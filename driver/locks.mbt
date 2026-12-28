///|
/// Checkouts, commands on PATH and Homebrew are shared across --db paths.
/// A name is the unit of exclusion even for two checkouts of the same tool.
fn lock_dir() -> String raise {
  guard @env.get_env_var("HOME") is Some(home) && home != "" else {
    raise Problem("set HOME to share release locks on this machine")
  }
  "\{home}/.local/share/sendoff/locks"
}

///|
/// True means this plan can change the tool. Two gates can use the same
/// external prerequisite, but neither can race a change to its installation.
fn reservations(plan : @release.Plan) -> Map[String, Bool] {
  let names = Map([])
  for entry in plan.repositories {
    for need in entry.config.needs {
      names[need.to_lower()] = false
    }
  }
  for entry in plan.repositories {
    names[entry.repo.to_lower()] = true
  }
  names
}

///|
/// Compare and reserve the entire set under one short lock. The kernel lock
/// on each plan's file is the sole evidence that its names are still held.
/// Only the next admission removes unlocked files, even after a SIGKILL.
async fn reserve(batch : @release.Batch) -> Result[@fs.File, @release.Answer] {
  let dir = lock_dir()
  @fs.mkdir(dir, permission=0o700, recursive=true, allow_existing=true)
  let admission = @fs.open(
    "\{dir}/start",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
  )
  defer admission.close()
  admission.lock(Exclusive)
  let wanted = reservations(batch.plan)
  for name in @fs.readdir(dir) {
    guard name.strip_suffix(".active") is Some(holder) else { continue }
    let path = "\{dir}/\{name}"
    let file = @fs.open(path, mode=ReadWrite)
    defer file.close()
    if file.try_lock(Exclusive) {
      @fs.remove(path)
      continue
    }
    let held : Map[String, Bool] = @json.from_json(
      @json.parse(file.text.read_all()),
    )
    for repo, writes in wanted {
      if held.get(repo) is Some(changing) && (writes || changing) {
        return Err(
          @release.refuse(
            Busy,
            "\{repo} is in use by plan \{holder}",
            fix="check sendoff status \{holder} and retry when it finishes",
          ),
        )
      }
    }
  }
  guard @release.name_ok(batch.id) else { raise Problem("invalid plan id") }
  let file = @fs.open(
    "\{dir}/\{batch.id}.active",
    mode=ReadWrite,
    create_mode=CreateNew,
    permission=0o600,
  )
  errdefer file.close()
  file.text.write_json(ToJson::to_json(wanted))
  file.lock(Exclusive)
  Ok(file)
}
