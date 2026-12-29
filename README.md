# sendoff

`sendoff` plans releases of command-line tools through a Homebrew tap. Review the commits, versions and dependency order before confirming a plan. An agent should release only when the owner asks.

`sendoff nightly on` lets this Mac release every tool with new commits each night by itself. `sendoff nightly status` says how the last night went.

Independent tools release in parallel, within a plan or in separate processes. Each dependent waits for its prerequisites to be published, installed and checked. Gates queue through greenlight and Homebrew installs one tool at a time.

If two plans would release the same tool or change a tool the other needs, the second gets `busy`. Check the holding plan with `sendoff status <id>` and retry when it finishes. After an interruption, use the same plan id to continue.

## Use

Build the development command on a Mac and read its manual.

```sh
. scripts/moon-path
moon run --target native cmd/main -- --help
```

Use `sendoff <command> --help` for its inputs and output and `sendoff help repository` for the repository contract. Add `--json` for a single JSON object on stdout. Progress goes to stderr.

An agent that works with the tool is sent to its help by [the skill](skills/sendoff/SKILL.md).

## Develop

One director uses `ringmaster` in one directory on one branch, runs `greenlight run ./gate.sh` once and pushes the default branch when green. Track work left for later in a GitHub issue.
