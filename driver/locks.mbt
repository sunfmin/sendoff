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
/// Match names even on case-insensitive checkouts. Keep the spelling of
/// the released tool for Busy. None means shared use by an external need.
fn reservations(plan : @release.Plan) -> Map[String, String?] {
  let names = Map([])
  for entry in plan.repositories {
    for need in entry.config.needs {
      names[need.to_lower()] = None
    }
  }
  for entry in plan.repositories {
    names[entry.repo.to_lower()] = Some(entry.repo)
  }
  names
}

///|
async fn open_lock(path : String) -> @fs.File {
  @fs.open(path, mode=ReadWrite, create_mode=OpenOrCreate)
}

///|
/// Compare and reserve the entire set under one short lock. The kernel lock
/// on each plan's file is the sole evidence that its names are still held.
/// Only the next admission removes unlocked files, even after a SIGKILL.
async fn reserve(batch : @release.Batch) -> Result[@fs.File, @release.Answer] {
  let dir = lock_dir()
  @fs.mkdir(dir, permission=0o700, recursive=true, allow_existing=true)
  let admission = open_lock("\{dir}/start")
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
    let held : Map[String, String?] = @json.from_json(
      @json.parse(file.text.read_all()),
    )
    for name, requested in wanted {
      guard held.get(name) is Some(active) else { continue }
      let repo = match (active, requested) {
        (None, None) => continue
        (Some(repo), _) | (_, Some(repo)) => repo
      }
      return Err(
        @release.refuse(
          Busy,
          "\{repo} is in use by plan \{holder}",
          fix="check sendoff status \{holder} in its store and retry when it finishes",
        ),
      )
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
