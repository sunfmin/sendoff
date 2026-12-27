///|
test "only verified prerequisites unblock a repository" {
  assert_eq(@policy.blocked_by([], []), -1)
  let needs : FixedArray[Bool] = [false, true, true]
  assert_eq(@policy.blocked_by(needs, [false, false, false]), 1)
  assert_eq(@policy.blocked_by(needs, [false, true, false]), 2)
  assert_eq(@policy.blocked_by(needs, [false, true, true]), -1)
}

///|
test "a change to any confirmed fact voids the plan" {
  let faults : Array[@policy.Drift] = [
    Repository,
    Branch,
    Dirty,
    Head,
    Origin,
    Tag,
    History,
    Stable,
  ]
  for i, fault in faults {
    assert_eq(
      @policy.drift(
        identity=i != 0,
        branch=i != 1,
        clean=i != 2,
        head=i != 3,
        origin=i != 4,
        tag=i != 5,
        history=i != 6,
      ),
      fault,
    )
  }
}
