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

///|
test "only an entire job list separates a missing runner from a job that failed" {
  let response =
    #|{"total_count":5,"jobs":[
    #| {"id":30000000001,"conclusion":"failure","runner_id":null,"steps":[]},
    #| {"id":30000000002,"conclusion":"skipped","runner_id":null,"steps":[]},
    #| {"id":30000000003,"conclusion":"cancelled","runner_id":1,"steps":[{}]},
    #| {"id":30000000004,"conclusion":"failure","runner_id":0,"steps":[{}]},
    #| {"id":30000000005,"conclusion":null,"runner_id":3,"steps":[]}]}
  let (jobs, ids) = @release.jobs(response).unwrap()
  assert_true(jobs.unstarted && jobs.running && jobs.red && jobs.cancelled)
  assert_eq(ids, ["30000000001", "30000000004"])
  assert_true(@release.jobs("{}") is None)
  assert_true(@release.jobs("{\"jobs\": [],\"total_count\":1}") is None)
  assert_true(@release.jobs("{\"jobs\": [],\"total_count\":0}") is None)
  let skipped =
    #|{"total_count":1,"jobs":[{"id":45,"conclusion":"skipped","runner_id":0,"steps":[]}]}
  assert_false(@release.jobs(skipped).unwrap().0.unstarted)
}

///|
test "only an explicit permanent rejection is evidence against an accepted dispatch" {
  assert_true(@release.rejected("gh: Unprocessable Entity (HTTP 422)\n"))
  assert_true(
    @release.rejected(
      "could not create workflow dispatch event: HTTP 403: denied",
    ),
  )
  for
    error in [
      "gh: Not Found", "gh: unavailable (HTTP 500)", "HTTP 422", "timeout", "",
    ] {
    assert_false(@release.rejected(error))
  }
}

///|
test "missing job fields and unfinished conclusions do not prove a release failed" {
  let incomplete =
    #|[{"databaseId":10,"displayTitle":"cli v1.2.3","status":"completed","conclusion":""}]
  assert_true(@release.runs(incomplete, "cli v1.2.3") is None)
  let zero =
    #|{"total_count":1,"jobs":[{"id":86,"conclusion":"failure","runner_id":0,"steps":[]}]}
  let jobs = @release.jobs(zero).unwrap().0
  assert_true(jobs.unstarted && !jobs.red)
  assert_true(@release.jobs(zero.replace_all(old="[]", new="null")) is None)
  assert_true(
    @release.jobs(zero.replace_all(old="\"failure\"", new="{}")) is None,
  )
}
