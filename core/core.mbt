// tide-cli skeleton 60, 19dc616b8d5afa3f: tide-cli upgrade rewrites this file while the hash matches the rest of it; delete this line to keep your edits.

///|
/// The binary's name, as its messages write it.
pub let binary : String = "sendoff"

///|
/// What `doctor` found, and the line that fixes it.
#derive(Eq, Debug)
pub(all) struct Finding {
  finding : String
  fix : String
}

///|
/// Why `sendoff` refused a command.
#derive(Eq, Debug)
pub(all) enum Refusal {
  /// The arguments do not parse.
  Usage
  /// The store cannot be opened, read or written.
  BadStore
  /// The store is at a version newer than this binary knows.
  StoreNewer
  /// `changes --since` names a cursor older than the changes kept.
  CursorExpired
}

///|
/// Every refusal, in the order the manual lists them.
pub fn Refusal::all() -> Array[Refusal] {
  [Usage, BadStore, StoreNewer, CursorExpired]
}

///|
pub impl @help.Table for Refusal with fn code(self) {
  match self {
    Usage => "usage"
    BadStore => "bad_store"
    StoreNewer => "store_newer"
    CursorExpired => "cursor_expired"
  }
}

///|
pub impl @help.Table for Refusal with fn help(self) {
  match self {
    Usage =>
      "The arguments do not parse: the message names what is wrong, and the command's `--help` says what it takes."
    BadStore =>
      "The store (`--db`, `SENDOFF_DB`) cannot be opened, read or written: the message names the file and SQLite's reason."
    StoreNewer =>
      "The store is at a version newer than this binary knows: upgrade `sendoff`; an older binary never writes it."
    CursorExpired =>
      "`changes --since` names a cursor older than the changes the store keeps: read the store whole again, then follow on from the cursor it answers."
  }
}

///|
/// One reason a command was refused: its code, what happened, its fix.
#derive(Eq, Debug)
pub(all) struct Fault {
  code : Refusal
  message : String
  fix : String
}

///|
/// What a command answers: it prints its words (`words`), or its one JSON
/// object with `--json`. Its lists are
/// `FixedArray`s: `moon prove` 0.1.20261207 cannot read an `Array` in an
/// enum's payload.
#derive(Eq, Debug)
pub(all) enum Answer {
  /// `doctor`'s answer: each finding with its fix.
  Doctor(findings~ : FixedArray[Finding])
  /// `changes`' answer: each change after `--since`, and the store's cursor
  /// to follow on from. Each change is its JSON as text: `moon prove`
  /// cannot read a `Json`.
  Changes(changes~ : FixedArray[String], cursor~ : String)
  /// `db export`'s answer: the whole store, its JSON as text.
  Exported(store~ : String)
  /// A refusal, naming every fault at once.
  Refused(error~ : String, faults~ : FixedArray[Fault])
}

///|
/// An exit code: 0 for an answer, 1 to 125 for a refusal, so it never reads
/// as a signal or a shell's own code. Its one constructor checks the bound.
#derive(Eq, Debug)
pub struct ExitCode {
  code : Int32
}

///|
/// The only way to make an exit code: `moon prove` refuses one past 125.
pub fn ExitCode::new(
  code : Int32,
) -> ExitCode where {
  proof_require: 0 <= code && code <= 125,
} {
  { code, }
}

///|
/// The code, for the process to exit with.
pub fn ExitCode::get(self : ExitCode) -> Int32 {
  self.code
}

///|
/// The exit code a command refused for this reason exits with.
pub fn Refusal::exit_code(
  self : Refusal,
) -> ExitCode where {
  proof_ensure: result => 0 <= result.code && result.code <= 125,
} {
  match self {
    Usage => ExitCode::new(2)
    BadStore => ExitCode::new(3)
    StoreNewer => ExitCode::new(4)
    CursorExpired => ExitCode::new(5)
  }
}

///|
/// The answer when the arguments did not parse: `message` says why; its fix
/// points at the help of `command`, the command they name, else the index.
pub fn Answer::usage(message : String, command? : String) -> Answer {
  let help = match command {
    Some(command) => "\{binary} \{command} --help"
    None => "\{binary} --help"
  }
  Answer::refuse(
    Usage,
    message,
    "run `\{help}`, then the command with what it takes",
  )
}

///|
/// The answer refusing for `code`: `message` says what happened, `fix` what
/// to do.
pub fn Answer::refuse(code : Refusal, message : String, fix : String) -> Answer {
  Refused(error=message, faults=[{ code, message, fix, }])
}

///|
/// The exit code: derived here, from the first fault's refusal.
pub fn Answer::exit_code(
  self : Answer,
) -> ExitCode where {
  proof_ensure: result => 0 <= result.code && result.code <= 125,
} {
  match self {
    Refused(faults~, ..) =>
      if faults.length() > 0 {
        faults[0].code.exit_code()
      } else {
        ExitCode::new(1)
      }
    _ => ExitCode::new(0)
  }
}
