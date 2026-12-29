///|
priv struct Job {
  store : @db.Store
  batch : @release.Batch
  gates : @async.Mutex
  entry : @release.Entry
  dir : String
  index : Int32
  refused : Ref[Int64]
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
          let waiting = if p.run != "" &&
            p.step is ("workflow" | "executing" | "cancelling") {
            "run \{p.run} in \{self.entry.tap()}"
          } else {
            activity(p.step)
          }
          self.say("waiting for \{waiting}")
        }
      },
      no_wait=true,
    )
    self.perform()
  })
}

///|
priv suberror Moved {
  Moved(String)
}

///|
async fn Job::validate(self : Job, require_tag~ : Bool = false) -> Checkout {
  let e = self.entry
  let p = self.progress()
  let tree = checkout(self.batch.plan.root, e.repo)
  let remote = tree.origin
  guard tree.owner == e.owner && tree.private_repo == e.private_repo else {
    raise Moved("\{e.repo}: origin identity or visibility changed")
  }
  // Once the lock exists it fixes the release commit. Later work on
  // the default branch cannot invalidate publication or prevent cleanup.
  if remote.tag(e.target) is Some(tag) {
    if e.current() && tag.commit == e.base {
      return tree
    }
    guard tag.object == p.tag_object && tag.commit == p.commit else {
      raise Moved(
        "\{e.repo}: origin's \{e.tag()} is held at \{tag.commit} by another release",
      )
    }
    return tree
  }
  if p.step == "retiring" {
    return tree
  }
  guard !require_tag && !e.current() && p.attempts == 0 else {
    raise Moved("\{e.repo}: origin lost \{e.tag()}")
  }
  let config = tracked_contract(tree.dir) catch {
    Problem(why) => raise Moved("\{e.repo}: \{why}")
    error => raise error
  }
  guard config == e.config else {
    raise Moved("\{e.repo}: sendoff.toml changed")
  }
  guard tree.branch == e.branch && remote.branch == e.branch else {
    raise Moved("\{e.repo}: branch changed, expected \{e.branch}")
  }
  guard !tree.dirty ||
    (p.step == "rollback" && tree.head == p.commit && self.at_parent_tree()) else {
    raise Moved("\{e.repo}: checkout is dirty")
  }
  let expected = if p.commit == "" { e.head } else { p.commit }
  guard tree.head == expected ||
    (p.step is ("version" | "rollback") && tree.head == e.head) else {
    raise Moved("\{e.repo}: HEAD moved from \{expected} to \{tree.head}")
  }
  guard remote.head == e.head || (p.tag_object != "" && remote.head == expected) else {
    raise Moved("\{e.repo}: origin/\{e.branch} moved to \{remote.head}")
  }
  let base = remote.latest()
  guard base.version == e.previous && base.commit == e.base else {
    raise Moved(
      "\{e.repo}: base tag changed to v\{base.version} at \{base.commit}",
    )
  }
  tree
}

///|
fn invalidation(batch : @release.Batch) -> String? {
  batch.progress.iter().find_first(p => p.state == "void").map(p => p.reason)
}

///|
fn Job::require_valid_plan(self : Job) -> Unit raise Moved {
  if invalidation(self.batch) is Some(why) {
    raise Moved(why)
  }
}

///|
/// A sibling can already have pushed while this checkout moved. Reconcile
/// its recorded tag with origin so it can still finish or clean up.
async fn void_plan(batch : @release.Batch, jobs : FixedArray[Job]) -> Unit {
  guard invalidation(batch) is Some(why) else { return }
  for job in jobs {
    let p = job.progress()
    if !(p.state is ("done" | "refused" | "void")) && p.tag_object == "" {
      job.invalidate(why)
    }
  }
}

///|
async fn execute(
  store : @db.Store,
  batch : @release.Batch,
  held : Reservation,
) -> @release.Answer {
  let entries = batch.plan.repositories
  let gates = @async.Mutex::Mutex()
  let jobs : FixedArray[Job] = entries.mapi((index, entry) => {
    store,
    batch,
    gates,
    entry,
    index,
    refused: Ref(0),
    dir: "\{batch.plan.root}/\{entry.repo}",
  })
  let before = batch.progress.copy()
  // Finish a killed invalidation before starting any more work.
  void_plan(batch, jobs)
  let unavailable = FixedArray::make(jobs.length(), false)
  for job in jobs {
    if job.progress().state is ("refused" | "done" | "void") ||
      job.progress().step == "retired" {
      continue
    }
    try job.validate() |> ignore catch {
      Moved(why) => {
        job.invalidate(why)
        void_plan(batch, jobs)
      }
      error => {
        let why = match error {
          Problem(why) => why
          _ => "could not read checkout or origin"
        }
        let reason = job.recover_stamp(why)
        unavailable[job.index] = true
        job.record({ ..job.progress(), state: "failed", reason, })
      }
    }
  }
  // The saved order puts every prerequisite first. Join just those tasks,
  // so a slow unrelated workflow cannot hold up a ready dependent.
  @async.with_task_group(fn(group) {
    let tasks : Array[@async.Task[Unit]] = []
    for i, job in jobs {
      let task = group.spawn(async fn() {
        let p = job.progress()
        if !p.pending() || unavailable[i] {
          return
        }
        for j, other in jobs {
          let name = other.entry.repo
          if job.entry.needs(name) {
            tasks[j].wait()
            if other.progress().state != "done" {
              job.record({
                ..p,
                state: "blocked",
                reason: "waiting for \{name}",
              })
              return
            }
          }
        }
        job.run()
        // Done is also a release whose `after` step was given up.
        if job.progress().state == "done" {
          held.finish(job.entry.repo) catch {
            _ => ()
          }
        }
      })
      tasks.push(task)
    }
  })
  // Each task owns just its row. Finish invalidation after all writers join.
  void_plan(batch, jobs)
  batch.report(run=true, preview=false, changed=before != batch.progress)
}

///|
async fn Job::invalidate(self : Job, why : String) -> Unit {
  let reason = self.recover_stamp(why)
  self.record({ ..self.progress(), state: "void", reason, })
}

///|
async fn Job::run(self : Job) -> Unit {
  self.follow() catch {
    Moved(why) => self.invalidate(why)
    @db.Failed(why) => raise @db.Failed(why)
    error => {
      let why = match error {
        Problem(why) => why
        Limited(why) => "\{why}, then resume with sendoff run \{self.batch.id}"
        _ => "cannot finish this step, check the host and retry"
      }
      let reason = self.recover_stamp(why)
      self.say(reason)
      self.record({ ..self.progress(), state: "failed", reason, })
    }
  }
}
