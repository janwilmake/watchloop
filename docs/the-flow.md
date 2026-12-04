# The flow's opinions

watchloop turns tickets into reviewed pull requests with no one watching.
It rests on a set of opinions about who may decide what, and which facts
count. This page is for an engineer deciding whether to adopt the flow or
port it: for each opinion, what it is, why, what it costs, and where it
lives.

## Words

- **the build flow**: tickets in, reviewed PRs out. **The customer flow**
  watches customers and drafts replies (opinion 14).
- **the reference**: the build flow's Claude Code skill at the repo root
  (`SKILL.md`, `gate.sh`, `lo-*.sh`) on `main`. It runs on real repos and
  tickets. The customer flow's reference is `runtime/customer`
  (opinion 14).
- **the user**: the person whose Claude Code session runs the reference.
- **the core**: the portable part of a flow, in `flows/` (and `checks/` for
  the build flow). **A target** is the build flow's core built for another
  runtime, in `targets/`.
- **the loop** picks the work and starts agents; **a tick** is one pass.
  In the reference, the tick is a model: the Claude Code session. On a
  target, **a run** is one start of the runtime's workflow, which may take
  several stages.
- **steps 2a–2s**: the reference's tick, in `SKILL.md`. Those named here:
  2a answers a person's comment, 2b re-drafts a promoted PR that broke, 2b2
  solves a conflict, 2c finishes the drafts (routes each one), and 2s
  answers Slack, where merge orders come in. The core's
  `draft-means-something` skill keeps the labels.
- **the base branch** (`LO_BASE`): the branch the loop's PRs merge into, its
  trunk. The default branch may be another one.
- **a stage**: one agent run with one job, such as implement, review, fix or
  rework. **The steward** is the targets' stage that answers a person's
  comment; in the reference, the tick answers them itself (2a).
- **a restack**: an agent that rebuilds the layers of a stack on top of a
  lower layer that changed. Only the reference has one.
- **the marker**: `🌙` in a PR body or comment, marking it as the loop's.
- **the log**: the one log comment per PR where the loop records what it did.
- **the router**: `checks/classify-draft.sh`. It reads a PR and prints a
  **state** (what the PR needs next, such as `needs-review` or `ready`) and
  the **head**, the commit it judged.
- **the gate**: `gate.sh`, the reference's 60-second shell probe. **The
  draft gates** are what a PR must pass to leave draft.
- **promote**: take a PR out of draft.
- **the merge channel**: where a person orders a merge. In the reference it
  is Slack; no target has one.
- **the permissions file** (`LO_PERMISSIONS`): the reference's file of who
  may order what. When it exists, it replaces the five `LO_SLACK_*_EMAILS`
  lists.

Opinions 1–5 say who decides and how a PR lands, 6–10 which facts count,
11–13 what bounds an agent, 14 covers the customer flow, and 15 keeps the
flow one source.

## 1. A person decides every merge

**What.** No agent merges or approves a PR. In the reference, the tick
merges, and only when a person names the PR in Slack: a person on the merge
list (`LO_SLACK_MERGE_EMAILS`) for the base branch. A merge into the
default branch, when that is not the base branch, needs a production order:
an explicit one, naming the PR, from a person in `LO_SLACK_PROD_EMAILS`,
who need not be on the merge list. When the permissions file exists, it
replaces those lists, and a person's mode in it decides what they may
order. One standing order is the exception: the loop merges the fix of a
small break of the base branch build without a per-PR order (`SKILL.md`
2s). In the core, "merge it" in a PR comment only gets an answer that
points to the merge channel.

A split is the one place an agent closes a PR: in the reference, the split
agent closes the original once the stack is up. On the targets, no agent
may close a PR, so the split agent leaves the original open with a `split`
entry that names the layers, and a person closes it.

**Why.** Author and reviewer are one model, so "no blockers left" is
evidence of care, not proof. In the reference the agents post as the
person's login; on any runtime, a PR comment's author proves nothing about
who ordered it.

**Cost.** Apart from the fix of a small build break, nothing merges without
a person's order. The targets have no merge channel, so they never merge,
and on them a person closes the original of every split.

**Where.** "Merge on a person's order" in
`flows/build/skills/draft-means-something/SKILL.md`.

## 2. Merge commits only, and the base is merged in

**What.** A merge is `gh pr merge --merge`: no squash, rebase, `--admin` or
`--delete-branch`. A conflict is solved by merging the base in, never by a
rebase or force-push. The core never merges a PR into the default branch
when that is not the base branch. The reference does so only on a
production order (opinion 1).
The router skips release PRs (from the base branch, or into the default
branch when that is not the base branch).

**Why.** A rebase rewrites what an open PR, its log entries (each names a
sha) and the layers above it point at.

**Cost.** A history of merge commits.

**Where.** Step 2b2 and "Merge on a person's order" in
`draft-means-something/SKILL.md`.

## 3. A PR stays a draft until the evidence promotes it

**What.** Every PR opens as a draft, before any code (on gh-aw, when the
agent ends). It leaves draft on
five draft gates: a `review` entry in the log newer than any `rework`
entry, a `fix` entry after that review, a screenshot when a user can see
the change, no conflict, and green CI on the head, including a named check
that proves CI ran. The router adds a few more, such as no unanswered
comment and no unpromoted layer below. No agent changes the draft state
of a PR it did not open: the loop promotes, and re-drafts before a
rework. On the targets,
the loop promotes only while the head is still the commit the router
judged. In the reference, a promoted PR that breaks goes back to draft; the
targets leave it promoted.

**Why.** A draft means "the loop is still on it", a ready PR "a person must
look".

**Cost.** A PR can wait on a check a person would wave through. The
screenshot gate needs a real browser, which no target fully has.

**Where.** Step 2c in `draft-means-something/SKILL.md`.

## 4. A fresh context reviews every PR, then makes one fix pass

**What.** One agent writes the code and stops. A second, sharing no session
or notes with it, reviews the diff, logs the review, then makes exactly one
fix pass. A `rework` entry after the review sends the PR back to a full
review.

**Why.** An author re-reads its diff with the intent it meant, not the
intent it wrote. One pass, because self-review does not converge.

**Cost.** At least two agent runs per PR, and blockers may be left; the
`fix` entry counts them. On Warp, a second review of a PR in one run
continues the first review's conversation.

**Where.** `flows/build/briefs/review.md`.

## 5. A PR is split only where a reviewer names the seam

**What.** A PR goes to `needs-split` only when a reviewer says it cannot be
reviewed in one sitting and names the seam, never on a line count. The
layers form a GitHub stack, promoted bottom-up.

**Why.** Whether a diff can be reviewed in one sitting is a reviewer's call.

**Cost.** Stacks need `gh stack` and a restack. No target has the restack,
so on the targets a stack whose lower layer changes waits for a person.
gh-aw allows 4 layers. On the targets a person closes the original PR
(opinion 1).

**Where.** "Stacks" in `draft-means-something/SKILL.md`.

## 6. A program decides whether there is work; on the targets, the route too

**What.** A program decides what happens next. In the reference, the gate
decides whether there is work, and wakes the tick's model only then; that
model routes each draft by 2c. On the targets, the router picks the stage,
and `checks/pr-gate.sh` decides which PRs and comments the loop may act on.
A target runs a pinned copy, never the PR's own.

**Why.** A model that routes can be talked into a route; a program that only
reads the PR cannot. Same evidence, same verdict, testable offline. In the
reference, a night with no work costs no model turn. The pin stops a PR from
being judged by its own edit of the router.

**Cost.** Every rule is code, and GitHub's quirks make it long. On Warp a
model, the foreman, relays the router's answer, so only the budget bounds a
wrong route.

**Where.** `checks/README.md`.

## 7. A failed read means do nothing

**What.** When GitHub cannot be read, the router answers `unknown` (exit 3).
A caller never acts on it, and never falls back to an older verdict. The
loop, in the reference too, promotes, re-drafts and merges nothing on state
it could not read fresh.

**Why.** Acting on a stale read is how a PR gets promoted past a red check.

**Cost.** A GitHub outage stops all PR work.

**Where.** "When the forge cannot be read" in
`draft-means-something/SKILL.md`.

## 8. The log is the record

**What.** One log comment per PR. Each agent action is one collapsed entry;
promoting and re-drafting write nothing, since the draft flag is the record.
No tick keeps anything in its head. In the reference, the claim is the
ticket status, the work is in the tick's caches, and which agents are
running is read from their lock files. In the core, the claim is the
ticket status, and the rest is the log and the draft flag. The router reads only log comments by
`LO_LOG_AUTHORS` logins, drops forged entries, and answers `needs-human` if
anyone else ever edited the log. Every writer (the reference `lo-log.sh`,
which Archon and Warp run, and gh-aw's port of it) writes only into the
loop's own log comment, and escapes what it quotes so that no quoted line
reads as an entry marker.

**Why.** A person stops reading a PR with five machine comments. State on
GitHub lets any tick be interrupted and any runtime resume any PR. The draft
gates trust the log, so it must be trustworthy.

**Cost.** Anyone with write access can delete the log, and every record in
it. gh-aw writes the log after the agent ends, because its outputs strip
HTML comments. On Warp, each run also leaves a lease comment of the loop's
on the PR, so a PR there carries more than one comment of the loop's
(opinion 12).

**Where.** `flows/build/skills/one-log-comment/SKILL.md`.

## 9. Every comment from a trusted person gets an answer

**What.** An unanswered comment is a comment or review on one of the loop's
PRs, from the last 14 days and after `LO_FEEDBACK_SINCE`, with no `ack:<id>`
for it in the log. Each gets one `human` entry that quotes it, even when it
needs no work. An open PR is reworked when the comment asks for a change;
on a merged or closed one, such a comment becomes a ticket. In the
reference, the tick re-drafts the PR, writes the entry and starts the
rework in one pass (2a). On the targets, the entry of a comment sent to
rework is written by the runtime, never the steward, and only when its
rework is about to run: on Archon and Warp once the PR is back in draft,
on gh-aw when the rework run starts. When that does not happen, the
comment stays unanswered and the next pass takes it up again:

- on Archon and Warp, a `note` says why: the PR is not open, the re-draft
  failed, the steward named no unanswered comment, or (Warp) another run
  holds the PR. A PR that is not the loop's gets nothing;
- on gh-aw, the steward's `verdict` job writes the `note` when it refuses
  a rework. A rework run refused at its start writes no ack and no note;
  one that waited past its lease leaves an `Expired` record.

The reference and the router count the logins in `LO_FEEDBACK_LOGINS`, or
else the repo's owners, members and collaborators. In the reference, the
router and Archon, a comment is the loop's own only when the loop's login
wrote it with a `🌙` outside a quote and outside fenced code. On Warp and
gh-aw, every comment by the loop's login is its own, so a person's comment
from that login asks nothing: give the loop a login of its own.

In the reference, feedback outranks all other work; the targets loosen
that order.

**Why.** The interface is a ticket and a PR comment, so the comment has to
work. Trust by login stops a stranger on a public repo from steering an
agent.

**Cost.** A comment leaves the 14-day window without any GitHub event, so
a runtime must also classify on a schedule, not only on events. Anyone
outside the repo's owners, members and collaborators, such as a client who
comments, steers nothing. Setting `LO_FEEDBACK_LOGINS`
replaces that group, so list everyone who should count. Without it, the
gate's notes line counts the comments the group left out, and in the
targets `pr-gate.sh` says the same in the run's log.

**Where.** `JQ_FEEDBACK`, byte for byte the same in `classify-draft.sh` and
`pr-gate.sh`; `checks/test/feedback-cross.py`.

## 10. A stuck record can only hold a PR

**What.** On the targets, a stage that leaves no new evidence (no push, no
log entry other than a note, no trusted comment, no body edit) gets the PR
recorded as stuck at that state, and no run sends it there again until the
evidence changes. Only new evidence releases a PR.

- Warp and gh-aw keep the record as a note in the log, keyed by a checksum
  of the evidence. A later record adds a state, never removes one.
- Archon keeps one file per PR in its state folder. The next record
  overwrites it, so it holds the newest state only.

**Why.** On Warp, `pr-gate.sh` has no secret an agent lacks: both write as
one login, so an agent could forge any record. So the log record fails
closed: a forged one can stop work on a PR, but never free one. gh-aw's
agents have a read-only token, and the job that writes their log entries
drops any summary that reads as a record, so there the rule is a second
line.

**Cost.** A stuck PR waits for a person or a push.

**Where.** The header of `checks/pr-gate.sh`.

## 11. Budgets bound retries, but not every chain

**What.** The router gives a red required check two CI-fix tries per head,
then answers `needs-human` (the header of `checks/classify-draft.sh`). The
reference has the same rule (`SKILL.md` 2b). A fix agent that pushes makes
a new head, and the count starts over there, so the cap does not bound a
chain of pushing fixes. What does:

- the reference: only capacity, set by free memory;
- Archon: 12 passes per run (`MAX_PASSES`), and nothing across runs;
- Warp: 5 dispatches of one state in 24 hours, at any head;
- gh-aw: nothing, since its budget and day cap count per key (the head,
  plus the comments it must answer), which a push changes.

**Why.** A stage that fails the same way would otherwise run all night.

**Cost.** A third try at one head waits for a person. On the reference,
Archon and gh-aw, a CI fix that keeps pushing keeps running.

**Where.** `pr-gate.sh lease`; `targets/warp/README.md`;
`targets/gh-aw/README.md`.

## 12. One agent per PR, and the tracker is the claim

**What.** One agent works on a PR at a time. A ticket is claimed on the
tracker before its agent starts; if that write fails, nothing starts. The
loop takes only `Todo` tickets assigned to the two configured assignees
(`LO_TIER1`, `LO_TIER2`); unassigned tickets and `Backlog` are off by
default.

**Why.** A second agent would fight the first. A name on a ticket in a ready
column is a person deciding it is ready.

**Cost.** The reference's lock is the agent's lock file. Each target builds
its own: a hold file (Archon), a lease comment (Warp), a concurrency group
(gh-aw).

**Where.** `flows/build/skills/ticket-intake/SKILL.md`.

## 13. One spawner, with standing rules no prompt can loosen

**What.** Every coding agent starts through one spawner, which appends the
standing rules: never write to production, merge, push to the base branch,
force-push, change the draft state of a PR the agent did not open, or touch
`.env`, and leave no background process. Coding agents get no web fetch, web
search or customer send; `curl` in the shell stays. On Archon, the two web
tools are denied on every agent node, and that no claude.ai connector loads
rests on Claude Code honouring `strictMcpConfig`, which is not proven. On
Warp, the ban sits in managed settings that the harness is not proven to
read. Two tasks get their own version of the rule on force-pushes and draft
state: a restack may force-push its stack's layers, and the agent on a
person's adopted PR leaves its draft state as it found it. The targets
append the rules to every stage, the steward's too. No agent changes a
draft state, and no prompt asks one to. The reference's tick re-drafts.
Archon and gh-aw do it in a step with no model. On Warp, the foreman (a
model) runs `wl redraft`, which reads the PR again.

**Why.** No single prompt should widen what an agent may do. A ticket may
carry a customer's words.

**Cost.** Reference coding agents still skip permissions, since they need
`npm`, `git push` and a browser, and `curl` stays. This narrows the agent;
it does not close it.

**Where.** `lo-spawn.sh`; `flows/build/briefs/standing-rules.md`.

## 14. The customer flow drafts; a person orders every send

**What.** The customer flow watches each customer's email, chat, calls and
tickets, and writes reply drafts. It sends one only when the user orders it.
Code, not the model, computes **Late** (an item past its deadline) and the
**trust moves** (a personal next step, such as a call or a visit). A
customer's name, address and words stay in the local ledger, never in a
ticket, PR, log or chat message. The one exception is a team task board that
an adapter syncs to, which holds the name and the item.

**Why.** A sent message cannot be taken back, and customer text is the
likeliest place for an instruction that is not the user's.

**Cost.** The user reads every draft. The core pins its restated rules to
three files' sha256, so any change there stops the extraction.

**Where.** "Rules" in `flows/customer/FLOW.md`.

## 15. One source, extracted rather than rewritten

**What.** Each flow has one source: its `SKILL.md`, plus the spawner, the log
writer and the customer README for a few passages. `tools/extract-core` cuts
the core out by anchor text and marks text the reference lacks. Every
source line must be core or runtime, so a new rule forces a choice.
`flows/build/flow.yaml` is the build flow as data; `tools/build-target`
makes each target from it, and `tools/check-core` fails when anything
generated is stale.

**Why.** Two copies of a rule drift.

**Cost.** A moved anchor stops the extraction until someone decides. It is a
lot of tooling for two flows, only one of which has targets.

**Where.** `tools/`; `runtime/upstream.txt`.

## Runtimes

[`TARGETS.md`](../TARGETS.md) grades each target against the reference:
**1:1**, **degraded**, **missing**, or **not run** (built and tested, never
run on its runtime).

- **The reference** is the baseline. Only it has a merge channel, the
  end-of-tick report, capacity by memory, real Chrome, and the steps
  `flow.yaml` lists under `not_in_flow`, such as re-drafting a promoted PR.
- **Archon** keeps the router, a fresh context per stage, the log, and the
  local `claude` login. Triggers become polls, capacity becomes fixed pools.
  It runs the reference `lo-log.sh`.
- **Warp** keeps the stages and the log. A model, the foreman, relays the
  router's answer and sees each event before `pr-gate.sh` checks it; only
  `feedback_logins` comments start a run. It pays with an API key and Warp
  credits.
- **gh-aw** keeps the router and a fresh context per stage. The PR and its
  log entries appear only after the agent ends. It pays with an API key.

All three use `targets/shared/tracker-linear`, tested against a stub only.

What ran:

- **Archon** ran end to end in a local sandbox, with real Claude Code
  agents, a fake `gh` and a markdown tracker, on an earlier pack and router.
  It was not repeated.
- **Warp has never run on Warp.** Its validator accepts the definition.
- **gh-aw has never run on GitHub.** `gh aw compile` passes. actionlint,
  run once by hand and not in CI, passes apart from three kinds of finding
  in what gh-aw itself generates.
- **CI** (`.github/workflows/ci.yml`) runs the offline suites and the
  customer-watch tests. Its first runs, on PR #43, passed. It runs no
  target on its runtime.

These offline tests show that the code agrees with itself and with recorded
replies, not that the runtimes behave as their docs say.
