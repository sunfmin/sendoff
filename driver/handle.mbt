///|
fn database(given : String) -> String {
  let env : Map[String, String] = Map([])
  for key in ["XDG_DATA_HOME", "HOME"] {
    if @env.get_env_var(key) is Some(value) {
      env[key] = value
    }
  }
  @db.path(given, name=@core.binary, env~)
}

///|
async fn doctor(db : String) -> @core.Answer {
  let opened = @service.handle(Doctor, db~)
  guard opened is Doctor(_) else { return opened }
  Doctor(findings=host_tools(@env.get_env_var("PATH").unwrap_or("")))
}

///|
async fn found(name : String, path : String) -> String? {
  for dir in path.split(":") {
    let file = "\{dir}/\{name}"
    if dir != "" && (@fs.can_execute(file) catch { _ => false }) {
      return Some(file)
    }
  }
  None
}

///|
async fn host_tools(path : String) -> FixedArray[@core.Finding] {
  let findings = []
  for
    name in [
      "git", "gh", "brew", "greenlight", "lipo", "codesign", "curl", "tar", "shasum",
    ] {
    if found(name, path) is None {
      findings.push(@core.Finding::{
        finding: "\{name} is missing",
        fix: "install \{name} and put it on PATH",
      })
    }
  }
  FixedArray::from_array(findings)
}

///|
/// Every command enters here. Check needs no store, including on a host
/// whose home is read-only.
pub async fn handle(
  request : @release.Request,
  db~ : String,
) -> @release.Answer {
  let db = database(db)
  try {
    let answer = match request {
      Doctor => doctor(db)
      Db(Export) => @service.handle(Db(Export), db~)
      Changes(since~) => @service.handle(Changes(since~), db~)
      Plan(repo~, also~, root~, dry_run~) => {
        let draft = plan(root, [repo, ..also])
        let store = @db.open(db, migrations=@core.migrations)
        defer store.close()
        return save(store, draft, dry_run)
      }
      Status(id~) => return saved_batch(db, id, false, true)
      Run(id~, dry_run~) => return saved_batch(db, Some(id), true, dry_run)
      Check(dir~, tag~) => return check(dir.unwrap_or("."), tag)
      Nightly(Run(root~, dry_run~)) => return nightly(db, root, dry_run)
      Nightly(On(at~, root~, dry_run~)) => {
        guard @policy.time(at) is Some(at) else {
          return @release.answer(
            ToJson::to_json(
              @core.Answer::usage(
                "--at takes a time HH:MM on a 24-hour clock",
                command="nightly",
              ),
            ),
          )
        }
        return nightly_on(db, at, root, dry_run)
      }
      Nightly(Off(dry_run~)) => return nightly_off(dry_run)
      Nightly(Status) => return nightly_status(db)
    }
    @release.answer(ToJson::to_json(answer))
  } catch {
    @db.Newer(..) =>
      @release.answer(
        ToJson::to_json(
          @core.Answer::refuse(
            StoreNewer,
            "a newer version created this store",
            "upgrade sendoff",
          ),
        ),
      )
    @db.Failed(_) =>
      @release.answer(
        ToJson::to_json(
          @core.Answer::refuse(
            BadStore,
            "cannot use the local store",
            "check --db and its permissions",
          ),
        ),
      )
    Problem(why) => @release.refuse(Contract, why)
    _ => @release.refuse(Unavailable, "could not inspect this host")
  }
}
