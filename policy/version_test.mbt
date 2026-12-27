///|
test "patches are bounded and ordered numerically" {
  let current = @policy.version("1.9.99").unwrap()
  assert_eq(current.next().unwrap().text(), "1.9.100")
  assert_true(@policy.version("1.10.0").unwrap().later(current))
  assert_false(@policy.version("1.0.100").unwrap().later(current))
  assert_false(current.later(current))
  assert_eq(@policy.version("1.9.2147483647").unwrap().next(), None)
  for
    bad in [
      "", "1", ".1.2", "v1.2.3", "1.2.3.4", "1.2.", "1.02.3", "1.2.3-rc", "1.+2.3",
      "2147483648.0.0", "1.2.4294967296", "1.2.9999999999999999999999999999999",
    ] {
    assert_eq(@policy.version(bad), None, msg=bad)
  }
}

///|
test "every accepted version round trips at the decimal edges" {
  @quickcheck.check(fn(n : Int32) {
    let tail = (n % 100).abs()
    let text = "0.2147483647.\{2147483548 + tail}"
    @policy.version(text).map(v => v.text()) == Some(text)
  })
}
