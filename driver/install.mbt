///|
async fn Job::verify(self : Job, work : String) -> Unit {
  self.step("verify")
  let e = self.entry
  let archives = match @release.archives(self.formula(), e) {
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
async fn Job::local_version(self : Job) -> Unit {
  let e = self.entry
  let prefix = output(
    self.dir,
    "brew",
    ["--prefix", e.formula()],
    "cannot find the Homebrew prefix",
  )
  guard prefix.has_prefix("/") else { raise Problem("invalid Homebrew prefix") }
  check_version(self.dir, "\{prefix}/bin/\{e.repo}", e.repo, e.target)
  check_version(self.dir, e.repo, e.repo, e.target)
}

///|
async fn Job::install(self : Job) -> Unit {
  let e = self.entry
  let versions = self.installed()
  if !versions.contains(e.target) {
    let action = if versions.is_empty() { "install" } else { "upgrade" }
    self.step("brew " + action)
    let ran = invoke(self.dir, "brew", [action, e.formula()], stdout=Discard)
    guard ran.exit_code == 0 else { raise Problem("brew \{action} failed") }
  }
  self.step("checking --version")
  self.local_version()
}

///|
fn Job::complete(self : Job) -> Unit raise {
  self.record({
    ..self.progress(),
    state: "done",
    step: "installed",
    reason: "",
    runner: false,
  })
}

///|
/// Confirmation rechecked the exact tag and branch. Before relying on a
/// successful row again, read the tap and this machine too. Reinstall a
/// missing command without revisiting publication or editing public notes.
async fn Job::refresh(self : Job) -> Unit {
  let e = self.entry
  self.say("checking the published version and local installation")
  let seen = self.publication()
  if @release.archives(seen.formula, e) is Err(why) {
    raise Problem(why)
  }
  if self.installed().contains(e.target) {
    self.local_version()
  } else {
    @scratch.with_dir("install", async fn(work) {
      self.verify(work)
      self.install()
    })
  }
  self.complete()
}
