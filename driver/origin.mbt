///|
async fn git(dir : String, args : Array[String]) -> String {
  let ran = invoke(dir, "git", args, env={
    "GIT_OPTIONAL_LOCKS": "0",
    "GIT_TERMINAL_PROMPT": "0",
    "GIT_NO_LAZY_FETCH": "1",
  })
  guard ran.exit_code == 0 else {
    raise Problem("git \{args[0]} failed, check the checkout and origin")
  }
  ran.stdout_text().trim_end(chars="\n").to_owned()
}

///|
async fn origin(dir : String) -> @release.Origin {
  let refs = git(dir, [
    "ls-remote", "--symref", "origin", "HEAD", "refs/tags/v*",
  ])
  guard @release.origin(refs) is Some(remote) else {
    raise Problem("origin has no readable default branch")
  }
  remote
}

///|
priv struct Checkout {
  dir : String
  head : String
  branch : String
  dirty : Bool
  owner : String
  private_repo : Bool
  origin : @release.Origin
}

///|
/// Only tracked, visible files can opt a checkout in. ls-files -v marks
/// files hidden by assume-unchanged or skip-worktree with a different flag.
async fn tracked_contract(dir : String) -> @release.Config {
  let config = configuration(dir)
  let names = ["sendoff.toml", "gate.sh", script]
  if config.version_file != "" {
    names.push(config.version_file)
  }
  let listed = invoke(
    dir,
    "git",
    ["ls-files", "-v", "--error-unmatch", "--", ..names],
  )
  let files = listed.stdout_text().split("\n").to_array()
  guard listed.exit_code == 0 && names.all(name => files.contains("H " + name)) else {
    raise Problem(
      "sendoff.toml, gate, build and version files must be tracked and visible to git",
    )
  }
  config
}

///|
/// Ask for config key names alone. Multiple URLs, mirrors and push URLs
/// could send a ref to a different destination than the one we checked.
async fn checkout(root : String, repo : String) -> Checkout {
  let dir = "\{root}/\{repo}"
  guard @fs.kind(dir, follow_symlink=false) == Directory &&
    git(dir, ["rev-parse", "--show-toplevel"]) == dir else {
    raise Problem("expected a checkout directly under the root")
  }
  let destinations = invoke(dir, "git", [
    "config", "--name-only", "--get-regexp", "^remote\\.origin\\.(url|pushurl|mirror)$",
  ])
  guard destinations.exit_code == 0 &&
    destinations.stdout_text().trim() == "remote.origin.url" else {
    raise Problem("origin must have one destination for reading and pushing")
  }
  let head = git(dir, ["rev-parse", "--verify", "HEAD"])
  let branch = git(dir, ["branch", "--show-current"])
  let dirty = git(dir, ["status", "--porcelain", "--untracked-files=normal"]) !=
    ""
  let remote = origin(dir)
  let about = output(
    dir,
    "gh",
    ["repo", "view", "--json", "nameWithOwner,isPrivate,defaultBranchRef"],
    "cannot read origin repository and visibility with gh",
  )
  guard @json.parse(about)
    is {
      "nameWithOwner": String(slug),
      "isPrivate": privacy,
      "defaultBranchRef": { "name": String(default_branch), .. },
      ..
    } &&
    privacy is (True | False) &&
    slug.split_once("/") is Some((owner, name)) &&
    name == repo &&
    @release.name_ok(owner.to_owned()) &&
    default_branch == remote.branch else {
    raise Moved(
      "\{repo}: gh repository or default branch disagrees with origin",
    )
  }
  // gh may have resolved an upstream fork with the same short name.
  // Match the owner/name inside Git and discard the response. A remote
  // URL, including any credentials in it, never enters the plan or logs.
  let expected = slug.replace_all(old=".", new="\\.")
  let matches = invoke(
    dir,
    "git",
    [
      "config",
      "--name-only",
      "--get-regexp",
      "^remote\\.origin\\.url$",
      "(^|[/:])\{expected}(\\.git)?/?$|^(/|file:///|\\.\\.?/)",
    ],
    stdout=Discard,
  )
  guard matches.exit_code == 0 else {
    raise Moved("\{repo}: gh resolved a different repository than origin")
  }
  {
    dir,
    head,
    branch,
    dirty,
    origin: remote,
    owner: owner.to_owned(),
    private_repo: privacy is True,
  }
}

///|
async fn inspect_entry(
  root : String,
  repo : String,
  requested : String?,
) -> @release.Entry {
  let tree = checkout(root, repo)
  let config = tracked_contract(tree.dir)
  guard tree.branch == tree.origin.branch else {
    raise Problem(
      "checkout must be on origin's default branch \{tree.origin.branch}",
    )
  }
  guard !tree.dirty else {
    raise Problem("dirty checkout, commit or move the changes")
  }
  guard tree.head == tree.origin.head else {
    raise Problem(
      "HEAD \{tree.head} is not origin/\{tree.branch} at \{tree.origin.head}",
    )
  }
  if tree.private_repo && config.publish != "self" {
    raise Problem("a private source needs its own publisher")
  }
  let latest = tree.origin.latest()
  let base : @release.Entry = {
    repo,
    owner: tree.owner,
    private_repo: tree.private_repo,
    branch: tree.branch,
    head: tree.head,
    previous: latest.version,
    base: latest.commit,
    target: latest.version,
    commits: [],
    config,
    reason: "",
  }
  let formula = check_public_version(tree.dir, base)
  let current = tree.head == latest.commit &&
    (requested is None || requested == Some(latest.version))
  let target = if current {
    latest.version
  } else {
    match tree.origin.target(requested) {
      Ok(version) => version
      Err(why) => raise Problem(why)
    }
  }
  if config.version_file != "" {
    let file = config.version_file
    guard @release.stamp(file, manifest(tree.dir, file), target) is Some(_) else {
      raise Problem("expected one X.Y.Z version in \{file}")
    }
  }
  let range = if latest.commit == "" {
    tree.head
  } else {
    let ancestor = invoke(tree.dir, "git", [
      "merge-base",
      "--is-ancestor",
      latest.commit,
      tree.head,
    ])
    guard ancestor.exit_code == 0 else {
      raise Problem(
        "origin's v\{latest.version} at \{latest.commit} is missing from checkout history",
      )
    }
    "\{latest.commit}..\{tree.head}"
  }
  let format = if tree.private_repo { "%H" } else { "%H%x09%s" }
  let raw = git(tree.dir, [
    "log",
    "--reverse",
    "--no-show-signature",
    "--format=\{format}",
    range,
    "--",
  ])
  let commits : Array[@release.Commit] = []
  for line in raw.split("\n") {
    if line == "" {
      continue
    }
    let (id, title) = line.split_once("\t").unwrap_or((line, ""))
    guard @release.hex_id(id.to_owned()) else {
      raise Problem("cannot read commit ids")
    }
    commits.push({ id: id.to_owned(), title: title.to_owned(), })
  }
  let entry : @release.Entry = {
    ..base,
    target,
    commits: FixedArray::from_array(commits),
    reason: if commits.is_empty() {
      "nothing new since v\{latest.version}"
    } else {
      ""
    },
  }
  if current {
    if @release.formula_matches(formula, latest.version) &&
      (
        config.publish == "self" ||
        release_body(tree.dir, base, source=false) is Some(_)
      ) {
      return { ..entry, reason: "\{entry.reason}, already published", }
    }
    return {
      ..entry,
      target: "",
      reason: "\{entry.reason}, whose formula or release is not in the tap",
    }
  }
  entry
}

///|
async fn open_root(root : String?) -> String {
  let parent = root.unwrap_or_else(() => {
    @env.get_env_var("HOME").unwrap_or(".") + "/Developments"
  })
  @fs.realpath(parent) catch {
    _ => raise Problem("cannot open the repository root")
  }
}

///|
/// Read every named repository. What stops one is its reason, never an
/// error, so the others are still read.
async fn inspect(root : String, names : Array[String]) -> Array[@release.Entry] {
  let entries = []
  let seen = []
  for spec in names {
    let (name, version) = match spec.split_once("@") {
      Some((name, version)) => (name.to_owned(), Some(version.to_owned()))
      None => (spec, None)
    }
    guard @release.name_ok(name) && !seen.contains(name) else {
      raise Problem("use distinct repository names without paths")
    }
    seen.push(name)
    let entry = inspect_entry(root, name, version) catch {
      Problem(why) | Moved(why) | Limited(why) => @release.refused(name, why)
      _ =>
        @release.refused(
          name, "cannot read the checkout, origin or its release contract",
        )
    }
    entries.push(entry)
  }
  entries
}

///|
async fn plan(root : String?, names : Array[String]) -> @release.Plan {
  let root = open_root(root)
  let entries = inspect(root, names)
  for i, entry in entries {
    if entry.current() &&
      !entries.any(other => {
        other.repo != entry.repo && other.config.needs.contains(entry.repo)
      }) {
      entries[i] = { ..entry, target: "", }
    }
  }
  @release.order(root, entries)
}
