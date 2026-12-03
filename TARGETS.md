# Targets: the build flow on other runtimes

`flows/build/flow.yaml` is the build flow written once. `tools/build-target`
turns it into a release for each runtime. Each target's README has its
mapping, its settings, and what was validated and what has never run:

- **reference**: `SKILL.md` itself, a Claude Code session on your machine
  that runs `cca` agents.
- **Archon**: [`targets/archon/`](./targets/archon/README.md), an Archon
  workflow pack.
- **Warp**: [`targets/warp/`](./targets/warp/README.md), a Warp Factories
  definition.
- **gh-aw**: [`targets/gh-aw/`](./targets/gh-aw/README.md), GitHub Agentic
  Workflows, which is a repository's `.github/`.

**Archon** has run end to end in a sandbox: real Archon and real Claude Code
agents on the local `claude` login, with a fake `gh` and a markdown tracker
(`targets/archon/test/README.md`). **Warp and gh-aw have never run on their
runtimes.** All three have their decisions tested offline (`tools/check-core`),
and their files pass each runtime's own validator or compiler where one exists
without an account.

The grades compare each target with the reference: **1:1**, **degraded**,
**missing**, or **not stated** where that target's README does not say. Each
target's README gives the reasons.

| capability | reference | Archon | Warp | gh-aw |
| --- | --- | --- | --- | --- |
| a stage per role, fresh context | a `cca` agent per stage | 1:1 | degraded | 1:1 |
| `fix` continues `review` | the same agent | 1:1 | 1:1 | 1:1 |
| the router decides without a model | `gate.sh`, `classify-draft.sh` | 1:1 | degraded | 1:1 |
| promote only on `ready` at the verdict's head | the tick | 1:1 | 1:1 | 1:1 |
| standing rules; no unfilled placeholder | the spawner | 1:1 | 1:1 | 1:1 |
| an agent starts only on the router's word | the tick spawns it | 1:1 | degraded | 1:1 |
| no model sees an untrusted comment | the shell gate filters first | 1:1 | degraded | degraded |
| the trust filter | `gate.sh` | 1:1 | 1:1 | 1:1 |
| the loop's own identity | the user's `gh` login | 1:1 (the user's `gh` login) | not stated | 1:1, not run (a GitHub App) |
| one log comment | `lo-log.sh` | 1:1 | 1:1 | degraded |
| the log writer writes only its own comment | the fix in `fix/trust-log-and-acks`, not on main yet | degraded | degraded | 1:1 |
| one agent per PR | the tick's own bookkeeping | degraded | degraded | 1:1, not run |
| a stage that leaves no evidence stops | the tick | 1:1 (in a run) | degraded (in a run) | 1:1 |
| a failed stage goes back to the router | the next tick | degraded | degraded | 1:1 |
| trigger: a comment | the 60 s shell gate | degraded | degraded | degraded |
| trigger: CI done | the shell gate | degraded | 1:1 | 1:1 for Actions CI |
| trigger: a ready ticket | the 60 s shell gate | degraded | degraded | degraded |
| the sweep | the tick | 1:1 | 1:1 | 1:1 |
| the tracker (Linear) | Linear's MCP | degraded | degraded | degraded |
| a draft PR before the code | the author opens it first | 1:1 | 1:1 | degraded |
| PR body edits as written | `gh pr edit` | 1:1 | 1:1 | degraded |
| CI on the agents' pushes | the user's token | 1:1 | not stated | 1:1, not run |
| the steward files a ticket | Linear's MCP | 1:1 | not stated | degraded |
| the steward starts the rework | a new agent | degraded | not stated | 1:1 |
| files an agent may change | any | not stated | not stated | degraded |
| split | `gh stack` | 1:1 | 1:1 | degraded |
| screenshots (a browser, an upload) | real Chrome, `gh-attach` | degraded | degraded | degraded |
| `REVIEW_COMMAND` | the session's review command | degraded | degraded | degraded |
| capacity: one agent per 2.5 GB | the tick | degraded | degraded | degraded |
| Step 2's order | the tick | degraded | degraded | degraded |
| a stranded ticket shown | the tick's report | 1:1 | not stated | degraded |
| pays with a Claude subscription | yes | 1:1 (the local `claude` login) | degraded (an API key) | degraded (an API key) |
| a merge channel | a person's order on Slack (`LO_SLACK_MERGE_EMAILS`) | missing | missing | missing |
| Step 5: report what landed | Step 5, "report and end" | missing | missing | missing |
| 2b, 2b2 on promoted PRs, 2e, restack, the `invalid` label | yes | missing | missing | missing |
