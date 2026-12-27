///|
fn seconds() -> Int64 {
  @env.now().reinterpret_as_int64() / 1000
}

///|
fn interval(key : String, cap : Int32, elapsed~ : Int64 = 0) -> Int32 {
  let requested = @string.parse_int(@env.get_env_var(key).unwrap_or("")) catch {
    _ => cap
  }
  @policy.left(requested.to_int64(), elapsed, cap.to_int64()).to_int()
}

///|
fn remaining(since : Int64, executing~ : Bool = false) -> Int32 {
  let elapsed = seconds() - since
  if executing {
    interval("RELEASE_EXECUTION_LIMIT", @policy.EXECUTION_SECONDS, elapsed~)
  } else {
    interval("RELEASE_WAIT_LIMIT", @policy.RUNNER_SECONDS, elapsed~)
  }
}

///|
async fn Job::pause(
  self : Job,
  why : String,
  left : Int32,
  poll : Int32,
) -> Unit {
  self.say("\{why}, \{left}s left")
  @async.sleep(
    interval("RELEASE_POLL", if left < poll { left } else { poll }) * 1000,
  )
}

///|
/// A failed gh call sometimes has a JSON response body on stdout. Only
/// a definite HTTP 404 is absence. No other failure authorises a write.
async fn read_gh(
  dir : String,
  args : Array[String],
  job? : Job,
  missing~ : Bool = false,
) -> String {
  let p = job.map(j => j.progress())
  let executing = p is Some({ step: "executing", .. })
  let watching = executing || p is Some({ step: "dispatch" | "workflow", .. })
  let start = if p is Some(progress) && progress.since > 0 && watching {
    progress.since
  } else {
    seconds()
  }
  let polling = args[0] == "run" && watching
  let mut attempt = 0
  while true {
    let left = remaining(start, executing~)
    let timeout = if left == 0 || left > 30 { 30 } else { left }
    let answer = @async.with_timeout_opt(timeout * 1000, async fn() {
      invoke(dir, "gh", args, stderr=Collect)
    })
    if answer is Some(ran) {
      if ran.exit_code == 0 {
        return ran.stdout_text()
      }
      if missing && ran.stderr_text().contains("(HTTP 404)") {
        return ""
      }
    }
    attempt += 1
    let left = remaining(start, executing~)
    if left == 0 || (!polling && attempt == 5) {
      break
    }
    if job is Some(j) {
      j.pause("retrying gh \{args[0]} \{args[1]}", left, 5)
    } else {
      @async.sleep(interval("RELEASE_POLL", 5) * 1000)
    }
  }
  raise Problem(
    "gh \{args[0]} \{args[1]} did not answer, publication is unknown",
  )
}

///|
async fn Job::read_gh(self : Job, args : Array[String]) -> String {
  read_gh(self.dir, args, job=self)
}

///|
async fn Job::runs(self : Job, source~ : Bool) -> @release.Runs {
  let e = self.entry
  let args = if source {
    ["-R", e.slug(), "--event", "push", "--branch", e.tag()]
  } else {
    ["-R", e.tap(), "--workflow", "release.yml", "--event", "workflow_dispatch"]
  }
  let text = self.read_gh(
    [
      "run", "list", ..args, "--limit", "100", "--json", "databaseId,displayTitle,status,conclusion",
    ],
  )
  let title = if source { "release " + e.tag() } else { e.title() }
  guard @release.runs(text, title) is Some(runs) else {
    raise Problem("cannot read workflow runs")
  }
  runs
}

///|
async fn tap_formula(dir : String, e : @release.Entry) -> String {
  read_gh(
    dir,
    [
      "api",
      "repos/\{e.tap()}/contents/Formula/\{e.repo}.rb",
      "-H",
      "Accept: application/vnd.github.raw",
    ],
    missing=true,
  )
}

///|
async fn release_body(
  dir : String,
  e : @release.Entry,
  source~ : Bool,
) -> String? {
  let slug = if source { e.slug() } else { e.tap() }
  let tag = if source { e.tag() } else { e.release() }
  let text = read_gh(
    dir,
    [
      "api",
      "repos/\{slug}/releases/tags/\{tag}",
      "--jq",
      "{draft,body,assets:[.assets[].name]}",
    ],
    missing=true,
  )
  if text == "" {
    return None
  }
  match @json.parse(text) {
    { "draft": False, "body": String(body), .. } => Some(body)
    { "draft": False, .. } => Some("")
    { "draft": True, .. } => None
    _ => raise Problem("cannot establish release visibility")
  }
}

///|
priv struct Publication {
  tap : @release.Runs
  source : @release.Runs
  formula : String
  body : String?
  source_release : Bool
}

///|
async fn Job::publication(self : Job) -> Publication {
  let tap = self.runs(source=false)
  let source = self.runs(source=true)
  let formula = tap_formula(self.dir, self.entry)
  let body = release_body(self.dir, self.entry, source=false)
  let source_release = release_body(self.dir, self.entry, source=true)
    is Some(_)
  { tap, source, formula, body, source_release, }
}

///|
fn Publication::evidence(
  self : Publication,
  entry : @release.Entry,
  ours~ : Bool,
) -> @policy.Evidence {
  {
    ours,
    public_version: self.body is Some(_) ||
    @release.protects(self.formula, entry.target),
    formula: @release.formula_matches(self.formula, entry.target),
    active: self.tap.active,
    success: self.tap.success,
    source: self.source_release || self.source.active || self.source.success,
  }
}
