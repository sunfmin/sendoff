///|
/// Compare and delete one annotated tag by its unpeeled object id.
/// No branch refspec or global force flag belongs in this transaction.
async fn Job::remove_tag(self : Job) -> Unit {
  let p = self.progress()
  let e = self.entry
  let tag_ref = "refs/tags/\{e.tag()}"
  self.say("removing unpublished \{e.tag()} at \{p.tag_object}")
  let ran = invoke(
    self.dir,
    "git",
    [
      "push",
      "--porcelain",
      "--no-signed",
      "--no-follow-tags",
      "--recurse-submodules=no",
      "--force-with-lease=\{tag_ref}:\{p.tag_object}",
      "origin",
      ":\{tag_ref}",
    ],
    env={ "GIT_TERMINAL_PROMPT": "0" },
  )
  let remote = origin(self.dir)
  if remote.tag(e.target) is Some(_) {
    if ran.exit_code != 0 {
      raise Problem(
        "origin refused removal or the tag changed, check \{e.tag()}",
      )
    }
    raise Problem("another tag is present, leaving it alone")
  }
}

///|
/// Failure is positive evidence. Neither a missing run nor an error
/// observing a run allows a retry or deletion. A post-tag source archive
/// can independently make this version public.
async fn Job::failure_facts(
  self : Job,
) -> (@policy.Evidence, Bool, Publication) {
  let e = self.entry
  let p = self.progress()
  let seen = self.publication()
  let tree = self.validate()
  let failed = if e.config.publish == "self" {
    p.step == "publish_failed" || p.step == "retiring"
  } else if p.run == "" {
    p.attempts > 0 &&
    p.step is ("rejected" | "retiring") &&
    seen.tap.newest == p.before &&
    !@release.after(seen.tap.unnamed, p.before)
  } else {
    p.attempts > 0 && seen.tap.newest == p.run && seen.tap.failed
  }
  let facts = seen.evidence(
    e,
    ours=tree.origin.tag(e.target) is Some(tag) &&
      tag.object == p.tag_object &&
      tag.commit == p.commit,
  )
  (facts, failed, seen)
}

///|
/// The removal intent survives a lost reply. Absence on restart finishes
/// this attempt. A different tag can only belong to another release.
async fn Job::retire(self : Job) -> Unit {
  let p = self.progress()
  let tree = self.validate()
  if tree.origin.tag(self.entry.target) is Some(_) {
    let (facts, failed, _) = self.failure_facts()
    guard facts.may_remove(failed~) else {
      raise Problem("a publication or run may exist, leaving the tag alone")
    }
    self.remove_tag()
  }
  self.record({ ..p, state: "failed", step: "retired", })
}

///|
async fn Job::failed(
  self : Job,
  work : String,
  reason : String,
  shortage~ : Bool,
) -> Unit {
  let p = self.progress()
  let (facts, failed, seen) = self.failure_facts()
  if facts.retry(p.attempts, shortage~, failed~) {
    self.say("\{reason}, trying once more")
    if !self.dispatch(work, seen) {
      self.failed(work, reason, shortage~)
    }
    return
  }
  guard facts.may_remove(failed~) else {
    if shortage && p.attempts == 2 && failed && facts.ours && facts.tap_clear() {
      self.record({ ..p, step: "workflow", runner: true, })
    }
    raise Problem(
      "\{reason}, keeping tag because publication cannot be excluded",
    )
  }
  self.record({ ..p, step: "retiring", reason, runner: shortage, })
  self.retire()
  raise Problem(reason)
}
