///|
/// The help library has single positionals and repeatable options. Expand
/// only the extra repository names, leaving option values untouched.
fn expand(argv : Array[String]) -> Array[String] {
  let args = []
  let mut value = false
  let mut plan = false
  let mut first = true
  for word in argv {
    if value {
      value = false
    } else if word == "--" {
      return argv
    } else if word.has_prefix("-") {
      value = word is ("--db" | "--root" | "--also")
    } else if !plan {
      if word != "plan" {
        return argv
      }
      plan = true
    } else if first {
      first = false
    } else {
      args.push("--also")
    }
    args.push(word)
  }
  args
}

///|
fn finish(answer : @release.Answer, json : Bool) -> Unit {
  if json {
    @output.answer(ToJson::to_json(answer))
  } else {
    @output.words(answer.words())
  }
  if answer.code != 0 {
    @env.exit(answer.code)
  }
}

///|
async fn main {
  let argv = expand(@env.args()[1:].to_owned())
  if argv == ["--version"] {
    @output.markdown("\{@core.binary} \{version}")
    return
  }
  let pages = manual()
  let json = pages.json(argv)
  let usage = fn(why) {
    let refusal = @core.Answer::usage(why, command?=pages.command_named(argv))
    finish(@release.answer(ToJson::to_json(refusal)), json)
  }
  let env : Map[String, String] = Map([])
  if @env.get_env_var("SENDOFF_DB") is Some(db) {
    env["SENDOFF_DB"] = db
  }
  match pages.parse(argv, env~) {
    Answer(text) => @output.markdown(text)
    Refused(why) => usage(why)
    Run(Help, args) => {
      let text = try {
        match args.values.get("topic") {
          Some([name, ..]) => pages.topic_help(name)
          _ => pages.index()
        }
      } catch {
        Faults(why) => return usage(why.join(", "))
      }
      @output.markdown(text)
    }
    Run(command, args) => {
      let db = args.values.get("db").unwrap_or([]).get(0).unwrap_or("")
      match pages.request(command, args) {
        Err(why) => usage(why)
        Ok(object) => {
          let request = @json.from_json(object) catch {
            _ => return usage("the command's arguments are incomplete")
          }
          finish(@driver.handle(request, db~), json)
        }
      }
    }
  }
}
