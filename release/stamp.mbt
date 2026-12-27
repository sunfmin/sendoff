///|
/// The old version and the exact bytes of a proposed version change.
pub fn stamp(file : String, text : String, to : String) -> (String, String)? {
  if @policy.version(to) is None {
    return None
  }
  if file == "VERSION" {
    let version = text.trim().to_owned()
    guard @policy.version(version) is Some(_) else { return None }
    return Some((version, text.replace_all(old=version, new=to)))
  }
  let lines = text.split("\n").map(line => line.to_owned()).collect()
  let mut current = None
  let mut in_package = file == "moon.mod"
  for i, line in lines {
    let trimmed = line.trim()
    if trimmed.has_prefix("[") {
      in_package = file == "Cargo.toml" &&
        (trimmed == "[workspace.package]" || trimmed == "[package]")
    }
    if in_package &&
      trimmed.split_once("=") is Some((key, value)) &&
      key.trim() == "version" {
      guard current is None &&
        quoted(value.trim()) is Some(version) &&
        @policy.version(version) is Some(_) else {
        return None
      }
      current = Some(version)
      lines[i] = line.replace_all(old=version, new=to)
    }
  }
  current.map(v => (v, lines.join("\n")))
}

///|
pub fn lock_versions(
  text : String,
  previous : String,
  target : String,
) -> String {
  let blocks = text
    .split("[[package]]")
    .map(block => block.to_owned())
    .collect()
  for i, block in blocks {
    if i > 0 && !block.contains("\nsource = ") {
      blocks[i] = block.replace_all(
        old="\nversion = \"\{previous}\"",
        new="\nversion = \"\{target}\"",
      )
    }
  }
  blocks.join("[[package]]")
}
