///|
pub const RUNNER_SECONDS : Int32 = 1800

///|
pub const EXECUTION_SECONDS : Int32 = 3600

///|
pub const AFTER_SECONDS : Int32 = 300

///|
pub const BREW_SECONDS : Int32 = 180

///|
/// GitHub's allowance comes back within an hour. Two let another program
/// use it up once more.
pub const RATE_SECONDS : Int32 = 7200

///|
/// Two independent pieces of evidence protect a version. A run can have
/// made it public before the formula lands. A dispatch can have succeeded
/// before the first run appears (including when its reply was lost).
#derive(Eq, Debug)
pub(all) struct Evidence {
  ours : Bool
  public_version : Bool
  formula : Bool
  active : Bool
  success : Bool
  source : Bool
}

///|
/// The source builds its own archive from the tag. It can protect that
/// tag while the tap still needs its first runner.
pub fn Evidence::tap_clear(
  self : Evidence,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (!self.active && !self.success && !self.public_version && !self.formula)
  },
} {
  !self.active && !self.success && !self.public_version && !self.formula
}

///|
pub fn Evidence::may_remove(
  self : Evidence,
  failed~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      self.ours &&
      failed &&
      !self.source &&
      !self.active &&
      !self.success &&
      !self.public_version &&
      !self.formula
    )
  },
} {
  self.ours && failed && !self.source && self.tap_clear()
}

///|
#derive(Eq, Debug)
pub(all) enum Next {
  Hold
  Publish
  Observe
  Verify
}

///|
/// An issued request is always observed before any further action.
pub fn Evidence::next(
  self : Evidence,
  issued~ : Bool,
  publisher~ : Bool,
) -> Next where {
  proof_ensure: result => {
    match result {
      Publish =>
        self.ours &&
        !issued &&
        !self.active &&
        !self.success &&
        !self.public_version &&
        !self.formula &&
        !(publisher && self.source)
      Verify => self.formula && !self.active
      Hold => !self.ours || self.public_version || (publisher && self.source)
      Observe => self.active || self.success || issued
    }
  },
} {
  if self.active {
    Observe
  } else if self.formula {
    Verify
  } else if self.success || issued {
    Observe
  } else if !self.ours || self.public_version || (publisher && self.source) {
    Hold
  } else {
    Publish
  }
}

///|
/// GitHub assigns no runner to a skipped job either. A failure of a job
/// that ran is a code failure even if another job never started.
#derive(Eq, Debug)
pub(all) struct Jobs {
  unstarted : Bool
  red : Bool
  cancelled : Bool
  running : Bool
}

///|
pub fn Jobs::shortage(
  self : Jobs,
) -> Bool where {
  proof_ensure: result => {
    result == (self.unstarted && !self.red && !self.running)
  },
} {
  self.unstarted && !self.red && !self.running
}

///|
pub fn Jobs::awaiting(
  self : Jobs,
  waiting~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (waiting && self.unstarted && !self.red && !self.running && !self.cancelled)
  },
} {
  waiting && self.shortage() && !self.cancelled
}

///|
pub fn Evidence::retry(
  self : Evidence,
  attempts : Int32,
  shortage~ : Bool,
  failed~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      attempts == 1 &&
      shortage &&
      failed &&
      self.ours &&
      !self.active &&
      !self.success &&
      !self.public_version &&
      !self.formula
    )
  },
} {
  attempts == 1 && shortage && failed && self.ours && self.tap_clear()
}

///|
/// A backwards clock stops the wait. An override may only shorten it.
pub fn left(
  requested : Int64,
  elapsed : Int64,
  cap : Int64,
) -> Int64 where {
  proof_require: cap >= 0,
  proof_ensure: result => {
    result >= 0 &&
    result <= cap &&
    (result == 0 || (elapsed >= 0 && result + elapsed <= cap)) &&
    (
      requested < 0 ||
      requested > cap ||
      elapsed < 0 ||
      elapsed >= requested ||
      result == requested - elapsed
    )
  },
} {
  let limit = if requested < 0 || requested > cap { cap } else { requested }
  if elapsed < 0 || elapsed >= limit {
    0
  } else {
    limit - elapsed
  }
}
