///|
/// Check the checkout and tag after reading the tap. A self-publisher
/// runs local code even after the tag has locked the release.
async fn Job::require_new_version(self : Job, tagged~ : Bool) -> Unit {
  let e = self.entry
  check_public_version(self.dir, e, tagged~) |> ignore
  let tree = self.validate(require_tag=tagged)
  if e.config.publish == "self" {
    self.require_script(tree)
  }
}

///|
async fn Job::require_script(self : Job, tree : Checkout) -> Unit {
  let head = self.progress().commit
  guard tree.head == head &&
    !tree.dirty &&
    tracked_contract(tree.dir) == self.entry.config else {
    raise Problem("resume from a clean checkout at \{head}")
  }
}

///|
async fn Job::run_script(
  self : Job,
  name : String,
  args : Array[String],
) -> Int32 {
  invoke(
    self.dir,
    "\{self.dir}/\{script}",
    [name, self.entry.tag(), ..args],
    stdout=Discard,
  ).exit_code
}

///|
/// False when a rate limit came between the evidence and the request. No
/// request was accepted then, and the caller has to look again.
async fn Job::dispatch(self : Job, work : String, seen : Publication) -> Bool {
  let e = self.entry
  let p = self.progress()
  let attempt = p.attempts + 1
  let step = if e.config.publish == "self" { "publish" } else { "dispatch" }
  let before = seen.tap.newest
  self.require_new_version(tagged=true)
  if github.until != seen.until {
    return false
  }
  self.say("\{step} attempt \{attempt}")
  self.record({
    ..p,
    step,
    state: "running",
    runner: false,
    reason: "",
    attempts: attempt,
    before,
    run: "",
    since: seconds(),
  })
  if e.config.publish == "self" {
    if self.run_script("publish", ["\{work}/out", "\{work}/notes"]) != 0 {
      self.record({ ..self.progress(), step: "publish_failed", })
      self.failed(work, "publisher failed", shortage=false)
    }
  } else {
    let args = e.dispatch_args()
    let ran = @async.with_timeout_opt(30000, async fn() {
      invoke(self.dir, "gh", args, stderr=Collect)
    })
    if ran is Some(reply) &&
      reply.exit_code != 0 &&
      @release.rate_limited(reply.stderr_text()) {
      // GitHub answered with a refusal, so unlike a lost reply this request
      // started nothing.
      self.record(p)
      github.refused(self.dir)
      self.require_patience()
      return false
    } else if ran is Some(reply) &&
      reply.exit_code == 0 &&
      e.dispatched(reply.stdout_text()) is Some(run) &&
      @release.after(run, before) {
      self.record({ ..self.progress(), run, step: "workflow", })
    } else if ran is Some(reply) &&
      reply.exit_code != 0 &&
      @release.rejected(reply.stderr_text()) {
      self.record({ ..self.progress(), step: "rejected", })
      self.say("dispatch rejected, checking for a run")
    } else if !(ran is Some(reply) && reply.exit_code == 0) {
      self.say("dispatch reply lost, looking for its run")
    }
  }
  true
}

///|
/// GitHub can answer reads and still refuse to dispatch. All refusals of one
/// run together may take no longer than one read may wait.
fn Job::require_patience(self : Job) -> Unit raise Limited {
  if self.refused.val == 0 {
    self.refused.val = seconds()
  }
  let elapsed = seconds() - self.refused.val
  guard interval("RELEASE_RATE_LIMIT", @policy.RATE_SECONDS, elapsed~) > 0 else {
    raise Limited(github.limited())
  }
}

///|
fn Job::recovery(self : Job, why : String) -> String {
  let command = self.entry.dispatch_args().join(" ")
  "\{why}. Only after confirming GitHub did not start it and nothing was published, run\n  gh \{command}\nThen resume with sendoff run \{self.batch.id}"
}

///|
/// Only a lost dispatch reply leaves the run to be found by its title.
async fn Job::find_run(self : Job, work : String) -> String {
  while true {
    let p = self.progress()
    if p.run != "" {
      return p.run
    }
    let last = p.step == "rejected" || remaining(p.since) == 0
    let age = if last { 0 } else { SHARED_SECONDS }
    let runs = self.runs(source=false, age~) catch {
      // Nothing was seen, so nothing says that a second dispatch is safe.
      Problem(why) =>
        raise Problem(
          "\{why}, keeping tag. Resume later with sendoff run \{self.batch.id}",
        )
      error => raise error
    }
    // A rate limit during that read has moved `since`.
    let p = self.progress()
    // An untitled run can be this release, whatever other run has the title.
    let unnamed = @release.after(runs.unnamed, p.before)
    if !unnamed && @release.after(runs.newest, p.before) {
      self.record({ ..p, run: runs.newest, step: "workflow", })
      return runs.newest
    }
    if !unnamed && p.step == "rejected" {
      self.failed(
        work,
        "GitHub rejected the release.yml dispatch",
        shortage=false,
      )
    }
    let left = remaining(p.since)
    guard left > 0 || !last else {
      raise Problem(
        if unnamed {
          "GitHub has not named run \{runs.unnamed} of release.yml yet, which may be this release. Do not dispatch it again, resume later with sendoff run \{self.batch.id}"
        } else {
          self.recovery("no new release.yml run visible, keeping tag")
        },
      )
    }
    let awaited = if unnamed {
      "GitHub to name run \{runs.unnamed} of release.yml"
    } else {
      "release.yml to appear"
    }
    self.pause("waiting for \{awaited}", left, 15)
  } nobreak {
    raise Problem("no release.yml run found")
  }
}

///|
async fn Job::wait_run(self : Job, work : String) -> Unit {
  while true {
    let id = self.find_run(work)
    guard self.observe(id) is Some((reason, shortage)) else { return }
    self.failed(work, reason, shortage~)
  }
}

///|
async fn Job::await_formula(self : Job) -> Unit {
  let e = self.entry
  while true {
    let formula = tap_formula(self.dir, e, job=self)
    if @release.formula_matches(formula, e.target) {
      return
    }
    guard !@release.protects(formula, e.target) else {
      raise Problem("tap formula changed, leaving the published version alone")
    }
    let left = remaining(self.progress().since)
    guard left > 0 else {
      raise Problem(
        "publisher may still be running, keeping tag until the formula appears",
      )
    }
    self.pause("waiting for \{e.formula()} from the publisher", left, 60)
  }
}

///|
async fn Job::publish(self : Job, work : String) -> Unit {
  let e = self.entry
  let p = self.progress()
  let seen = self.publication()
  if p.step == "publish_failed" &&
    !@release.formula_matches(seen.formula, e.target) {
    self.failed(work, "publisher failed", shortage=false)
  }
  let tree = self.validate()
  let facts = seen.evidence(
    e,
    ours=tree.origin.tag(e.target) is Some(tag) && tag.object == p.tag_object,
  )
  let notes = e.notes()
  let file = "\{work}/notes"
  @fs.write_text(file, notes, permission=0o600)
  match
    facts.next(issued=p.attempts != 0, publisher=e.config.publish == "self") {
    Publish => if !self.dispatch(work, seen) { return self.publish(work) }
    Hold => raise Problem("publication already exists, cannot republish")
    Observe | Verify => ()
  }
  if e.config.publish == "self" {
    if self.progress().step == "publish" && !facts.formula {
      self.await_formula()
    }
    return
  }
  if !facts.formula ||
    seen.tap.active ||
    p.step is ("workflow" | "executing" | "cancelling") ||
    (p.attempts > 0 && p.run == "" && @release.after(seen.tap.newest, p.before)) {
    self.wait_run(work)
  }
  if self.progress().attempts > 0 &&
    self.progress().step is ("workflow" | "executing" | "notes" | "cancelling") &&
    self.progress().run != "" {
    let body = release_body(self.dir, e, source=false, job=self)
    guard body is Some(body) else {
      raise Problem("workflow ended without a public release")
    }
    if body != notes {
      self.step("notes")
      output(
        self.dir,
        "gh",
        ["release", "edit", e.release(), "-R", e.tap(), "--notes-file", file],
        "could not set release notes",
      )
      |> ignore
    }
  }
}
