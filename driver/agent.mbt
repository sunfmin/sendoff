///|
/// Only these pass from the login shell into the agent. A token found
/// there would end up in a file, so nothing else is read.
let carried : Array[String] = [
  "PATH", "LANG", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME", "GH_CONFIG_DIR",
]

///|
priv struct Launchd {
  home : String
  label : String
  file : String
  domain : String
  logs : String
}

///|
async fn launchd() -> Launchd {
  guard @env.get_env_var("HOME") is Some(home) && home != "" else {
    raise Problem("set HOME to find this user's LaunchAgents")
  }
  let label = "com.github.sunfmin.sendoff.nightly"
  let user = output("/", "id", ["-u"], "cannot read this user's id")
  {
    home,
    label,
    file: "\{home}/Library/LaunchAgents/\{label}.plist",
    domain: "user/\{user}",
    logs: "\{home}/Library/Logs/\{@core.binary}",
  }
}

///|
async fn Launchd::call(self : Launchd, args : Array[String]) -> Unit {
  output(
    "/",
    "launchctl",
    args,
    "launchctl \{args[0]} failed for \{self.label}",
  )
  |> ignore
}

///|
/// What launchd says of the agent, or None when it is not loaded.
async fn Launchd::loaded(self : Launchd) -> String? {
  let ran = invoke("/", "launchctl", ["print", "\{self.domain}/\{self.label}"])
  if ran.exit_code == 0 {
    Some(ran.stdout_text())
  } else {
    None
  }
}

///|
async fn Launchd::written(self : Launchd) -> String {
  if regular(self.file) {
    @fs.read_text(self.file)
  } else {
    ""
  }
}

///|
/// Unloading the agent ends its process, and with it a release under way.
async fn Launchd::unload(self : Launchd) -> @release.Answer? {
  guard self.loaded() is Some(state) else { return None }
  if state.contains("state = running") {
    return Some(
      @release.refuse(
        Busy,
        "tonight's run is still going",
        fix="retry when sendoff nightly status shows it ended",
      ),
    )
  }
  self.call(["bootout", "\{self.domain}/\{self.label}"])
  None
}

///|
/// Make `text` the loaded agent, or with an empty one leave none.
async fn Launchd::settle(
  self : Launchd,
  text : String,
  dry_run : Bool,
  fields : Map[String, Json],
) -> @release.Answer {
  let before = self.written()
  let changed = before != text || (self.loaded() is Some(_)) != (text != "")
  fields["changed"] = Json::boolean(changed)
  fields["file"] = Json::string(self.file)
  if changed {
    let undo = match @release.scheduled(before) {
      Some(at) => "on --at \{at.text()}"
      None => if text == "" { "on" } else { "off" }
    }
    fields["undo"] = Json::array([Json::string("sendoff nightly \{undo}")])
  }
  if changed && !dry_run {
    if self.unload() is Some(refusal) {
      return refusal
    }
    if text != "" {
      for dir in [self.logs, "\{self.home}/Library/LaunchAgents"] {
        @fs.mkdir(dir, recursive=true, allow_existing=true)
      }
      let next = self.file + ".new"
      @fs.write_text(next, text)
      @fs.rename(next, self.file)
      self.call(["bootstrap", self.domain, self.file])
    } else if before != "" {
      @fs.remove(self.file)
    }
  }
  @release.answer(Json::object(fields))
}

///|
/// Ask the login shell, with only what launchd gives a program. The shell
/// that runs `on` can hold a session's own directories and tokens.
async fn login_environment(home : String) -> Map[String, String] {
  let shell = @env.get_env_var("SHELL").unwrap_or("/bin/zsh")
  let bare : Map[String, String] = {
    "HOME": home,
    "SHELL": shell,
    "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
  }
  for key in ["USER", "LOGNAME"] {
    if @env.get_env_var(key) is Some(value) {
      bare[key] = value
    }
  }
  let ran = @async.with_timeout_opt(10000, async fn() {
    @process.run(
      shell,
      ["-l", "-c", "/usr/bin/env"],
      extra_env=bare,
      inherit_env=false,
      stdin=Empty,
      stdout=Collect,
      stderr=Discard,
      cwd="/",
      accepted_exit_code=_ => true,
    )
  }) catch {
    _ => None
  }
  guard ran is Some(ran) && ran.exit_code == 0 else {
    raise Problem("cannot read the environment of the login shell \{shell}")
  }
  let env : Map[String, String] = Map([])
  for line in ran.stdout_text().split("\n") {
    if line.split_once("=") is Some((key, value)) &&
      carried.contains(key.to_owned()) &&
      value != "" {
      env[key.to_owned()] = value.to_owned()
    }
  }
  env
}

///|
/// The night has no shell to borrow a token from. Prove that gh signs in
/// with what the agent will have.
async fn signed_in(home : String, env : Map[String, String]) -> Bool {
  guard found("gh", env.get("PATH").unwrap_or("")) is Some(gh) else {
    return false
  }
  let env = env.copy()
  env["HOME"] = home
  env["GH_PROMPT_DISABLED"] = "1"
  let ran = @process.run(
    gh,
    ["auth", "status", "--hostname", "github.com"],
    extra_env=env,
    inherit_env=false,
    stdin=Empty,
    stdout=Discard,
    stderr=Discard,
    cwd="/",
    accepted_exit_code=_ => true,
  )
  ran.exit_code == 0
}

///|
/// This command as it was called, so a Homebrew link stays a link and the
/// agent runs each later version too.
async fn this_command() -> String {
  let name = @env.args()[0]
  if name.contains("/") {
    return absolute(name)
  }
  guard found(name, @env.get_env_var("PATH").unwrap_or("")) is Some(path) else {
    raise Problem("cannot find \{name} on PATH")
  }
  path
}

///|
fn absolute(path : String) -> String {
  if path.has_prefix("/") {
    path
  } else {
    "\{@env.current_dir().unwrap_or("")}/\{path}"
  }
}

///|
async fn nightly_on(
  db : String,
  at : @policy.Time,
  root : String?,
  dry_run : Bool,
) -> @release.Answer {
  let agent = launchd()
  let env = login_environment(agent.home)
  if host_tools(env.get("PATH").unwrap_or("")) is [first, ..] {
    raise Problem(
      "\{first.finding} on the PATH of the login shell, which the night uses",
    )
  }
  guard signed_in(agent.home, env) else {
    raise Problem(
      "gh is not signed in without this shell's variables, run gh auth login",
    )
  }
  let program = [this_command(), "--db", absolute(db), "nightly", "run"]
  if root is Some(_) {
    program.append(["--root", open_root(root)])
  }
  let text = @release.Agent::{
    label: agent.label,
    program: FixedArray::from_array(program),
    env: FixedArray::from_iter(env.iter()),
    at,
    log: "\{agent.logs}/nightly.log",
  }.plist()
  let fields : Map[String, Json] = { "at": Json::string(at.text()) }
  if dry_run {
    fields["agent"] = Json::string(text)
  }
  agent.settle(text, dry_run, fields)
}

///|
async fn nightly_off(dry_run : Bool) -> @release.Answer {
  launchd().settle("", dry_run, Map([]))
}

///|
async fn nightly_status(db : String) -> @release.Answer {
  let agent = launchd()
  let at = @release.scheduled(agent.written())
  let on = at is Some(_) && agent.loaded() is Some(_)
  let store = @db.open(db, migrations=@core.migrations)
  defer store.close()
  let fields : Map[String, Json] = { "on": Json::boolean(on) }
  if at is Some(at) && on {
    let at = at.text()
    let next = store.read(tx => {
      tx.query(
        (
          #|SELECT date('now','localtime',
          #|  CASE WHEN strftime('%H:%M','now','localtime') < ?1 THEN '+0 days' ELSE '+1 day' END
          #|) || ' ' || ?1
        ),
        [Text(at)],
      )[0].text(0)
    })
    fields["next"] = Json::string(next)
  }
  let nights = store.read(tx => {
    tx
    .query("SELECT night FROM nights ORDER BY id DESC LIMIT 1", [])
    .map(row => row.text(0))
  })
  fields["last"] = if nights is [text] {
    Json::object(last_night(store, @json.from_json(@json.parse(text))))
  } else {
    Json::null()
  }
  @release.answer(Json::object(fields))
}
