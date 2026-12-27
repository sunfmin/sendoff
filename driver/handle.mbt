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
  let findings = []
  let paths = @env.get_env_var("PATH").unwrap_or("").split(":").to_array()
  for
    name in [
      "git", "gh", "brew", "greenlight", "lipo", "codesign", "curl", "tar", "shasum",
    ] {
    let mut found = false
    for path in paths {
      if path != "" && (@fs.can_execute("\{path}/\{name}") catch { _ => false }) {
        found = true
        break
      }
    }
    if !found {
      findings.push(@core.Finding::{
        finding: "\{name} is missing",
        fix: "install \{name} and put it on PATH",
      })
    }
  }
  Doctor(findings=FixedArray::from_array(findings))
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
      Status(_) | Run(..) =>
        return @release.refuse(UnknownPlan, "no matching plan")
      Plan(..) => return @release.refuse(Contract, "no repository")
      Check(dir~, tag~) => return check(dir.unwrap_or("."), tag)
    }
    @release.answer(ToJson::to_json(answer))
  } catch {
    Problem(why) => @release.refuse(Contract, why)
    _ => @release.refuse(Unavailable, "could not inspect this host")
  }
}
