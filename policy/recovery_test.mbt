///|
test "neither an existing tag nor a possible publication can be undone" {
  for bits in 0..<64 {
    let seen : @policy.Evidence = {
      ours: (bits & 1) != 0,
      public_version: (bits & 2) != 0,
      formula: (bits & 4) != 0,
      active: (bits & 8) != 0,
      success: (bits & 16) != 0,
      source: (bits & 32) != 0,
    }
    assert_eq(seen.may_remove(failed=true), bits == 1)
    assert_false(seen.may_remove(failed=false))
    assert_eq(seen.tap_clear(), (bits & 30) == 0)
    for publisher in [true, false] {
      assert_eq(
        seen.next(issued=false, publisher~) == Publish,
        bits == 1 || (!publisher && bits == 33),
      )
      assert_false(seen.next(issued=true, publisher~) == Publish)
    }
  }
}

///|
test "one runner retry excludes red jobs, cancellations and pending approvals" {
  let jobs : @policy.Jobs = {
    unstarted: true,
    red: false,
    cancelled: false,
    running: false,
  }
  assert_eq(@policy.RUNNER_SECONDS, 1800)
  assert_false(jobs.shortage(failure=false, waiting=false, expired=true))
  assert_false(jobs.shortage(failure=false, waiting=true, expired=false))
  assert_true(jobs.shortage(failure=false, waiting=true, expired=true))
  let cancelled = { ..jobs, cancelled: true, }
  assert_false(cancelled.shortage(failure=false, waiting=true, expired=true))
  assert_true(cancelled.shortage(failure=true, waiting=false, expired=false))
  let red = { ..jobs, red: true, }
  assert_false(red.shortage(failure=true, waiting=false, expired=false))
  assert_true(@policy.retry(1, shortage=true, safe=true))
  assert_false(@policy.retry(2, shortage=true, safe=true))
  assert_false(@policy.retry(1, shortage=true, safe=false))
  assert_false(@policy.retry(1, shortage=false, safe=true))
}

///|
test "time lost on the first run excuses a running second job only with no red or cancelled peers" {
  let running : @policy.Jobs = {
    unstarted: false,
    red: false,
    cancelled: false,
    running: true,
  }
  assert_true(running.timeout(second=true, waiting=true))
  assert_false(running.timeout(second=false, waiting=true))
  assert_false(running.timeout(second=true, waiting=false))
  assert_false({ ..running, red: true, }.timeout(second=true, waiting=true))
  assert_false(
    { ..running, cancelled: true, }.timeout(second=true, waiting=true),
  )
}

///|
test "elapsed time survives restarts and an override cannot extend a runner deadline" {
  assert_eq(@policy.left(1800, 0), 1800)
  assert_eq(@policy.left(1800, 1799), 1)
  assert_eq(@policy.left(1800, 1800), 0)
  assert_eq(@policy.left(5, 6), 0)
  assert_eq(@policy.left(0, 0), 0)
  assert_eq(@policy.left(2000, 20), 1780)
  assert_eq(@policy.left(-1, 100), 1700)
  assert_eq(@policy.left(1800, -1), 0)
}

///|
test "a visible upload after an interrupted request waits for its formula" {
  let upload : @policy.Evidence = {
    ours: true,
    public_version: true,
    formula: false,
    active: false,
    success: false,
    source: true,
  }
  assert_eq(upload.next(issued=true, publisher=true), Observe)
  assert_eq(upload.next(issued=false, publisher=true), Hold)
  assert_eq(
    { ..upload, formula: true, }.next(issued=true, publisher=true),
    Verify,
  )
  assert_false(upload.may_remove(failed=true))
}
