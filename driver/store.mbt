///|
/// Serialise comparison with insertion. Repeating a plan is a read until
/// its attempt ends in failure or is void. A fresh confirmation then has
/// its own id and can never inherit the previous attempt's tag.
fn save(
  store : @db.Store,
  draft : @release.Plan,
  dry_run : Bool,
) -> @release.Answer raise {
  let snapshot = ToJson::to_json(draft)
  let (id, changed) = store.write(dry_run~, tx => {
    let old = tx.query(
      (
        #|SELECT id FROM plans WHERE plan = ? AND NOT EXISTS (
        #|  SELECT 1 FROM progress WHERE plan_id = plans.id
        #|  AND json_extract(progress,'$.state') IN ('void','failed')
        #|) ORDER BY rowid DESC LIMIT 1
      ),
      [Text(snapshot.stringify())],
    )
    if old.length() > 0 {
      return old[0].text(0)
    }
    let id = tx.query("SELECT lower(hex(randomblob(8)))", [])[0].text(0)
    tx.execute("INSERT INTO plans(id, plan) VALUES (?, ?)", [
      Text(id),
      Text(snapshot.stringify()),
    ])
    tx.change(kind="plan", id~, from=None, to=Some(snapshot))
    id
  })
  draft.preview(if dry_run && changed { "" } else { id }, changed)
}

///|
fn load(store : @db.Store, id : String?) -> @release.Batch? raise {
  store.read(tx => {
    let rows = match id {
      None =>
        tx.query("SELECT id, plan FROM plans ORDER BY rowid DESC LIMIT 1", [])
      Some(id) =>
        tx.query("SELECT id, plan FROM plans WHERE id = ?", [Text(id)])
    }
    guard rows is [row] else { return None }
    let id = row.text(0)
    let plan : @release.Plan = @json.from_json(@json.parse(row.text(1)))
    let progress = plan.repositories.map(entry => {
      let saved = tx.query(
        "SELECT progress FROM progress WHERE plan_id = ? AND repo = ?",
        [Text(id), Text(entry.repo)],
      )
      if saved is [row] {
        @json.from_json(@json.parse(row.text(0)))
      } else {
        entry.initial()
      }
    })
    Some({ id, plan, progress, cursor: tx.cursor(), })
  })
}

///|
async fn saved_batch(
  db : String,
  id : String?,
  run : Bool,
  preview : Bool,
) -> @release.Answer {
  let store = @db.open(db, migrations=@core.migrations)
  defer store.close()
  if run && !preview {
    let lock = @fs.open(
      db + ".run.lock",
      mode=ReadWrite,
      create_mode=OpenOrCreate,
    )
    defer lock.close()
    // Older versions hold this exclusively and know no repository names.
    guard lock.try_lock(Shared) else {
      return @release.refuse(Busy, "an older sendoff is running in this store")
    }
    guard load(store, id) is Some(snapshot) else {
      return @release.refuse(UnknownPlan, "no matching plan in this store")
    }
    let held = match reserve(snapshot) {
      Err(refusal) => return refusal
      Ok(file) => file
    }
    defer held.close()
    // A previous run may have finished between reading the immutable plan
    // and obtaining its names. Only trust progress read after admission.
    guard load(store, id) is Some(batch) else {
      return @release.refuse(UnknownPlan, "no matching plan in this store")
    }
    return execute(store, batch)
  }
  guard load(store, id) is Some(batch) else {
    return @release.refuse(UnknownPlan, "no matching plan in this store")
  }
  batch.report(run~, preview~, changed=false)
}
