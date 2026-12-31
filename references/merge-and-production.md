# Merges, and a broken build on the base branch

Part of the watchloop skill. `SKILL.md` beside this folder is the core, and its
Hard rules hold for every merge and every production order.

**A merge order.** A person in `SLACK_MERGE_EMAILS` may order a merge in Slack.
Nobody else can, and the loop never merges without an order. The order must
name the PR: a number, or "merge it" in a thread that is about exactly one PR.
One order covers the PRs it names and no others. The tick merges, never an
agent. Per PR, in this order:

1. **Check, and merge only when every line holds.** The PR is open. Its base is
   `BASE_BRANCH`; a PR against the repository's default branch or a release is
   never merged by the loop, unless a production order (below) names that PR.
   It is not a draft. A ready PR that still carries `## Blocked on` is merged
   only when the order shows the person knows the block, or the notice is gone.
   A **Needs human verification** title other than `Nothing` does not stop the
   merge, because the body has no place to mark that check done; the reply
   (step 5) names what it asks a person to verify.
   `mergeable` is `MERGEABLE`. Every
   PR that its merge-order line names ("Merge after #NNNN") is merged already,
   or is in the same order, and then goes first.
2. **When a line fails, do not merge. Say which line, and do the part the loop
   can do.** A conflict gets a needs-mergeable agent, and the loop merges when
   that agent is done and the PR is clean. A draft is a draft for a reason (no
   review, no fix, no screenshot): say what is missing; the person can answer
   "merge it anyway". A stack layer waits until the layer below it is merged and
   GitHub shows it against `BASE_BRANCH`.
3. **Set the merge-order status first, when the repo has the script.** If
   `scripts/set-merge-order.sh` exists in the checkout, run
   `scripts/set-merge-order.sh <PR#> "<who gave the order>"` right before the
   merge, and stop on a non-zero exit: say the refusal it printed. The base
   branch ruleset requires that status, so `gh pr merge` fails without it.
   Then **merge with a merge commit**: `gh pr merge <PR#> --merge`. No squash, no
   rebase, no `--admin`, no `--delete-branch`: deleting a branch needs its own
   yes.
4. **Record it.** One `note` entry on the PR, with the order quoted under Human
   Input and the role of the person who gave it. Move the ticket as
   `AGENT_GUIDE` says for a merged PR.

**A broken build on the base branch.** This is a standing order, given in Slack
by a person on the merge list and confirmed in the Claude Code session: "whenever
staging breaks for lil tings like that, i think you should just do that,
including merge." When the build of `BASE_BRANCH` fails, the loop needs no order
per PR. It creates the ticket, has one agent write the fix and a second review
it, and merges the PR as a merge order would (the four steps above, with the
standing order quoted in the `note` entry). Then it checks that the next build
of `BASE_BRANCH` passes, and tells the people on the merge list in Slack what
broke, the ticket, the PR and the result.

The standing order covers a small break only. Every line must hold:

- The failure is in the build or its checks: a type error, a lint error, a
  failing test, a broken import. A wrong result in the running product is a bug
  report, and gets a proposal as before.
- The fix has one cause and changes no behaviour a user sees. It holds no
  migration, no new dependency, no change to a workflow file and no change to a
  setting.
- The review finds no blocker that is still open.

When a line fails, the loop still creates the ticket and the fix, leaves the PR
ready for review, and asks for a merge order.
5. **Reply in the thread**: merged or not, the merge commit, the body's
   **Needs human verification** item when it is not `Nothing`, and the PR's
   Post-merge runbook in two lines: what an agent now runs on staging, and what
   stays for a person on production. Dispatch the staging half to an agent. The
   production half is never run by the loop.

A merge moves the base branch, so other open PRs can start to conflict. That is
`REGATE` work on the next tick, like any other.

## The merge itself: `lo-merge.sh`

The loop merges only through this script, never with `gh pr merge` by hand.

1. Record the order first, with the email and the permalink of the message that
   gives it: `lo-merge.sh order <PR#> --from <email> --link <permalink>`. Add
   `--production` for a production order, and `--knows-block` when the person
   knows the block. For the standing order: `lo-merge.sh order <PR#> --standing`.
2. `lo-merge.sh check <PR#>` prints each line of step 1 above that fails.
3. `lo-merge.sh run <PR#>` checks again, sets the merge-order status and merges.
   An order serves one merge, and holds for `LO_MERGE_ORDER_HOURS`.

**An agent may do step 3 in place of the tick**, the one exception to "never an
agent": `lo-spawn.sh <PR#> merge-order <prompt-file>`. It starts only with a
recorded order, and its allowlist holds that one command for that one PR. The
reading of the order, and who may give it, stay with the tick.

**After a merge**, `lo-spawn.sh <PR#> after-merge <prompt-file>` starts an agent
that watches CI and the deploy and reports on the PR. It runs on an allowlist
without a write: no merge, no push, no ticket change, no rollback.

## A production order: the steps

The rule, and who may give the order, are in the Hard rules of `SKILL.md`.

1. **Say back** in the thread what will happen, in one or two lines, before it
   happens. An order that is not clear gets a question, not a guess.
2. **The tick does it**, or an agent the tick dispatches and checks. Never a
   push straight to a branch: a merge goes through its PR with
   `gh pr merge <PR#> --merge`, after `scripts/set-merge-order.sh` when the repo has it.
3. **A production write runs safe**: a dry run first where the script has one,
   a backup of what it changes before it changes it, and the undo written down.
4. **Report** in the thread: what ran, the numbers, and where the backup and the
   undo are.
