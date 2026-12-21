# The flow's opinions

watchloop turns tickets into reviewed pull requests with no one watching.
It rests on a set of opinions about who may decide what, and which facts
count. This page is for an engineer deciding whether to adopt the flow or
port it: for each opinion, what it is, why, what it costs, and where it
lives. How each runtime carries an opinion out is not repeated here: where
a target differs, the opinion names the [`TARGETS.md`](../TARGETS.md) row
that grades it, and the target's README gives the detail.

## Words

- **the build flow**: tickets in, reviewed PRs out. **The customer flow**
  watches customers and drafts replies (opinion 14).
- **the reference**: the build flow's Claude Code skill at the repo root
  (`SKILL.md`, `gate.sh`, `lo-*.sh`) on `main`. It runs on real repos and
  tickets. The customer flow's reference is `runtime/customer`.
- **the user**: the person whose Claude Code session runs the reference.
- **the core**: the portable part of a flow, in `flows/` (and `checks/` for
  the build flow). **A target** is the build flow's core built for another
  runtime, in `targets/`: Archon, Warp or gh-aw.
- **the loop** picks the work and starts agents; **a tick** is one pass of
  the reference. The tick is a model: the Claude Code session. On a target,
  **a run** is one start of the runtime's workflow, which may hold several
  stages.
- **step 2's parts**: the reference's tick works through labelled parts of
  its step 2, in `SKILL.md` and its `references/` (2a, 2s, 2t, 2i, 2m, 2b, 2r, 2b2, 2c, 2e, 2d, in
  that order); the core's skills keep the labels. Those named here: 2a
  answers a person's comment, 2s answers Slack, where merge orders come in,
  2b re-drafts a promoted PR that broke, 2b2 solves a conflict, 2c finishes
  the drafts, and 2e looks after adopted PRs.
- **the base branch** (`LO_BASE`): the branch the loop's PRs merge into. The
  default branch may be another one.
- **a stage**: one agent session with one job, such as implement, review,
  fix or rework. **The steward** is the targets' stage that answers a person's
  comment; in the reference, the tick answers them itself.
- **an adopted PR**: a person's own PR that the loop looks after without
  owning it (2e). It never promotes, re-drafts, merges or closes one.
- **a restack**: the reference's agent for a finished stack that cannot
  merge. It rebases the layers onto each other and force-pushes them. The
  targets have none.
- **the marker**: `🌙` in a PR body or comment, marking it as the loop's.
- **the log**: the one log comment per PR where the loop records what it did.
- **the head**: a PR's newest commit.
- **the router**: `checks/classify-draft.sh`. It reads a PR and prints a
  **state** (what the PR needs next, such as `needs-review` or `ready`) and
  the head it judged.
- **the gate**: `gate.sh`, the reference's 60-second shell probe. **The
  draft gates** are what a PR must pass to leave draft.
- **promote**: take a PR out of draft. **Re-draft**: put it back.
- **the merge channel**: where a person orders a merge. In the reference it
  is Slack; no target has one. **The merge list** (`LO_SLACK_MERGE_EMAILS`):
  the people whose order in Slack merges a PR into the base branch.
- **the log writer**: `lo-log.sh`, the one script that writes the log (gh-aw
  runs a port of it).

Opinions 1–5 say who decides and how a PR lands, 6–10 which facts count,
11–13 what bounds an agent, 14 covers the customer flow, and 15 keeps the
flow one source.

## 1. A person decides every merge

**What.** No agent merges or approves a PR. In the reference, the tick
merges only when a person on the merge list names the PR in Slack. A merge
into the default branch, when that is not the base branch, needs an
explicit production order naming the PR. When the permissions file
(`LO_PERMISSIONS`) exists, it replaces those lists. One standing order is
the exception: the loop merges the fix of a small break of the base
branch's build without a per-PR order (2s). In the core, "merge it" in a PR
comment only gets an answer that points to the merge channel. The one PR
an agent closes is the original of a split, in the reference only.

**Why.** Author and reviewer are one model, so "no blockers left" is
evidence of care, not proof. A PR comment's author proves nothing about who
ordered it: in the reference the agents post as the person's login.

**Cost.** Apart from that build fix, nothing merges without a person's
order. The targets have no merge channel, so they never merge, and a person
closes the original of every split (TARGETS.md, "split").

**Where.** "Merge on a person's order" in
`flows/build/skills/draft-means-something/SKILL.md`.

## 2. Merge commits only, and the base is merged in

**What.** A merge is `gh pr merge --merge`: no squash, rebase, `--admin` or
`--delete-branch`. A conflict is solved by merging the base in. No rebase or
force-push on a branch with an open PR, except a restack (opinion 5). The core never merges
into the default branch when that is not the base branch. The router skips
release PRs.

**Why.** A rebase rewrites what an open PR, its log entries (each names a
sha) and the layers above it point at.

**Cost.** A history of merge commits.

**Where.** 2b2 and "Merge on a person's order" in
`draft-means-something/SKILL.md`.

## 3. A PR stays a draft until the evidence promotes it

**What.** Every PR opens as a draft, before any code (TARGETS.md, "a draft
PR before the code"). It leaves draft on
five draft gates: a `review` entry in the log newer than any `rework`
entry, a `fix` entry after that review, a screenshot when a user can see
the change, no conflict, and green CI on the head, including a named check
that proves CI ran. The router adds a few, such as no unanswered comment
and no unpromoted layer below. Only the loop promotes. A PR goes back to
draft before a rework (opinion 9). In
the reference, a promoted PR that breaks goes back to draft (2b); the
targets leave it promoted.

**Why.** A draft means "the loop is still on it", a ready PR "a person must
look".

**Cost.** A PR can wait on a check a person would wave through. The
screenshot gate needs a real browser, which no target fully has.

**Where.** 2c in `draft-means-something/SKILL.md`; TARGETS.md, "promote
only on `ready` at the verdict's head".

## 4. A fresh context reviews every PR, then makes one fix pass

**What.** One agent writes the code and stops. A second, sharing no session
or notes with it, reviews the diff, logs the review, then makes exactly one
fix pass. A `rework` entry after the review sends the PR back to a full
review.

**Why.** An author re-reads its diff with the intent it meant, not the
intent it wrote. One pass, because self-review does not converge.

**Cost.** At least two agent sessions per PR, and blockers may be left; the
`fix` entry counts them.

**Where.** `flows/build/briefs/review.md`; TARGETS.md, "a stage per role,
fresh context".

## 5. A PR is split only where a reviewer names the seam

**What.** A PR goes to `needs-split` only when a reviewer says it cannot be
reviewed in one sitting and names the seam, never on a line count. The
layers form a GitHub stack, promoted bottom-up. A finished stack that
cannot merge gets a restack.

**Why.** Whether a diff can be reviewed in one sitting is a reviewer's call.

**Cost.** Stacks need `gh stack`. The targets have no restack: a draft layer
that conflicts gets the base merged in, like any draft, and a finished
stack that cannot merge waits for a person. How each target handles the
original PR is in TARGETS.md, "split".

**Where.** "Stacks" in `draft-means-something/SKILL.md`.

## 6. A program decides whether there is work; on the targets, the route too

**What.** In the reference, the gate decides whether there is work, and
starts a full tick only then; the tick's model routes each draft by 2c. On
the targets, the router picks the stage, and `checks/pr-gate.sh` decides
which PRs and comments the loop may act on. A target runs a pinned copy of
both, never the PR's own.

**Why.** A model that routes can be talked into a route; a program that only
reads the PR cannot. Same evidence, same verdict, testable offline. In the
reference, a night with no work costs only a short model turn every 40
minutes to re-arm the waiter (`LO_WAIT_MAX`), plus the hourly safety-net
tick, never a full tick.

**Cost.** Every rule is code, and GitHub's quirks make it long. Where a
model still relays the route, TARGETS.md, "the route to a PR's next stage",
says so.

**Where.** `checks/README.md`.

## 7. A failed read means do nothing

**What.** When GitHub cannot be read, the router answers `unknown` (exit 3).
A caller never acts on it, and never falls back to an older verdict. The
loop promotes, re-drafts and merges nothing on state it could not read
fresh.

**Why.** Acting on a stale read is how a PR gets promoted past a red check.

**Cost.** A GitHub outage stops all PR work.

**Where.** "When the forge cannot be read" in
`draft-means-something/SKILL.md`.

## 8. The log is the record

**What.** One log comment per PR. Each agent action is one collapsed entry;
promoting and re-drafting write nothing, since the draft state is the
record. The claim is the ticket status; the rest is the log and the draft
state. The
router reads only log comments by `LO_LOG_AUTHORS` logins, drops forged
entries, and answers `needs-human` if anyone else ever edited the log. The
log writer writes only into the loop's own log comment, and escapes what it
quotes so that no quoted line reads as an entry marker.

**Why.** A person stops reading a PR with five machine comments. State on
GitHub lets any tick be interrupted and any runtime resume any PR. The draft
gates trust the log, so it must be trustworthy.

**Cost.** Anyone with write access can delete the log, and every record in
it. Where a target writes it late or adds comments of its own, TARGETS.md
says so ("one log comment", "one agent per PR").

**Where.** `flows/build/skills/one-log-comment/SKILL.md`.

## 9. Every comment from a trusted person gets an answer

**What.** An unanswered comment is a comment or review on one of the loop's
PRs, from the last 14 days and after `LO_FEEDBACK_SINCE`, with no `ack:<id>`
for it in the log. Each gets one `human` entry that quotes it, even when it
needs no work. An open PR is re-drafted and reworked when the comment asks
for a change; on a merged or closed one, such a comment becomes a ticket.
In the reference, the tick writes the `human` entry and re-drafts even when
no agent slot is free: neither needs an agent. The rework starts only if a
slot is free on that tick, and nothing records that it is still owed: the
entry answers the comment (only an `invalid` label keeps such a record).
On the targets, when the rework cannot start, the comment stays
unanswered and the next pass takes it up again; who writes the entry, and
when, differs by target (TARGETS.md, "a request routed to rework").

Trusted means a login in `LO_FEEDBACK_LOGINS`, or else the repo's owners,
members and collaborators. A comment by the loop's own login is its own,
not a request, when it carries a `🌙` outside a quoted line (`gate.sh`).
The router and Archon also ignore a `🌙` inside fenced code; Warp and gh-aw
count every comment by the loop's login as its own, so give the loop a
login of its own.

In the reference, feedback, with Slack, comes before all other work; the
targets loosen that order (TARGETS.md, "Step 2's order").

**Why.** The interface is a ticket and a PR comment, so the comment has to
work. Trust by login stops a stranger on a public repo from steering an
agent.

**Cost.** A comment leaves the 14-day window without any GitHub event, so
a runtime must also classify on a schedule. A client who comments steers
nothing. Setting `LO_FEEDBACK_LOGINS` replaces the default group, so list
everyone who should count; without it, the gate and `pr-gate.sh` count the
comments the group left out. On gh-aw a comment goes through the router, so
the loop answers no comment on a PR the router holds as `needs-human` (a
finished split, an edited log, a log whose edit history was not read whole)
until a person acts (TARGETS.md, "trigger: a comment").

**Where.** 2a in `one-log-comment/SKILL.md`; `JQ_FEEDBACK`, byte for byte
the same in `classify-draft.sh` and `pr-gate.sh`.

## 10. A stuck record can only hold a PR

**What.** On the targets, a stage that leaves no new evidence (no push, no
log entry other than a note, no trusted comment, no body edit) gets the PR
recorded as stuck at that state, and no run sends it there again until the
evidence changes. Only new evidence releases a PR. A record that an agent
could forge can stop work on a PR, never free one.

**Why.** Where an agent writes as the same login as the loop, it could
forge any record, so the record must fail closed.

**Cost.** A stuck PR waits for a person or a push. Where each target keeps
the record: TARGETS.md, "a stage that leaves no evidence stops".

**Where.** The header of `checks/pr-gate.sh`.

## 11. Budgets bound retries, but not every chain

**What.** The router gives a red required check two CI-fix tries per head,
then answers `needs-human`, as 2b does. A CI fix that pushes makes a new
head, which starts with that fix's own `ci` entry: one try spent. So the
cap does not bound a chain of fixes that keep pushing; a target's own
budget may (each target's README).

**Why.** A stage that fails the same way would otherwise run all night.

**Cost.** A third try at one head waits for a person, and a CI fix that
keeps pushing keeps running in the reference.

**Where.** The header of `checks/classify-draft.sh`.

## 12. One agent per PR, and the tracker is the claim

**What.** One agent works on a PR at a time. A ticket is claimed on the
tracker before its agent starts; if that write fails, nothing starts. The
loop takes only `Todo` tickets assigned to the two configured assignees;
unassigned tickets and `Backlog` are off by default.

**Why.** A second agent would fight the first. A name on a ticket in a ready
column is a person deciding it is ready.

**Cost.** Each runtime needs a lock of its own (TARGETS.md, "one agent per
PR").

**Where.** `flows/build/skills/ticket-intake/SKILL.md`.

## 13. One spawner, with standing rules no prompt can loosen

**What.** Every coding agent starts through one spawner, which appends the
standing rules: never write to production, merge, push to the base branch,
force-push, change the draft state of a PR the agent did not open, or touch
`.env`, and leave no background process. Coding agents get no web fetch, web
search or customer send. A few tasks get their own second rule: a restack
may force-push its stack's layers, the agent on an adopted PR leaves its
draft state as it found it, and on the targets the steward may re-draft the
one PR it answers. On the targets, the build refuses any agent text that
tells an agent to promote, close or merge a PR.

**Why.** No single prompt should widen what an agent may do. A ticket may
carry a customer's words.

**Cost.** Coding agents still run with wide permissions, since they need
`npm`, `git push` and a browser, and `curl` stays. This narrows the agent;
it does not close it. How each runtime denies tools, and what is not proven
there, is in its README.

**Where.** `lo-spawn.sh`; `flows/build/briefs/standing-rules.md`.

## 14. The customer flow drafts; a person orders every send

**What.** The customer flow watches each customer's email, chat, calls and
tickets, and writes reply drafts. It sends one only when the user orders it.
Code, not the model, computes **Late** (an item past its deadline) and the
**trust moves** (a personal next step, such as a call or a visit). A
customer's name, address and words stay in the local ledger, never in a
ticket, PR, log or chat message. The one exception is a team task board that
an adapter (the code that reads and drafts in one system of record) syncs
to, which holds the name and the item.

**Why.** A sent message cannot be taken back, and customer text is the
likeliest place for an instruction that is not the user's.

**Cost.** The user reads every draft. The core pins its restated rules to
three files' sha256, so any change there stops the extraction.

**Where.** "Rules" in `flows/customer/FLOW.md`.

## 15. One source, extracted rather than rewritten

**What.** Each flow has one source: its `SKILL.md` (for the build flow, with its `references/`), plus the spawner, the log
writer and the customer README for a few passages. `tools/extract-core` cuts
the core out by anchor text and marks text the reference lacks. Every
content line of `SKILL.md` and its references must be core or runtime, so a new rule forces a
choice.
`flows/build/flow.yaml` is the build flow as data; `tools/build-target`
makes each target from it, and `tools/check-core` fails when anything
generated is stale.

**Why.** Two copies of a rule drift.

**Cost.** A moved anchor stops the extraction until someone decides. It is a
lot of tooling for two flows, only one of which has targets.

**Where.** `tools/`; `runtime/upstream.txt`.

## Runtimes

[`TARGETS.md`](../TARGETS.md) grades each target against the reference:
**1:1**, **degraded** or **missing**, and in a few rows "none, as the
reference" or "more than the reference". Every Warp and gh-aw grade rests on
offline tests, since neither has run on its runtime; **not run** marks the
rows that depend on the runtime itself.

- **The reference** is the baseline. Only it has a merge channel, the
  end-of-tick report, capacity by memory, real Chrome, and the steps
  `flow.yaml` lists under `not_in_flow`, such as re-drafting a promoted PR.
- **Archon** keeps the router, a fresh context per stage, the log, and the
  local `claude` login. Triggers become polls, capacity becomes fixed pools.
- **Warp** keeps the stages and the log. A model, the foreman, relays the
  router's answer. It pays with an API key and Warp credits.
- **gh-aw** keeps the router and a fresh context per stage. The PR and its
  log entries appear only after the agent ends. It pays with an API key.

What ran:

- **Archon** ran end to end in a local sandbox, with real Claude Code
  agents, a fake `gh` and a markdown tracker, on an earlier version of its
  workflows and router. It was not repeated.
- **Warp has never run on Warp.** Its validator accepts the definition.
- **gh-aw has never run on GitHub.** `gh aw compile` passes. actionlint,
  run once by hand and not in CI, passes apart from three kinds of finding
  in what gh-aw itself generates.
- **CI** (`.github/workflows/ci.yml`) runs the offline suites and the
  customer-watch tests. It runs no target on its runtime.
- The Linear tracker client all three targets use is tested against a stub
  only.

These offline tests show that the code agrees with itself and with recorded
replies, not that the runtimes behave as their docs say.
