///|
/// No local ref. A random annotation makes concurrent pushes of the same
/// commit different objects. Record that object *before* the push, so even
/// a lost reply can be resolved by comparing the unpeeled id on origin.
async fn Job::make_tag(self : Job, work : String) -> String {
  let p = self.progress()
  guard p.commit != "" && p.passed == p.commit else {
    raise Problem("missing gate pass for this commit")
  }
  guard @env.rand(16) is Some(bytes) else {
    raise Problem("could not identify this invocation")
  }
  let text = "object \{p.commit}\ntype commit\ntag \{self.entry.tag()}\ntagger sendoff <release@localhost.invalid> \{seconds()} +0000\n\nsendoff \{@hex.encode(bytes)}\n"
  let path = "\{work}/annotation"
  @fs.write_text(path, text)
  let made = invoke(self.dir, "git", ["mktag"], stdin=FromFile(path))
  let oid = made.stdout_text().trim().to_owned()
  guard made.exit_code == 0 && @release.hex_id(oid) else {
    raise Problem("could not prepare the release tag")
  }
  oid
}

///|
async fn Job::claim(self : Job, work : String) -> Unit {
  let e = self.entry
  let p = self.progress()
  let tree = self.validate()
  if tree.origin.tag(e.target) is Some(_) {
    return
  }
  guard p.attempts == 0 && tree.head == p.passed && tree.head == p.commit else {
    raise Problem("cannot push without the gate pass on this commit")
  }
  let seen = self.publication(before_tag=true)
  let facts = seen.evidence(e, ours=false)
  guard facts.tap_clear() && !facts.source else {
    raise Problem(
      "this version is public or a workflow may still publish it, use the next version",
    )
  }
  let oid = if p.tag_object == "" { self.make_tag(work) } else { p.tag_object }
  self.say("pushing \{e.tag()} on \{p.commit}")
  self.validate() |> ignore
  // A sibling can invalidate the plan while this checkout is building.
  for other in self.batch.progress {
    if other.state == "void" {
      raise Moved(other.reason)
    }
  }
  self.record({
    ..p,
    step: "tag",
    tag_object: oid,
    before: seen.tap.newest,
    source_before: seen.source.newest,
  })
  let refs = []
  if e.head != p.commit {
    refs.push("\{p.commit}:refs/heads/\{e.branch}")
  }
  refs.push("\{oid}:refs/tags/\{e.tag()}")
  let pushed = invoke(
    self.dir,
    "git",
    [
      "push", "--atomic", "--porcelain", "--no-signed", "--no-follow-tags", "origin",
      ..refs,
    ],
    env={ "GIT_TERMINAL_PROMPT": "0" },
  )
  let remote = origin(self.dir)
  guard remote.tag(e.target) is Some(tag) else {
    let why = if pushed.exit_code == 0 {
      "tag missing after push"
    } else {
      "origin rejected the push"
    }
    raise Problem(why)
  }
  guard tag.object == oid && tag.commit == p.commit else {
    raise Moved(
      "\{e.repo}: another push won at \{tag.commit}, leaving its tag alone",
    )
  }
}
