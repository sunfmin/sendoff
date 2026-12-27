///|
pub const NO_RUNNER : Int32 = 75

///|
pub const FAILED : Int32 = 1

///|
#derive(Eq, Debug)
pub(all) enum Fault {
  Contract
  UnknownPlan
  Busy
  Unavailable
}

///|
pub fn Fault::all() -> Array[Fault] {
  [Contract, UnknownPlan, Busy, Unavailable]
}

///|
pub impl @help.Table for Fault with fn code(self) {
  match self {
    Contract => "contract"
    UnknownPlan => "unknown_plan"
    Busy => "busy"
    Unavailable => "unavailable"
  }
}

///|
pub impl @help.Table for Fault with fn help(self) {
  match self {
    Contract => "Check the repository file, executable build and its outputs."
    UnknownPlan => "Plan first or supply the id and store used by the plan."
    Busy => "A run is in progress on this machine. Check its status."
    Unavailable =>
      "A local tool or directory was unavailable. Check the host and path."
  }
}

///|
/// Keep the wire object intact, including a store refusal's own exit code.
#derive(Eq, Debug)
pub struct Answer {
  body : String
  code : Int32
}

///|
fn classify(
  success : Bool,
  runner : Bool,
) -> Int32 where {
  proof_ensure: result => {
    (result == 0 && success) ||
    (result == NO_RUNNER && !success && runner) ||
    (result == FAILED && !success && !runner)
  },
} {
  if success {
    0
  } else if runner {
    NO_RUNNER
  } else {
    FAILED
  }
}

///|
pub fn answer(json : Json) -> Answer {
  let code = match json {
    { "faults": [{ "code": String(code), .. }, ..], .. } =>
      match
        @core.Refusal::all()
        .iter()
        .find_first(fault => @help.Table::code(fault) == code) {
        Some(fault) => fault.exit_code().get()
        None => FAILED
      }
    { "ok": False, "runner": True, .. } => classify(false, true)
    { "ok": False, .. } => classify(false, false)
    _ => classify(true, false)
  }
  { body: json.stringify(), code, }
}

///|
pub fn refuse(fault : Fault, message : String, fix? : String) -> Answer {
  answer({
    "error": Json::string(message),
    "faults": [
      {
        "code": Json::string(@help.Table::code(fault)),
        "message": Json::string(message),
        "fix": Json::string(fix.unwrap_or(@help.Table::help(fault))),
      },
    ],
  })
}

///|
pub impl ToJson for Answer with fn to_json(self) {
  @json.parse(self.body) catch {
    _ => Json::null()
  }
}

///|
pub impl @json.FromJson for Answer with fn from_json(json, path) {
  guard json is Object(_) else { raise path.error("expected an answer object") }
  answer(json)
}

///|
pub fn Answer::words(self : Answer) -> String {
  let json = ToJson::to_json(self)
  match json {
    { "findings": [], .. } => "nothing to fix"
    _ => @help.words(json)
  }
}
