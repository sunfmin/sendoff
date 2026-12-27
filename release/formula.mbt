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
  if !formula_matches(text, version) {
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
#derive(Eq, Debug)
pub struct Archive {
  url : String
  digest : String
  archs : String
}

///|
/// The shared workflow writes one archive. A self-publisher may serve
/// separate native builds. Check both before letting Homebrew choose one.
pub fn archives(text : String, entry : Entry) -> Result[Array[Archive], String] {
  guard formula_matches(text, entry.target) else {
    return Err("tap formula must be version \{entry.target}")
  }
  let urls = fields(text, "url")
  let sums = fields(text, "sha256")
  let platforms = if entry.config.archs == "arm64" {
    ["arm64"]
  } else if entry.config.publish == "self" &&
    urls.get(0) is Some(first) &&
    first.has_suffix("-macos-arm64.tar.gz") {
    ["arm64", "x86_64"]
  } else {
    ["universal"]
  }
  let found = []
  for i, platform in platforms {
    guard urls.get(i) is Some(url) &&
      sums.get(i) is Some(digest) &&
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
    guard name == "\{entry.repo}-\{entry.target}-macos-\{platform}.tar.gz" else {
      return Err("the formula does not name the \{platform} Mac archive")
    }
    let archs = if platform == "universal" { defaults.archs } else { platform }
    found.push(Archive::{ url, digest, archs, })
  }
  Ok(found)
}

///|
pub fn formula_version(text : String) -> String? {
  if text == "" {
    return Some("")
  }
  guard fields(text, "version") is [value] && valid_version(value) else {
    return None
  }
  Some(value)
}

///|
/// A malformed or newer formula cannot be taken as evidence of absence.
pub fn protects(text : String, target : String) -> Bool {
  text != "" &&
  !(formula_version(text) is Some(version) && newer(target, version))
}

///|
pub fn formula_matches(text : String, version : String) -> Bool {
  version != "" && formula_version(text) == Some(version)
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
