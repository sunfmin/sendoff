///|
/// One row of the dependency graph. The first unmet prerequisite blocks a
/// release until its installed command has answered with the right version.
pub fn blocked_by(
  needs : FixedArray[Bool],
  ready : FixedArray[Bool],
) -> Int32 where {
  proof_require: needs.length() == ready.length(),
  proof_ensure: result => {
    (
      result == -1 &&
      (∀ j : Int32, 0 <= j && j < needs.length() → !needs[j] || ready[j])
    ) ||
    (0 <= result && result < needs.length() && needs[result] && !ready[result])
  },
} {
  for i = 0, first = -1; i < needs.length(); {
    if first == -1 && needs[i] && !ready[i] {
      continue i + 1, i
    } else {
      continue i + 1, first
    }
  } nobreak {
    first
  } where {
    proof_invariant: 0 <= i && i <= needs.length(),
    proof_invariant: first == -1 ||
    (0 <= first && first < i && needs[first] && !ready[first]),
    proof_invariant: ∀ j : Int32,
      first == -1 && 0 <= j && j < i → !needs[j] || ready[j],
  }
}

///|
/// The check is repeated at confirmation, after the gate and at the push.
/// Own changes are matched against their recorded exact commit, tree and tag.
#derive(Eq, Debug)
pub(all) enum Drift {
  Stable
  Repository
  Branch
  Dirty
  Head
  Origin
  Tag
  History
}

///|
pub fn drift(
  identity~ : Bool,
  branch~ : Bool,
  clean~ : Bool,
  head~ : Bool,
  origin~ : Bool,
  tag~ : Bool,
  history~ : Bool,
) -> Drift where {
  proof_ensure: result => {
    (match result {
      Stable => true
      _ => false
    }) ==
    (identity && branch && clean && head && origin && tag && history)
  },
} {
  if !identity {
    Repository
  } else if !branch {
    Branch
  } else if !clean {
    Dirty
  } else if !head {
    Head
  } else if !origin {
    Origin
  } else if !tag {
    Tag
  } else if !history {
    History
  } else {
    Stable
  }
}

///|
pub const UNPLACED : Int32 = -1

///|
pub const REFUSED : Int32 = -2

///|
#derive(Eq, Debug)
pub(all) enum Placement {
  Ready
  Waiting(Int32)
  Blocked(Int32)
}

///|
/// Only Ready can give a tool a nonnegative position. Every edge from
/// that tool then points strictly backwards in the resulting schedule.
pub fn placement(
  needs : FixedArray[Bool],
  positions : FixedArray[Int32],
  next : Int32,
) -> Placement where {
  proof_require: needs.length() == positions.length(),
  proof_ensure: result => {
    match result {
      Ready =>
        ∀ i : Int32,
          0 <= i && i < needs.length() →
          !needs[i] || (0 <= positions[i] && positions[i] < next)
      Waiting(i) =>
        0 <= i &&
        i < needs.length() &&
        needs[i] &&
        positions[i] != REFUSED &&
        (positions[i] < 0 || next <= positions[i])
      Blocked(i) =>
        0 <= i && i < needs.length() && needs[i] && positions[i] == REFUSED
    }
  },
} {
  for i = 0, blocked = -1, waiting = -1; i < needs.length(); {
    if needs[i] && positions[i] == REFUSED {
      continue i + 1, i, waiting
    } else if needs[i] && (positions[i] < 0 || positions[i] >= next) {
      continue i + 1, blocked, i
    } else {
      continue i + 1, blocked, waiting
    }
  } nobreak {
    if waiting != -1 {
      Waiting(waiting)
    } else if blocked == -1 {
      Ready
    } else {
      Blocked(blocked)
    }
  } where {
    proof_invariant: 0 <= i && i <= needs.length(),
    proof_invariant: blocked == -1 ||
    (
      0 <= blocked &&
      blocked < i &&
      needs[blocked] &&
      positions[blocked] == REFUSED
    ),
    proof_invariant: waiting == -1 ||
    (
      0 <= waiting &&
      waiting < i &&
      needs[waiting] &&
      positions[waiting] != REFUSED &&
      (positions[waiting] < 0 || next <= positions[waiting])
    ),
    proof_invariant: ∀ j : Int32,
      blocked == -1 && waiting == -1 && 0 <= j && j < i →
      !needs[j] || (0 <= positions[j] && positions[j] < next),
  }
}
