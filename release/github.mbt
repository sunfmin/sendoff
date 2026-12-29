///|
pub fn Entry::tap(self : Entry) -> String {
  self.owner + "/homebrew-tap"
}

///|
pub fn Entry::slug(self : Entry) -> String {
  self.owner + "/" + self.repo
}

///|
pub fn Entry::tag(self : Entry) -> String {
  "v" + self.target
}

///|
pub fn Entry::title(self : Entry) -> String {
  self.repo + " " + self.tag()
}

///|
pub fn Entry::release(self : Entry) -> String {
  self.repo + "-" + self.tag()
}

///|
pub fn Entry::formula(self : Entry) -> String {
  self.owner + "/tap/" + self.repo
}

///|
/// These validated words are also the manual recovery command.
pub fn Entry::dispatch_args(self : Entry) -> Array[String] {
  let args = [
    "workflow",
    "run",
    "release.yml",
    "-R",
    self.tap(),
    "-f",
    "repo=\{self.repo}",
    "-f",
    "tag=\{self.tag()}",
  ]
  if self.config.archs != defaults.archs {
    args.append(["-f", "archs=\{self.config.archs}"])
  }
  args
}

///|
/// gh emits one array of matching tap refs or one array per page
/// of source releases. Neither is in numeric version order.
pub fn Entry::latest_version(
  self : Entry,
  text : String,
  source~ : Bool,
) -> String? {
  let prefix = if source { "v" } else { "refs/tags/\{self.repo}-v" }
  let mut best = ""
  for page in text.trim().split("\n") {
    guard (@json.parse(page) catch { _ => return None }) is Array(rows) else {
      return None
    }
    for row in rows {
      let tag = match (source, row) {
        (false, { "ref": String(tag), .. }) => tag
        (true, { "draft": True, .. }) => continue
        (true, { "draft": False, "tag_name": String(tag), .. }) => tag
        _ => return None
      }
      if tag.strip_prefix(prefix) is Some(version) &&
        newer(version.to_owned(), best) {
        best = version.to_owned()
      }
    }
  }
  Some(best)
}

///|
/// `unnamed` is the newest unfinished run whose title GitHub has yet to fill
/// in. It may be any tool's, so it is never evidence of whose it is.
#derive(Eq, Debug)
pub(all) struct Runs {
  newest : String
  unnamed : String
  active : Bool
  success : Bool
  failed : Bool
}

///|
pub fn after(id : String, other : String) -> Bool {
  id.length() > other.length() || (id.length() == other.length() && id > other)
}

///|
/// A tool's runs are those with its title and the one GitHub said it
/// `dispatched`, whose title can come many minutes later.
pub fn runs(text : String, title : String, dispatched~ : String = "") -> Runs? {
  guard (@json.parse(text, preserve_number_repr=true) catch {
      _ => return None
    })
    is Array(list) else {
    return None
  }
  let mut newest = ""
  let mut unnamed = ""
  let mut active = false
  let mut success = false
  let mut failed = false
  for row in list {
    guard row
      is {
        "displayTitle": String(name),
        "databaseId": Number(_, repr=Some(id)),
        "status": String(status),
        "conclusion": conclusion,
        ..
      } &&
      decimal(id) else {
      return None
    }
    if name != title && id != dispatched {
      if status != "completed" &&
        row is { "workflowName": String(workflow), .. } &&
        name == workflow &&
        after(id, unnamed) {
        unnamed = id
      }
      continue
    }
    if status != "completed" {
      active = true
    } else if conclusion is String("success") {
      success = true
    } else if !(conclusion is String(outcome) && outcome != "") {
      return None
    }
    if after(id, newest) {
      newest = id
      failed = status == "completed" && conclusion != Json::string("success")
    }
  }
  Some({ newest, unnamed, active, success, failed, })
}

///|
/// One run's row in a list, whatever its title.
pub fn run(text : String, id : String) -> Json? {
  guard (@json.parse(text, preserve_number_repr=true) catch {
      _ => return None
    })
    is Array(list) else {
    return None
  }
  list
  .iter()
  .find_first(row => {
    row is { "databaseId": Number(_, repr=Some(found)), .. } && found == id
  })
}

///|
fn decimal(text : String) -> Bool {
  for char in text {
    if char < '0' || char > '9' {
      return false
    }
  }
  !text.is_empty()
}

///|
/// Never diagnose a runner shortage from a partial jobs page. One of the
/// missing jobs could have run and failed.
pub fn jobs(text : String) -> @policy.Jobs? {
  guard (@json.parse(text) catch { _ => return None })
    is { "total_count": Number(count, ..), "jobs": Array(list), .. } &&
    list.length() > 0 &&
    count == list.length().to_double() else {
    return None
  }
  let mut unstarted = false
  let mut red = false
  let mut cancelled = false
  let mut running = false
  for row in list {
    guard row
      is {
        "conclusion": result,
        "runner_id": runner,
        "steps": Array(steps),
        ..
      } &&
      result is (Null | String(_)) &&
      runner is (Null | Number(_)) else {
      return None
    }
    if result is String("skipped") {
      continue
    }
    if (runner is Null || runner == Json::number(0.0)) && steps.is_empty() {
      unstarted = true
    } else {
      match result {
        Null | String("") => running = true
        String("success") => ()
        String("cancelled") => cancelled = true
        String(_) => red = true
        _ => return None
      }
    }
  }
  Some({ unstarted, red, cancelled, running, })
}

///|
/// The run id in the address `gh workflow run` prints. An older gh or
/// GitHub answers without one.
pub fn Entry::dispatched(self : Entry, reply : String) -> String? {
  match
    reply.trim().strip_prefix("https://github.com/\{self.tap()}/actions/runs/") {
    Some(id) if decimal(id.to_owned()) => Some(id.to_owned())
    _ => None
  }
}

///|
/// A transport failure or server error may hide an accepted
/// dispatch. Even after a client error a newer run takes precedence.
pub fn rejected(message : String) -> Bool {
  let text = message.trim()
  for code in ["400", "401", "403", "404", "422"] {
    if (text.has_prefix("gh: ") && text.has_suffix(" (HTTP \{code})")) ||
      text.has_prefix(
        "could not create workflow dispatch event: HTTP \{code}: ",
      ) {
      return true
    }
  }
  false
}

///|
/// GitHub refuses a read this way without looking at what was asked.
pub fn rate_limited(message : String) -> Bool {
  (message.contains("HTTP 403") || message.contains("HTTP 429")) &&
  (
    message.contains("API rate limit exceeded") ||
    message.contains("secondary rate limit")
  )
}

///|
/// When to ask again, from the headers `gh api --include` prints. A reply
/// that names no later time gives GitHub's minimum of a minute.
pub fn resume_at(reply : String, now : Int64) -> Int64 {
  let headers : Map[String, Int64] = Map([])
  for line in reply.split("\n") {
    if line.trim().is_empty() {
      break
    }
    if line.split_once(":") is Some((name, value)) &&
      decimal(value.trim().to_owned()) {
      headers[name.to_owned().to_lower()] = @string.parse_int64(value.trim()) catch {
        _ => continue
      }
    }
  }
  if headers.get("retry-after") is Some(wait) && wait > 0 {
    return now + wait
  }
  if headers.get("x-ratelimit-remaining") is Some(0) &&
    headers.get("x-ratelimit-reset") is Some(reset) &&
    reset >= now {
    // The allowance returns in the course of the second GitHub names.
    return reset + 1
  }
  now + 60
}
