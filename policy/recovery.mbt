///|
pub const RUNNER_SECONDS : Int32 = 1800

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
  uncertain : Bool
  failed : Bool
}

///|
pub fn Evidence::may_remove(
  self : Evidence,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      self.ours &&
      self.failed &&
      !self.active &&
      !self.success &&
      !self.public_version &&
      !self.formula &&
      !self.uncertain
    )
  },
} {
  self.ours &&
  self.failed &&
  !self.active &&
  !self.success &&
  !self.public_version &&
  !self.formula &&
  !self.uncertain
}

///|
#derive(Eq, Debug)
pub(all) enum Next {
  Hold
  Publish
  Observe
  Verify
  Stop
}

///|
/// A second dispatch requires a separately authorised runner retry. An
/// unknown disposition calls for observation, including on a fresh host.
pub fn Evidence::next(
  self : Evidence,
  issued~ : Bool,
) -> Next where {
  proof_ensure: result => {
    match result {
      Publish =>
        self.ours &&
        !issued &&
        !self.active &&
        !self.uncertain &&
        !self.failed &&
        !self.success &&
        !self.public_version &&
        !self.formula
      Verify => self.formula && !self.active && !self.uncertain
      Hold => !self.ours || (self.public_version && !issued)
      Observe => self.active || self.uncertain || self.success || issued
      Stop => self.failed
    }
  },
} {
  if self.uncertain || self.active {
    Observe
  } else if self.formula {
    Verify
  } else if self.success {
    Observe
  } else if self.failed {
    Stop
  } else if !self.ours || (self.public_version && !issued) {
    Hold
  } else if issued {
    Observe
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
  failure~ : Bool,
  waiting~ : Bool,
  expired~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      self.unstarted &&
      !self.red &&
      !self.running &&
      (failure || (waiting && expired && !self.cancelled))
    )
  },
} {
  self.unstarted &&
  !self.red &&
  !self.running &&
  (failure || (waiting && expired && !self.cancelled))
}

///|
pub fn retry(
  attempts : Int32,
  shortage~ : Bool,
  safe~ : Bool,
) -> Bool where {
  proof_ensure: result => result == (attempts == 1 && shortage && safe),
} {
  attempts == 1 && shortage && safe
}

///|
/// The second attempt exists only because the first lacked a runner. At
/// its deadline distinguish a still busy job from a red or cancelled one.
pub fn Jobs::timeout(
  self : Jobs,
  second~ : Bool,
  waiting~ : Bool,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      waiting &&
      !self.red &&
      !self.cancelled &&
      (
        (self.unstarted && !self.running) ||
        (second && (self.running || self.unstarted))
      )
    )
  },
} {
  waiting &&
  !self.red &&
  !self.cancelled &&
  (
    (self.unstarted && !self.running) ||
    (second && (self.running || self.unstarted))
  )
}

///|
/// Both an expired clock and a clock moved backwards stop this wait.
/// Configuration may shorten a wait, never extend the 30 minute budget.
pub fn left(
  requested : Int32,
  elapsed : Int32,
) -> Int32 where {
  proof_ensure: result => {
    0 <= result &&
    result <= RUNNER_SECONDS &&
    (result == 0 || (elapsed >= 0 && result + elapsed <= RUNNER_SECONDS)) &&
    (
      requested < 0 ||
      requested > RUNNER_SECONDS ||
      elapsed < 0 ||
      elapsed >= requested ||
      result == requested - elapsed
    )
  },
} {
  let limit = if requested < 0 || requested > RUNNER_SECONDS {
    RUNNER_SECONDS
  } else {
    requested
  }
  if elapsed < 0 || elapsed >= limit {
    0
  } else {
    limit - elapsed
  }
}
