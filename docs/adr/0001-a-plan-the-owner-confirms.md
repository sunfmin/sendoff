# A plan the owner confirms

Each tool repository carried its own release script, hundreds of lines that pushed a tag, dispatched the tap's workflow, waited and cleaned up, each a little different. Some forgot to leave a tag. `sendoff` is the one place for that sequence.

- It releases command-line tools published through a Homebrew tap. It deploys no site and submits to no app store.
- The same command releases tools written in different languages.
- A release has two steps. The plan names each repository, the version it has and gets (the next patch unless told), and the commits in between. Confirming the plan's id runs it. If an untagged repository has moved, the plan is void and says what moved.
- There is no daemon and nothing starts by itself. `sendoff` cannot tell a person from an agent, so releasing only when the owner asks stays the agent's rule, and the help says so.
- Release notes are the commit titles between the two tags. A private repository's notes hold the version alone, since the tap is public.
- Completed repositories are skipped. After a tag push, the repository identity and tag object lock the release. Later commits cannot prevent cleanup of a failed version.
- An origin tag with no public release cannot serve as the next release base.
