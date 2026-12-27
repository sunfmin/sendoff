// tide-cli skeleton 58, 71289f41c905212c: tide-cli upgrade rewrites this file while the hash matches the rest of it; delete this line to keep your edits.

///|
/// Who runs a command: the agent.
let by_the_agent : String = "Run by the agent"

///|
/// The binary's commands, each answering its help.
enum Command {
  Doctor
  Changes
  Db
  Help
}

///|
impl @help.Command for Command with fn help(self) {
  match self {
    Doctor =>
      @help.CommandHelp::new(
        "doctor",
        group=by_the_agent,
        text=(
          #|Says whether this machine can run `sendoff`: opens the store, migrating it, and changes nothing else.
          #|
          #|Answers `{"findings": [{"finding": "…", "fix": "…"}]}`, empty when there is nothing to fix.
        ),
      )
    Changes =>
      @help.CommandHelp::new(
        "changes",
        group=by_the_agent,
        text=(
          #|Lists the store's changes after a cursor: reads the store, changes nothing.
          #|
          #|Every write that changed something appends one change per thing it changed, in its own transaction; a read answers the store's cursor beside its data. Read once whole, then `sendoff changes --since <its cursor>`, missing no change and seeing none twice.
          #|
          #|Answers `{"changes": [{"cursor": "…", "at": "…", "kind": "…", "id": "…", "from": … | null, "to": … | null}], "cursor": "…"}`: `from` is the thing's JSON before, `to` after, `null` for one created or deleted. Changes are kept for the retention the store's `store_config` holds, 30 days unless set; a `--since` older than that is refused `cursor_expired`.
        ),
        args=[
          @help.Arg::option(
            "since",
            help="A cursor `sendoff` answered; opaque. Every change kept when not given.",
            value_name="CURSOR",
            field=Optional(Text),
          ),
        ],
        json=true,
      )
    Db =>
      @help.CommandHelp::new(
        "db",
        group=by_the_agent,
        text=(
          #|Answers the store whole, so it is never a file only `sendoff` understands: reads it, changes nothing.
          #|
          #|`sendoff db export` answers `{"version": 1, "tables": {"<table>": [{"<column>": …}]}}`, `version` the schema's, every table by its rows.
        ),
        args=[
          @help.Arg::positional("verb", help="What of the store.", values=[
            ("export", "The whole store as JSON."),
          ]),
        ],
        json=true,
      )
    Help =>
      @help.CommandHelp::new(
        "help",
        group=by_the_agent,
        text="Shows one topic of this manual, or all of it.",
        args=[
          @help.Arg::positional(
            "topic",
            help="The topic, or `all` for the whole manual; none answers the index.",
            required=false,
          ),
        ],
        request=false,
      )
  }
}

///|
/// The binary's manual, assembled from the help written on each type.
fn manual() -> @help.Help[Command] {
  @help.Help::new(
    @core.binary,
    text=(
      #|Say here, in a sentence or two, what `sendoff` does and for whom.
      #|
      #|It keeps its data in its own SQLite store, `$XDG_DATA_HOME/sendoff/sendoff.db` (`~/.local/share` when unset), or `--db`, or `SENDOFF_DB`; opening it migrates it. Every write is one `BEGIN IMMEDIATE` transaction, and its `--dry-run` runs it and rolls it back. A read answers the store's cursor, which `sendoff changes --since` follows on from.
      #|
      #|Every command answers in words on stdout, to be read as they are; with `--json`, one JSON object, for a program. Each command's page gives its answer as that object, whose fields its words hold too. A refusal in words is an `error:` and a `fix:` line for each fault; with `--json` it is `{"error": "…", "faults": [{"code": "…", "message": "…", "fix": "…"}]}`. Its exit code, the same either way, is the first fault's; each code is one of:
      #|
      #|{table:refusal}
      #|
      #|What a program reads is JSON without the flag too: the commands `--json` names below.
      #|
      #|Run `sendoff doctor` first on a new host.
      #|
      #|When changing this tool, work in one directory on one branch. The director uses `ringmaster`, runs `./gate.sh` once and pushes the default branch when green. See `tide-cli help hand-in`.
    ),
    args=[
      @help.Arg::option(
        "db",
        help="The SQLite store; made, with its directory, when first opened. `$XDG_DATA_HOME/sendoff/sendoff.db` when not given.",
        value_name="PATH",
        env="SENDOFF_DB",
      ),
    ],
    commands=[
      // in the order `help` lists them
      Doctor,
      Changes,
      Db,
      Help,
    ],
  ).table("refusal", @core.Refusal::all())
}

///|
/// Prints `answer` and exits with its code.
fn finish(answer : @core.Answer) -> Unit {
  @output.words(printed(answer))
  exit(answer)
}

///|
/// `answer` as this run prints it: in words, or its one JSON object when
/// its arguments ask for JSON or its command always answers it.
fn printed(answer : @core.Answer) -> String {
  if manual().json(@env.args()[1:].to_owned()) {
    ToJson::to_json(answer).stringify()
  } else {
    answer.words()
  }
}

///|
/// Exits with `answer`'s code, once it is printed.
fn exit(answer : @core.Answer) -> Unit {
  let code = answer.exit_code().get()
  if code != 0 {
    @env.exit(code)
  }
}

///|
/// Answers `help`: the index with no topic, else the topic, `all` the whole
/// manual.
fn help(manual : @help.Help[Command], args : @argparse.Matches) -> Unit {
  let topic = value(args, "topic")
  let answer = try {
    if topic == "" {
      manual.index()
    } else {
      manual.topic_help(topic)
    }
  } catch {
    Faults(faults) => return finish(@core.Answer::usage(faults.join("; ")))
  }
  @output.markdown(answer)
}

///|
/// Entry point: parse argv into a `Request`, carry it to `handle`, print its
/// `Answer` with the exit code it derives.
async fn main {
  let argv = @env.args()[1:].to_owned()
  if argv == ["--version"] {
    @output.markdown("\{@core.binary} \{version}")
    return
  }
  let manual = manual()
  match manual.parse(argv, env=@env.get_env_vars()) {
    Answer(text) => @output.markdown(text)
    Refused(why) =>
      finish(@core.Answer::usage(why, command?=manual.command_named(argv)))
    Run(Help, args) => help(manual, args)
    // Every other command: its `Request`, read as its help declares it.
    Run(command, args) => {
      guard request(manual, command, args) is Some(request) else { return }
      finish(carry(request, args))
    }
  }
}

///|
/// `command`'s `Request`, read from `args` as its help declares each
/// field; `None` once the refusal of what it lacks is printed.
fn request(
  manual : @help.Help[Command],
  command : Command,
  args : @argparse.Matches,
) -> @core.Request? {
  let refused = match manual.request(command, args) {
    Ok(json) =>
      try {
        return Some(@json.from_json(json))
      } catch {
        error => error.to_string()
      }
    Err(why) => why
  }
  finish(@core.Answer::usage(refused))
  None
}

///|
/// The one value an argument was given; empty when it was given none.
fn value(args : @argparse.Matches, name : String) -> String {
  match args.values.get(name) {
    Some([value, ..]) => value
    _ => ""
  }
}

///|
/// Carries `request` to `handle`, in this process, on the store `--db`
/// names.
async fn carry(
  request : @core.Request,
  args : @argparse.Matches,
) -> @core.Answer {
  @service.handle(request, db=store(args))
}

///|
/// The store's path: `--db` or `SENDOFF_DB`, else in the XDG data directory.
fn store(args : @argparse.Matches) -> String {
  @db.path(value(args, "db"), name=@core.binary, env=@env.get_env_vars())
}
