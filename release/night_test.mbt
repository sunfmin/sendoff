///|
test "a later begun plan replaces an earlier one for the same tool, unless it refused it" {
  let entry = {
    ..@release.refused("tool", ""),
    head: "b",
    previous: "1.0.0",
    base: "a",
    target: "1.0.1",
  }
  fn begun(id, entry : @release.Entry) -> @release.Batch {
    {
      id,
      plan: { root: "/", repositories: [entry], },
      progress: [entry.initial()],
      cursor: "",
    }
  }

  let first = begun("first", entry)
  let second = begun("second", entry)
  let refusal = begun("refusal", @release.refused("tool", "dirty checkout"))
  assert_eq(@release.unfinished([first, second]).map(b => b.id), ["second"])
  assert_eq(@release.unfinished([first, refusal]).map(b => b.id), ["first"])
}
