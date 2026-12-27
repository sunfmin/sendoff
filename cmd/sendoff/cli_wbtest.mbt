///|
/// Each case has a fresh HOME and can only reach file remotes. Build the
/// native executable the same way a developer trying this checkout does.
async fn scenario(name : String) -> Unit {
  let built = @process.run(
    "moon",
    ["build", "--target", "native", "cmd/sendoff"],
    stdout=Collect,
    stderr=Collect,
    accepted_exit_code=_ => true,
  )
  guard built.exit_code == 0 else { fail(built.stderr_text()) }
  let exe = built
    .stdout_text()
    .trim()
    .split(" ")
    .to_array()
    .last()
    .unwrap()
    .to_owned()
  assert_true(exe.has_suffix("sendoff.exe"), msg=exe)
  @scratch.with_dir("release", async fn(dir) {
    let ran = @process.run(
      "python3",
      ["tests/cli.py", exe, dir, name],
      stdin=Empty,
      stdout=Collect,
      stderr=Collect,
      accepted_exit_code=_ => true,
    )
    assert_eq(ran.exit_code, 0, msg=ran.stdout_text() + ran.stderr_text())
  })
}

///|
async test "the binary reports missing tools and refuses an unconfirmed release" {
  scenario("doctor")
}

///|
async test "the gate checks the actual offline build and refuses a broken formula" {
  scenario("offline")
}

///|
async test "a saved plan lists numeric ranges and gates in dependency order" {
  scenario("plan")
}

///|
async test "plan names each refusal, the conflicting commit and the cycle without writing to origin" {
  scenario("refusals")
}

///|
async test "a private plan cannot put commit titles in notes or the store" {
  scenario("private_plan")
}

///|
async test "a moved checkout voids confirmation before any gate or push" {
  scenario("void")
}

///|
async test "a failing gate is on the exact version commit and prevents every push" {
  scenario("gate")
}

///|
async test "tag once, publish the approved notes, verify the tap, install and skip on rerun" {
  scenario("publish")
}
