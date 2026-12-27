///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Commit {
  id : String
  title : String
}

///|
/// A plan is immutable, including the commit peeled from the base tag.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Entry {
  repo : String
  owner : String
  private_repo : Bool
  branch : String
  head : String
  previous : String
  base : String
  target : String
  commits : FixedArray[Commit]
  config : Config
  reason : String
}

///|
pub fn refused(repo : String, reason : String) -> Entry {
  {
    repo,
    owner: "",
    private_repo: false,
    branch: "",
    head: "",
    previous: "",
    base: "",
    target: "",
    commits: [],
    config: defaults,
    reason,
  }
}

///|
pub fn Entry::notes(self : Entry) -> String {
  if self.private_repo {
    self.target
  } else {
    self.commits.map(commit => commit.title).join("\n")
  }
}

///|
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Plan {
  root : String
  repositories : FixedArray[Entry]
}

///|
/// Each call uses the same proved row check, during planning and after the
/// on-host version probes. Dependencies outside this batch are not released.
pub fn Entry::blocker(
  self : Entry,
  entries : FixedArray[Entry],
  ready : FixedArray[Bool],
) -> String? {
  let row = entries.map(entry => self.config.needs.contains(entry.repo))
  let i = @policy.blocked_by(row, ready)
  if i < 0 {
    None
  } else {
    Some(entries[i].repo)
  }
}

///|
/// Stable topological sort. Follow the unsatisfied edges after a stall so
/// a dependent of a cycle can see exactly which repositories form it.
pub fn order(root : String, input : Array[Entry]) -> Plan {
  let entries = FixedArray::from_array(input)
  let placed = FixedArray::make(entries.length(), false)
  let ready = FixedArray::make(entries.length(), false)
  let result = []
  while result.length() < entries.length() {
    let before = result.length()
    for i, entry in entries {
      if !placed[i] && entry.blocker(entries, placed) is None {
        placed[i] = true
        if entry.reason == "" && entry.blocker(entries, ready) is Some(name) {
          result.push({ ..entry, reason: "prerequisite \{name} was refused", })
        } else {
          ready[i] = entry.reason == ""
          result.push(entry)
        }
      }
    }
    if before == result.length() {
      for i, entry in entries {
        if placed[i] {
          continue
        }
        let path = []
        let mut current = entry
        while !path.contains(current.repo) {
          path.push(current.repo)
          let next = current.blocker(entries, placed).unwrap()
          current = entries.iter().find_first(e => e.repo == next).unwrap()
        }
        path.push(current.repo)
        result.push({
          ..entry,
          reason: "dependency cycle: \{path.join(" -> ")}",
        })
      }
      break
    }
  }
  { root, repositories: FixedArray::from_array(result), }
}

///|
pub fn Plan::preview(self : Plan, id : String, changed : Bool) -> Answer {
  let names = self.repositories
    .iter()
    .filter(e => e.reason == "")
    .map(e => e.repo)
    .collect()
  let rows = self.repositories.map(e => {
    let row : Json = {
      "repo": Json::string(e.repo),
      "from": Json::string(e.previous),
      "to": Json::string(e.target),
      "head": Json::string(e.head),
      "commits": ToJson::to_json(e.commits),
      "notes": Json::string(e.notes()),
      "needs": ToJson::to_json(e.config.needs),
      "reason": Json::string(e.reason),
    }
    row
  })
  let fields : Map[String, Json] = {
    "id": if id == "" {
      Json::null()
    } else {
      Json::string(id)
    },
    "changed": Json::boolean(changed),
    "order": ToJson::to_json(names),
    "repositories": ToJson::to_json(rows),
  }
  if changed {
    fields["undo"] = Json::null()
    fields["irreversible"] = Json::string("saved plans are an audit record")
  }
  answer(Json::object(fields))
}
