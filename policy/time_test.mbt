///|
test "a nightly time is HH:MM on a 24-hour clock" {
  for good in ["00:00", "02:00", "09:05", "23:59"] {
    assert_eq(@policy.time(good).map(t => t.text()), Some(good))
  }
  for
    bad in [
      "", "2:00", "24:00", "12:60", "02:0", "02:000", "-1:00", "02:-1", "0200", "02:00:00",
      "aa:bb", "+2:00",
    ] {
    assert_eq(@policy.time(bad), None, msg=bad)
  }
}

///|
test "a reset is named by the first full minute after it" {
  assert_eq(@policy.utc(1798518639), "04:31 UTC")
  assert_eq(@policy.utc(1798518660), "04:31 UTC")
  assert_eq(@policy.utc(1798502399), "00:00 UTC")
}
