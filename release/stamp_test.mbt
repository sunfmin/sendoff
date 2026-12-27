///|
test "only the package or workspace version changes" {
  let before =
    #|[workspace.package]
    #|version = "0.9.0"
    #|[dependencies.cli]
    #|version = "0.9.0"
  let after =
    #|[workspace.package]
    #|version = "1.0.0"
    #|[dependencies.cli]
    #|version = "0.9.0"
  assert_eq(
    @release.stamp("Cargo.toml", before, "1.0.0"),
    Some(("0.9.0", after)),
  )
  assert_eq(
    @release.stamp("VERSION", "1.2.3\n", "1.2.4"),
    Some(("1.2.3", "1.2.4\n")),
  )
  assert_eq(
    @release.stamp("moon.mod", "version = \"1.2.3\"\n", "1.2.4"),
    Some(("1.2.3", "version = \"1.2.4\"\n")),
  )
  assert_eq(@release.stamp("VERSION", "1.2.3\njunk", "1.2.4"), None)
  assert_eq(@release.stamp("VERSION", "1.2.3", "1.02.4"), None)
  assert_eq(
    @release.stamp(
      "moon.mod", "version = \"1.2.3\"\nversion = \"2.3.4\"", "1.2.4",
    ),
    None,
  )
}

///|
test "a version commit leaves pinned registry dependencies alone" {
  let lock =
    #|version = 4
    #|[[package]]
    #|name = "tool"
    #|version = "1.0.0"
    #|
    #|[[package]]
    #|name = "other"
    #|version = "1.0.0"
    #|source = "registry"
  let changed = @release.lock_versions(lock, "1.0.0", "2.0.0")
  assert_true(changed.contains("name = \"tool\"\nversion = \"2.0.0\""))
  assert_true(changed.contains("name = \"other\"\nversion = \"1.0.0\""))
}
