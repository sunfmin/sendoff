///|
pub fn valid_version(value : String) -> Bool {
  @policy.version(value) is Some(_)
}

///|
/// Only literal fields participate. Never evaluate a formula as Ruby.
/// The first url/hash pair belongs to macOS. Linux pairs can follow it.
fn fields(text : String, key : String) -> Array[String] {
  let values = []
  for line in text.split("\n") {
    if line.trim().strip_prefix(key + " ") is Some(rest) &&
      quoted(rest.trim()) is Some(value) {
      values.push(value)
    }
  }
  values
}

///|
pub fn template(text : String, version : String, archs : String) -> String? {
  if fields(text, "version") != [version] {
    return Some("formula must declare version \"\{version}\"")
  }
  if fields(text, "url").get(0) != Some("@URL@") ||
    fields(text, "sha256").get(0) != Some("@SHA256@") {
    return Some("first formula url and sha256 must be @URL@ and @SHA256@")
  }
  let constraints = text
    .split("\n")
    .filter(line => line.trim().has_prefix("depends_on arch"))
    .map(line => line.trim().to_owned())
    .collect()
  let expected = if archs == "arm64" { ["depends_on arch: :arm64"] } else { [] }
  if constraints != expected {
    return Some("formula architecture does not match \{archs}")
  }
  None
}

///|
pub fn archive(
  text : String,
  entry : Entry,
) -> Result[(String, String), String] {
  guard fields(text, "version") == [entry.target] else {
    return Err("tap formula must be version \{entry.target}")
  }
  guard fields(text, "url").get(0) is Some(url) &&
    fields(text, "sha256").get(0) is Some(digest) &&
    digest.length() == 64 &&
    hex_id(digest) else {
    return Err("missing literal macOS URL or SHA-256 in the tap formula")
  }
  let tap = "https://github.com/\{entry.tap()}/releases/download/\{entry.release()}/"
  let source = "https://github.com/\{entry.slug()}/releases/download/\{entry.tag()}/"
  let name = if url.strip_prefix(tap) is Some(name) {
    name
  } else if entry.config.publish == "self" &&
    url.strip_prefix(source) is Some(name) {
    name
  } else {
    return Err("the formula URL is outside this release")
  }
  guard name_ok(name.to_owned()) &&
    name.has_prefix("\{entry.repo}-\{entry.target}-macos-") &&
    name.has_suffix(".tar.gz") else {
    return Err("the formula does not name this Mac archive")
  }
  Ok((url, digest))
}

///|
/// A malformed or newer formula cannot be taken as evidence of absence.
pub fn protects(text : String, target : String) -> Bool {
  if text == "" {
    return false
  }
  guard fields(text, "version") is [value] &&
    @policy.version(value) is Some(current) &&
    @policy.version(target) is Some(proposed) else {
    return true
  }
  !proposed.later(current)
}

///|
pub fn formula_matches(text : String, version : String) -> Bool {
  fields(text, "version") == [version]
}

///|
pub fn signed(text : String) -> Bool {
  let lines = text.split("\n").to_array()
  let authority = lines
    .iter()
    .any(line => line.has_prefix("Authority=Developer ID Application: "))
  for line in lines {
    if line.strip_prefix("TeamIdentifier=") is Some(team) && team.length() == 10 {
      for ch in team {
        match ch {
          'A'..<='Z' | '0'..<='9' => ()
          _ => return false
        }
      }
      return authority
    }
  }
  false
}
