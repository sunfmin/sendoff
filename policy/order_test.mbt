///|
test "a position requires every dependency to precede it and none to be refused" {
  let needs : FixedArray[Bool] = [true, false, true]
  assert_eq(@policy.placement(needs, [1, -1, 0], 2), Ready)
  assert_eq(@policy.placement(needs, [1, -1, 2], 2), Waiting(2))
  assert_eq(@policy.placement(needs, [1, -1, -1], 2), Waiting(2))
  assert_eq(@policy.placement(needs, [1, -1, -2], 2), Blocked(2))
}
