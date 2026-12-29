# Each repository names what it needs

- A repository carries a small file that says how it is released, and which other tools its gate runs. `sendoff` computes the order from these. There is no central list to keep in step. Independent tools can run in parallel (ADR 0004).
- A new version is installed on this machine and its `--version` checked before what depends on it is released. Other machines are left alone.
- If a repository fails before its installed version is confirmed, its dependents stop. The others go on, and the answer reports all of them.
- A repository keeps its `build`. One that signs and publishes by itself keeps `publish` too and gets its own credentials. `sendoff` handles no signing key.
- The rest of an old release script is deleted as its repository moves over, so the sequence never has two homes. One repository moves first and is released once for real. The others follow in batches, and `tide-cli`'s template last.
- Refresh the local tap with `brew update` before `brew install` or `brew upgrade`. A failed update stops both. An update can succeed without bringing a formula GitHub already shows, so repeat it for a short time until Homebrew offers the version.
- An unchanged prerequisite with a published version and matching tap formula satisfies the plan. Verify its installation before the dependent runs.
- The offline build needs no credentials, so `check` and `run` can report its own error. They keep up to ten lines from the last 2 KiB of stderr on failure. The fix in `check` gives the command for full output.
- A repository may need to update another package index. The plan names its optional `after` step. Offline, `check` validates one lowercase word other than `build` or `publish` without running it.
- For a new release, `run` calls that step with the tag after verifying the public version and its installation. Like a self-publisher it requires a clean checkout at the released commit. Later commits on origin are fine. If the checkout itself changes, leave the step owed. This preserves local work and avoids running unreviewed code.
- Record the step before invoking it. On failure or timeout the release stays public and `done` for dependents, but `ok` is false and the result gives the step and reason. Resuming the same id repeats only that step for this repository.
