///|
/// Check the old object *advertised to this push* as well as ls-remote.
/// Git's normal receive-pack transaction also checks that object under
/// the ref lock. Forward the exact input to any repository pre-push hook.
let removal_hook =
  #|#!/bin/sh
  #|set -eu
  #|read -r src new dst old
  #|test "$src" = '(delete)'
  #|test "$dst" = "$SENDOFF_REF"
  #|test "$old" = "$SENDOFF_OBJECT"
  #|if read -r extra; then exit 1; fi
  #|if test -x "$SENDOFF_HOOK"; then
  #|  printf '%s %s %s %s\n' "$src" "$new" "$dst" "$old" | "$SENDOFF_HOOK" "$@"
  #|fi
  #|

///|
async fn Job::remove_tag(self : Job, work : String) -> Unit {
  let p = self.progress()
  let e = self.entry
  let tag_ref = "refs/tags/\{e.tag()}"
  let hook = git(self.dir, ["rev-parse", "--git-path", "hooks/pre-push"])
  @fs.write_text("\{work}/pre-push", removal_hook, permission=0o700)
  self.say("removing unpublished \{e.tag()} at \{p.tag_object}")
  let ran = invoke(
    self.dir,
    "git",
    [
      "-c",
      "core.hooksPath=\{work}",
      "push",
      "--porcelain",
      "--no-signed",
      "--no-follow-tags",
      "--recurse-submodules=no",
      "origin",
      ":\{tag_ref}",
    ],
    env={
      "GIT_TERMINAL_PROMPT": "0",
      "SENDOFF_REF": tag_ref,
      "SENDOFF_OBJECT": p.tag_object,
      "SENDOFF_HOOK": hook,
    },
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
async fn Job::can_retire(self : Job) -> Bool {
  let e = self.entry
  let p = self.progress()
  let seen = self.publication()
  let tree = self.validate()
  let failed = if e.config.publish == "self" {
    p.step == "publish_failed" || p.step == "retiring"
  } else if p.run == "" {
    p.attempts > 0 &&
    p.step is ("rejected" | "retiring") &&
    seen.tap.newest == p.before
  } else {
    p.attempts > 0 && seen.tap.newest == p.run && seen.tap.failed
  }
  let evidence : @policy.Evidence = {
    ours: tree.origin.tag(e.target) is Some(tag) &&
    tag.object == p.tag_object &&
    tag.commit == p.commit,
    public_version: seen.protects(e) || seen.source_release,
    formula: @release.formula_matches(seen.formula, e.target),
    active: seen.tap.active || seen.source.active,
    success: seen.tap.success || seen.source.success,
    uncertain: false,
    failed,
  }
  evidence.may_remove()
}

///|
/// The removal intent survives a lost reply. Absence on restart finishes
/// this attempt. A different tag can only belong to another release.
async fn Job::retire(self : Job, work : String) -> Unit {
  let p = self.progress()
  let tree = self.validate()
  if tree.origin.tag(self.entry.target) is Some(_) {
    guard self.can_retire() else {
      raise Problem("a publication or run may exist, leaving the tag alone")
    }
    self.remove_tag(work)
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
  let safe = self.can_retire()
  if @policy.retry(p.attempts, shortage~, safe~) {
    self.say("\{reason}, trying once more")
    self.dispatch(work, p.run)
    return
  }
  guard safe else {
    raise Problem(
      "\{reason}, keeping tag because publication cannot be excluded",
    )
  }
  self.record({ ..p, step: "retiring", reason, runner: shortage, })
  self.retire(work)
  raise Problem(reason)
}
