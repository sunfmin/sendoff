///|
test "only an exact workflow title counts, across unsorted 64 bit ids" {
  let list =
    #|[
    #| {"databaseId":99999999999,"displayTitle":"app v2.3.40","status":"completed","conclusion":"success"},
    #| {"databaseId":10000000000,"displayTitle":"app v2.3.4","status":"queued","conclusion":""},
    #| {"databaseId":9999999999,"displayTitle":"app v2.3.4","status":"completed","conclusion":"failure"}
    #|]
  let runs = @release.runs(list, "app v2.3.4").unwrap()
  assert_eq(runs.newest, "10000000000")
  assert_true(runs.active)
  assert_false(runs.success)
  assert_false(runs.failed)
  assert_true(@release.after(runs.newest, "9999999999"))
  assert_false(@release.after(runs.newest, "10000000000"))
  assert_eq(@release.runs("{}", "test"), None)
}
