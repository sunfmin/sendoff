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
/// Only the exact staged parent with no other changes can be the
/// intermediate state of a rollback interrupted after read-tree.
async fn Job::at_parent_tree(self : Job) -> Bool {
  let dir = self.dir
  git(dir, ["diff", "--cached", "--name-only", self.entry.head, "--"]) == "" &&
  git(dir, ["diff", "--name-only", "--"]) == "" &&
  git(dir, ["ls-files", "--others", "--exclude-standard"]) == ""
}

///|
/// Keep the commit object for a retry. Move only the reviewed branch,
/// and only if it still points to this attempt's unpushed commit.
async fn Job::undo_stamp(self : Job) -> Unit {
  let e = self.entry
  let p = self.progress()
  let tree = self.validate()
  if tree.head == p.commit {
    let refs = git(self.dir, ["ls-remote", "origin"])
    guard !refs.split("\n").any(line => line.has_prefix(p.commit + "\t")) else {
      raise Problem("version commit is on origin")
    }
    guard git(self.dir, ["branch", "--show-current"]) == e.branch &&
      git(self.dir, ["rev-parse", "HEAD"]) == p.commit &&
      (tree.dirty || git(self.dir, ["status", "--porcelain"]) == "") else {
      raise Problem("checkout changed before undoing the version")
    }
    self.record({ ..p, step: "rollback", })
    if !tree.dirty {
      git(self.dir, ["read-tree", "-u", "-m", p.commit, e.head]) |> ignore
    }
    guard self.at_parent_tree() else { raise Problem("version files changed") }
    git(self.dir, [
      "update-ref",
      "-m",
      "undo failed release stamp",
      "refs/heads/\{e.branch}",
      e.head,
      p.commit,
    ])
    |> ignore
  }
  self.record({ ..p, step: "version", })
}

///|
/// Recording the tag object is the last step before invoking git push.
/// From then on even a failed reply may have left a commit on origin.
async fn Job::recover_stamp(self : Job, why : String) -> String {
  let e = self.entry
  let p = self.progress()
  if p.commit == "" || p.commit == e.head || p.attempts != 0 {
    return why
  }
  if p.tag_object == "" && p.step != "rollback" {
    try {
      self.undo_stamp()
      return why
    } catch {
      @db.Failed(reason) => raise @db.Failed(reason)
      _ => ()
    }
  }
  "\{why}. Check git status and git log for version commit \{p.commit}, save any changes and reconcile \{e.branch} with origin before planning again"
}

///|
async fn Job::perform(self : Job) -> Unit {
  let e = self.entry
  if self.progress().state == "done" {
    self.complete()
    return
  }
  if self.progress().step == "retiring" {
    self.retire()
    return
  }
  let tagged = if e.current() || self.progress().passed != "" {
    self.prepare()
  } else {
    // Greenlight queues gates. Include the checkout check after each one
    // before stamping the next tool. Builds and publication can overlap.
    self.gates.acquire()
    defer self.gates.release()
    if invalidation(self.batch) is Some(_) {
      return
    }
    self.prepare() catch {
      Moved(why) => {
        self.invalidate(why)
        return
      }
      error => raise error
    }
  }
  if e.current() {
    guard release_body(self.dir, e, source=false) is Some(_) ||
      (
        e.config.publish == "self" &&
        release_body(self.dir, e, source=true) is Some(_)
      ) else {
      raise Problem("the prerequisite release is no longer public")
    }
    @scratch.with_dir("verify", async fn(work) { self.verify(work) })
    self.install()
    self.complete()
    return
  }
  self.release(tagged)
}

///|
async fn Job::prepare(self : Job) -> Bool {
  let e = self.entry
  if self.progress().step == "rollback" {
    self.undo_stamp()
  }
  if self.progress().attempts == 0 && host_tools() is [first, ..] {
    raise Problem("\{first.finding}, \{first.fix}")
  }
  let tree = self.validate()
  let tagged = tree.origin.tag(e.target) is Some(_)
  if e.current() {
    return tagged
  }
  if !tagged && invalidation(self.batch) is Some(why) {
    raise Moved(why)
  }
  if !tagged && tree.head != self.progress().commit {
    check_public_version(self.dir, e) |> ignore
  }
  if self.progress().commit == "" {
    self.step("version")
    let commit = @scratch.with_dir("version", async fn(dir) {
      self.version_commit(dir)
    })
    self.record({ ..self.progress(), commit, })
  }
  let commit = self.progress().commit
  if !tagged && tree.head != commit {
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
    guard gate.exit_code == 0 else { raise Problem("gate failed on \{commit}") }
    self.validate() |> ignore
    self.record({ ..self.progress(), passed: commit, })
  }
  tagged
}

///|
async fn Job::release(self : Job, tagged : Bool) -> Unit {
  let e = self.entry
  @scratch.with_dir("build", async fn(work) {
    let p = self.progress()
    let rebuild = p.attempts == 0 &&
      e.config.publish == "self" &&
      (!tagged || !@release.formula_matches(tap_formula(self.dir, e), e.target))
    if p.tag_object == "" || rebuild {
      self.require_new_version(tagged~)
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
