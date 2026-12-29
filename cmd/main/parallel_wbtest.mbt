///|
async test "two plans overlap at the tap and adopt only their own dispatch" {
  scenario("parallel_plans")
}

///|
async test "busy names the repository and plan before changes and a kill frees it even with a live child" {
  scenario("reservations")
}

///|
async test "two finished publications share Homebrew even across different stores" {
  scenario("brew_race")
}

///|
async test "independent releases in one plan overlap and a dependent waits only for its own prerequisite" {
  scenario("parallel_batch")
}

///|
async test "a moved sibling stops an unfinished build from pushing and restores its version commit" {
  scenario("parallel_rollback")
}

///|
async test "a changed checkout cannot strand concurrent tags or delete the successful sibling on restart" {
  scenario("parallel_restart")
}

///|
async test "sibling tasks serialize their Homebrew calls in the same process" {
  scenario("batch_brew")
}

///|
async test "jobs waiting on the tap share one read of its runs" {
  scenario("watching")
}

///|
async test "a rate limit holds the whole batch once, off every job's clock, and never reads as unknown" {
  scenario("allowance")
}

///|
async test "a finished tool is free for other plans once its dependents in the run are finished too" {
  scenario("give_up")
}
