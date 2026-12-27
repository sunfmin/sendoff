///|
test "a repository can take all defaults or name just its exceptions" {
  assert_eq(@release.config("# the defaults\n"), Ok(@release.defaults))
  let saved : Json = {
    "needs": [],
    "archs": "x86_64 arm64",
    "version_file": "",
    "publish": "tap",
  }
  assert_eq(@json.from_json(saved), @release.defaults)
  assert_eq(ToJson::to_json(@release.defaults), saved)
  let file =
    #|needs = [
    #|  "alpha", # another CLI
    #|  "dot.name",
    #|]
    #|archs = "arm64"
    #|version_file = "Cargo.toml"
    #|publish = "self"
    #|after = "scoop"
  assert_eq(
    @release.config(file),
    Ok({
      needs: ["alpha", "dot.name"],
      archs: "arm64",
      version_file: "Cargo.toml",
      publish: "self",
      after: Some("scoop"),
    }),
  )
}

///|
test "unknown, duplicate and unsafe release settings are refused" {
  for
    line in [
      "site = true", "archs = 1", "[publish]", "publish = \"custom\"", "archs = \"ppc\"",
      "needs = [\"a\", \"a\"]", "needs = [\"a\",,]", "needs = [\"a/../b\"]", "needs = [\"a\"",
      "needs = \"a\"", "version_file = \"../VERSION\"", "needs=[]\nneeds=[]",
    ] {
    assert_true(@release.config(line) is Err(_), msg=line)
  }
  for name in ["", ".", "-d", "a/b", "a\\b", "two words", "a..b", "a\n"] {
    assert_false(@release.name_ok(name))
  }
}
