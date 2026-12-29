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
/// Jobs that only wait share one list of the tap's runs this old at most.
/// What GitHub must answer for each job alone is asked this rarely.
const SHARED_SECONDS : Int32 = 30

///|
const OWN_SECONDS : Int32 = 300

///|
/// GitHub gives all of this user's programs one allowance of calls, so every
/// read of this process goes through one place. It knows until when GitHub
/// refuses to answer and keeps the last list of each tap's runs.
priv struct GitHub {
  refusals : @async.Mutex
  mut until : Int64
  lists : @async.Mutex
  listed : Map[String, (Int64, @process.ProcessResult?)]
}

///|
let github : GitHub = {
  refusals: @async.Mutex(),
  until: 0,
  lists: @async.Mutex(),
  listed: Map([]),
}

///|
fn GitHub::refuses(self : GitHub) -> Bool {
  self.until > seconds()
}

///|
/// None is no answer. After a rate limit refusal `refuses` holds as well.
async fn GitHub::ask(
  self : GitHub,
  dir : String,
  args : Array[String],
  timeout : Int32,
) -> @process.ProcessResult? {
  let ran = @async.with_timeout_opt(timeout * 1000, async fn() {
    invoke(dir, "gh", args, stderr=Collect)
  })
  if ran is Some(reply) &&
    reply.exit_code != 0 &&
    @release.rate_limited(reply.stderr_text()) {
    self.refused(dir)
    return None
  }
  ran
}

///|
/// gh prints no headers with a refusal, and `gh api rate_limit` can name
/// another reset than the refusals do. Ask once for the headers of a
/// real read, for all jobs refused together.
async fn GitHub::refused(self : GitHub, dir : String) -> Unit {
  self.refusals.acquire()
  defer self.refusals.release()
  if self.refuses() {
    return
  }
  let reply = @async.with_timeout_opt(30000, async fn() {
    invoke(dir, "gh", ["api", "--include", "repos/{owner}/{repo}"]).stdout_text()
  })
  self.until = @release.resume_at(reply.unwrap_or(""), seconds())
  @stdio.stderr.text.write(
    "\{self.limited()}, every read of GitHub waits until then\n",
  ) catch {
    _ => ()
  }
}

///|
fn GitHub::limited(self : GitHub) -> String {
  "rate limited until \{@policy.utc(self.until)}"
}

///|
/// Wait until GitHub answers again and return the seconds that took. The
/// reads before it in this call have already spent `held` of the limit.
async fn GitHub::hold(self : GitHub, held : Int64) -> Int64 {
  let start = seconds()
  let left = interval("RELEASE_RATE_LIMIT", @policy.RATE_SECONDS, elapsed=held)
  guard self.until - start <= left.to_int64() else {
    raise Limited(self.limited())
  }
  @async.sleep((self.until - start).to_int() * 1000)
  seconds() - start
}

///|
/// The same list for every job that asks within `age` seconds.
async fn GitHub::list(
  self : GitHub,
  dir : String,
  args : Array[String],
  timeout : Int32,
  age : Int32,
) -> @process.ProcessResult? {
  let oldest = @async.now() - age.to_int64() * 1000
  self.lists.acquire()
  defer self.lists.release()
  if self.refuses() {
    return None
  }
  let key = args.join(" ")
  if self.listed.get(key) is Some((began, reply)) && began > oldest {
    return reply
  }
  let began = @async.now()
  let reply = self.ask(dir, args, timeout)
  if !self.refuses() {
    self.listed[key] = (began, reply)
  }
  reply
}

///|
/// A failed gh call sometimes has a JSON response body on stdout. Only
/// a definite HTTP 404 is absence. No other failure authorises a write.
/// A rate limit is no failure of the call: wait it out, off the job's clock.
async fn read_gh(
  dir : String,
  args : Array[String],
  job? : Job,
  missing~ : Bool = false,
  shared? : Int32,
) -> String {
  let step = job.map_or("", j => j.progress().step)
  let executing = step == "executing"
  let polling = args[0] == "run" &&
    (executing || step is ("dispatch" | "workflow"))
  let mut start = if polling && job is Some(j) && j.progress().since > 0 {
    j.progress().since
  } else {
    seconds()
  }
  let mut held = 0L
  let mut attempt = 0
  while true {
    if github.refuses() {
      let waited = github.hold(held)
      held += waited
      start += waited
      if job is Some(j) {
        j.credit(waited)
      }
      continue
    }
    let left = remaining(start, executing~)
    let timeout = if left == 0 || left > 30 { 30 } else { left }
    let answer = match shared {
      Some(age) => github.list(dir, args, timeout, age)
      None => github.ask(dir, args, timeout)
    }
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
    } else if github.refuses() {
      continue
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
/// Time in which GitHub refused every read is not the runner's or the run's.
fn Job::credit(self : Job, waited : Int64) -> Unit raise {
  let p = self.progress()
  if p.since > 0 {
    self.record({ ..p, since: p.since + waited, })
  }
}

///|
async fn Job::read_gh(self : Job, args : Array[String]) -> String {
  read_gh(self.dir, args, job=self)
}

///|
async fn Job::list_runs(self : Job, source~ : Bool, age~ : Int32 = 0) -> String {
  let e = self.entry
  let args = if source {
    ["-R", e.slug(), "--event", "push", "--branch", e.tag()]
  } else {
    ["-R", e.tap(), "--workflow", "release.yml", "--event", "workflow_dispatch"]
  }
  let args = [
    "run", "list", ..args, "--limit", "100", "--json", "databaseId,displayTitle,workflowName,status,conclusion",
  ]
  // Only the tap's list is the same for every job.
  let shared = if source { None } else { Some(interval("RELEASE_POLL", age)) }
  read_gh(self.dir, args, job=self, shared?)
}

///|
/// A list begun before this call is no evidence for a write. Only a job
/// that would wait anyway may pass an `age`.
async fn Job::runs(
  self : Job,
  source~ : Bool,
  age~ : Int32 = 0,
) -> @release.Runs {
  let e = self.entry
  let text = self.list_runs(source~, age~)
  let title = if source { "release " + e.tag() } else { e.title() }
  let dispatched = if source { "" } else { self.progress().run }
  guard @release.runs(text, title, dispatched~) is Some(runs) else {
    raise Problem("cannot read workflow runs")
  }
  runs
}

///|
async fn tap_formula(dir : String, e : @release.Entry, job? : Job) -> String {
  read_gh(
    dir,
    [
      "api",
      "repos/\{e.tap()}/contents/Formula/\{e.repo}.rb",
      "-H",
      "Accept: application/vnd.github.raw",
    ],
    job?,
    missing=true,
  )
}

///|
async fn release_body(
  dir : String,
  e : @release.Entry,
  source~ : Bool,
  job? : Job,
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
    job?,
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
async fn latest_version(
  dir : String,
  e : @release.Entry,
  source~ : Bool,
) -> String {
  let text = if source {
    read_gh(dir, [
      "api",
      "repos/\{e.slug()}/releases?per_page=100",
      "--paginate",
      "--jq",
      "if type == \"array\" then map({tag_name, draft}) else null end | @json",
    ])
  } else {
    read_gh(dir, [
      "api",
      "repos/\{e.tap()}/git/matching-refs/tags/\{e.repo}-v",
      "--jq",
      "@json",
    ])
  }
  guard e.latest_version(text, source~) is Some(version) else {
    raise Problem("cannot read public versions of \{e.repo}")
  }
  version
}

///|
/// Only the tap's record of this repository's source can identify
/// the commit. Neither the tap tag nor today's checkout can do so.
async fn source_commit(dir : String, e : @release.Entry) -> String? {
  let asset = @async.with_timeout_opt(30000, async fn() {
    output(
      dir,
      "gh",
      [
        "release",
        "download",
        e.release(),
        "-R",
        e.tap(),
        "-p",
        "SOURCE.txt",
        "-O",
        "-",
      ],
      "cannot read SOURCE.txt",
    )
  }) catch {
    _ => None
  }
  let prefix = "Source https://github.com/\{e.slug()}/commit/"
  if asset is Some(text) &&
    text.strip_prefix(prefix) is Some(id) &&
    @release.hex_id(id.to_owned()) {
    return Some(id.to_owned())
  }
  None
}

///|
/// A tap tag reserves the version even if its release is unfinished.
/// Only the owner of the matching origin tag may resume that release.
async fn check_public_version(
  dir : String,
  e : @release.Entry,
  tagged~ : Bool = false,
) -> String {
  let tap = latest_version(dir, e, source=false)
  let source = if e.config.publish == "self" {
    latest_version(dir, e, source=true)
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
  if tagged && @release.newer(e.target, latest) {
    return formula
  }
  if @release.newer(latest, e.previous) {
    let public = { ..e, target: latest, }
    let released = tap == latest &&
      release_body(dir, public, source=false) is Some(_)
    if !released && latest != version && latest != source {
      if tagged && latest == e.target {
        return formula
      }
      raise Problem(
        "tap tag \{public.release()} is ahead of the reviewed origin tags. Check whether its release finished before planning again",
      )
    }
    if tagged {
      raise Problem("v\{latest} is public, cannot republish \{e.tag()}")
    }
    let commit = if released { source_commit(dir, public) } else { None }
    let fix = if commit is None {
      "find the source commit and replace COMMIT in"
    } else {
      "run"
    }
    let command = "git push origin \{commit.unwrap_or("COMMIT")}:refs/tags/\{public.tag()}"
    raise Problem(
      "\{public.tag()} is public without a tag on origin. To restore it, \{fix} \{command}",
    )
  } else if e.previous != "" && source != e.previous {
    let base = { ..e, target: e.previous, }
    let published = tap == e.previous &&
      release_body(dir, base, source=false) is Some(_)
    guard published ||
      (
        e.config.publish != "self" &&
        release_body(dir, base, source=true) is Some(_)
      ) else {
      raise Problem(
        "origin's \{base.tag()} has no public release, resume its plan before using it as a base",
      )
    }
  }
  formula
}

///|
/// Evidence for one decision. `until` says which rate limit came before it.
priv struct Publication {
  until : Int64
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
  let until = github.until
  let formula = if before_tag {
    check_public_version(self.dir, self.entry)
  } else {
    tap_formula(self.dir, self.entry, job=self)
  }
  let tap = self.runs(source=false)
  let source = self.runs(source=true)
  let body = release_body(self.dir, self.entry, source=false, job=self)
  let source_release = release_body(self.dir, self.entry, source=true, job=self)
    is Some(_)
  // A wait for the reset can take hours, and the reads before it are as old.
  if github.until != until {
    return self.publication(before_tag~)
  }
  { until, tap, source, formula, body, source_release, }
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
