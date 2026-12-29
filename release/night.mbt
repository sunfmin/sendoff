///|
/// The tools one night took up in one plan. A continued plan also holds
/// tools that an earlier run finished.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Share {
  plan : String
  repos : FixedArray[String]
}

///|
/// What became of each tool stays in its plan's progress. An empty `ended`
/// is a night that is still running or was killed.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Night {
  started : String
  ended : String
  shares : FixedArray[Share]
  fault : String
}

///|
/// Whether running this plan again can still do something for the tool.
pub fn Progress::pending(self : Progress) -> Bool {
  !self.finished() &&
  !(self.state is ("refused" | "void")) &&
  self.step != "retired"
}

///|
/// The tools a run of this batch takes up.
pub fn Batch::pending(self : Batch) -> FixedArray[String] {
  let repos = []
  for i, p in self.progress {
    if p.pending() {
      repos.push(self.plan.repositories[i].repo)
    }
  }
  FixedArray::from_array(repos)
}

///|
/// The begun plans to continue, oldest first. A later begun plan for the
/// same tool replaces the earlier one. A blocked tool alone is no reason to
/// continue, because what it waited for has ended in this plan.
pub fn unfinished(begun : Array[Batch]) -> Array[Batch] {
  let taken = []
  let open = []
  for batch in begun.rev() {
    let entries = batch.plan.repositories
    let mut wanted = false
    for i, p in batch.progress {
      if p.pending() && p.state != "blocked" && !taken.contains(entries[i].repo) {
        wanted = true
      }
    }
    if wanted {
      open.push(batch)
    }
    for i, p in batch.progress {
      if p.state != "refused" {
        taken.push(entries[i].repo)
      }
    }
  }
  open.rev()
}

///|
/// A tool that failed tonight at this very commit is not tried twice.
/// Refusing it here also stops what needs it.
pub fn Entry::after_attempts(self : Entry, tried : Array[Batch]) -> Entry {
  for batch in tried {
    for i, entry in batch.plan.repositories {
      let p = batch.progress[i]
      if entry.repo == self.repo &&
        entry.head == self.head &&
        p.state == "failed" {
        return refused(self.repo, "plan \{batch.id} stopped: \{p.reason}")
      }
    }
  }
  self
}

///|
/// Plan every tool with something new, every refused one, and the unchanged
/// ones whose installation a release tonight depends on.
pub fn nightly(root : String, entries : Array[Entry]) -> Plan {
  order(
    root,
    entries.filter(e => {
      !e.current() ||
      entries.any(other => other.reason == "" && other.needs(e.repo))
    }),
  )
}

///|
/// What a night did, or with `preview` what it would do. Each tool has one
/// line, the last plan's unless that plan refused what an earlier one took up.
pub fn Night::report(
  self : Night,
  batches : Array[Batch],
  preview~ : Bool,
) -> Map[String, Json] {
  let released : Map[String, Json] = Map([])
  let stopped : Map[String, Json] = Map([])
  let owed : Map[String, Json] = Map([])
  let failed = []
  for share in self.shares {
    guard batches.iter().find_first(b => b.id == share.plan) is Some(batch) else {
      continue
    }
    for i, entry in batch.plan.repositories {
      let repo = entry.repo
      let p = batch.progress[i]
      if !share.repos.contains(repo) ||
        (entry.current() && p.state is ("planned" | "done")) ||
        (
          p.state == "refused" &&
          (released.contains(repo) || stopped.contains(repo))
        ) {
        continue
      }
      released.remove(repo)
      stopped.remove(repo)
      owed.remove(repo)
      failed.retain(name => name != repo)
      let reason = p.reason.split("\n").to_array()[0].to_owned()
      let at = "(plan \{batch.id})"
      if p.state == "refused" {
        stopped[repo] = Json::string(reason)
      } else if p.state == "done" || (preview && p.pending()) {
        released[repo] = Json::string(entry.target)
        if p.state == "done" && !p.finished() {
          owed[repo] = Json::string("\{p.step}: \{reason} \{at}")
          failed.push(repo)
        }
      } else {
        let why = if reason == "" { p.step } else { reason }
        stopped[repo] = Json::string(
          "\{p.state} at \{entry.target}: \{why} \{at}",
        )
        failed.push(repo)
      }
    }
  }
  let ok = preview ||
    (self.fault == "" && self.ended != "" && failed.is_empty())
  let fields : Map[String, Json] = { "ok": Json::boolean(ok) }
  let key = if preview { "would_release" } else { "released" }
  fields[key] = Json::object(released)
  fields["not_released"] = Json::object(stopped)
  if !owed.is_empty() {
    fields["owed"] = Json::object(owed)
  }
  fields
}
