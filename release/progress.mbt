///|
/// Only progress belongs here. A recorded attempt is a reason to look
/// for a run, never evidence of publication or tag ownership.
#derive(Eq, Debug, ToJson, @json.FromJson)
pub(all) struct Progress {
  state : String
  step : String
  reason : String
  warning : String?
  commit : String
  passed : String
  tag_object : String
  before : String
  source_before : String
  attempts : Int32
  since : Int64
  run : String
  runner : Bool
}

///|
/// A release can be done for dependents while its last step is still owed.
pub fn Progress::finished(self : Progress) -> Bool {
  self.state == "done" && self.step == "installed"
}

///|
pub fn Entry::initial(self : Entry) -> Progress {
  {
    state: if self.reason == "" || self.current() {
      "planned"
    } else {
      "refused"
    },
    step: "plan",
    reason: self.reason,
    warning: None,
    commit: "",
    passed: "",
    tag_object: "",
    before: "",
    source_before: "",
    attempts: 0,
    since: 0,
    run: "",
    runner: false,
  }
}

///|
pub(all) struct Batch {
  id : String
  plan : Plan
  progress : FixedArray[Progress]
  cursor : String
}

///|
pub fn Batch::report(
  self : Batch,
  run~ : Bool,
  preview~ : Bool,
  changed~ : Bool,
) -> Answer {
  let entries = self.plan.repositories
  let rows = self.progress.mapi((i, p) => {
    let row : Map[String, Json] = {
      "repo": Json::string(entries[i].repo),
      "version": Json::string(entries[i].target),
      "state": Json::string(p.state),
      "step": Json::string(p.step),
      "reason": Json::string(p.reason),
      "run": Json::string(p.run),
    }
    if p.warning is Some(warning) {
      row["warning"] = Json::string(warning)
    }
    Json::object(row)
  })
  let fields : Map[String, Json] = {
    "id": Json::string(self.id),
    "repositories": ToJson::to_json(rows),
  }
  if !run || preview {
    fields["cursor"] = Json::string(self.cursor)
  }
  if run {
    let ok = preview || self.progress.all(p => p.finished())
    fields["ok"] = Json::boolean(ok)
    fields["changed"] = Json::boolean(changed)
    if !ok &&
      self.progress.any(p => p.runner && p.step is ("retired" | "workflow")) &&
      self.progress.all(p => {
        (p.runner && p.step is ("retired" | "workflow")) ||
        p.finished() ||
        p.state == "blocked"
      }) {
      fields["runner"] = Json::boolean(true)
    }
    if changed || preview {
      fields["undo"] = Json::null()
      fields["irreversible"] = Json::string(
        "a public version stays, fix forward",
      )
    }
  }
  answer(Json::object(fields))
}
