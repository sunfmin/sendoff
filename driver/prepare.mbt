///|
/// Build the new tree in an alternate index. No file in the checkout
/// changes until the exact commit is recorded in SQLite. A fast-forward
/// that has already happened is recognised by its id on restart.
async fn Job::version_commit(self : Job, work : String) -> String {
  let e = self.entry
  let file = e.config.version_file
  if file == "" {
    return e.head
  }
  let text = manifest(self.dir, file)
  guard @release.stamp(file, text, e.target) is Some((old, updated)) else {
    raise Problem("cannot update \{file}")
  }
  if old == e.target {
    return e.head
  }
  let files = [(file, updated)]
  if file == "Cargo.toml" && regular(self.dir + "/Cargo.lock") {
    let lock = manifest(self.dir, "Cargo.lock")
    files.push(("Cargo.lock", @release.lock_versions(lock, old, e.target)))
  }
  let stage = async fn(args : Array[String]) {
    let ran = invoke(self.dir, "git", args, env={
      "GIT_INDEX_FILE": "\{work}/index",
    })
    guard ran.exit_code == 0 else {
      raise Problem("cannot stage the version commit")
    }
    ran.stdout_text().trim().to_owned()
  }
  stage(["read-tree", e.head]) |> ignore
  for pair in files {
    let (name, body) = pair
    let mode = git(self.dir, ["ls-tree", e.head, "--", name])
    guard mode.has_prefix("100644 blob ") else {
      raise Problem("expected tracked regular \{name}")
    }
    let tmp = "\{work}/\{name}"
    @fs.write_text(tmp, body)
    let oid = stage(["hash-object", "-w", "--", tmp])
    stage(["update-index", "--cacheinfo", "100644,\{oid},\{name}"]) |> ignore
  }
  let tree = stage(["write-tree"])
  git(self.dir, [
    "commit-tree",
    tree,
    "-p",
    e.head,
    "-m",
    "Release \{e.repo} \{e.target}",
  ])
}

///|
async fn Job::perform(self : Job) -> Unit {
  let e = self.entry
  if self.progress().step == "retiring" {
    self.retire()
    return
  }
  if self.progress().attempts == 0 && host_tools() is [first, ..] {
    raise Problem("\{first.finding}, \{first.fix}")
  }
  let tree = self.validate()
  if self.progress().commit == "" {
    self.step("version")
    let commit = @scratch.with_dir("version", async fn(dir) {
      self.version_commit(dir)
    })
    self.record({ ..self.progress(), commit, })
  }
  let commit = self.progress().commit
  if tree.head != commit && tree.origin.tag(e.target) is None {
    self.validate() |> ignore
    git(self.dir, ["merge", "--ff-only", "--no-edit", "--no-autostash", commit])
    |> ignore
  }
  self.validate() |> ignore
  if self.progress().passed != commit {
    self.step("gate")
    let gate = invoke(
      self.dir,
      "greenlight",
      ["run", "--dir", self.dir, "./gate.sh"],
      stdout=Discard,
    )
    guard gate.exit_code == 0 else {
      raise Problem("gate failed on \{commit}, nothing pushed")
    }
    self.validate() |> ignore
    self.record({ ..self.progress(), passed: commit, })
  }
  @scratch.with_dir("build", async fn(work) {
    let p = self.progress()
    if p.tag_object == "" || (p.attempts == 0 && e.config.publish == "self") {
      if e.config.publish == "self" {
        self.require_publisher()
      }
      self.step("build")
      build(self.dir, e.repo, e.config, e.target, "\{work}/out")
    }
    self.claim(work)
    self.publish(work)
    self.verify(work)
    self.install()
    self.complete()
  })
}
