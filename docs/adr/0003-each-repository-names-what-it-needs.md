# Each repository names what it needs

- A repository carries a small file that says how it is released, and which other tools its gate runs. `sendoff` computes the order from these. There is no central list to keep in step.
- A new version is installed on this machine and its `--version` checked before what depends on it is released. Other machines are left alone.
- A failure stops the repositories that depend on it. The others go on, and the answer reports all of them.
- A repository keeps only its `build`. One that signs and publishes by itself keeps `publish` too, and gets its own credentials: `sendoff` handles no signing key.
- The rest of an old release script is deleted as its repository moves over, so the sequence never has two homes. One repository moves first and is released once for real. The others follow in batches, and `tide-cli`'s template last.
- Refresh the local tap with `brew update` before `brew upgrade`. A failed update stops the upgrade.
- An unchanged prerequisite with a published version and matching tap formula satisfies the plan. Verify its installation before the dependent runs.
- The offline build needs no credentials, so `check` and `run` can report its own error. They keep up to ten lines from the last 2 KiB of stderr on failure. The fix in `check` gives the command for full output.
