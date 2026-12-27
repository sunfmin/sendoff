///|
test "the Mac archive belongs to this release, with a literal digest" {
  let item = { ..@release.refused("cli", ""), owner: "tools", target: "1.2.3", }
  let good = "https://github.com/tools/homebrew-tap/releases/download/cli-v1.2.3/cli-1.2.3-macos-universal.tar.gz"
  let sha = "0123456789abcdef".repeat(4)
  let rb = "version \"1.2.3\"\n  url \"\{good}\"\n  sha256 \"\{sha}\"\n  url \"linux\"\n  sha256 \"linux\""
  assert_eq(@release.archive(rb, item), Ok((good, sha)))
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
    assert_true(@release.archive(bad, item) is Err(_))
  }
}
