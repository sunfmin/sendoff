// Generated from the manual by `SENDOFF_WRITE_REQUEST=1 moon test --target native cmd/main/manual_wbtest.mbt`: never edit it by hand.

///|
/// A command, as data: what the binary parsed, one variant per command of
/// the manual, each field declared by an argument of the command.
#derive(Eq, Debug)
pub(all) enum Request {
  /// `plan`, as `--help` says.
  Plan(repo~ : String, also~ : Array[String], root~ : String?, dry_run~ : Bool)
  /// `run`, as `--help` says.
  Run(id~ : String, dry_run~ : Bool)
  /// `status`, as `--help` says.
  Status(id~ : String?)
  /// `nightly`, as `--help` says.
  Nightly(NightlyVerb)
  /// `check`, as `--help` says.
  Check(dir~ : String?, tag~ : String?)
  /// `doctor`, as `--help` says.
  Doctor
  /// `changes`, as `--help` says.
  Changes(since~ : String?)
  /// `db`, as `--help` says.
  Db(DbVerb)
}

///|
/// The verbs of `nightly`.
#derive(Eq, Debug)
pub(all) enum NightlyVerb {
  /// `nightly run`: Release what is new now, as the agent does.
  Run(root~ : String?, dry_run~ : Bool)
  /// `nightly on`: Start it every night.
  On(at~ : String, root~ : String?, dry_run~ : Bool)
  /// `nightly off`: Stop starting it.
  Off(dry_run~ : Bool)
  /// `nightly status`: Say whether it is on and how the last night went.
  Status
}

///|
/// The verbs of `db`.
#derive(Eq, Debug)
pub(all) enum DbVerb {
  /// `db export`: Every table as JSON.
  Export
}

///|
/// The request as JSON: its command under `command`, its verb under `verb`,
/// its fields beside them, an optional field `null` when `None`.
pub impl ToJson for Request with fn to_json(self) {
  match self {
    Plan(repo~, also~, root~, dry_run~) =>
      @help.tagged("plan", [("repo", ToJson::to_json(repo)), ("also", ToJson::to_json(also)), ("root", @help.nullable(root)), ("dry_run", ToJson::to_json(dry_run))])
    Run(id~, dry_run~) =>
      @help.tagged("run", [("id", ToJson::to_json(id)), ("dry_run", ToJson::to_json(dry_run))])
    Status(id~) => @help.tagged("status", [("id", @help.nullable(id))])
    Nightly(Run(root~, dry_run~)) =>
      @help.tagged("nightly", [("root", @help.nullable(root)), ("dry_run", ToJson::to_json(dry_run))], verb="run")
    Nightly(On(at~, root~, dry_run~)) =>
      @help.tagged("nightly", [("at", ToJson::to_json(at)), ("root", @help.nullable(root)), ("dry_run", ToJson::to_json(dry_run))], verb="on")
    Nightly(Off(dry_run~)) =>
      @help.tagged("nightly", [("dry_run", ToJson::to_json(dry_run))], verb="off")
    Nightly(Status) => @help.tagged("nightly", [], verb="status")
    Check(dir~, tag~) =>
      @help.tagged("check", [("dir", @help.nullable(dir)), ("tag", @help.nullable(tag))])
    Doctor => @help.tagged("doctor", [])
    Changes(since~) =>
      @help.tagged("changes", [("since", @help.nullable(since))])
    Db(Export) => @help.tagged("db", [], verb="export")
  }
}

///|
/// The request `json` holds, every key known: what [ToJson] writes, an
/// optional field or a flag also left out.
pub impl @json.FromJson for Request with fn from_json(json, path) {
  let fields = @help.Fields::new(json, path)
  let request : Request = match (fields.command(), fields.verb()) {
    ("plan", None) =>
      Plan(repo=fields.need("repo"), also=fields.need("also"), root=fields.optional("root"), dry_run=fields.or("dry_run", false))
    ("run", None) =>
      Run(id=fields.need("id"), dry_run=fields.or("dry_run", false))
    ("status", None) => Status(id=fields.optional("id"))
    ("nightly", Some("run")) =>
      Nightly(Run(root=fields.optional("root"), dry_run=fields.or("dry_run", false)))
    ("nightly", Some("on")) =>
      Nightly(On(at=fields.or("at", "02:00"), root=fields.optional("root"), dry_run=fields.or("dry_run", false)))
    ("nightly", Some("off")) =>
      Nightly(Off(dry_run=fields.or("dry_run", false)))
    ("nightly", Some("status")) => Nightly(Status)
    ("check", None) =>
      Check(dir=fields.optional("dir"), tag=fields.optional("tag"))
    ("doctor", None) => Doctor
    ("changes", None) => Changes(since=fields.optional("since"))
    ("db", Some("export")) => Db(Export)
    (command, verb) => raise fields.unknown(command, verb)
  }
  fields.end()
  request
}
