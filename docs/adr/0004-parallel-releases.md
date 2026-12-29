# Reserve tools while their plans run

> “A run whose `needs` name a tool that another run is releasing now must not build on a half-installed one.”

One store-wide lock made an unrelated release wait whenever GitHub had no runner. Independent plans and independent repositories in a plan can release in parallel. The saved order puts prerequisites first and keeps answers stable. Each release waits for the tools it needs. An unrelated tool waiting for a GitHub runner cannot hold it up. ADR 0003 still governs failures.

- Reserve the whole plan before release work. Use tool names across checkouts and stores under the same home directory because the checkout, installed command and formula share a name. A second run that conflicts gets `busy` with the tool and holding plan id.
- External `needs` reserve shared use. Two plans can use the same installed tool. Refuse a conflicting release in either direction. Waiting could silently change the version a gate uses, and a failed installation gives no safe signal to continue. The caller can inspect the holding plan and decide when to retry.
- Serialize the comparison and registration of names under a short lock. A kernel lock on the plan file keeps the reservations alive until exit. A finished tool gives up its name early, and stays in shared use while an unfinished tool of the run needs it. The next admission discards unlocked files. Hold a shared lock on `<db>.run.lock` throughout. An older sendoff needs exclusive access, so the two versions cannot run together on one store.
- Keep the version commit, gate, checkout checks and rollback under the tool reservation. Gates queue through greenlight. Check the checkout after a gate before stamping the next tool. A moved checkout voids untagged work. A matching tag already on origin still permits recovery under ADR 0002. Cleanup compares the exact tag object before deleting it.
- Each task writes its own progress row and change record in one short SQLite transaction. Re-read progress after acquiring reservations. No transaction spans an external command.
- Serialize Homebrew from `brew list` through `brew --prefix`, including update and upgrade together or install. Release that lock before checking the command's version. The tool reservation still protects those checks.
- Match the tap workflow by its exact tool and tag title and a newer run id than the one seen before dispatch. The tap's release workflow groups dispatches by repository. Different tools can run together when runners are available.
