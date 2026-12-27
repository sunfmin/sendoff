///|
/// A component is decimal and fits in a signed 32-bit integer. Negative
/// results stand for refusal at the two arithmetic boundaries.
fn digit(
  prefix : Int32,
  value : Int32,
) -> Int32 where {
  proof_require: prefix >= 0 && 0 <= value && value < 10,
  proof_ensure: result => {
    (result == -1 && prefix * 10 + value > 2147483647) ||
    (result >= 0 && result <= 2147483647 && result == prefix * 10 + value)
  },
} {
  if prefix > 214748364 || (prefix == 214748364 && value > 7) {
    -1
  } else {
    prefix * 10 + value
  }
}

///|
#derive(Eq, Debug)
pub struct Version {
  major : Int32
  minor : Int32
  patch : Int32
}

///|
fn component(text : StringView) -> Int32 {
  if text.is_empty() || (text.length() > 1 && text.has_prefix("0")) {
    return -1
  }
  let mut n = 0
  for c in text {
    guard '0' <= c && c <= '9' else { return -1 }
    n = digit(n, c.to_int() - '0'.to_int())
    guard n >= 0 else { return -1 }
  }
  n
}

///|
pub fn version(text : String) -> Version? {
  guard text.split(".").to_array() is [a, b, c] else { return None }
  let major = component(a)
  let minor = component(b)
  let patch = component(c)
  guard major >= 0 && minor >= 0 && patch >= 0 else { return None }
  Some({ major, minor, patch, })
}

///|
pub fn Version::text(self : Version) -> String {
  "\{self.major}.\{self.minor}.\{self.patch}"
}

///|
pub fn Version::next(
  self : Version,
) -> Version? where {
  proof_require: self.patch >= 0 && self.patch <= 2147483647,
  proof_ensure: result => {
    match result {
      None => self.patch == 2147483647
      Some(v) =>
        v.major == self.major &&
        v.minor == self.minor &&
        v.patch == self.patch + 1 &&
        v.patch <= 2147483647
    }
  },
} {
  if self.patch == 2147483647 {
    None
  } else {
    Some({ major: self.major, minor: self.minor, patch: self.patch + 1, })
  }
}

///|
pub fn Version::later(
  self : Version,
  than : Version,
) -> Bool where {
  proof_ensure: result => {
    result ==
    (
      self.major > than.major ||
      (self.major == than.major && self.minor > than.minor) ||
      (
        self.major == than.major &&
        self.minor == than.minor &&
        self.patch > than.patch
      )
    )
  },
} {
  if self.major != than.major {
    self.major > than.major
  } else if self.minor != than.minor {
    self.minor > than.minor
  } else {
    self.patch > than.patch
  }
}
