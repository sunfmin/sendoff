///|
async fn Job::verify(self : Job, work : String) -> Unit {
  self.step("verify")
  let e = self.entry
  let archives = match @release.archives(tap_formula(self.dir, e), e) {
    Ok(archives) => archives
    Err(why) => raise Problem(why)
  }
  for artifact in archives {
    self.verify_archive(work, artifact)
  }
}

///|
async fn Job::verify_archive(
  self : Job,
  work : String,
  artifact : @release.Archive,
) -> Unit {
  let e = self.entry
  let url = artifact.url
  let digest = artifact.digest
  let archive = "\{work}/macos.tar.gz"
  output(
    self.dir,
    "curl",
    [
      "-q", "--proto", "=https", "--proto-redir", "=https", "-fsSL", "--retry", "3",
      "--max-time", "60", "-o", archive, url,
    ],
    "cannot download the published Mac archive",
  )
  |> ignore
  let sum = output(
    self.dir,
    "shasum",
    ["-a", "256", archive],
    "cannot calculate SHA-256",
  )
  guard sum.has_prefix(digest + " ") else {
    raise Problem("published archive SHA-256 differs from the formula")
  }
  // Extract just the command as bytes. No paths, links or other entries
  // from the downloaded tarball are written to the filesystem.
  let unpacked = invoke(self.dir, "tar", ["-xOzf", archive, "--", e.repo])
  guard unpacked.exit_code == 0 else {
    raise Problem("the archive does not contain \{e.repo}")
  }
  let binary = "\{work}/signed-\{artifact.archs}"
  @fs.write_binary(binary, unpacked.stdout_binary(), permission=0o700)
  architecture(self.dir, binary, artifact.archs)
  let details = invoke(
    self.dir,
    "codesign",
    ["-dv", "--verbose=4", binary],
    stderr=Collect,
  )
  guard details.exit_code == 0 &&
    @release.signed(details.stderr_text()) &&
    invoke(self.dir, "codesign", ["--verify", "--strict", binary]).exit_code ==
    0 else {
    raise Problem(
      "published command has no valid Developer ID signature and team",
    )
  }
}

///|
async fn Job::installed(self : Job) -> Array[String] {
  let e = self.entry
  let ran = invoke(self.dir, "brew", ["list", "--versions", e.formula()])
  let line = ran.stdout_text().trim()
  if line == "" && (ran.exit_code == 0 || ran.exit_code == 1) {
    return []
  }
  guard ran.exit_code == 0 &&
    line.split(" ").to_array() is [name, .. versions] &&
    (name == e.repo || name == e.formula()) else {
    raise Problem("cannot read installed versions from brew")
  }
  versions.map(s => s.to_owned())
}

///|
/// The version Homebrew would install, empty for a formula it cannot find.
async fn Job::offered(self : Job) -> String {
  let ran = invoke(self.dir, "brew", ["info", "--json=v2", self.entry.formula()])
  match (@json.parse(ran.stdout_text()) catch { _ => Json::null() }) {
    { "formulae": [{ "versions": { "stable": String(version), .. }, .. }], .. } =>
      version
    _ => ""
  }
}

///|
/// GitHub can show a formula that `brew update` does not bring yet. An
/// upgrade would then succeed without installing anything.
async fn Job::refresh_tap(self : Job) -> Unit {
  let start = seconds()
  while true {
    self.step("brew update")
    let ran = invoke(self.dir, "brew", ["update"], stdout=Discard)
    guard ran.exit_code == 0 else { raise Problem("brew update failed") }
    if self.offered() == self.entry.target {
      return
    }
    let left = interval(
      "RELEASE_BREW_LIMIT",
      @policy.BREW_SECONDS,
      elapsed=seconds() - start,
    )
    guard left > 0 else {
      raise Problem(
        "\{self.entry.repo} is published, but Homebrew does not offer \{self.entry.target} yet. Install it later with sendoff run \{self.batch.id}",
      )
    }
    self.pause("Homebrew does not offer the new formula yet", left, 15)
  }
}

///|
async fn Job::install(self : Job) -> Unit {
  let e = self.entry
  let prefix = self.brew_install()
  self.step("checking --version")
  guard prefix.has_prefix("/") else { raise Problem("invalid Homebrew prefix") }
  check_version(self.dir, "\{prefix}/bin/\{e.repo}", e.repo, e.target)
  check_version(self.dir, e.repo, e.repo, e.target)
}

///|
/// Hold one lock from the installed-version read through the prefix lookup.
/// Wait asynchronously so sibling jobs never occupy all filesystem workers
/// blocking on the job that still needs one to finish.
async fn Job::brew_install(self : Job) -> String {
  let lock = open_lock("\{lock_dir()}/brew")
  defer lock.close()
  if !lock.try_lock(Exclusive) {
    self.step("waiting for Homebrew")
    while !lock.try_lock(Exclusive) {
      @async.sleep(100)
    }
  }
  let e = self.entry
  let versions = self.installed()
  if !versions.contains(e.target) {
    // Homebrew refreshes a tap by itself only now and then. Until then it
    // knows neither a new version nor a new tool.
    let action = if versions.is_empty() { "install" } else { "upgrade" }
    self.refresh_tap()
    self.step("brew " + action)
    let ran = invoke(self.dir, "brew", [action, e.formula()], stdout=Discard)
    guard ran.exit_code == 0 else { raise Problem("brew \{action} failed") }
  }
  output(
    self.dir,
    "brew",
    ["--prefix", e.formula()],
    "cannot find the Homebrew prefix",
  )
}

///|
async fn Job::complete(self : Job) -> Unit {
  let installed : @release.Progress = {
    ..self.progress(),
    state: "done",
    step: "installed",
    reason: "",
    runner: false,
  }
  if !self.entry.current() && self.entry.config.after is Some(name) {
    // Save the obligation before calling the script, including on a restart.
    let owed = { ..installed, step: "after \{name}", }
    self.record(owed)
    self.say(owed.step)
    let limit = interval("RELEASE_AFTER_LIMIT", @policy.AFTER_SECONDS)
    let reason = try {
      let ran = @async.with_timeout_opt(limit * 1000, async fn() {
        self.require_script(self.validate(require_tag=true))
        self.run_script(name, [])
      })
      match ran {
        Some(0) => ""
        Some(code) => "\{script} \{name} exited \{code}"
        None => "\{script} \{name} timed out after \{limit}s"
      }
    } catch {
      Problem(why) | Moved(why) => why
      _ => "could not check the checkout or run \{script} \{name}"
    }
    if reason != "" {
      self.say(reason)
      self.record({ ..owed, reason, })
      return
    }
  }
  self.record(installed)
}
