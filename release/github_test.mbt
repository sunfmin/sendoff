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
  let jobs = @release.jobs(response).unwrap()
  assert_true(jobs.unstarted && jobs.running && jobs.red && jobs.cancelled)
  assert_true(@release.jobs("{}") is None)
  assert_true(@release.jobs("{\"jobs\": [],\"total_count\":1}") is None)
  assert_true(@release.jobs("{\"jobs\": [],\"total_count\":0}") is None)
  let skipped =
    #|{"total_count":1,"jobs":[{"id":45,"conclusion":"skipped","runner_id":0,"steps":[]}]}
  assert_false(@release.jobs(skipped).unwrap().unstarted)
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
  let jobs = @release.jobs(zero).unwrap()
  assert_true(jobs.unstarted && !jobs.red)
  assert_true(@release.jobs(zero.replace_all(old="[]", new="null")) is None)
  assert_true(
    @release.jobs(zero.replace_all(old="\"failure\"", new="{}")) is None,
  )
}

///|
test "a rate limit refusal is told from other refusals and names its reset" {
  let refusal = "failed to get run: HTTP 403: API rate limit exceeded for user ID 1014. If you reach out to GitHub Support for help, please include the request ID E117 (https://api.github.com/repos/tools/homebrew-tap/actions/runs/7)"
  assert_true(@release.rate_limited(refusal))
  assert_true(
    @release.rate_limited(
      "gh: You have exceeded a secondary rate limit (HTTP 429)",
    ),
  )
  for
    other in [
      "gh: Resource not accessible (HTTP 403)", "gh: Not Found (HTTP 404)", "API rate limit exceeded",
      "",
    ] {
    assert_false(@release.rate_limited(other))
  }
  let headers = "HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 0\r\nX-Ratelimit-Reset: 1798518639\r\n"
  assert_eq(@release.resume_at(headers + "\r\n{}", 1798518457), 1798518640)
  assert_eq(@release.resume_at(headers, 1798518640), 1798518700)
  assert_eq(
    @release.resume_at(headers.replace(old=": 0", new=": 9"), 1798518457),
    1798518517,
  )
  assert_eq(@release.resume_at(headers + "Retry-After: 90\r\n", 100), 190)
  assert_eq(@release.resume_at("\r\n\r\nRetry-After: 90", 100), 160)
}

///|
test "a run is found in the shared list by its exact 64 bit id" {
  let list =
    #|[{"databaseId":9007199254740993,"status":"queued"},{"databaseId":9007199254740992,"status":"completed"}]
  assert_true(
    @release.run(list, "9007199254740992")
    is Some({ "status": String("completed"), .. }),
  )
  assert_true(@release.run(list, "7") is None)
  assert_true(@release.run("{}", "7") is None)
}

///|
test "a run without its title belongs only to the dispatch that was told its id" {
  let list =
    #|[
    #| {"databaseId":12,"displayTitle":"release","workflowName":"release","status":"queued","conclusion":""},
    #| {"databaseId":11,"displayTitle":"release","workflowName":"release","status":"queued","conclusion":""},
    #| {"databaseId":13,"displayTitle":"release","workflowName":"release","status":"completed","conclusion":"failure"}
    #|]
  let lost = @release.runs(list, "app v2.3.4").unwrap()
  assert_eq((lost.newest, lost.unnamed, lost.active), ("", "12", false))
  let told = @release.runs(list, "app v2.3.4", dispatched="11").unwrap()
  assert_eq((told.newest, told.unnamed, told.active), ("11", "12", true))
  let app : @release.Entry = { ..@release.refused("app", ""), owner: "tools", }
  let url = "https://github.com/tools/homebrew-tap/actions/runs/"
  assert_eq(app.dispatched(url + "42\n"), Some("42"))
  for
    reply in [
      "",
      url,
      url + "42/jobs",
      "https://github.com/tools/app/actions/runs/42",
    ] {
    assert_eq(app.dispatched(reply), None)
  }
}
