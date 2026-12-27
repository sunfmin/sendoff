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
#derive(Eq, Debug)
pub(all) struct Runs {
  newest : String
  active : Bool
  success : Bool
  failed : Bool
}

///|
pub fn after(id : String, other : String) -> Bool {
  id.length() > other.length() || (id.length() == other.length() && id > other)
}

///|
pub fn runs(text : String, title : String) -> Runs? {
  guard (@json.parse(text, preserve_number_repr=true) catch {
      _ => return None
    })
    is Array(list) else {
    return None
  }
  let mut newest = ""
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
    if name != title {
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
  Some({ newest, active, success, failed, })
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
/// missing jobs could have run and failed. Keep only ids for diagnostics.
pub fn jobs(text : String) -> (@policy.Jobs, Array[String])? {
  guard (@json.parse(text, preserve_number_repr=true) catch {
      _ => return None
    })
    is { "total_count": Number(count, ..), "jobs": Array(list), .. } &&
    list.length() > 0 &&
    count == list.length().to_double() else {
    return None
  }
  let mut unstarted = false
  let mut red = false
  let mut cancelled = false
  let mut running = false
  let ids = []
  for row in list {
    guard row
      is {
        "id": Number(_, repr=Some(id)),
        "conclusion": result,
        "runner_id": runner,
        "steps": Array(steps),
        ..
      } &&
      decimal(id) &&
      result is (Null | String(_)) &&
      runner is (Null | Number(_)) else {
      return None
    }
    if result is String("skipped") {
      continue
    }
    if (runner is Null || runner == Json::number(0.0)) && steps.is_empty() {
      unstarted = true
      ids.push(id)
    } else {
      match result {
        Null | String("") => running = true
        String("success") => ()
        String("cancelled") => cancelled = true
        String(_) => {
          red = true
          ids.push(id)
        }
        _ => return None
      }
    }
  }
  Some(({ unstarted, red, cancelled, running, }, ids))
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
