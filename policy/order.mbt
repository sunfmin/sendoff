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
