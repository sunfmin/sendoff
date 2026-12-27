///|
let script = "packaging/release.sh"

///|
fn tool_name(dir : String) -> String {
  dir.split("/").to_array().last().unwrap().to_owned()
}

///|
async fn configuration(dir : String) -> @release.Config {
  let path = "\{dir}/sendoff.toml"
  guard regular(path) else { raise Problem("missing regular sendoff.toml") }
  let config = match @release.config(@fs.read_text(path)) {
    Ok(config) => config
    Err(why) => raise Problem(why)
  }
  guard @release.name_ok(tool_name(dir), tap=config.publish == "tap") else {
    raise Problem("invalid tool name, release.yml accepts [a-z0-9][a-z0-9-]*")
  }
  for file in ["gate.sh", script] {
    let path = "\{dir}/\{file}"
    guard regular(path) && @fs.can_execute(path) else {
      raise Problem("missing executable \{file}")
    }
  }
  config
}

///|
async fn manifest(dir : String, file : String) -> String {
  let path = "\{dir}/\{file}"
  guard regular(path) else { raise Problem("missing regular \{file}") }
  @fs.read_text(path)
}

///|
async fn check(dir : String, tag : String?) -> @release.Answer {
  let dir = @fs.realpath(dir)
  let repo = tool_name(dir)
  let config = configuration(dir)
  let mut version = "0.0.1"
  if config.version_file != "" {
    let file = config.version_file
    guard @release.stamp(file, manifest(dir, file), version)
      is Some((current, _)) else {
      raise Problem("expected one X.Y.Z version in \{file}")
    }
    version = current
  }
  if tag is Some(tag) {
    guard tag.strip_prefix("v") is Some(text) &&
      @release.valid_version(text.to_owned()) else {
      raise Problem("build tag must be vX.Y.Z")
    }
    version = text.to_owned()
  }
  @scratch.with_dir("check", async fn(out) {
    build(dir, repo, config, version, out)
  }) catch {
    Problem(why) =>
      return @release.refuse(
        Contract,
        why,
        fix="For full output in the checkout, run CARGO_NET_OFFLINE=true GIT_ALLOW_PROTOCOL=file \{script} build v\{version} \"$(mktemp -d)\"",
      )
    error => raise error
  }
  @release.answer({
    "repo": Json::string(repo),
    "version": Json::string(version),
    "archs": Json::string(config.archs),
    "publish": Json::string(config.publish),
    "needs": ToJson::to_json(config.needs),
    "ok": true,
  })
}

///|
async fn build(
  dir : String,
  repo : String,
  config : @release.Config,
  version : String,
  out : String,
) -> Unit {
  let ran = invoke(
    dir,
    "\{dir}/\{script}",
    ["build", "v\{version}", out],
    stdout=Discard,
    stderr=Collect,
    env={ "CARGO_NET_OFFLINE": "true", "GIT_ALLOW_PROTOCOL": "file" },
  )
  guard ran.exit_code == 0 else {
    let log = ran.stderr_binary()
    let text = @utf8.decode_lossy(log[(log.length() - 2048).max(0):])
    let lines = text.trim_end(chars="\r\n").split("\n").to_array()
    let tail = lines[(lines.length() - 10).max(0):].join("\n")
    raise Problem("\{script} build failed\n\{tail}".trim_end().to_owned())
  }
  let binary = "\{out}/\{repo}"
  guard regular(binary) && @fs.can_execute(binary) else {
    raise Problem("build did not leave an executable \{repo}")
  }
  architecture(dir, binary, config.archs)
  check_version(dir, binary, repo, version)
  let formula = manifest(out, "\{repo}.rb")
  if @release.template(formula, version, config.archs) is Some(why) {
    raise Problem(why)
  }
}

///|
async fn check_version(
  dir : String,
  binary : String,
  repo : String,
  version : String,
) -> Unit {
  let why = "\{repo} --version must say \{repo} \{version}"
  guard output(dir, binary, ["--version"], why) == "\{repo} \{version}" else {
    raise Problem(why)
  }
}

///|
async fn architecture(dir : String, binary : String, expected : String) -> Unit {
  let why = "lipo must report \{expected}"
  guard output(dir, "lipo", ["-archs", binary], why) == expected else {
    raise Problem(why)
  }
}
