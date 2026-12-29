///|
async test "a night with nothing new succeeds and leaves no plan" {
  scenario("nightly_quiet")
}

///|
async test "a night releases what is new, names each refusal and leaves an unconfirmed plan alone" {
  scenario("nightly_release")
}

///|
async test "a red gate at night stops only its dependents and is tried once a night until its commit changes" {
  scenario("nightly_red")
}

///|
async test "a version whose tag was given back is planned again with what it blocked" {
  scenario("nightly_retired")
}

///|
async test "a night continues a begun plan and an owed step before it plans anew" {
  scenario("nightly_continue")
}

///|
async test "a night ends with busy while another plan holds a tool" {
  scenario("nightly_busy")
}

///|
async test "a killed night says so and the next one continues its plan" {
  scenario("nightly_killed")
}

///|
async test "nightly on and off are repeatable, keep tokens out and never stop a running night" {
  scenario("nightly_agent")
}
