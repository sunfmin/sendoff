///|
async fn Job::dispatch(self : Job, work : String, before : String) -> Unit {
  let e = self.entry
  let p = self.progress()
  let attempt = p.attempts + 1
  let step = if e.config.publish == "self" { "publish" } else { "dispatch" }
  self.say("\{step} attempt \{attempt}")
  self.record({
    ..p,
    step,
    state: "running",
    attempts: attempt,
    before,
    run: "",
    since: seconds(),
  })
  if e.config.publish == "self" {
    let ran = invoke(self.dir, "\{self.dir}/\{script}", [
      "publish",
      e.tag(),
      "\{work}/out",
      "\{work}/notes",
    ])
    if ran.exit_code != 0 {
      raise Problem("publisher failed, checking publication before cleanup")
    }
  } else {
    let args = [
      "workflow",
      "run",
      "release.yml",
      "-R",
      e.tap(),
      "-f",
      "repo=\{e.repo}",
      "-f",
      "tag=\{e.tag()}",
    ]
    if e.config.archs != @release.defaults.archs {
      args.append(["-f", "archs=\{e.config.archs}"])
    }
    let ran = invoke(self.dir, "gh", args)
    if ran.exit_code != 0 {
      self.say("dispatch reply lost, looking for its run")
    }
  }
}

///|
async fn Job::find_run(self : Job) -> String {
  let p = self.progress()
  if p.run != "" {
    return p.run
  }
  while true {
    let runs = self.runs(source=false)
    if @release.after(runs.newest, p.before) {
      self.record({ ..p, run: runs.newest, step: "workflow", })
      return runs.newest
    }
    let left = remaining(p.since)
    guard left > 0 else {
      raise Problem(
        "no new release.yml run visible, keeping tag pending confirmation",
      )
    }
    self.pause("waiting for release.yml to appear", left, 5)
  } nobreak {
    raise Problem("no release.yml run found")
  }
}

///|
async fn Job::wait_run(self : Job) -> Unit {
  let id = self.find_run()
  let tap = self.entry.tap()
  let url = "https://github.com/\{tap}/actions/runs/\{id}"
  self.say("waiting for \{url}")
  while true {
    let text = self.read_gh([
      "run", "view", id, "-R", tap, "--json", "status,conclusion",
    ])
    guard @json.parse(text)
      is { "status": String(status), "conclusion": conclusion, .. } else {
      raise Problem("cannot read workflow status")
    }
    if status == "completed" {
      if conclusion is String("success") {
        return
      }
      raise Problem("workflow failed, inspect \{url}")
    }
    let left = remaining(self.progress().since)
    guard left > 0 else { raise Problem("workflow still active at \{url}") }
    self.pause("waiting for \{url}", left, 15)
  }
}

///|
async fn Job::publish(self : Job, work : String) -> Unit {
  let e = self.entry
  let p = self.progress()
  let seen = self.publication()
  let tree = self.validate()
  let facts : @policy.Evidence = {
    ours: tree.origin.tag(e.target) is Some(tag) && tag.object == p.tag_object,
    public_version: seen.protects(e) ||
    (e.config.publish == "self" && seen.source_release),
    formula: @release.formula_matches(seen.formula, e.target),
    active: seen.tap.active,
    success: seen.tap.success,
    uncertain: false,
    failed: false,
  }
  let notes = e.notes()
  let file = "\{work}/notes"
  @fs.write_text(file, notes, permission=0o600)
  match facts.next(issued=p.attempts != 0) {
    Publish => self.dispatch(work, seen.tap.newest)
    Hold => raise Problem("publication already exists, cannot republish")
    Observe | Verify => ()
    Stop => raise Problem("release stopped")
  }
  if e.config.publish == "tap" && !facts.formula {
    self.wait_run()
  }
  if e.config.publish == "tap" && self.progress().run != "" {
    let body = self.release_body(source=false)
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
