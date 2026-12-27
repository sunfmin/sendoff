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
