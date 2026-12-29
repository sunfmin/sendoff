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
/// A finished tool that an unfinished one needs is thereby in shared use.
fn reservations(unfinished : Array[@release.Entry]) -> Map[String, String?] {
  let names = Map([])
  for entry in unfinished {
    for need in entry.config.needs {
      names[need.to_lower()] = None
    }
  }
  for entry in unfinished {
    names[entry.repo.to_lower()] = Some(entry.repo)
  }
  names
}

///|
async fn open_lock(path : String) -> @fs.File {
  @fs.open(path, mode=ReadWrite, create_mode=OpenOrCreate)
}

///|
/// The names a run holds. The file is locked until the run ends.
priv struct Reservation {
  file : @fs.File
  size : Int32
  unfinished : Array[@release.Entry]
}

///|
/// Give up what only this finished tool still held. The names only shrink,
/// and spaces cover the rest of the old text. A failure leaves them held
/// until the run ends.
async fn Reservation::finish(self : Reservation, repo : String) -> Unit {
  self.unfinished.retain(entry => entry.repo != repo)
  let admission = open_lock("\{lock_dir()}/start")
  defer admission.close()
  while !admission.try_lock(Exclusive) {
    @async.sleep(20)
  }
  let text = ToJson::to_json(reservations(self.unfinished)).stringify()
  self.file.at(0).write(@utf8.encode(text.pad_end(self.size, ' ')))
}

///|
/// Compare and reserve the entire set under one short lock. The kernel lock
/// on each plan's file is the sole evidence that its names are still held.
/// Only the next admission removes unlocked files, even after a SIGKILL.
async fn reserve(
  batch : @release.Batch,
) -> Result[Reservation, @release.Answer] {
  let dir = lock_dir()
  @fs.mkdir(dir, permission=0o700, recursive=true, allow_existing=true)
  let admission = open_lock("\{dir}/start")
  defer admission.close()
  admission.lock(Exclusive)
  let unfinished = []
  for i, entry in batch.plan.repositories {
    if !batch.progress[i].finished() {
      unfinished.push(entry)
    }
  }
  let wanted = reservations(unfinished)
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
  // A run of this plan whose last tool is just finished holds no name.
  guard @fs.exists("\{dir}/\{batch.id}.active") == false else {
    return Err(@release.refuse(Busy, "plan \{batch.id} is still running"))
  }
  guard @release.name_ok(batch.id) else { raise Problem("invalid plan id") }
  let file = @fs.open(
    "\{dir}/\{batch.id}.active",
    mode=ReadWrite,
    create_mode=CreateNew,
    permission=0o600,
  )
  errdefer file.close()
  let text = ToJson::to_json(wanted).stringify()
  file.text.write(text)
  file.lock(Exclusive)
  Ok({ file, size: text.length(), unfinished, })
}
