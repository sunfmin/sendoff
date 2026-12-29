# A release every night

> “弄成每天晚上发一个版吧。” “有改动的、需要发版的，最后弄好了之后都发版所有的。”

The owner decided on 2026-12-29 that this Mac releases every tool with new commits each night, with nobody and no AI present. During the day ADR 0001 still holds, and an agent releases only when the owner asks.

- launchd starts `sendoff nightly run` once a night. There is still no daemon. `on` and `off` are repeatable and never interrupt a running night, because unloading the agent would kill a release.
- The tools are the checkouts under the root that track a `sendoff.toml` (ADR 0003). A tool with nothing new is no fault and is left out of the plan.
- The night uses the code of `plan` and `run`. It adds which tools to name and which plans to continue. A refused tool stays in the plan, so its reason is kept and only what needs it stops.
- Continue a plan that a run began before planning anew. A plan that was only saved still waits for the owner. A later run of the same tools replaces an earlier one.
- A tool that failed tonight is not tried twice on the same commit. If its tag was given back, the plan cannot go on and the next night plans it again.
- The night ends with `busy` if another plan holds one of its tools. The next night tries again. Waiting could run into the working day.
- The agent's `PATH` comes from the login shell when `on` runs. The shell that runs `on` may be an AI's session, whose `PATH` holds directories of its own, such as an `rm` that refuses. A named few variables pass and nothing else is read, so no token reaches the file. `on` proves that the tools are there and that `gh` signs in without one.
- The agent belongs to the user's background session. That session exists without anyone logged in at the screen, and an agent loaded in one session cannot start twice.
- The store records when a night began and ended and which tools it took up in which plans. What became of them stays in the plans, so a plan resumed in the morning shows as it is now.
- Another program may upgrade the same formulae while a night still runs. Homebrew locks each formula. If the other one installs the new version first, the night finds it installed and checks it. If they collide, the night's installation fails, the public release stays, its dependents wait and the next night continues the plan.
