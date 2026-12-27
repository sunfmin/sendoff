# sendoff

`sendoff` releases command-line tools through a Homebrew tap: it plans which repositories get which version, and once the plan is confirmed it tags, publishes, waits and installs them in the order they need each other. It is made for an AI agent whose owner asked for a release.

It is being built: today it answers `sendoff doctor` and its help.

## Use

`sendoff --help` is the manual, and its only copy: it lists every command, and `sendoff <command> --help` says what one reads, writes and answers. Every command answers in words on stdout, and with `--json` in one JSON object, for a program.

An agent that works with the tool is sent to its help by [the skill](skills/sendoff/SKILL.md).

## Develop

One director uses `ringmaster` in one directory on one branch, runs `greenlight run ./gate.sh` once and pushes the default branch when green. Track work left for later in a GitHub issue.
