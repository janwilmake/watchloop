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

**Archon** has run end to end in a sandbox, with an earlier build of the
pack and a `classify-draft.sh` from before the rework rule (the run's pinned
`core_dir`): real Archon and real Claude Code agents on the local `claude`
login, with a fake `gh` and a markdown tracker
(`targets/archon/test/README.md`). `pr-gate.sh` and the denied tools changed
after that run, and it was not repeated; the offline tests
(`gate-cases.py`, and `replay.sh`) cover the current pack. **Warp and gh-aw have never run on their
runtimes**: that needs an account (Warp Factories is early access), an
Anthropic API key, and for gh-aw a GitHub App and a test repository. All three
have their decisions tested offline (`tools/check-core`), and their files pass
each runtime's own validator or compiler where one runs without an account:
Warp's validation service, and `gh aw compile` with actionlint.

Each target ships its own copies of the shared scripts (`pr-gate.sh`,
`classify-draft.sh`, `tracker-linear`, a `lo-log.sh` port) and of the
skills, and gh-aw its compiled `.lock.yml` files. Those copies are generated
by `tools/build-target` and checked by its `--check`: edit only the sources
(`checks/`, `targets/shared/`, `flows/`, a target's own `src/`, or the port
files), never a copy.

The grades compare each target with the reference: **1:1**, **degraded** or
**missing**. **Not run** marks a 1:1 that is built and tested offline but has
never run on that runtime. The words in parentheses say how; each target's
README gives the reasons.

| capability | reference | Archon | Warp | gh-aw |
| --- | --- | --- | --- | --- |
| a stage per role, fresh context | a `cca` agent per stage | 1:1 | degraded (a second `review` of a PR in one work item continues the worker's conversation) | 1:1 |
| `fix` continues `review` | the same agent | 1:1 | 1:1 | 1:1 |
| the router decides without a model | `gate.sh`, `classify-draft.sh` | 1:1 | degraded (the foreman, a model, runs `wl classify` and copies its answer) | 1:1 |
| promote only on `ready` at the verdict's head | the tick | 1:1 | 1:1 | 1:1 |
| standing rules; no unfilled placeholder | the spawner | 1:1 | 1:1 | 1:1 |
| an agent starts only on the router's word | the tick spawns it | 1:1 | degraded (the foreman routes; the budget bounds a wrong route) | 1:1 |
| no model sees an untrusted comment | the shell gate filters first | 1:1 | degraded (the foreman receives each event) | degraded (a private repository's integrity filter passes everything) |
| the trust filter | `gate.sh` | 1:1 | 1:1 | 1:1 |
| the loop's own identity | the user's `gh` login | 1:1 (the user's `gh` login) | 1:1, not run (a GitHub account for the loop alone; with `EXECUTOR`, Warp's GitHub App, which other Warp runs may share) | 1:1, not run (a GitHub App) |
| one log comment | `lo-log.sh` | 1:1 | 1:1 | degraded (a job writes it after the agent ends) |
| the log writer writes only its own comment | `lo-log.sh` with the fix on `fix/trust-log-and-acks` (7d515ab, #37, the stack's last change to `lo-log.sh`), not on main yet | degraded until that fix is on main (it runs the pinned checkout's `lo-log.sh`) | 1:1 (its copy of 7d515ab's `lo-log.sh`: no temp file, nothing deleted) | 1:1 (its own port of the fix, which reads each write back and keeps its work files in one reused folder that nothing deletes) |
| one agent per PR | the tick's own bookkeeping | degraded (a hold file of the pack's own) | degraded (a lease in a PR comment) | 1:1, not run |
| a stage that leaves no evidence stops | the tick | 1:1 (seen within a run; the record holds across runs) | 1:1 (the lease's dispatch lines, also when the run died) | 1:1 |
| a failed stage goes back to the router | the next tick | degraded (a failed start is fired again the next hour) | 1:1 (the failure edge goes to `classify`) | 1:1 |
| threat detection on the agent's writes | none | none, as the reference | none, as the reference | more than the reference: it blocks every write |
| trigger: a comment | the 60 s shell gate | degraded (a 60 s poll) | degraded (the 30-minute sweep; events only from `feedback_logins`) | degraded (`issue_comment`; a review only by the sweep) |
| trigger: CI done | the shell gate | degraded (the 30-minute sweep) | 1:1 (`check_suite_completed`) | 1:1 for Actions CI |
| trigger: a ready ticket | the 60 s shell gate | degraded (a 60 s poll) | degraded (an event only: a missed one waits) | degraded (the 30-minute cron) |
| the sweep | the tick | 1:1 | 1:1 | 1:1 |
| the tracker (Linear) | Linear's MCP | degraded (`tracker-linear`, against a stub only) | degraded (`tracker-linear`, against a stub only) | degraded (`tracker-linear`, against a stub only) |
| a draft PR before the code | the author opens it first | 1:1 | 1:1 | degraded (the PR opens when the agent ends) |
| PR body edits as written | `gh pr edit` | 1:1 | 1:1 | degraded (sanitized) |
| merge the base | a merge commit | 1:1 | 1:1 | 1:1, not run |
| CI on the agents' pushes | the user's token | 1:1 (the user's token) | 1:1, not run (`checks-completed` assumes the factory's pushes start check suites) | 1:1, not run |
| files an agent may change | any | 1:1 (any: only commands are denied) | 1:1 (any: only commands are denied) | degraded (dot folders, `CLAUDE.md` and the other protected files are never pushed) |
| the steward files a ticket | Linear's MCP | 1:1 (the `tracker` command) | 1:1 (`wl tracker`; `steer` holds the Linear key) | degraded (duplicates checked by exact title only) |
| the steward starts the rework | a new agent | degraded (the next node, not a new agent) | degraded (the foreman starts the `rework` stage) | 1:1 |
| split | `gh stack` | 1:1 | 1:1 | degraded (at most 4 layers) |
| screenshots (a browser, an upload) | real Chrome, `gh-attach` | degraded | degraded | degraded |
| `REVIEW_COMMAND` | the session's review command | degraded | degraded | degraded |
| capacity: one agent per 2.5 GB | the tick | degraded (2 tickets and 4 PRs at once) | degraded (Warp's own scheduling) | degraded (Actions runners) |
| Step 2's order | the tick | degraded | degraded | degraded |
| a stranded ticket shown | the tick's report | 1:1 (`archon workflow attention`) | degraded (the run ends at `no-pr`; only Warp's run list shows it) | degraded (a warning, not a report) |
| pays with a Claude subscription | yes | 1:1 (the local `claude` login) | degraded (an API key; the foreman on Warp's credits) | degraded (an API key) |
| a merge channel | a person's order on Slack (`LO_SLACK_MERGE_EMAILS`) | missing | missing | missing |
| Step 5: report what landed | Step 5, "report and end" | missing | missing | missing |
| 2b, 2b2 on promoted PRs, 2e, restack, the `invalid` label | yes | missing | missing | missing |
