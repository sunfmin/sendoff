///|
test "help reserves confirmation for the owner and gives the release contract" {
  let pages = manual()
  @help.check(pages)
  let all = pages.manual()
  for
    word in [
      "only when the owner asks", "sendoff plan", "sendoff run", "sendoff status",
      "sendoff check", "sendoff doctor", "sendoff.toml", "packaging/release.sh build",
      "packaging/release.sh publish", "private", "next patch", "greenlight", "fix",
      "no daemon", "RELEASE_EXECUTION_LIMIT", "gh workflow run", "brew update", "unpublished tag",
      "unchanged prerequisite", "warning", "unpushed tip", "SOURCE.txt", "every public version",
      "tap tag", "uncertain push", "after = \"scoop\"", "packaging/release.sh scoop vX.Y.Z",
      "RELEASE_AFTER_LIMIT", "after scoop", "full output", "in parallel", "holding plan",
      "waiting for Homebrew", "older sendoff", "sendoff nightly status", "sendoff nightly on",
      "nightly.log",
    ] {
    assert_true(all.contains(word), msg=word)
  }
  assert_false(all.contains("{const:"))
  assert_false(all.contains("deploy"))
}

///|
async test "release requests come from the command pages" {
  let rewrite = "SENDOFF_WRITE_REQUEST=1 moon test --target native cmd/main/manual_wbtest.mbt"
  let source = manual().request_source(rewrite~)
  let path = "release/request.mbt"
  if @env.get_env_var("SENDOFF_WRITE_REQUEST") == Some("1") {
    @fs.write_text(path, source)
  }
  assert_true(@fs.exists(path) && @fs.read_text(path) == source, msg=rewrite)
}
