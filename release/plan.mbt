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
/// A named prerequisite already published at its current commit only
/// needs a verified local installation. It never acquires a new tag.
pub fn Entry::current(self : Entry) -> Bool {
  self.previous != "" && self.previous == self.target && self.head == self.base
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
fn Entry::row(self : Entry, entries : FixedArray[Entry]) -> FixedArray[Bool] {
  entries.map(entry => !self.current() && self.config.needs.contains(entry.repo))
}

///|
/// Stable topological sort. Follow the unsatisfied edges after a stall so
/// a dependent of a cycle can see exactly which repositories form it.
pub fn order(root : String, input : Array[Entry]) -> Plan {
  let entries = FixedArray::from_array(input)
  let positions = FixedArray::make(entries.length(), @policy.UNPLACED)
  let rows = entries.map(entry => entry.row(entries))
  let result = []
  while result.length() < entries.length() {
    let before = result.length()
    for i, entry in entries {
      if positions[i] != @policy.UNPLACED {
        continue
      }
      let next = result.length()
      match @policy.placement(rows[i], positions, next) {
        Waiting(_) => continue
        Blocked(j) if entry.reason == "" => {
          positions[i] = @policy.REFUSED
          result.push({
            ..entry,
            reason: "prerequisite \{entries[j].repo} was refused",
          })
        }
        Ready | Blocked(_) => {
          positions[i] = if entry.reason == "" || entry.current() {
            next
          } else {
            @policy.REFUSED
          }
          result.push(entry)
        }
      }
    }
    if before == result.length() {
      for i, entry in entries {
        if positions[i] != @policy.UNPLACED {
          continue
        }
        let path = []
        let mut current = i
        while !path.contains(entries[current].repo) {
          path.push(entries[current].repo)
          // No position changed during the last pass. Every remaining
          // entry has a waiting edge into this same finite set.
          guard @policy.placement(rows[current], positions, before)
            is Waiting(j) else {
            break
          }
          current = j
        }
        path.push(entries[current].repo)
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
    let row : Map[String, Json] = {
      "repo": Json::string(e.repo),
      "from": Json::string(e.previous),
      "to": Json::string(e.target),
      "head": Json::string(e.head),
      "commits": ToJson::to_json(e.commits),
      "notes": Json::string(e.notes()),
      "needs": ToJson::to_json(e.config.needs),
      "reason": Json::string(e.reason),
    }
    if e.reason == "" && e.config.after is Some(name) {
      row["after"] = Json::string(name)
    }
    Json::object(row)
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
