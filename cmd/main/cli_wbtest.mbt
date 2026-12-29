///|
/// Each case has a fresh HOME and can only reach file remotes. Build the
/// native executable the same way a developer trying this checkout does.
async fn scenario(name : String) -> Unit {
  let built = @process.run(
    "moon",
    ["build", "--target", "native", "cmd/main"],
    stdout=Collect,
    stderr=Collect,
    accepted_exit_code=_ => true,
  )
  guard built.exit_code == 0 else { fail(built.stderr_text()) }
  let exe = built
    .stdout_text()
    .trim()
    .split(" ")
    .to_array()
    .last()
    .unwrap()
    .to_owned()
  assert_true(exe.has_suffix("main.exe"), msg=exe)
  @scratch.with_dir("release", async fn(dir) {
    let ran = @process.run(
      "python3",
      ["tests/cli.py", exe, dir, name],
      stdin=Empty,
      stdout=Collect,
      stderr=Collect,
      accepted_exit_code=_ => true,
    )
    assert_eq(ran.exit_code, 0, msg=ran.stdout_text() + ran.stderr_text())
  })
}

///|
async test "the binary reports missing tools and refuses an unconfirmed release" {
  scenario("doctor")
}

///|
async test "the gate checks the actual offline build and refuses a broken formula" {
  scenario("offline")
}

///|
async test "check and run keep the end of a failing build's stderr and check gives the replay command" {
  scenario("build_error")
}

///|
async test "a saved plan lists numeric ranges and gates in dependency order" {
  scenario("plan")
}

///|
async test "plan names each refusal, the conflicting commit and the cycle without writing to origin" {
  scenario("refusals")
}

///|
async test "a private plan cannot put commit titles in notes or the store" {
  scenario("private_plan")
}

///|
async test "a moved checkout voids confirmation before any gate or push" {
  scenario("void")
}

///|
async test "a failing gate is on the exact version commit and prevents every push" {
  scenario("gate")
}

///|
async test "tag once, publish the approved notes, verify the tap, install and skip on rerun" {
  scenario("publish")
}

///|
async test "a failed or timed out after step leaves dependents free and resumes alone" {
  scenario("after")
}

///|
async test "a dirty or later checkout leaves the after step owed on a finished release" {
  scenario("after_drift")
}

///|
async test "one retry for an unstarted job, then 75 and removal of just our unpublished tag" {
  scenario("runner")
}

///|
async test "a failed started job, cancellation, skipped jobs and unreadable jobs never authorize a retry" {
  scenario("red")
}

///|
async test "only queued or in-progress unstarted jobs indicate runner starvation at timeout" {
  scenario("timed")
}

///|
async test "a lost dispatch reply and transient reads never select the previous run or issue a second request" {
  scenario("observe")
}

///|
async test "even a red run preserves a public version, an active source run and uncertain visibility" {
  scenario("protect")
}

///|
async test "a failed source archive stops the waiting tap and identifies the upstream run" {
  scenario("source_failure")
}

///|
async test "a public version or a tag held by another release is never claimed even at the same commit" {
  scenario("preexisting")
}

///|
async test "a private publisher gets its build and version only, both signed Mac archives are checked" {
  scenario("self_publish")
}

///|
async test "a failed publisher only loses a tag when neither source nor tap became public" {
  scenario("self_fail")
}

///|
async test "a kill at each release step resumes with one version commit, tag, dispatch, notes edit and install" {
  scenario("restart")
}

///|
async test "a kill during cancellation and after tag removal resumes without cancelling or deleting twice" {
  scenario("restart_cleanup")
}

///|
async test "a killed private publisher is reconciled from the tap and never invoked twice" {
  scenario("restart_private")
}

///|
async test "two machines reach the push together and only the owner of the annotated tag publishes" {
  scenario("race")
}

///|
async test "the pre-push and receive-pack checks preserve a replacement even during cleanup" {
  scenario("swap")
}

///|
async test "a completed repository is skipped while its dependent resumes after a later push" {
  scenario("refresh")
}

///|
async test "a release failure blocks only its dependents until the new local command answers with its version" {
  scenario("batch")
}

///|
async test "bad formula, archive, architecture, signature, download and brew failures never roll back a release" {
  scenario("verify")
}

///|
async test "one tool with only build goes first while unmigrated tools stay untouched" {
  scenario("migration")
}

///|
async test "the reviewed contract must be tracked and origin must have one destination" {
  scenario("contract_identity")
}

///|
async test "gate and build changes to the reviewed tree invalidate the batch before its first push" {
  scenario("drift")
}

///|
async test "a missing or edited contract voids a confirmed plan before any gate" {
  scenario("changed_contract")
}

///|
async test "run discovery and observation retry transient errors to the deadline while jobs stop at five reads" {
  scenario("patient")
}

///|
async test "a single JSON answer follows named waits on stderr, including an arm64-only workflow" {
  scenario("progress")
}

///|
async test "an explicit dispatch rejection frees the unpublished tag only after checking for a late run" {
  scenario("rejected")
}

///|
async test "missing verification tools and a name the tap refuses stop before any release work" {
  scenario("preflight")
}

///|
async test "a rejected tag push cannot partly publish the version commit or dispatch anything" {
  scenario("reject_push")
}

///|
async test "store errors and malformed cursors keep the database runtime's exit codes" {
  scenario("store_faults")
}

///|
async test "a restarted publisher waits for a delayed formula without repeating a public upload" {
  scenario("publishing")
}

///|
async test "a default gh repository cannot redirect a plan and a different owner is refused" {
  scenario("target_origin")
}

///|
async test "a source run or archive protects its tag without spending the tap runner retry" {
  scenario("source_retry")
}

///|
async test "a red mirror after publication warns and still verifies and installs the approved version" {
  scenario("mirror")
}

///|
async test "later pushes leave the locked release intact and cannot strand a failed tag" {
  scenario("tagged_drift")
}

///|
async test "a tagged self publisher cannot execute unreviewed code after a restart" {
  scenario("publisher_drift")
}

///|
async test "execution has its own wait and neither a running retry nor a late runner is cancelled" {
  scenario("executing")
}

///|
async test "an unknown dispatch gives its exact recovery command and adopts the manually started run" {
  scenario("dispatch_adoption")
}

///|
async test "a red gate leaves a dirty tree, a later commit or a published stamp alone with recovery advice" {
  scenario("preserve_red")
}

///|
async test "a kill after staging the previous version can finish rollback and gate the same commit again" {
  scenario("rollback_restart")
}

///|
async test "refresh a stale local tap before upgrading and leave a failed update resumable" {
  scenario("tap_update")
}

///|
async test "replanning a partial batch verifies an unchanged published prerequisite without releasing it twice" {
  scenario("replan")
}

///|
async test "an unpublished tag is neither a release base nor a satisfied prerequisite" {
  scenario("dead_base")
}

///|
async test "an unreadable origin blocks its dependents and a later visibility change voids only unfinished releases" {
  scenario("partial_void")
}

///|
async test "plan refuses a public formula ahead of origin even with an explicit version" {
  scenario("formula_ahead")
}

///|
async test "plan finds a public tap release beyond the formula and gives the tag command from SOURCE.txt" {
  scenario("release_ahead")
}

///|
async test "plan counts a self publisher's public source release even without a tap release" {
  scenario("source_ahead")
}

///|
async test "an unreadable tap cannot establish the first public version" {
  scenario("unreadable_tap")
}

///|
async test "run checks public versions before the version commit" {
  scenario("before_version")
}

///|
async test "run checks public versions again between gate and build" {
  scenario("before_build")
}

///|
async test "run checks public versions again between build and tag push" {
  scenario("before_push")
}

///|
async test "a newer public release stops a tagged restart before rebuilding or publishing" {
  scenario("newer_after_tag")
}

///|
async test "a tap tag ahead of origin blocks a plan without claiming a public release" {
  scenario("tap_tag_ahead")
}

///|
async test "a tagged restart can resume its own bare tap tag but stops at a newer one" {
  scenario("resume_tap_tag")
}

///|
async test "a refusal after a dirty build names the version commit and preserves local work" {
  scenario("dirty_stamp")
}

///|
async test "a run GitHub has not named is known by the dispatch reply, or awaited without a second dispatch" {
  scenario("unnamed")
}

///|
async test "installing waits until Homebrew itself offers the new version" {
  scenario("tap_lag")
}

///|
async test "a source build that fails later still ends the wait without a second dispatch" {
  scenario("late_source")
}

///|
async test "evidence from before a rate limit never starts a second run" {
  scenario("held_evidence")
}

///|
async test "a dispatch the rate limit refused is sent again after the reset and keeps its tag" {
  scenario("refused_dispatch")
}
