///|
/// The checkouts that opt in are the list of tools. A linked worktree is
/// another view of one of them, not another tool.
async fn opted_in(root : String) -> Array[String] {
  let names = []
  for name in @fs.readdir(root) {
    let dir = "\{root}/\{name}"
    let checkout = (@fs.kind("\{dir}/.git", follow_symlink=false) == Directory) catch {
      _ => false
    }
    if checkout &&
      @release.name_ok(name) &&
      invoke(
        dir,
        "git",
        ["ls-files", "--error-unmatch", "--", "sendoff.toml"],
        env={ "GIT_OPTIONAL_LOCKS": "0" },
        stdout=Discard,
      ).exit_code ==
      0 {
      names.push(name)
    }
  }
  names.sort()
  names
}

///|
/// Plans with a progress row were confirmed and started. One that was only
/// saved still waits for the owner and is never continued at night.
fn begun(store : @db.Store) -> Array[@release.Batch] raise {
  let ids = store.read(tx => {
    tx
    .query(
      "SELECT id FROM plans WHERE id IN (SELECT plan_id FROM progress) ORDER BY rowid",
      [],
    )
    .map(row => row.text(0))
  })
  let batches = []
  for id in ids {
    if load(store, Some(id)) is Some(batch) {
      batches.push(batch)
    }
  }
  batches
}

///|
fn local_time(tx : @db.Tx) -> String raise {
  tx.query("SELECT strftime('%Y-%m-%d %H:%M','now','localtime')", [])[0].text(0)
}

///|
priv struct Watch {
  store : @db.Store
  db : String
  id : Int64
  mut night : @release.Night
}

///|
fn begin_night(store : @db.Store, db : String) -> Watch raise {
  let ((id, night), _) = store.write(dry_run=false, tx => {
    let night : @release.Night = {
      started: local_time(tx),
      ended: "",
      shares: [],
      fault: "",
    }
    let value = ToJson::to_json(night)
    tx.execute("INSERT INTO nights(night) VALUES (?)", [Text(value.stringify())])
    let id = tx.query("SELECT last_insert_rowid()", [])[0].int64(0)
    tx.change(kind="night", id=id.to_string(), from=None, to=Some(value))
    (id, night)
  })
  { store, db, id, night, }
}

///|
fn Watch::record(self : Watch, night : @release.Night) -> Unit raise {
  let value = ToJson::to_json(night)
  self.store.write(dry_run=false, tx => {
    tx.execute("UPDATE nights SET night = ? WHERE id = ?", [
      Text(value.stringify()),
      Int64(self.id),
    ])
    tx.change(
      kind="night",
      id=self.id.to_string(),
      from=Some(ToJson::to_json(self.night)),
      to=Some(value),
    )
  })
  |> ignore
  self.night = night
}

///|
fn Watch::finish(self : Watch, fault : String) -> Unit raise {
  self.record({ ..self.night, ended: self.store.read(local_time), fault, })
}

///|
/// Record what the night takes up before running it, so a killed night
/// still says which plans it was in.
fn Watch::take_up(self : Watch, share : @release.Share) -> Unit raise {
  let shares = self.night.shares.iter().collect()
  shares.push(share)
  self.record({ ..self.night, shares: FixedArray::from_array(shares), })
}

///|
/// Run one plan as `sendoff run` does. A refusal, `busy` among them, comes
/// back as it is and ends the night.
async fn Watch::release(
  self : Watch,
  share : @release.Share,
) -> @release.Answer? {
  self.take_up(share)
  let answer = saved_batch(self.db, Some(share.plan), true, false)
  guard ToJson::to_json(answer) is { "error": String(why), .. } else {
    return None
  }
  self.finish(why)
  Some(answer)
}

///|
/// Finish what earlier runs began, then plan and release what is new.
async fn Watch::work(
  self : Watch,
  root : String,
  shares : Array[@release.Share],
) -> @release.Answer? {
  for share in shares {
    if self.release(share) is Some(refusal) {
      return Some(refusal)
    }
  }
  let tried = night_batches(self.store, self.night)
  let plan = nightly_plan(root, opted_in(root), tried)
  if plan.repositories.is_empty() {
    return None
  }
  let saved = save(self.store, plan, false)
  guard ToJson::to_json(saved) is { "id": String(id), .. } else {
    raise Problem("the night's plan was not saved")
  }
  let share : @release.Share = {
    plan: id,
    repos: plan.repositories.map(e => e.repo),
  }
  if plan.repositories.iter().any(e => e.reason == "") {
    return self.release(share)
  }
  // A plan of refusals alone has nothing to run. It keeps their reasons.
  self.take_up(share)
  None
}

///|
fn night_batches(
  store : @db.Store,
  night : @release.Night,
) -> Array[@release.Batch] raise {
  let batches = []
  for share in night.shares {
    if load(store, Some(share.plan)) is Some(batch) {
      batches.push(batch)
    }
  }
  batches
}

///|
/// Read every tool as `plan` does. One that already failed tonight at the
/// same commit is refused before the order is made, with what needs it.
async fn nightly_plan(
  root : String,
  names : Array[String],
  tried : Array[@release.Batch],
) -> @release.Plan {
  let entries = inspect(root, names)
  @release.nightly(root, entries.map(e => e.after_attempts(tried)))
}

///|
async fn nightly(
  db : String,
  root : String?,
  dry_run : Bool,
) -> @release.Answer {
  let root = open_root(root)
  let store = @db.open(db, migrations=@core.migrations)
  defer store.close()
  let open = @release.unfinished(begun(store))
  let shares = open.map(batch => @release.Share::{
    plan: batch.id,
    repos: batch.pending(),
  })
  if dry_run {
    return foresee(root, open, shares)
  }
  let watch = begin_night(store, db)
  let mut fault = "stopped on an unexpected error, run sendoff doctor"
  errdefer watch.finish(fault)
  let refusal = watch.work(root, shares) catch {
    Problem(why) => {
      fault = why
      raise Problem(why)
    }
    error => raise error
  }
  if refusal is Some(refusal) {
    return refusal
  }
  watch.finish("")
  let fields = last_night(store, watch.night)
  fields["changed"] = Json::boolean(!watch.night.shares.is_empty())
  if fields.get("released") is Some(Object(rows)) && !rows.is_empty() {
    fields["undo"] = Json::null()
    fields["irreversible"] = Json::string("a public version stays, fix forward")
  }
  @release.answer(Json::object(fields))
}

///|
/// Tonight's answer from the same reads, with nothing saved.
async fn foresee(
  root : String,
  open : Array[@release.Batch],
  shares : Array[@release.Share],
) -> @release.Answer {
  let names = opted_in(root)
  let plan = nightly_plan(root, names, [])
  let draft : @release.Batch = {
    id: "",
    plan,
    progress: plan.repositories.map(e => e.initial()),
    cursor: "",
  }
  let night : @release.Night = {
    started: "",
    ended: "",
    shares: FixedArray::from_array(
      [..shares, { plan: "", repos: plan.repositories.map(e => e.repo), }],
    ),
    fault: "",
  }
  let fields = night.report([..open, draft], preview=true)
  fields["continues"] = ToJson::to_json(open.map(batch => batch.id))
  fields["tools"] = ToJson::to_json(names)
  fields["changed"] = Json::boolean(false)
  @release.answer(Json::object(fields))
}

///|
fn last_night(
  store : @db.Store,
  night : @release.Night,
) -> Map[String, Json] raise {
  let fields : Map[String, Json] = {
    "started": Json::string(night.started),
    "ended": if night.ended == "" {
      Json::null()
    } else {
      Json::string(night.ended)
    },
  }
  let fault = if night.ended == "" {
    "still running, or stopped and left for the next night to continue"
  } else {
    night.fault
  }
  if fault != "" {
    fields["fault"] = Json::string(fault)
  }
  let batches = night_batches(store, night)
  for key, value in night.report(batches, preview=false) {
    fields[key] = value
  }
  fields
}
