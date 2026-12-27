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
