///|
priv enum Workflow {
  Finished(String)
  Active(String)
}

///|
async fn Job::view_run(self : Job, id : String) -> Workflow {
  let text = self.read_gh([
    "run",
    "view",
    id,
    "-R",
    self.entry.tap(),
    "--json",
    "status,conclusion",
  ])
  workflow(@json.parse(text))
}

///|
/// The run as the shared list of the tap last showed it. The list holds the
/// newest hundred, so an older run is asked for by itself.
async fn Job::watch_run(self : Job, id : String) -> Workflow {
  let list = self.list_runs(source=false, age=SHARED_SECONDS)
  match @release.run(list, id) {
    Some(row) => workflow(row)
    None => self.view_run(id)
  }
}

///|
fn workflow(run : Json) -> Workflow raise Problem {
  match run {
    { "status": String("completed"), "conclusion": String(result), .. } if result !=
      "" => Finished(result)
    { "status": String(status), .. } if status
      is ("queued" | "in_progress" | "waiting" | "pending" | "requested") =>
      Active(status)
    _ => raise Problem("cannot read workflow status, keeping tag")
  }
}

///|
async fn Job::jobs(self : Job, id : String) -> @policy.Jobs? {
  let text = self.read_gh([
    "api",
    "repos/\{self.entry.tap()}/actions/runs/\{id}/jobs?per_page=100",
    "--jq",
    "{total_count,jobs:[.jobs[]|{runner_id,conclusion,steps:(.steps|if type == \"array\" then map({}) else null end)}]}",
  ]) catch {
    Limited(why) => raise Limited(why)
    _ => return None
  }
  @release.jobs(text)
}

///|
async fn Job::cancel(
  self : Job,
  id : String,
  reason : String,
  shortage~ : Bool,
) -> Workflow {
  let p = self.progress()
  let e = self.entry
  guard p.attempts > 0 && p.run == id && @release.after(id, p.before) else {
    raise Problem("cannot cancel a run we did not dispatch")
  }
  self.validate() |> ignore
  let runs = self.runs(source=false)
  guard runs.newest == id &&
    runs.active &&
    !runs.success &&
    self.jobs(id) is Some(latest) else {
    raise Problem("run \{id} changed or may be executing, keeping tag")
  }
  if latest.running {
    return Active("in_progress")
  }
  guard latest.unstarted else {
    raise Problem("run \{id} may still publish, keeping tag")
  }
  self.record({ ..p, step: "cancelling", runner: shortage, reason, })
  self.say("\{reason}, cancelling run \{id}")
  invoke(self.dir, "gh", ["run", "cancel", id, "-R", e.tap()]) |> ignore
  let start = seconds()
  // Acknowledging a cancellation is not evidence that the run stopped.
  for i in 0..<6 {
    let result = self.view_run(id)
    if result is Finished(_) {
      return result
    }
    let left = remaining(start)
    if left == 0 || i == 5 {
      break
    }
    self.pause("waiting for run \{id} to stop", left, 5)
  }
  raise Problem("run \{id} may still publish, keeping tag")
}

///|
async fn Job::source_failure(self : Job) -> String? {
  let source = self.runs(source=true)
  let e = self.entry
  if source.failed &&
    @release.after(source.newest, self.progress().source_before) {
    let id = source.newest
    return Some(
      "source build failed at https://github.com/\{e.slug()}/actions/runs/\{id}, inspect gh run view \{id} -R \{e.slug()} --log-failed",
    )
  }
  None
}

///|
async fn Job::executing(self : Job, id : String) -> Unit {
  self.record({
    ..self.progress(),
    step: "executing",
    since: seconds(),
    runner: false,
  })
  self.say("run \{id} has a runner, waiting for execution")
}

///|
async fn Job::observe(self : Job, id : String) -> (String, Bool)? {
  let tap = self.entry.tap()
  let url = "https://github.com/\{tap}/actions/runs/\{id}"
  let inspect = "gh run view \{id} -R \{tap} --log-failed"
  self.say("waiting for \{url}")
  let mut status = ""
  let mut asked = 0L
  while true {
    // Watch the shared list. Ask for this run itself before giving up on it.
    let p = self.progress()
    let deciding = p.step == "cancelling" ||
      remaining(p.since, executing=p.step == "executing") == 0
    let mut state = if deciding {
      self.view_run(id)
    } else {
      self.watch_run(id)
    }
    if state is Finished("success") {
      return None
    }
    let ask = deciding ||
      !(state is Active(now) && now == status) ||
      interval("RELEASE_POLL", OWN_SECONDS, elapsed=seconds() - asked) == 0
    let source = if ask && !(p.step == "executing" && state is Active(_)) {
      asked = seconds()
      self.source_failure()
    } else {
      None
    }
    if source is Some(_) && !deciding {
      state = self.view_run(id)
      if state is Finished("success") {
        return None
      }
    }
    if state is Active(now) {
      status = now
      // A rate limit during these reads has moved `since`.
      let p = self.progress()
      let executing = p.step == "executing"
      let left = remaining(p.since, executing~)
      if executing {
        guard left > 0 || !deciding else {
          raise Problem(
            "run \{id} may still be executing, keeping tag, inspect \{url}",
          )
        }
        self.pause("run \{id} executing, waiting for \{url}", left, 15)
        continue
      }
      let wait = p.step != "cancelling" &&
        source is None &&
        (left > 0 || !deciding)
      let reported = if wait && (status != "in_progress" || !ask) {
        None
      } else {
        self.jobs(id)
      }
      if reported is Some({ running: true, .. }) {
        self.executing(id)
        continue
      }
      if wait {
        self.pause("run \{id} \{status}, waiting for \{url}", left, 15)
        continue
      }
      guard reported is Some(jobs) else {
        raise Problem("run \{id} jobs unknown, keeping tag, inspect \{url}")
      }
      let shortage = if p.step == "cancelling" {
        p.runner
      } else {
        source is None &&
        jobs.awaiting(waiting=status is ("queued" | "in_progress"))
      }
      let why = if p.step == "cancelling" {
        p.reason
      } else if shortage {
        "no GitHub runner for run \{id} before timeout"
      } else {
        source.unwrap_or(
          "run \{id} still \{status} at timeout, inspect \{inspect}",
        )
      }
      state = self.cancel(id, why, shortage~)
    }
    match state {
      Finished("success") => return None
      Finished(conclusion) => {
        if @release.formula_matches(
            tap_formula(self.dir, self.entry, job=self),
            self.entry.target,
          ) &&
          release_body(self.dir, self.entry, source=false, job=self) is Some(_) {
          let warning = "tap run \{id} ended with \{conclusion} after publication, check the atomgit mirror with \{inspect}"
          self.record({ ..self.progress(), warning: Some(warning), })
          self.say("warning: \{warning}")
          return None
        }
        if conclusion == "cancelled" && self.progress().step == "cancelling" {
          return Some((self.progress().reason, self.progress().runner))
        }
        if source is Some(why) {
          return Some((why, false))
        }
        if conclusion == "failure" &&
          self.jobs(id) is Some(jobs) &&
          jobs.shortage() {
          return Some(("GitHub gave run \{id} no runner", true))
        }
        return Some(("workflow did not succeed, inspect \{inspect}", false))
      }
      Active(_) => self.executing(id)
    }
  } nobreak {
    raise Problem("cannot read \{url}")
  }
}
