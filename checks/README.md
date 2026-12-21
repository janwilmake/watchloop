# checks/

Deterministic programs that any runtime can call. Each one reads GitHub, decides
nothing by judgement, and prints one line of flat JSON.

## classify-draft.sh

```bash
LO_BASE=dev LO_OWNER=night LO_REQUIRED_CHECK="Test (shard" LO_LOG_AUTHORS=acme-dev \
  ~/.watchloop/checks/classify-draft.sh acme/web 42
{"state":"needs-fix","held":false,"head":"9f2c1e7a…","reasons":"review entry without a fix entry after it"}
```

It applies the draft gates of `references/drafts.md` 2c to one PR, plus the one part of 2a
that has to come first: a person's comment that nobody answered. **`ready`
means "the local loop would promote this".** It agrees with the reference on
`main`, where the fix stack (#35 to #42) landed. The script's header holds
the exact rules and marks each place it still differs (DEVIATION). This page covers how to call it.

It writes no file: every reply stays in memory. Two runs on one PR at the same
moment share nothing, and there is nothing to clean up.

**Set these three first:**

- `LO_BASE`: the loop's trunk.
- `LO_REQUIRED_CHECK`: defaults to `Test (shard`, which is the reference repo's
  CI naming. On any other repo every PR waits until this names a check of your
  own that always runs (not one a path filter can skip), or `:required`.
- `LO_LOG_AUTHORS`: the login that opens the loop's PRs and writes their log
  (or `LO_GH_LOGIN`, the fixed reference's name for it).

### Run a pinned copy, never the PR's own

**The classifier must not come from the PR it judges.** If a repo vendors
`checks/` and the runtime runs `checks/classify-draft.sh` from the PR
checkout, a PR that edits the script is judged by its own edit. That edit
could come from an agent's "tweak the classifier" ticket, or from someone
who wants their PR to print `ready`. The local loop is safe from this: it runs
the skill from `~/.claude/skills`, not from the PR.

So run a copy fixed outside the PR:

- the watchloop repo, checked out at a tag or commit sha you chose;
- a release tarball whose checksum you pinned;
- or the skill directory the runtime installs.

The sketches below all do this. In GitHub Actions the *workflow file* must be
pinned too: see the gh-aw notes.

### What each state asks the caller to do

| state | action |
| --- | --- |
| `skip` | Nothing. The PR is not a draft of this loop: closed, merged, promoted, unmarked, from a fork, opened by a login not in `LO_LOG_AUTHORS`, or a release PR. |
| `needs-human` | Nothing automatic: tell a person. `held` is true. Three causes, each named in `reasons`: **"log comment edited by X"**: someone outside `LO_LOG_AUTHORS` edited the loop's log, now or earlier in its edit history, so its entries cannot be trusted. A person deletes that comment; the loop starts a new log, and the PR is reviewed again. **"CI still red after two CI-fix tries at <sha>"** or **"… says no code fix clears it"**: as `references/drafts.md` 2b, the log holds two `ci` entries at this head, or one whose summary starts `no code fix:`, and a required check is still red. A person clears the check (a deployment, an approval, a CLA); the next push makes a new head, which gets its two tries again. **"split into #<n>, …: a person closes this PR"**: a `split` entry whose summary starts `Layers: #<n>, #<n>` (none of them this PR's own number) records a finished split. It comes before every other gate and holds whatever entries follow it (a rework, a new review asking for a split). A target's agents close no PR, so the original stays open; a person closes it, and it is never sent to the split again (added for portability) |
| `needs-answer` | 2a: re-draft if needed, write a `human` entry with `--ack <id>` for each id in `reasons`, then act on the comment (rework, ticket, or answer). |
| `waiting` | Nothing. Check again on the next event or the next sweep. `reasons` says what it waits for: a stack layer below it, `mergeable` UNKNOWN, or CI. Some CI waits need a person, and `reasons` says so: a failure nothing requires, ACTION_REQUIRED, a CANCELLED run, a proof check that only SKIPPED. |
| `needs-mergeable` | The needs-mergeable prompt: merge the base in (never rebase), or fix the required check that `reasons` names. Write a `merge` entry after a conflict fix and a `ci` entry after a CI fix; when no code change can clear the check, push nothing and write a `ci` entry that starts `no code fix:`. Only `ci` entries count as tries: after two at one head (or one `no code fix:`), a red is `needs-human`, not another agent. `reasons` says "one CI-fix try at this head so far" after the first. |
| `needs-fix` | The needs-fix prompt: one fix pass over the existing review, one `fix` entry. Do not review again. A `merge` entry is no fix pass. |
| `needs-split` | The needs-split prompt: re-cut into a stack, or answer with a `split` entry whose summary says the change is indivisible (the word, anywhere, not negated). |
| `needs-review` | The needs-review prompt: a `review` entry (or a `split` entry, unless `reasons` says "do not split again"), then one fix pass and a `fix` entry. `reasons` says when a `rework` entry came after the latest review: review the whole diff again, not only what the rework changed. |
| `needs-screenshot` | The needs-screenshot prompt: capture the changed screen and upload it to the body with `gh-attach`. Change no code. If nothing a user sees changed, write a `note` (or `screenshot`) entry whose summary starts `Not visual:` instead; `ready` then lists "screenshot waived" with who and the sha. A runtime with no browser (gh-aw) has no honest way to capture: send this state to a person. |
| `ready` | Promote, **only if the head has not moved** (below). |
| `unknown` | Nothing. GitHub could not be read (the PR, or with `:required` the base branch's rulesets), or the PR is too big to classify. Never act on it, and never fall back to an older verdict. |

`held` is a flag, not a state. A held draft goes through the same gates and is
promoted the same way. Its `## Blocked on` notice or `needs human` label tells
the person what they still owe.

**Before `gh pr ready`, re-read the head and compare.** `head` is the sha the
verdict was made on. If someone pushed after the check ran, the new commit has
no review and no CI result:

```bash
v=$("$CHECK" "$repo" "$pr"); rc=$?
if [ "$rc" = 0 ] && [ "$(jq -r .state <<<"$v")" = ready ] \
   && [ "$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid)" = "$(jq -r .head <<<"$v")" ]; then
  gh pr ready "$pr" --repo "$repo"
fi
```

A `--promote` mode that classifies, re-reads the head and promotes in one
process would make this one deterministic call. It is a possible follow-up,
not built yet.

### Caller duties

- **One agent per PR.** The check cannot see a running agent; gate.sh filters
  those out with its dispatch markers. Between a reviewer's `review` entry and
  its own `fix` entry the verdict is `needs-fix`. Dispatching a second agent then
  is the caller's bug. Hold a per-PR lock (a concurrency group, a label, a
  marker) from dispatch until the agent ends.
- **Classify again after every stage, on every PR event, and on a schedule.**
  The verdict is a snapshot. Some changes come with no event: `mergeable`
  leaving UNKNOWN, the 14-day feedback window closing, and anything written
  with an Actions `GITHUB_TOKEN` (see the gh-aw notes below).
- **The log writer follows the reference `lo-log.sh`** on `main`:
  - It writes only into a header comment whose author is its own login, and
    creates its own when there is none, even when someone else posted a
    comment with the header first. It never edits another login's comment. The
    check reads only `LO_LOG_AUTHORS` comments as the log, and names any other
    header comment in a `note:`.
  - It escapes `<!--` as `&lt;!--` in everything an entry quotes, summary and
    detail, and inside fenced code only the marker opener `<!-- 🌙`. Outside
    code that renders the same on GitHub. A `human` entry quotes a person's
    comment verbatim, and that comment can hold a forged `</details>` and entry
    markers. Unescaped, the quote adds a `review` and a `fix` entry to the log.
    An `ack:` in quoted text needs no escaping: acks are read from the marker
    lines only. The check also drops an entry whose
    marker appears in a comment an entry answers, or whose `at=` is later than
    the log comment's last update or than now. A forged marker in a comment
    that was since deleted, with a plausible time, still needs the escaping
    writer.
  - Each write starts the comment with the header line and writes the entry
    markers verbatim, with `at=` the time of the write. A writer may append a
    new comment per entry instead of editing one: the check reads every
    trusted log comment and orders entries by `at=`.

### Exit codes and stdout

| exit | stdout |
| --- | --- |
| 0 | a verdict |
| 2 | `{"state":"unknown",…,"reasons":"usage: …"}`, plus the usage line on stderr |
| 3 | `{"state":"unknown",…,"reasons":"<why>"}`. Causes: GitHub unreadable or timed out, a reply with errors or for another PR, a push between pages, with `:required` rulesets that could not be read for any reason but a 403 or 404 that is not a rate limit, the edit history of the log unreadable, no login for `LO_LOG_AUTHORS`, or a PR too big to classify. |

stdout always holds one line of JSON. A runtime that fails a step on a non-zero
exit drops that JSON. Keep it with `|| [ $? = 3 ]`, and route `unknown` to "do
nothing".

### Calling it from a runtime

These are sketches. Check the field names against your runtime's current docs.
`WATCHLOOP_SHA` is the commit of the watchloop repo you chose to trust.

**Archon**: install the pinned copy outside every worktree once, then call it
from a `bash:` node with `output_format`, with one guard per target:

```yaml
# once, on the host:
#   git clone https://github.com/janwilmake/watchloop ~/.watchloop && git -C ~/.watchloop checkout "$WATCHLOOP_SHA"
- id: classify
  bash: |
    ~/.watchloop/checks/classify-draft.sh "$REPO" "$PR" || [ $? = 3 ]
  output_format:
    type: object
    properties:
      state: { enum: [skip, needs-human, needs-answer, waiting, needs-mergeable, needs-fix, needs-split, needs-review, needs-screenshot, ready, unknown] }
      held:  { type: boolean }
      head:  { type: string }
      reasons: { type: string }
- id: promote
  depends_on: [classify]
  when: "$classify.output.state == 'ready'"
  bash: |
    head="$classify.output.head"
    [ "$(gh pr view "$PR" --repo "$REPO" --json headRefOid --jq .headRefOid)" = "$head" ] \
      && gh pr ready "$PR" --repo "$REPO"
```

Archon substitutes node outputs inside `bash:`, as in `$classify.output.head`.
Substitute only `state` and `head` there: the check made both, and they hold
only a state name and a hex sha. **Never put `reasons` into a `bash:` node**:
it carries check names and logins that people chose, and substituted text
runs as shell. Pass it to a prompt, or to a step that reads it from the
environment. Cap the loop that dispatches on the verdict: a state that
repeats with the same `head` and `reasons` after its agent ran is a person's
job.

**GitHub Agentic Workflows**: plain jobs ahead of the agent jobs. They check out
watchloop at the pinned commit, never the PR, and run from the default
branch's copy of the workflow file:

```yaml
name: watchloop-classify
on:
  workflow_run:
    workflows: [CI]               # the name of your CI workflow
    types: [completed]
  issue_comment:                  # only a member's comment starts a run (below)
    types: [created, edited]
  schedule:
    - cron: "*/15 * * * *"        # required: see below
permissions:
  contents: read
  pull-requests: read
  checks: read
  statuses: read
jobs:
  targets:
    # A stranger may comment on a public repo; their comment changes no verdict,
    # so it starts nothing.
    if: >-
      github.event_name != 'issue_comment' ||
      contains(fromJSON('["OWNER","MEMBER","COLLABORATOR"]'), github.event.comment.author_association)
    runs-on: ubuntu-latest
    outputs:
      prs: ${{ steps.t.outputs.prs }}
    steps:
      - id: t
        env:
          GH_TOKEN: ${{ github.token }}
          EVENT: ${{ github.event_name }}
          RUN_PRS: ${{ toJSON(github.event.workflow_run.pull_requests) }}
          ISSUE_PR: ${{ github.event.issue.pull_request && github.event.issue.number || '' }}
        run: |
          case "$EVENT" in
            workflow_run) prs=$(jq -c '[.[]?.number]' <<<"$RUN_PRS") ;;
            issue_comment) prs=$(jq -nc --arg n "$ISSUE_PR" 'if $n == "" then [] else [$n | tonumber] end') ;;
            *) prs=$(gh pr list --repo "$GITHUB_REPOSITORY" --draft --limit 200 --json number --jq '[.[].number]') ;;
          esac
          echo "prs=$prs" >> "$GITHUB_OUTPUT"
  classify:
    needs: targets
    if: needs.targets.outputs.prs != '[]'
    runs-on: ubuntu-latest
    strategy:
      matrix:
        pr: ${{ fromJSON(needs.targets.outputs.prs) }}
    # One job per PR at a time: a second event queues behind it, never beside.
    concurrency:
      group: watchloop-pr-${{ matrix.pr }}
      cancel-in-progress: false
    steps:
      - uses: actions/checkout@<ACTIONS_CHECKOUT_SHA>   # v4, pinned by sha
        with:
          repository: janwilmake/watchloop
          ref: <WATCHLOOP_SHA>
          path: .watchloop
      - id: c
        env:
          GH_TOKEN: ${{ github.token }}
          PR: ${{ matrix.pr }}
          LO_LOG_AUTHORS: acme-loop[bot]
          LO_BASE: dev
        run: |
          v=$(.watchloop/checks/classify-draft.sh "$GITHUB_REPOSITORY" "$PR") || [ $? = 3 ]
          echo "$v"
          echo "state=$(jq -r .state <<<"$v")" >> "$GITHUB_OUTPUT"
          echo "head=$(jq -r .head <<<"$v")" >> "$GITHUB_OUTPUT"
```

The agent and promote steps then route on `steps.c.outputs.state`, in the
same matrix job or in a workflow it calls. Give every job that acts on a PR the
same `concurrency` group, `watchloop-pr-<number>` with `cancel-in-progress:
false`, so no two agents work one PR at the same time, and a burst of comments
queues one run instead of starting several. (Actions keeps one pending run per
group and replaces an older pending one; the scheduled sweep catches anything
replaced.)

The group only orders the jobs; it does not refresh a verdict. A run that
classified while another run's agent was still working holds a verdict that
agent may have made false, and its own agent would start after it on that
stale verdict: a second fix pass, for one. So **classify and act in one job**
(add the agent step to the matrix job above, right after the check), **or have
the agent job run the check again as its first step** and act only on that
fresh verdict.

A matrix holds at most 256 jobs, and `--limit 200` keeps the sweep under that:
a repo with more open drafts needs the sweep split in pages.

Notes for gh-aw and Actions, from GitHub's documented behaviour and gh-aw's
source:

- **Never trigger on `pull_request` (or `pull_request_review`).** On those
  events Actions runs the workflow file from the PR's merge ref. A PR that
  edits the workflow then sets its own `WATCHLOOP_SHA`, `LO_LOG_AUTHORS` or
  steps, and the pin above means nothing. The loop's own agents can do that
  when their token may write workflows. `workflow_run`, `schedule` and
  `issue_comment` run the default branch's copy of the file. That is safe here
  because no job checks out the PR's code.
- **`check_suite: completed` does not fire for GitHub Actions CI.** GitHub
  creates no such event for suites that Actions created, to prevent recursion.
  `workflow_run` on the CI workflow is the trigger that does fire.
- **A scheduled sweep is required.** Comments, labels, pushes and reviews made
  with the workflow's own `GITHUB_TOKEN` trigger no workflow. After an agent
  writes its `fix` entry as `github-actions`, no event re-classifies the PR.
  The same holds for `mergeable` UNKNOWN settling and the feedback window
  closing.
- **A push with `GITHUB_TOKEN` starts no CI.** The PR then waits with "no Test
  (shard… check on the head (did CI run?)" forever. Agents that push need a
  GitHub App token or a PAT. The App's bot login (`acme-loop[bot]`) then goes
  in `LO_LOG_AUTHORS`, with `[bot]`: a plain name means a user of that name.
- **gh-aw's built-in safe outputs strip HTML comments.**
  `sanitizeContentCore` in `actions/setup/js/sanitize_content_core.cjs` runs
  `removeXmlComments` over every non-code region of agent-provided text
  (gh-aw `main` at commit `c534572`, line 2409). `collect_ndjson_output.cjs`
  applies it to safe-output fields, so a log entry posted through the built-in
  `add-comment` arrives without its `<!-- 🌙 … -->` markers, and the check never
  sees it. Write the log from a custom safe-output job, or a plain step, that
  runs the log writer itself.
- The promote job needs `pull-requests: write`.

**Warp Factories**: ship the script in a skill's `scripts/`, which is installed
with the skill and not taken from the PR. The stage prompt runs it and relays
the fields, so the foreman's prose condition reads values a program produced.
A model relaying JSON is the weak link here, and the `--promote` follow-up
above would remove it.

```markdown
Run `scripts/classify-draft.sh {repo} {pr}` and report its JSON fields exactly:
state, held, head. Exit code 3 means state = unknown: report that and do nothing else.
```

### Token permissions

The check only reads.

- **Private repos:** it needs read access to contents, pull requests, checks
  and commit statuses. For a fine-grained token, that means *Contents*, *Pull
  requests*, *Checks* and *Commit statuses* set to read. In Actions, use
  `contents: read, pull-requests: read, checks: read, statuses: read`.
- **`gh api user`**, which fills in the default for `LO_LOG_AUTHORS`, needs a
  user token. With an App or Actions token it fails, and the check exits 3.
- **`LO_REQUIRED_CHECK=:required`** reads two more things:
  - the base branch's rulesets (`GET /repos/{owner}/{repo}/rules/branches/{branch}`);
  - its branch protection contexts (`refUpdateRule` in GraphQL).

  Both answered with a plain read token on public repos (verified on cli/cli
  and vercel/next.js). On a private repo the rulesets endpoint may need more.
  When the token may not read the rulesets (HTTP 403 or 404), the reason says
  so, and the check judges by the checks GitHub marks `isRequired` instead.
  Any other failure (a 5xx, a timeout, a primary or secondary rate limit,
  though GitHub sends those as 403 too) is tried three times, then `unknown`:
  a required check that has not started yet shows only in the rules.
- **Unverified:** whether `isRequired` answers under an Actions `GITHUB_TOKEN`.

### Environment

An empty value means the default, never "off".

| variable | default | meaning |
| --- | --- | --- |
| `LO_BASE` | the repo's default branch | The loop's trunk. A PR from it is a release PR. While the trunk is not the default branch, a PR into the default branch is also a release PR. Both are skipped. When the trunk *is* the default branch, a hotfix into it is classified like any draft (gate.sh drops anything into the literal `main`). |
| `LO_REQUIRED_CHECK` | `LO_CI_PROOF`, else `Test (shard` | Proof that CI ran: a successful check run whose name starts with this. Runs with this prefix also count as required (red sends an agent). `:required` means each context the base branch's rules require. |
| `LO_OWNER` | none (bare `🌙`) | The loop's tag, as in `lo-log.sh`. It must match the body marker and the log markers. |
| `LO_LOG_AUTHORS` | `LO_GH_LOGIN`, else the token's login (`gh api user`) | Comma-separated logins that open the loop's PRs and write their log; only their comments, acks and PRs count. `name[bot]` or `app/name` (the reference gate.sh's spelling) is the App bot, and a plain `name` is a user. Case is ignored. |
| `LO_FEEDBACK_LOGINS` | the repo's owner, members and collaborators (author association, as the reference gate.sh) | Comma-separated logins whose comments and reviews need an answer. A comment with 🌙 counts too, unless a `LO_LOG_AUTHORS` login wrote it. |
| `LO_FEEDBACK_SINCE` | `2026-08-18T17:00:00Z` | Comments and reviews older than this, or older than 14 days, need no answer. |
| `LO_UI_PATHS` | routes, components, pages, views, templates, layouts, ui and styles folders, plus markup and style files and images under `public/` or `static/` | A jq regex. A changed path that matches is user-visible. Set it for your stack. |
| `LO_UI_EXCLUDE` | `.server` files and folders, tests, specs, stories, `__tests__`, `__mocks__`, `.d.ts`, and API routes | A jq regex. A matching path is never user-visible. `^$` excludes nothing. |
| `CLASSIFY_RETRY_DELAYS` | `0 5 20` | Seconds before each attempt to read GitHub. |
| `CLASSIFY_TIMEOUT` | `60` | Whole seconds one `gh` call may take, where `timeout` (GNU, or BusyBox with `-t`) or `gtimeout` exists. Bare macOS has neither, so set a step timeout there. Anything but a whole number is a usage error (exit 2). The check reads gh's output through a pipe, so a `gh` wrapper script whose child outlives the time limit holds the call until that child ends (GNU `timeout` signals the whole process group; BusyBox does not). |
| `CLASSIFY_FIXTURE`, `CLASSIFY_RULES_FIXTURE`, `CLASSIFY_NOW` | (tests only) | Recorded replies and a fixed clock. |

### CI, as the check reads it

The runs judged are **every run of the newest check suite of each (app,
workflow, event)**, a workflow being its id: a `ci.yml` and a `ci-e2e.yml`
that are both named "CI" are two workflows. A new workflow run (a new suite) replaces the older one
whole. A re-run inside one workflow run keeps its suite, and GitHub's rollup
already lists only the latest attempt of each job: vercel/next.js run
46958464684, attempt 2, no longer lists attempt 1's failed job. Two jobs of one
name in one workflow run both count (grafana/grafana#139546 has two "Lint"
jobs in one suite). The push run and the pull_request run of one workflow both
count: they test different refs.

A run or status is **required** when GitHub marks it `isRequired`, when its name
starts with `LO_REQUIRED_CHECK` (the proof), or, with `:required`, when the base
branch's rules name it.

| | rule | decides |
| --- | --- | --- |
| red | A required run COMPLETED as FAILURE, TIMED_OUT or STARTUP_FAILURE, or a required status FAILURE or ERROR. It counts at once, while other runs still go, as in the reference gate.sh. After two `ci` entries at the same head, or one that starts `no code fix:`, it is `needs-human` (`references/drafts.md` 2b). | `needs-mergeable` |
| green | `references/drafts.md` 2c: all of these hold. | `ready` |
| | • Every judged run is COMPLETED with SUCCESS, NEUTRAL or SKIPPED. | |
| | • Every commit status is SUCCESS. | |
| | • The rollup is not PENDING or EXPECTED, and not FAILURE or ERROR unless a judged run or a status explains it ("rollup FAILURE that no judged run explains"). | |
| | • Every check suite on the head is COMPLETED: a GitHub Actions suite, or any suite with runs. A `needs:` job has no run until its suite gets to it. | |
| | • The proof check passed. | |
| waiting | Anything else, with the reason. These never send an agent, because an agent cannot fix them: | `waiting` |
| | • a failure nothing requires ("not required: a person decides"); | |
| | • ACTION_REQUIRED (a person approves the run); | |
| | • CANCELLED or STALE (a person re-runs it); | |
| | • a proof check that only SKIPPED (a path filter: name a check that always runs). | |

**DEVIATION:** the reference gate.sh also reads a failure nothing requires as
failing, once a proof check finished. The check waits for a person there
instead.

**DEVIATION:** the reference gate.sh keeps the latest run per (name, workflow
name, event). The check keeps the newest suite per (app, workflow id, event),
so a job that the newest workflow run skipped is not judged by an older run of
it. As a safety net, a failing rollup that no judged run explains waits.

### Added for portability

The reference `SKILL.md` does not teach these yet. A runtime's prompts must:

- **Indivisible split.** A `split` entry whose summary contains the word
  "indivisible", not negated ("not indivisible", "isn't indivisible", "never
  indivisible"), ends needs-split. No later `split` entry restarts it, so the
  reviewer cannot be sent back to the split agent.
- **Not visual.** A `note` (or `screenshot`) entry whose summary starts "Not
  visual", written at the current head, ends needs-screenshot. It is an agent's
  word, not evidence, so `ready` says "screenshot waived: Not visual (by <login>
  at <sha>)" for a person to see.
- **A log edited by someone else.** The check reads the whole edit history of
  the loop's log comments, those by a `LO_LOG_AUTHORS` login: the last 100
  edits come with the PR, and older ones are read back 100 to a page, up to
  30 pages (3,000 edits; more is `unknown`). The history of anyone else's
  comment is never read, so a stranger who posts the header and edits it
  thousands of times costs no call and stalls nothing. An edit by a login outside
  `LO_LOG_AUTHORS` makes the PR `needs-human`, even after the loop wrote to
  the log again; the reason says to delete that log comment. A history that
  could not be read whole holds the PR as well, and one that cannot be read at
  all is `unknown`. The reference does not look at who edited its log.

**Feedback**, as the reference gate.sh counts it: a review that requests changes,
has only inline comments or only an image, and a comment or review of the
loop's login whose 🌙 is only in quoted lines. **DEVIATION:** the check also
counts an acked comment edited after its ack, does not take a 🌙 that is only
in fenced code or another HTML comment as the loop's own, and does not count a
minimized comment. The reference gate.sh does none of these.

### Tests

```bash
checks/test/classify-draft.test.sh     # offline: fixtures, plus a stub gh (and timeout) on PATH
checks/test/fixtures/build.sh          # regenerate the fixtures after a change
checks/test/feedback-cross.py          # offline: every fixture through classify-draft.sh and pr-gate.sh
```

Neither deletes anything. The suite works in one fixed directory per checkout,
`<base>/classify-draft-test-<checksum of the checkout path>` (or
`CLASSIFY_TEST_DIR`), where `<base>` is `$RUNNER_TEMP` in GitHub Actions and
`${XDG_CACHE_HOME:-~/.cache}/watchloop` elsewhere. The directory is this
user's own, mode 700, never a shared `/tmp`; `<base>` itself is left as it
is. It is reused by every run: each file in it is overwritten, and
the path is printed at the end. Two checkouts (two worktrees, a reviewer and
the author) run side by side; one checkout runs one suite at a time. A test
checks that the check itself writes no file. `build.sh` lists any fixture it no
longer writes, for a person to delete.

## pr-gate.sh

The targets' shared gate around `classify-draft.sh`, with no model: which PRs
are the loop's, which comments are a trusted person's unanswered ones, and the
stuck record. `tools/build-target` copies it into each target (the Archon
pack's `.shared/bin/`, the Warp factory's `skills/watchloop/scripts/`, the
gh-aw repository's `.github/watchloop/`), and its header holds the exact
rules. Which feedback needs an answer is one rule, carried byte for byte by
both `classify-draft.sh` and `pr-gate.sh` (`JQ_FEEDBACK`);
`test/feedback-cross.py` runs every fixture through both and fails when they
list different comments, or when a `needs-answer` has nothing to answer.

Without `LO_FEEDBACK_LOGINS`, only the repository's owner, members and
collaborators count. `pr-gate.sh` counts what that left out (`left_out`:
the comments the same rule would ask about if every author counted), and
`pr` and `classify` say it on stderr, which each runtime's run log keeps.
So a teammate whose membership the token cannot see is noticed
(`one-log-comment`, "An unanswered comment"). The count runs the shared
rule a second time; the rule itself is unchanged.

```bash
PG_CLASSIFY=~/.watchloop/checks/classify-draft.sh LO_OWNER=night LO_LOG_AUTHORS=acme-dev \
  ~/.watchloop/checks/pr-gate.sh classify acme/web 42
```

The stuck record says that a stage the router sent a PR to left no evidence (no
push, no log entry other than a note, no trusted comment, no body edit), so no
run sends it there again until the PR changes. `PG_RECORD=file` keeps it in
`$PG_STATE` (a runtime with a disk that outlives its runs); `PG_RECORD=log`
writes it as a `note` entry in the PR's own log through `PG_LOG_WRITER`, for a
runtime whose runs keep no disk. Such a note is a record only in the exact
form the gate writes, the whole summary `<time> · Stuck at <state> [<key>]: no
new evidence; a person looks`, and only while `<key>` is the checksum of the
current evidence. A note in any other form is an ordinary note, and a record
with another key holds nothing. Every record at the current key holds its
state (`stuck_in`), so a later one adds a state and takes none away. The gate
cannot sign a record that an agent writing as the loop's own login could not
copy, so the rule is built to fail closed: a record an agent writes past the
gate can only hold the PR, never release it, and no later note can release a
PR that the evidence still holds.

**What counts as progress.** The evidence is the head, the number of log
entries that are not notes, the newest comment or review of a trusted person,
and the body. A note is never progress: a stage that only writes "could not do
it" is a stage that did nothing, and the next pass finds the PR stuck. Neither
is a bot's comment, a stranger's, or the loop's own log and lease comments.
Both targets share this rule. With `PG_RECORD=log`, any comment by a
`LO_LOG_AUTHORS` login is the loop's own too: that runtime writes as a login
of its own, so such a comment is never a request and never progress. With
`file` (Archon) the log author is the person whose login the loop borrows,
and their comments count.

**The lease** (`PG_RECORD=log` only), for a runtime that can start two runs on
one PR and keeps no disk between them. `pr-gate.sh lease <repo> <n> <run>
<ttl> [<state> <budget> [<per-day>]]` takes or renews the PR for one run, in a comment of
the loop's own (a `log_authors` login's), one per run:

```text
<!-- 🌙 lo:night lease run=<run> -->
<!-- 🌙 lo:night dispatch run=<run> state=<state> head=<sha> ids=<asks> ev=<evidence key> at=<time> until=<time> -->
<!-- 🌙 lo:night renew run=<run> at=<time> until=<time> -->
<!-- 🌙 lo:night release run=<run> at=<time> -->
```

A lease is live while its last line is not a `release` and its latest
`until` is in the future. Of the live leases, the one in the comment with the
lowest id holds the PR. A run writes its comment and then reads again; when
another run's comment has a lower id, it deletes its own and answers `busy`.
`pr-gate.sh release <repo> <n> <run>` lets go. An `until` more than
`PG_LEASE_MAX` seconds (default 7200) ahead of now is ignored, so no comment
holds the PR longer than that. A renewal (no state) keeps the run's live lease,
or takes a PR the run never held (the author, right after opening it); it does
not take back a lease that ended or was released, so a late agent learns that
it no longer holds the PR. The `dispatch` lines are also the budget: with
`<state> <budget>`, the lease is refused once that many dispatches name the
same state, head and asks, so a stage that changes something (say, the body)
without moving the PR cannot run forever; and with `<per-day>`, once that many
name the same state in the last 24 hours at any head, so a stage that pushes a
new head each time cannot either. And when
the newest dispatch names the current state at the current evidence, the
stage it started left nothing: stuck, even when the run that started it died.
Comments by anyone else that look like a lease are ignored.

This holds when GitHub lists comments in id order and a new comment is in the
next read of the list. Two runs could both proceed only when neither one's
comment is listed in the other's read after its own write. GitHub does not
document that it cannot happen, so the lease is as sound as that read.
