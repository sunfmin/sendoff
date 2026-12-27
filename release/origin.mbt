///|
pub(all) struct Tag {
  version : String
  object : String
  commit : String
}

///|
pub(all) struct Origin {
  branch : String
  head : String
  tags : FixedArray[Tag]
}

///|
pub fn hex_id(text : String) -> Bool {
  if text.length() != 40 && text.length() != 64 {
    return false
  }
  for ch in text {
    match ch {
      '0'..<='9' | 'a'..<='f' => ()
      _ => return false
    }
  }
  true
}

///|
/// Read ls-remote without fetching. The annotated tag object identifies
/// who won the push. Its peeled commit identifies what that machine built.
pub fn origin(text : String) -> Origin? {
  let mut branch = ""
  let mut head = ""
  let tags : Map[String, String] = Map([])
  let peeled : Map[String, String] = Map([])
  for line in text.split("\n") {
    guard line.split_once("\t") is Some((left, name)) else { continue }
    let id = left.to_owned()
    if name == "HEAD" {
      if left.strip_prefix("ref: refs/heads/") is Some(value) {
        branch = value.to_owned()
      } else {
        head = id
      }
    } else if name.strip_prefix("refs/tags/v") is Some(tag) {
      guard hex_id(id) else { return None }
      if tag.strip_suffix("^{}") is Some(version) {
        peeled[version.to_owned()] = id
      } else if valid_version(tag.to_owned()) {
        tags[tag.to_owned()] = id
      }
    }
  }
  guard branch != "" && hex_id(head) else { return None }
  let versions : Array[Tag] = []
  for version, object in tags {
    versions.push({
      version,
      object,
      commit: peeled.get(version).unwrap_or(object),
    })
  }
  Some({ branch, head, tags: FixedArray::from_array(versions), })
}

///|
pub fn Origin::tag(self : Origin, version : String) -> Tag? {
  self.tags.iter().find_first(tag => tag.version == version)
}

///|
/// The empty base precedes even a first release of 0.0.0.
pub fn newer(version : String, base : String) -> Bool {
  @policy.version(version) is Some(v) &&
  (base == "" || (@policy.version(base) is Some(previous) && v.later(previous)))
}

///|
pub fn Origin::latest(self : Origin) -> Tag {
  let mut best : Tag = { version: "", object: "", commit: "", }
  for tag in self.tags {
    if newer(tag.version, best.version) {
      best = tag
    }
  }
  best
}

///|
pub fn Origin::target(
  self : Origin,
  requested : String?,
) -> Result[String, String] {
  let tag = self.latest()
  if requested is Some(want) {
    guard valid_version(want) else { return Err("expected a version X.Y.Z") }
    if self.tag(want) is Some(existing) && existing.commit != self.head {
      return Err("v\{want} already names \{existing.commit} on origin")
    }
    if !newer(want, tag.version) {
      return Err("choose a version newer than v\{tag.version}")
    }
    return Ok(want)
  }
  let base = @policy.version(tag.version).unwrap_or_else(() => {
    @policy.version("0.0.0").unwrap()
  })
  match base.next() {
    Some(next) => Ok(next.text())
    None => Err("patch overflow, specify a newer minor or major version")
  }
}
