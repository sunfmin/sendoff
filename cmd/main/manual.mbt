///|
enum Command {
  Plan
  Run
  Status
  Nightly
  Check
  Doctor
  Changes
  Db
  Help
}

///|
let agent = "On the owner's request"

///|
let read = "Inspection"

///|
fn plan_id(required~ : Bool) -> @help.Arg {
  @help.Arg::positional(
    "id",
    help="The id returned by `sendoff plan` on this machine.",
    required~,
    field=if required { Text } else { Optional(Text) },
  )
}

///|
impl @help.Command for Command with fn help(self) {
  match self {
    Plan =>
      @help.CommandHelp::new(
        "plan",
        group=agent,
        text=(
          #|Read checkouts, origins and published releases, then save exactly what the owner will confirm.
          #|
          #|Give names in one directory, for example `sendoff plan editor parser@2.0.0`. An extra name is shorthand for `--also NAME`. The default is the next patch, starting at `0.0.1`. Even an explicit version must exceed the highest numeric `vX.Y.Z` tag on origin and every public version.
          #|
          #|`plan` checks the tap formula, matching tap tags and a self-publisher's public source releases. An unreadable tap stops that repository. A tap tag alone reserves the version. The plan that owns the matching origin tag can resume an unfinished release.
          #|
          #|If the latest public version lacks its origin tag, restore the tag and plan again. The refusal gives the command using the source commit from the tap release's `SOURCE.txt` when available. Otherwise find that commit first. If the highest origin tag lacks a public release, resume its plan first. Fetch missing history yourself. No checkout, tag, workflow or installation changes here.
          #|
          #|Read [the repository contract](help:repository) first. The order puts each requested prerequisite before the tools that need it. Independent releases can finish in either order. Other prerequisites must already be available to their gates. A cycle, a missing file, changes in the checkout, a conflicting tag, an unexpected branch, a different origin tip or no new commits leave a reason beside the repository. Inspect every refusal before confirming. Independent entries can still run.
          #|
          #|An unchanged prerequisite with a public release and matching formula can satisfy a new plan. It shows the same `from` and `to` and stays out of the release order. `run` verifies it and installs it locally if needed before starting dependents.
          #|
          #|The answer gives the id, whether the store changed, the order and every repository. Review any `after` step before confirming. `from` is empty before the first release. Commit titles are the notes in oldest-first order. For a private repository only ids are read and the notes contain the version alone. Repeating an unchanged plan returns the same id. Saved plans are an audit record and have no undo.
          #|
          #|`{"id":"…","changed":true,"undo":null,"irreversible":"…","order":["parser"],"repositories":[{"repo":"parser","from":"1.9.9","to":"2.0.0","head":"…","commits":[{"id":"…","title":"Read tabs"}],"notes":"Read tabs","needs":[],"reason":"","after":"scoop"}]}`
        ),
        args=[
          @help.Arg::positional(
            "repo",
            help="A name or name@X.Y.Z.",
            field=Text,
          ),
          @help.Arg::option(
            "also",
            help="Another name or name@X.Y.Z.",
            repeatable=true,
            field=List(Text),
          ),
          @help.Arg::option(
            "root",
            help="Directory containing the checkouts. Defaults to ~/Developments.",
            field=Optional(Text),
          ),
          @help.Arg::flag(
            "dry-run",
            help="Read the same facts without saving a plan.",
            field=Switch,
          ),
        ],
      )
    Run =>
      @help.CommandHelp::new(
        "run",
        group=agent,
        text=(
          #|Confirm an id to release the planned versions, or continue that run after an interruption.
          #|
          #|Run only when the owner asks. Independent repositories release in parallel within one plan and across separate invocations. Results stay in plan order. Progress lines on stderr name the repository and can interleave.
          #|
          #|Before release work, `run` reserves the plan's tool names across stores under the same home directory. If two plans release the same tool, or one releases a tool the other needs, the second gets `busy` with the tool and holding plan id. Check `sendoff status <id>` in that plan's store and retry when it finishes. An older sendoff running in this store blocks the whole run and cannot identify its plan. A tool's name is free once it is finished: released, installed, checked and its `after` step done or given up. While an unfinished tool of the same run needs it, other plans can use it but not release it. All other names stay held until the process exits.
          #|
          #|Completed releases are skipped except for an owed `after` step. A changed checkout or origin before tagging voids the untagged work. Resume the same id for tags it already owns and plan again for the rest. `run` rechecks public versions before the version commit, build, tag push and publication.
          #|
          #|`sendoff` runs `greenlight run ./gate.sh` on the version commit unless the plan records a pass on it. If the run fails before the push, it undoes the version commit only at a clean, unpushed tip. After an uncertain push or a checkout change, inspect the reported commit and preserve local changes before planning again.
          #|
          #|The build precedes the push. The first machine to create the tag on origin owns the release. Neither push is forced. After tagging, the repository identity and tag object must still match. Later commits can land while the workflow runs. A local publisher needs the clean, approved checkout.
          #|
          #|If no runner is available, wait up to {const:wait} seconds per attempt and try once more. A source build or archive protects the tag while the tap retries. Cleanup can delete only the exact unpublished tag this run created. A public version stays. Fix it in a later version.
          #|
          #|Once a job starts, allow {const:execution} seconds for execution. At that limit, report the run and keep its tag. An executing run is never cancelled. `RELEASE_WAIT_LIMIT`, `RELEASE_EXECUTION_LIMIT` and `RELEASE_POLL` can shorten the queue wait, execution wait and poll interval in seconds.
          #|
          #|If GitHub's rate limit refuses a read, the whole run waits until the reset GitHub names and says so once. That time counts against neither wait. A read is held at most {const:rate} seconds, which `RELEASE_RATE_LIMIT` can shorten. After that the reason is `rate limited until <time>`. Resume the same id after that time.
          #|
          #|The dispatch reply names the run. If that reply is lost, `sendoff` looks for the run by its title. GitHub can take many minutes to fill that in. While the tap has an unfinished run without a title, it may be this release, so `sendoff` waits, keeps the tag and never advises a second dispatch. If no run appears, the result shows the exact `gh workflow run` command. Only use it after confirming the request never started and nothing was published. Resume the same id to adopt the new run.
          #|
          #|Verify the tap's formula, archive, SHA-256, architecture and signature. Install through Homebrew, one tool at a time. Run `brew update` before `brew install` or `brew upgrade`, and repeat it for up to {const:brew} seconds (`RELEASE_BREW_LIMIT` can shorten that) until Homebrew offers the new version. If it still does not, the release stays public and resuming the same id installs it. Check `--version` on this machine before releasing dependents. A failure blocks those dependents. The rest continue.
          #|
          #|The optional `after` step needs a clean checkout at the released commit. It has a separate limit of {const:after} seconds per attempt. `RELEASE_AFTER_LIMIT` can shorten it. If the checkout has moved or the step fails, the release stays `done` and dependents continue. The result names the step and reason. Resume the same id with the released commit checked out to repeat just that step for this repository.
          #|
          #|The result lists each repository's version, state, step, reason and workflow run id when known. A failed mirror after publication adds a `warning` once the release and matching formula are visible. Verification and installation must still pass. `ok` is false if any repository failed, was refused, was blocked or still owes a step. A release is irreversible.
          #|
          #|`{"id":"…","changed":true,"ok":true,"undo":null,"irreversible":"…","repositories":[{"repo":"parser","version":"2.0.0","state":"done","step":"installed","reason":"","run":"42"}]}`
        ),
        args=[
          plan_id(required=true),
          @help.Arg::flag(
            "dry-run",
            help="Preview the stored order and progress. No gate, network or release.",
            field=Switch,
          ),
        ],
      )
    Status =>
      @help.CommandHelp::new(
        "status",
        group=read,
        text=(
          #|Read one plan's saved progress, by default the most recent plan.
          #|
          #|Supply the plan id when following several releases. Several repositories can be `running` together. The step `waiting for Homebrew` means another local installation has the lock.
          #|
          #|No network or release. Each repository has its version, state (`planned`, `running`, `done`, `failed`, `blocked`, `void` or `refused`), last step, reason, run id and any `warning` after publication. `cursor` follows the change log. An unknown id is refused. Only `run` refreshes remote facts.
          #|
          #|A `done` repository with a step such as `after scoop` has been installed and still owes that step. Once it succeeds, the step reads `installed`.
          #|
          #|`{"id":"…","cursor":"2","repositories":[{"repo":"parser","version":"2.0.0","state":"running","step":"gate","reason":"","run":""}]}`
        ),
        args=[plan_id(required=false)],
      )
    Nightly =>
      @help.CommandHelp::new(
        "nightly",
        group=agent,
        text=(
          #|Release every tool with new commits each night, with nobody present, or see how the last night went.
          #|
          #|`sendoff nightly status` is the one to read in the morning. It says whether the agent is on, when it runs next and what the last night did with each tool: `released`, `not_released` with the reason, and `owed` for a tool that is out but whose `after` step failed. A tool with nothing new is not listed. Read `sendoff status <plan>` for the whole reason and resume that plan with `sendoff run <plan>`, or leave it for the next night.
          #|
          #|`sendoff nightly on` and `off` need the owner's word. `on` writes one LaunchAgent for this user and loads it, `off` unloads and removes it. Repeating either changes nothing. Neither interrupts a night that is running, they answer `busy`. launchd runs a missed night when the Mac wakes. A Mac that was off skips it.
          #|
          #|launchd gives a program almost no environment. `on` asks the login shell for `PATH`, `LANG`, the `XDG` directories and `GH_CONFIG_DIR` and writes only those into the agent. It refuses if a release tool is missing from that `PATH` or if `gh` is not signed in without a token from the environment. Run `on` again after changing the login shell's `PATH`. The agent runs the `sendoff` that ran `on`, by the path it was called with.
          #|
          #|`sendoff nightly run` is what the agent starts. It takes every checkout directly under the root that tracks a `sendoff.toml`. First it continues each plan that a run began and did not finish, unless a later run took up the same tools. A plan that was only saved is left alone. Then it plans the next patch of each tool with new commits and runs that plan as `sendoff run` does. A refused tool stops only what needs it. A tool that failed tonight is not tried again on the same commit. If another run holds one of the tools, the night ends with `busy`.
          #|
          #|`ok` is false if a release that started did not finish. Refused tools and a night with nothing to release leave it true. `run --dry-run` reads the same facts, answers `would_release` and the plans it `continues`, and saves nothing. It cannot foresee a red gate. A tool halfway through its release can still show as refusing what needs it. A release is irreversible.
          #|
          #|The agent writes to `~/Library/Logs/sendoff/nightly.log`.
          #|
          #|`status`: `{"on":true,"next":"2030-01-02 02:00","last":{"started":"2030-01-01 02:00","ended":"2030-01-01 02:41","ok":false,"released":{"parser":"1.9.10"},"not_released":{"editor":"dirty checkout, commit or move the changes","tool":"failed at 0.3.1: gate failed on … (plan …)"}}}`
          #|
          #|`run` answers what `last` holds, with `changed`. `on` answers `{"changed":true,"at":"02:00","file":"…","undo":["sendoff nightly off"]}`, `off` the same without `at`, and `on --dry-run` adds the file's text as `agent`.
        ),
        args=[
          @help.Arg::positional("verb", help="What to do.", values=[
            ("run", "Release what is new now, as the agent does."),
            ("on", "Start it every night."),
            ("off", "Stop starting it."),
            ("status", "Say whether it is on and how the last night went."),
          ]),
          @help.Arg::option(
            "at",
            help="Local time HH:MM.",
            default="02:00",
            field=Text,
            verbs=["on"],
          ),
          @help.Arg::option(
            "root",
            help="Directory containing the checkouts. Defaults to ~/Developments.",
            field=Optional(Text),
            verbs=["run", "on"],
          ),
          @help.Arg::flag(
            "dry-run",
            help="Answer what it would do and change nothing.",
            field=Switch,
            verbs=["run", "on", "off"],
          ),
        ],
      )
    Check =>
      @help.CommandHelp::new(
        "check",
        group=read,
        text=(
          #|Run the offline [repository contract](help:repository) in a tool's gate.
          #|
          #|Read the local file and execute its build in the checkout with a temporary output directory. Use a trusted checkout with dependencies already present. This command uses no store, git remote, publisher, signing key or network service. A broken contract exits {const:failed} with a fault and its fix.
          #|
          #|On build failure, the fault includes the end of the build's stderr and the command to repeat it with full output. A release run saves the same diagnostic in its reason. Keep credentials out of the offline build.
          #|
          #|`{"repo":"parser","version":"2.0.0","archs":"arm64","publish":"tap","needs":[],"ok":true}`
        ),
        args=[
          @help.Arg::positional(
            "dir",
            help="Repository directory, by default here.",
            required=false,
            field=Optional(Text),
          ),
          @help.Arg::option(
            "tag",
            help="Build vX.Y.Z. Defaults to the file's version, otherwise v0.0.1.",
            field=Optional(Text),
          ),
        ],
      )
    Doctor =>
      @help.CommandHelp::new(
        "doctor",
        group=read,
        text=(
          #|Check local release tools and open the store on this Mac.
          #|
          #|No network or release. A usable store is migrated if needed. Check that `gh` is already signed in separately. Each finding gives a fix. An empty list means the commands were found.
          #|
          #|`{"findings":[{"finding":"gh is missing","fix":"install gh and put it on PATH"}]}`
        ),
      )
    Changes =>
      @help.CommandHelp::new(
        "changes",
        group=read,
        text=(
          #|Read the store's changes in cursor order.
          #|
          #|An expired cursor requires a fresh status. Each change includes its cursor, time, kind, id and previous and new values (`from` and `to`). `{"changes":[],"cursor":"0"}`
        ),
        args=[
          @help.Arg::option(
            "since",
            help="Cursor from status or changes. Omit for all retained changes.",
            field=Optional(Text),
          ),
        ],
        json=true,
      )
    Db =>
      @help.CommandHelp::new(
        "db",
        group=read,
        text=(
          #|Read the whole local store.
          #|
          #|`sendoff db export` gives the schema version and table rows. `{"version":1,"tables":{"plans":[],"progress":[]}}`
        ),
        args=[
          @help.Arg::positional("verb", help="What to read.", values=[
            ("export", "Every table as JSON."),
          ]),
        ],
        json=true,
      )
    Help =>
      @help.CommandHelp::new(
        "help",
        group="Reference",
        text="Read a topic, or the whole manual with `help all`.",
        args=[
          @help.Arg::positional("topic", help="Topic or all.", required=false),
        ],
        request=false,
      )
  }
}

///|
fn manual() -> @help.Help[Command] {
  @help.Help::new(
    @core.binary,
    text=(
      #|Release independent command-line tools in parallel through a Homebrew tap, respecting their dependencies.
      #|
      #|There is no daemon. An agent must release only when the owner asks. Only `sendoff nightly on` lets this Mac release by itself, once a night. This program cannot distinguish the owner from an agent. Read `sendoff <command> --help` before first use. Start with `sendoff doctor`, then `sendoff plan <repo>...`. Review its commits, versions, refusals and order before `sendoff run <id>`.
      #|
      #|Use a Mac with git, an authenticated gh, Homebrew, greenlight and the developer tools. This machine stores plans and progress in SQLite at `$XDG_DATA_HOME/sendoff/sendoff.db` (under `~/.local/share` by default). Opening the store migrates it.
      #|
      #|One answer on stdout in words or one object with `--json`. Help is Markdown. A refusal gives an error and a fix for each fault, `{"error":"…","faults":[{"code":"…","message":"…","fix":"…"}]}`. A plan can report refusals and still exit zero. A failed check or batch exits {const:failed}. A runner shortage alone exits {const:runner}. Store and usage errors have their own nonzero codes.
      #|
      #|{table:refusal}
      #|
      #|{table:release}
    ),
    args=[
      @help.Arg::option(
        "db",
        help="Path to this machine's SQLite store.",
        env="SENDOFF_DB",
      ),
    ],
    commands=[Plan, Run, Status, Nightly, Check, Doctor, Changes, Db, Help],
  )
  .topic(@help.Topic::new("repository", repository))
  .table("refusal", @core.Refusal::all())
  .table("release", @release.Fault::all())
  .constant("wait", @policy.RUNNER_SECONDS)
  .constant("execution", @policy.EXECUTION_SECONDS)
  .constant("after", @policy.AFTER_SECONDS)
  .constant("brew", @policy.BREW_SECONDS)
  .constant("rate", @policy.RATE_SECONDS)
  .constant("failed", @release.FAILED)
  .constant("runner", @release.NO_RUNNER)
  .constant("universal", @release.defaults.archs)
  .constant("publisher", @release.defaults.publish)
}

///|
let repository =
  #|A tool opts in with a tracked `sendoff.toml` at the checkout root.
  #|
  #|An empty file takes all defaults. Use just the exceptions. Write one key per line, quoted literal strings without escapes, comments with `#` and lists of quoted names. Unknown or repeated keys fail. The complete set follows.
  #|
  #|```toml
  #|needs = []                   # tools the gate uses
  #|archs = "{const:universal}"      # or "arm64"
  #|version_file = ""            # or "VERSION", "moon.mod", "Cargo.toml"
  #|publish = "{const:publisher}"              # or "self"
  #|# after = "scoop"            # optional, omitted by default
  #|```
  #|
  #|Use the repository name for the directory, command and formula. The tap is `OWNER/homebrew-tap` under the same GitHub owner as origin. The gate is executable `./gate.sh`. By default the build stamps the tag. A plain `VERSION` contains X.Y.Z alone. A manifest has one quoted `version` assignment at top level or under Cargo's package or workspace.package. A tracked Cargo.lock is updated offline.
  #|
  #|Provide executable `packaging/release.sh build vX.Y.Z OUT`. This is also the offline check. It must need no network, credentials or tag on the host. Leave an executable `OUT/NAME` reporting `NAME X.Y.Z` on `--version` and a formula `OUT/NAME.rb` with a literal version, `url "@URL@"` and `sha256 "@SHA256@"`. Only an arm64-only formula declares `depends_on arch: :arm64`. The default publisher is the tap's `release.yml`. It takes names matching `[a-z0-9][a-z0-9-]*`.
  #|
  #|With `publish = "self"` also provide `packaging/release.sh publish vX.Y.Z OUT NOTES`. Use the build output and the notes file, get credentials in the publisher itself, and publish the signed archive and formula. Return success once the formula is visible. The Mac archive is `NAME-X.Y.Z-macos-universal.tar.gz` or `NAME-X.Y.Z-macos-arm64.tar.gz` according to `archs`. A self-publisher can also supply separate `arm64` then `x86_64` archives in place of `universal`. Serve them from the tap release `NAME-vX.Y.Z` or the source release `vX.Y.Z`. Never overwrite an existing public artifact. Keep all other release logic in sendoff. A private repository needs this mode because the tap cannot check out its source.
  #|
  #|With either publisher, `after = "scoop"` tells `run` to call `packaging/release.sh scoop vX.Y.Z` in the checkout once the new public version is verified, installed and answers `--version`. Make it safe to repeat after an interruption. Use one word of lowercase letters (`[a-z]+`). The script reserves `build` and `publish`. The offline check validates the word without running the step.
  #|
  #|For example, `needs = ["parser"]` delays the gate until parser is installed and its version checked when both appear in the plan. Otherwise keep parser installed. Several plans can use it together. A separate plan releasing parser conflicts with either use and the later run gets `busy`. Run `sendoff check` in the gate.
