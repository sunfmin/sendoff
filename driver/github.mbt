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
  let limit = if args.contains("--paginate") { 180 } else { 30 }
  let mut attempt = 0
  while true {
    let left = remaining(start, executing~)
    let timeout = if left == 0 || left > limit { limit } else { left }
    let answer = @async.with_timeout_opt(timeout * 1000, async fn() {
      invoke(dir, "gh", args, stderr=Collect)
    })
    if answer is Some(ran) {
      if ran.exit_code == 0 {
        if missing && ran.stdout_text().is_empty() {
          raise Problem("empty reply from gh, publication is unknown")
        }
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
async fn latest_release(
  dir : String,
  slug : String,
  prefix : String,
  pages : Map[String, String],
) -> String {
  if !pages.contains(slug) {
    pages[slug] = read_gh(dir, [
      "api",
      "repos/\{slug}/releases?per_page=100",
      "--paginate",
      "--jq",
      "if type == \"array\" then map({tag_name, draft}) else null end | @json",
    ])
  }
  guard @release.latest_release(pages[slug], prefix) is Some(version) else {
    raise Problem("cannot read public releases of \{slug}")
  }
  version
}

///|
/// Only the tap's record of this repository's source can identify
/// the commit. Neither the tap tag nor today's checkout can do so.
async fn source_commit(dir : String, e : @release.Entry) -> String? {
  let asset = @async.with_timeout_opt(30000, async fn() {
    invoke(dir, "gh", [
      "release",
      "download",
      e.release(),
      "-R",
      e.tap(),
      "-p",
      "SOURCE.txt",
      "-O",
      "-",
    ])
  }) catch {
    _ => None
  }
  let prefix = "Source https://github.com/\{e.slug()}/commit/"
  if asset is Some(ran) &&
    ran.exit_code == 0 &&
    ran.stdout_text().trim().strip_prefix(prefix) is Some(id) &&
    @release.hex_id(id.to_owned()) {
    return Some(id.to_owned())
  }
  None
}

///|
/// One listing per tap within a plan. A run takes a fresh reading
/// before each change, including when the original plan had no base.
async fn check_public_version(
  dir : String,
  e : @release.Entry,
  pages~ : Map[String, String] = Map([]),
  tagged~ : Bool = false,
) -> String {
  let tap = latest_release(dir, e.tap(), e.repo + "-v", pages)
  let source = if e.config.publish == "self" {
    latest_release(dir, e.slug(), "v", pages)
  } else {
    ""
  }
  let formula = tap_formula(dir, e)
  guard @release.formula_version(formula) is Some(version) else {
    raise Problem("cannot read the public version in the tap formula")
  }
  let mut latest = version
  for candidate in [tap, source] {
    if @release.newer(candidate, latest) {
      latest = candidate
    }
  }
  if tagged {
    guard @release.newer(e.target, latest) else {
      raise Problem("v\{latest} is public, cannot republish \{e.tag()}")
    }
  } else if @release.newer(latest, e.previous) {
    let public = { ..e, target: latest, }
    let commit = if tap == latest { source_commit(dir, public) } else { None }
    let fix = if commit is None {
      "find the source commit and replace COMMIT in"
    } else {
      "run"
    }
    let command = "git push origin \{commit.unwrap_or("COMMIT")}:refs/tags/\{public.tag()}"
    raise Problem(
      "\{public.tag()} is public without a tag on origin. To restore it, \{fix} \{command}",
    )
  } else if e.previous != "" && tap != e.previous && source != e.previous {
    let base = { ..e, target: e.previous, }
    guard e.config.publish != "self" &&
      release_body(dir, base, source=true) is Some(_) else {
      raise Problem(
        "origin's \{base.tag()} has no public release, resume its plan before using it as a base",
      )
    }
  }
  formula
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
async fn Job::publication(
  self : Job,
  before_tag~ : Bool = false,
) -> Publication {
  let formula = if before_tag {
    check_public_version(self.dir, self.entry)
  } else {
    tap_formula(self.dir, self.entry)
  }
  let tap = self.runs(source=false)
  let source = self.runs(source=true)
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
