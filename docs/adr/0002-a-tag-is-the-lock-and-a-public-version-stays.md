# A tag is the lock, and a public version stays

- Only a commit on origin's default branch is released. `sendoff` pushes two things: the commit that sets the version, where a repository keeps it in a file, and the tag. Neither is ever forced.
- The gate must be green on that very commit. With no record of a pass, `sendoff` runs it through `greenlight`. A red gate stops that repository before either push.
- The tag on origin is the lock between machines. Whoever pushes it first releases. A version whose tag is on another commit is refused, naming that commit. ADR 0004 covers local reservations.
- A version that became public is never deleted or overwritten: someone may have installed it. The fix is the next version. A version that failed before it was public loses the tag this run pushed, never one that was there before.
- When GitHub gives no runner, it waits 30 minutes at most, tries once more, then stops and says it was the runner and not the code.
- What happened is read again from origin, the tap and the workflow's runs. The store holds plans and progress, so an interrupted batch goes on, and a version that is out is skipped.
- An active, successful or published source build protects its tag. The tap can still retry once for a missing runner if its own run ended without publication and no other tap run is active.
- A failed tap workflow with a public release and a matching formula is a warning. Verification and installation still have to pass.
- A job that has a runner has a separate one-hour limit. When that expires, report the run without cancelling it or removing its tag.
- The dispatch reply gives the run's id. GitHub can leave a run without its title for many minutes, so with a lost reply an untitled run is neither adopted nor taken as absent.
- An uncertain dispatch keeps the tag. If no run appears, give the exact workflow command. Resuming the same id adopts a matching run started by hand.
- If a run fails before the push, it takes back its version commit only at a clean, unpushed branch tip. If the checkout changed or the push is uncertain, it leaves the checkout alone and names the commit for recovery.
