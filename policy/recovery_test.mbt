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
    assert_eq(
      seen.retry(1, shortage=true, failed=true),
      bits == 1 || bits == 33,
    )
    assert_false(seen.retry(2, shortage=true, failed=true))
    assert_false(seen.retry(1, shortage=false, failed=true))
    assert_false(seen.retry(1, shortage=true, failed=false))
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
  assert_false(jobs.awaiting(waiting=false))
  assert_true(jobs.awaiting(waiting=true))
  let cancelled = { ..jobs, cancelled: true, }
  assert_false(cancelled.awaiting(waiting=true))
  assert_true(cancelled.shortage())
  assert_false({ ..jobs, red: true, }.shortage())
}

///|
test "a running job is never a runner shortage even beside an unstarted job" {
  for mask in 0..<8 {
    let jobs : @policy.Jobs = {
      unstarted: (mask & 1) != 0,
      red: (mask & 2) != 0,
      cancelled: (mask & 4) != 0,
      running: true,
    }
    assert_false(jobs.shortage())
    assert_false(jobs.awaiting(waiting=true))
  }
}

///|
test "elapsed time survives restarts and an override cannot extend a runner deadline" {
  assert_eq(@policy.RUNNER_SECONDS, 1800)
  assert_true(@policy.EXECUTION_SECONDS > 45 * 60)
  for
    cap in [
      @policy.RUNNER_SECONDS.to_int64(),
      @policy.EXECUTION_SECONDS.to_int64(),
    ] {
    assert_eq(@policy.left(cap, 0, cap), cap)
    assert_eq(@policy.left(cap, cap - 1, cap), 1)
    assert_eq(@policy.left(cap, cap, cap), 0)
    assert_eq(@policy.left(5, 6, cap), 0)
    assert_eq(@policy.left(0, 0, cap), 0)
    assert_eq(@policy.left(cap + 1, 20, cap), cap - 20)
    assert_eq(@policy.left(-1, 100, cap), cap - 100)
    assert_eq(@policy.left(cap, -1, cap), 0)
  }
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
