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
