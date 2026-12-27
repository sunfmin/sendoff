///|
test "the Mac archive belongs to this release, with a literal digest" {
  let item = { ..@release.refused("cli", ""), owner: "tools", target: "1.2.3", }
  let good = "https://github.com/tools/homebrew-tap/releases/download/cli-v1.2.3/cli-1.2.3-macos-universal.tar.gz"
  let sha = "0123456789abcdef".repeat(4)
  let rb = "version \"1.2.3\"\n  url \"\{good}\"\n  sha256 \"\{sha}\"\n  url \"linux\"\n  sha256 \"linux\""
  let archive = @release.archives(rb, item).unwrap()[0]
  assert_eq((archive.url, archive.digest), (good, sha))
  assert_eq(archive.archs, @release.defaults.archs)
  for
    bad in [
      rb.replace_all(old="tools", new="other"),
      rb.replace_all(old="1.2.3", new="1.2.30"),
      rb.replace_all(old=sha, new="1234"),
      rb.replace_all(old=good, new="file:///etc/passwd"),
      rb.replace_all(old=good, new=good + "?key"),
      rb.replace_all(old="cli-1.", new="../cli-1."),
      rb + "\nversion \"1.2.3\"",
    ] {
    assert_true(@release.archives(bad, item) is Err(_))
  }
}

///|
test "a self publisher can serve a pair of Mac archives from the source or tap" {
  let config = { ..@release.defaults, publish: "self", }
  let item = {
    ..@release.refused("cli", ""),
    owner: "tools",
    target: "1.2.3",
    config,
  }
  let base = "https://github.com/tools/cli/releases/download/v1.2.3/cli-1.2.3-macos-"
  let sha = "1234567890abcdef".repeat(4)
  let arm = "version \"1.2.3\"\nurl \"\{base}arm64.tar.gz\"\nsha256 \"\{sha}\"\n"
  let pair = arm + "url \"\{base}x86_64.tar.gz\"\nsha256 \"\{sha}\""
  let archives = @release.archives(pair, item).unwrap()
  assert_eq(archives.map(item => item.archs), ["arm64", "x86_64"])
  assert_true(@release.archives(arm, item) is Err(_))
  assert_true(
    @release.archives(pair.replace_all(old="x86_64", new="arm64"), item)
    is Err(_),
  )
  assert_true(
    @release.archives(pair, { ..item, config: @release.defaults, }) is Err(_),
  )
}
