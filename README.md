# sendoff

`sendoff` plans releases of command-line tools through a Homebrew tap. Review the commits, versions and dependency order before confirming a plan. An agent should release only when the owner asks.

A run gates each release, publishes it and verifies the local installation before starting dependent tools. After an interruption, use the same plan id to continue.

## Use

Build the development command on a Mac and read its manual.

```sh
scripts/build-sendoff
_build/bin/sendoff --help
```

Use `sendoff <command> --help` for its inputs and output and `sendoff help repository` for the repository contract. Add `--json` for a single JSON object on stdout. Progress goes to stderr.

An agent that works with the tool is sent to its help by [the skill](skills/sendoff/SKILL.md).

## Develop

The release CLI lives in `cmd/sendoff`. The generated `cmd/main` and packaging script still target the starter CLI. Packaging must point to `cmd/sendoff` before distributing the command.

One director uses `ringmaster` in one directory on one branch, runs `greenlight run ./gate.sh` once and pushes the default branch when green. Track work left for later in a GitHub issue.
