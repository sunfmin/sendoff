///|
priv struct Job {
  store : @db.Store
  batch : @release.Batch
  entry : @release.Entry
  dir : String
  index : Int32
}

///|
fn Job::progress(self : Job) -> @release.Progress {
  self.batch.progress[self.index]
}

///|
/// Commit each transition and its change record together. No transaction
/// spans an external command. A concurrent status sees the step we await.
fn Job::record(self : Job, progress : @release.Progress) -> Unit raise {
  let before = self.progress()
  if before == progress {
    return
  }
  let id = self.batch.id
  let repo = self.entry.repo
  let value = ToJson::to_json(progress)
  self.store.write(dry_run=false, tx => {
    tx.execute(
      (
        #|INSERT INTO progress(plan_id,repo,progress) VALUES (?,?,?)
        #|ON CONFLICT(plan_id,repo) DO UPDATE SET progress=excluded.progress
      ),
      [Text(id), Text(repo), Text(value.stringify())],
    )
    tx.change(
      kind="progress",
      id="\{id}/\{repo}",
      from=if before.state == "planned" {
        None
      } else {
        Some(ToJson::to_json(before))
      },
      to=Some(value),
    )
  })
  |> ignore
  self.batch.progress[self.index] = progress
}

///|
async fn Job::say(self : Job, message : String) -> Unit {
  @stdio.stderr.text.write(
    "\{self.entry.repo} v\{self.entry.target}  \{message}\n",
  ) catch {
    _ => ()
  }
}

///|
async fn Job::step(self : Job, step : String) -> Unit {
  self.record({
    ..self.progress(),
    step,
    state: "running",
    reason: "",
    runner: false,
  })
  self.say(activity(step))
}

///|
fn activity(step : String) -> String {
  match step {
    "gate" => "greenlight run ./gate.sh"
    "build" => "\{script} build"
    "publish" => "\{script} publish"
    "tag" => "pushing the reviewed tag"
    "retiring" => "removing the unpublished tag"
    "dispatch" => "dispatching release.yml"
    "verify" => "checking the tap formula and signed archive"
    "installed" => "checking the local installation"
    _ => step
  }
}

///|
/// Never forward publisher output or a gate log. A quiet, long-running
/// command still reports its current step once a minute.
async fn Job::follow(self : Job) -> Unit {
  @async.with_task_group(async fn(group) {
    group.spawn_bg(
      async fn() {
        while true {
          @async.sleep(60000)
          let p = self.progress()
          let waiting = if p.run != "" && p.step is ("workflow" | "cancelling") {
            "run \{p.run} in \{self.entry.tap()}"
          } else {
            activity(p.step)
          }
          self.say("waiting for \{waiting}")
        }
      },
      no_wait=true,
    )
    if self.progress().step == "installed" {
      self.refresh()
    } else {
      self.perform()
    }
  })
}

///|
priv suberror Moved {
  Moved(String)
}

///|
async fn Job::validate(self : Job) -> Checkout {
  let e = self.entry
  let p = self.progress()
  let tree = checkout(self.batch.plan.root, e.repo)
  let remote = tree.origin
  let base = remote.latest(except=e.target)
  let tag = remote.tag(e.target)
  let expected = if p.commit == "" { e.head } else { p.commit }
  let resuming_version = p.step == "version" && tree.head == e.head
  let own_tag = tag is Some(t) &&
    t.object == p.tag_object &&
    t.commit == expected
  let config = tracked_contract(tree.dir) catch {
    Problem(why) => raise Moved("\{e.repo}: \{why}")
    error => raise error
  }
  let change = @policy.drift(
    identity=tree.owner == e.owner &&
      tree.private_repo == e.private_repo &&
      config == e.config,
    branch=tree.branch == e.branch && remote.branch == e.branch,
    clean=!tree.dirty,
    head=tree.head == expected || resuming_version,
    origin=if own_tag {
      remote.head == expected
    } else {
      remote.head == e.head || (p.tag_object != "" && remote.head == expected)
    },
    tag=own_tag || (tag is None && (p.attempts == 0 || p.step == "retiring")),
    history=base.version == e.previous && base.commit == e.base,
  )
  let why = match change {
    Stable => return tree
    Repository => "origin identity, visibility or sendoff.toml changed"
    Branch => "branch changed, expected \{e.branch}"
    Dirty => "checkout is dirty"
    Head => "HEAD moved from \{expected} to \{tree.head}"
    Origin => "origin/\{e.branch} moved to \{remote.head}"
    Tag =>
      match tag {
        None => "origin lost v\{e.target}"
        Some(t) =>
          "origin's v\{e.target} is held at \{t.commit} by another release"
      }
    History => "base tag changed to v\{base.version} at \{base.commit}"
  }
  raise Moved("\{e.repo}: \{why}")
}

///|
fn void_plan(jobs : FixedArray[Job], why : String) -> Unit raise {
  for job in jobs {
    let p = job.progress()
    if p.state != "done" && p.state != "refused" {
      job.record({ ..p, state: "void", reason: why, })
    }
  }
}

///|
async fn execute(store : @db.Store, batch : @release.Batch) -> @release.Answer {
  let entries = batch.plan.repositories
  let jobs : FixedArray[Job] = entries.mapi((index, entry) => {
    store,
    batch,
    entry,
    index,
    dir: "\{batch.plan.root}/\{entry.repo}",
  })
  let before = batch.progress.copy()
  let report = () => {
    batch.report(run=true, preview=false, changed=before != batch.progress)
  }
  // A killed invalidation is finished before any local or remote effect.
  for p in before {
    if p.state == "void" {
      void_plan(jobs, p.reason)
      return report()
    }
  }
  let ready = FixedArray::make(jobs.length(), false)
  let unavailable = FixedArray::make(jobs.length(), false)
  for job in jobs {
    if job.progress().state == "refused" || job.progress().step == "retired" {
      continue
    }
    try job.validate() |> ignore catch {
      Moved(why) => {
        if job.progress().state == "done" {
          job.record({ ..job.progress(), state: "void", reason: why, })
        }
        void_plan(jobs, why)
        return report()
      }
      error => {
        let reason = match error {
          Problem(why) => why
          _ => "could not read checkout or origin"
        }
        unavailable[job.index] = true
        job.record({ ..job.progress(), state: "failed", reason, })
      }
    }
  }
  for i, job in jobs {
    let p = job.progress()
    if p.state == "refused" || p.step == "retired" || unavailable[i] {
      continue
    }
    if p.step != "installed" && job.entry.blocker(entries, ready) is Some(name) {
      job.record({ ..p, state: "blocked", reason: "waiting for \{name}", })
      continue
    }
    try {
      job.follow()
      ready[i] = job.progress().state == "done"
    } catch {
      Moved(why) => {
        void_plan(jobs, why)
        break
      }
      Problem(why) => {
        job.say(why)
        job.record({ ..job.progress(), state: "failed", reason: why, })
      }
      @db.Failed(why) => raise @db.Failed(why)
      _ =>
        job.record({
          ..job.progress(),
          state: "failed",
          reason: "cannot finish this step, check the host and retry",
        })
    }
  }
  report()
}
