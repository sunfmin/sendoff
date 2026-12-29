# A plan the owner confirms

Each tool repository carried its own release script, hundreds of lines that pushed a tag, dispatched the tap's workflow, waited and cleaned up, each a little different. Some forgot to leave a tag. `sendoff` is the one place for that sequence.

- It releases command-line tools published through a Homebrew tap. It deploys no site and submits to no app store.
- The same command releases tools written in different languages.
- A release has two steps. The plan lists each repository, its current and proposed versions and the commits in between. The default is the next patch, starting at `0.0.1`. Confirming the plan's id runs it. If an untagged repository has moved, the remaining untagged work is void and the answer says what moved. ADR 0004 covers recovery of tags already on origin.
- There is no daemon. Nothing starts by itself except the nightly release the owner turned on (ADR 0005). `sendoff` cannot tell a person from an agent, so releasing only when the owner asks stays the agent's rule, and the help says so.
- Release notes are the commit titles between the two tags. A private repository's notes hold the version alone, since the tap is public.
- Completed repositories are skipped. After a tag push, the repository identity and tag object lock the release. Later commits cannot prevent cleanup of a failed version.
- An origin tag with no public release cannot serve as the next release base.
- A new version, even an explicit one, must exceed every numeric version in origin tags, matching tap tags, the tap formula and a self-publisher's public source releases.
- An unreadable tap stops the repository. If the latest public version lacks its origin tag, the plan refuses it and gives the restore command using the tap release's SOURCE.txt or asks for the source commit.
- `run` rechecks public versions before the version commit, build, tag push and publication.
- A tap tag alone reserves the version. The plan that owns the matching origin tag can resume an unfinished release.
