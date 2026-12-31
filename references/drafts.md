# De-gate, conflicts, drafts, stacks and adopted PRs (2b, 2b2, 2c, 2e)

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

## A stale board, `STACK` and `RESTACK` (Step 1)

When the board cannot be read, the probe uses the last good one while it is
younger than `LO_PR_CACHE_MAX`. Each line taken from it (`INVALID`, `DRAFTS`,
`STACK`, `RESTACK`, `ADOPT`) ends in `(stale Nm)`, `REGATE` is left out, and
`TODO-CANDIDATES` is deduped against that board. With no usable board the PR
lines are left out. Linear, Slack, the inbox, `SCHEDULES-DUE` and `SWEEP-DUE`
run as usual.

**`STACK`** — sort the layers bottom-up by their `base` and review and promote
them in that order.

**`RESTACK`** — the stack cannot merge even though every layer reads
`MERGEABLE` with green CI. Restack the **whole** stack bottom-up in one
operation, in **its own agent**, never in the user's checkout. This is the loop's
own work: dispatch it, do not ask. It is the one sanctioned exception to "no
history rewrite on a branch with an open PR", and its edges are narrow — layers
of one stack the loop opened, rebased only onto each other, when every layer is
promoted. Restack when the stack is otherwise finished, not after each fix pass.

#### 2b — De-gate

For each PR on the `REGATE` line:

1. **Skip it if a live agent holds its branch** — `~/.claude/agents/agent-N.lock`
   plus `git -C "$(gate.sh --slot-dir N)" branch --show-current`.
2. `gh pr ready --undo <PR#>`.
3. Record it in `WORK_CACHE` as `needs-mergeable`.
4. **With a slot, dispatch the fix now.** Steps 1–3 need none. The agent logs a
   `merge` or `ci` entry when it is done.

Only ever touch PRs carrying the `🌙` marker that the loop's own GitHub login
opened from a branch of this repo: the gate skips the marker in a fork or in
another login's PR. **Keep fixing, however many times it takes**, as long as
each try changes code. If the same paths keep colliding, have the agent stop
and name the file and whose work it fights.

**A red check no code change can clear gets at most two CI-fix agents per head.**
A required check now reads failing before any test has run, so a required
deployment status in ERROR, a manual approval or a CLA status would otherwise
send a CI-fix agent every tick. Before any CI fix (here, in 2c and in 2e), read
the PR's log for `ci` entries whose `sha=` is the head's first seven characters
(`gh pr view <PR#> --json headRefOid`). When one of them starts `no code fix:`,
or there are two (the second agent pushed nothing), dispatch no CI fix for that
head. On the loop's own PR, add `## Blocked on` naming the check and who can
clear it, so it stays a draft as **held**; on an adopted PR, change nothing.
Either way, say in the Step 5 report which check holds the PR and who can clear
it. A new head gets its tries again, counted the same way: a CI-fix agent
that pushes writes its `ci` entry after the push, with the new head's sha, so
a head it pushed starts with one try spent and gets one more; a head someone
else pushed gets two. An agent that pushes nothing ends the head's tries.

#### 2b2 — Solve every conflict

The `CONFLICTS` line lists every open PR that conflicts with its base: the
loop's own drafts, promoted PRs and adopted PRs alike. REGATE covers only the
loop's promoted ones. **The loop solves them all, unasked.** Per PR not already
in an agent's hands, queue one merge-only fix: merge the PR's base branch into
it, keep both intents, the base winning for behaviour that shipped, no rebase,
no force-push, and one `merge` entry in the PR's log naming each conflict, as
for needs-mergeable (never `fix`: 2c counts a `fix` entry as the review's fix
pass). On an
adopted PR the agent changes only what the conflict needs and keeps the
person's commits; the rest of the adopted-PR rule holds (no promote, re-draft,
merge, close or retitle). A promoted PR goes through 2b as well, so it is
re-drafted first.

`still UNKNOWN: m` counts PRs GitHub has not judged since their base moved.
The board query asks for them, so they settle on a later probe; a count that
stays above 0 for an hour is worth a look.

#### 2c — Finish the drafts

A draft becomes ready on five gates: a `review` entry in its log newer than any
`rework` entry; a `fix` entry after that review; a screenshot if a user can see
the change;
`mergeable` that is not `CONFLICTING`; and CI green on the head commit (the
latest run of every non-skipped check `SUCCESS` and no failed required commit
status, with every `LO_CI_PROOF` check, default `Test (shard …)`, finished with
a result to prove the workflow ran).

**Those five are the only reasons to keep a draft.** A PR that passes them but
still needs a person — a manual test, a credential, an unconnected account — gets
**promoted**. That item is already in the body's **Needs human verification**
title, so the promotion writes nothing.

`WORK_CACHE` holds what each draft is missing, rebuilt on the same 30-minute
staleness rule as `QUEUE_CACHE`:

```bash
gh pr list --state open --base <BASE_BRANCH> --draft \
  --json number,title,body,files,reviews,comments,commits
```

Classify each draft. **Check `## Blocked on` and the `needs human` label first**:

- **held** — the body carries `## Blocked on` as a heading on its own line
  (`grep -E '^## Blocked on'`, never as a substring), or the PR carries the
  `needs human` label. **It gets every other gate below** — review, fix,
  screenshot, mergeable — **and is promoted once they pass, like any other
  draft.** A ready PR means "a person must look and act": merge it, or answer
  what the notice asks. A draft means the loop is still working on it. The notice
  or the label stays in the PR and says what the person owes; never remove
  either. A research PR lands here by design. (The user of the Claude Code
  session, 23 Oct 2026: "i thought waiting on a person should also be undrafted.
  green means i need to look and do smth or merge...")
- **needs-mergeable** — `mergeable` is `CONFLICTING`, or CI on the head commit is
  failing. `UNKNOWN` is not this state; it means ask again next tick. A red
  check that has had its two tries on this head gets no CI fix (2b).
- **needs-split** — a reviewer read it and said it cannot be reviewed in one
  sitting, naming the seam. Nothing else puts a PR here — not a file or line count.
- **needs-review** — the log has no `kind=review` entry, or a `rework` entry
  came after the latest one: reworked code is unreviewed. Read only the marker
  lines, at the start of a line, in the log written by the loop's own login:
  `grep -oE '^<!-- 🌙( lo:[^ ]+)? entry kind=[a-z-]+ at=[^ ]+'` on that comment's
  body. A PR from before the log existed counts a review-shaped `🌙` comment
  instead, only from the loop's own login.
- **needs-fix** — the latest `review` entry is newer than every `rework` entry,
  and no `fix` entry came after it. A fix pass only ever answers a review of the
  code as it is now; after a rework the PR is needs-review first.
- **needs-screenshot** — it touches a route, a component or a non-`.server` UI
  file, and the body carries no screenshot. A screenshot is a raster image on
  GitHub's attachment host: a URL containing `user-attachments`, not ending in
  `.svg`. Do not accept `raw.githubusercontent.com` (that would pass a committed
  image) and do not test for `![` or `<img` alone (CI bots inject SVG badges).
  Test the whole body, not a heading.
- **ready** — `gh pr ready <PR#>` and drop it from the cache. This is the only
  place a PR is promoted, and it happens on evidence, never on an agent's say-so.

Order after held: needs-mergeable, needs-fix, needs-split, needs-review,
needs-screenshot. Oldest PR first within a kind.

#### 2e — Look after adopted PRs

`LO_ADOPT_AUTHORS` names GitHub logins whose PRs the loop looks after without
owning them. Only PRs created after `LO_ADOPT_SINCE` count. The gate lists each
one on the `ADOPT` line with `needs`: one or more of `mergeable` (it conflicts
with its base), `ci` (CI is red on the head), and `review` (no person the repo
trusts other than the author has reviewed or commented, and the loop has not
reviewed it yet). A person the repo trusts is its owner, a member or a
collaborator, or a login in `LO_FEEDBACK_LOGINS`.

Dispatch **one agent per PR**, kind `adopt-review`, with every item it needs, in
this order: merge the base in, fix CI, then review. Write the dispatch marker as
for any PR.

An adopted PR is a person's PR, not the loop's:

* **Never** promote it, re-draft it, merge it, close it, or edit its title or
  body. The author owns them.
* The loop's review is a log entry of kind `adopt-review`. Its marker carries
  `🌙 lo:<OWNER> adopt-review`, which is how the gate knows the review happened,
  so it runs once only. It counts only in a comment by the loop's own login.
* The review pass is the same as **needs-review** in 2c: one `adopt-review`
  entry, then one fix pass over its blockers, one commit, one `fix` entry.
* The merge and the CI fix are the same as **needs-mergeable**: merge the base,
  never rebase, never force-push.
* A required check that no code change can fix (a CLA status, a manual
  approval) gets no CI-fix agent: the two-tries-per-head rule in 2b holds here
  too. Say in the Step 5 report which check holds the PR and who can clear it.
