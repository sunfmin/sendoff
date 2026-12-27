///|
/// The script and workflow names are conventions. A checkout can name
/// a subcommand, never a shell command.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Config {
  needs : FixedArray[String]
  archs : String
  version_file : String
  publish : String
  after : String?
}

///|
pub let defaults : Config = {
  needs: [],
  archs: "x86_64 arm64",
  version_file: "",
  publish: "tap",
  after: None,
}

///|
pub fn name_ok(name : String, tap~ : Bool = false) -> Bool {
  if name.is_empty() ||
    name.length() > 100 ||
    name.contains("..") ||
    name.has_prefix("-") ||
    name.has_prefix(".") {
    return false
  }
  for ch in name {
    match ch {
      'a'..<='z' | '0'..<='9' | '-' => ()
      'A'..<='Z' | '_' | '.' if !tap => ()
      _ => return false
    }
  }
  true
}

///|
fn quoted(value : StringView) -> String? {
  for quote in ["\"", "'"] {
    if value.strip_prefix(quote) is Some(rest) &&
      rest.strip_suffix(quote) is Some(text) &&
      !text.contains(quote) {
      return Some(text.to_owned())
    }
  }
  None
}

///|
fn dependencies(value : StringView) -> FixedArray[String]? {
  guard value.strip_prefix("[") is Some(list) &&
    list.strip_suffix("]") is Some(list) else {
    return None
  }
  if list.trim().is_empty() {
    return Some([])
  }
  let names = []
  let items = list.trim().strip_suffix(",").unwrap_or(list).split(",")
  for item in items {
    guard quoted(item.trim()) is Some(name) &&
      name_ok(name) &&
      !names.contains(name) else {
      return None
    }
    names.push(name)
  }
  Some(FixedArray::from_array(names))
}

///|
/// A deliberately small TOML subset. No legal value contains a '#',
/// backslash, quote or newline. Diagnostics never repeat an unknown value.
pub fn config(text : String) -> Result[Config, String] {
  let mut config = defaults
  let seen = []
  let mut pending = ""
  let mut number = 0
  for raw in text.split("\n") {
    number += 1
    let line = raw.split_once("#").map(pair => pair.0).unwrap_or(raw).trim()
    if line.is_empty() {
      continue
    }
    let row = pending + line.to_owned()
    let at = "sendoff.toml line \{number}"
    guard row.split_once("=") is Some((field, raw_value)) else {
      return Err("\{at} needs a key and a value")
    }
    let key = field.trim().to_owned()
    let value = raw_value.trim()
    if key == "needs" && value.has_prefix("[") && !value.has_suffix("]") {
      pending = row + " "
      continue
    }
    pending = ""
    guard !seen.contains(key) else { return Err("\{at} repeats a key") }
    seen.push(key)
    match (key, quoted(value)) {
      ("needs", _) => {
        guard dependencies(value) is Some(needs) else {
          return Err("\{at} needs a list of distinct tool names")
        }
        config = { ..config, needs, }
      }
      ("archs", Some(archs)) if archs == defaults.archs || archs == "arm64" =>
        config = { ..config, archs, }
      ("publish", Some(publish)) if publish == defaults.publish ||
        publish == "self" => config = { ..config, publish, }
      ("after", word) => {
        guard word is Some(name) &&
          !(name is ("" | "build" | "publish")) &&
          name.iter().all(ch => ch is ('a'..<='z')) else {
          return Err(
            "\{at} after needs one lowercase word other than build or publish",
          )
        }
        config = { ..config, after: word, }
      }
      ("version_file", Some(version_file)) if version_file
        is ("" | "VERSION" | "moon.mod" | "Cargo.toml") =>
        config = { ..config, version_file, }
      _ => return Err("\{at} has an unknown key or unsupported value")
    }
  }
  if pending != "" {
    Err("sendoff.toml has an open list")
  } else {
    Ok(config)
  }
}
