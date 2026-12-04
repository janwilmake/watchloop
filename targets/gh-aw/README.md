# targets/gh-aw — the build flow as GitHub Agentic Workflows

`repo/` is watchloop's build flow (`flows/build/flow.yaml`) as a repository's
`.github/` for [GitHub Agentic Workflows](https://github.com/github/gh-aw)
(gh-aw). It holds one plain Actions workflow, `watchloop-router.yml`. That
workflow takes every trigger and runs no model. There is one gh-aw workflow
per agent stage, `watchloop-<stage>.md`, with the `.lock.yml` that
`gh aw compile` made from it. Watchloop's pinned scripts are in
`.github/watchloop/`.

`tools/build-target gh-aw` generates every file from the flow, the briefs, the
skills, `checks/` and `src/lo-log.sh`, and `tools/build-target --check` fails
when one is stale. Edit those sources, not these files.

**None of this has ever run on GitHub.** No workflow was pushed, dispatched or
run, and no model was called. The lock files are compiled by gh-aw itself and
linted by actionlint (see below). Everything after that is unverified.

**The checked-in `repo/` refuses every step** until you name your GitHub App:
it is built with `identity=app` and no `app_login`, so `wl` exits before it
reads or writes anything. Build your own (Install, below).

The pinned compiler is gh-aw **v1.2.2**, source commit 399a445f, as
`GHAW_VERSION` in `tools/build-target` records. `repo/.github/watchloop/compiled.txt`
records, for each lock file, the sha256 of the source it was compiled from and
of the lock file itself. [`gh-aw.sha256`](gh-aw.sha256) records the checksums
of that release's binaries, which CI checks the one it installs against.

The lock files are `gh aw compile`'s output, kept as it writes them: their
`rm -f` and `rm -rf` lines (on paths such as `${RUNNER_TEMP}/gh-aw/…` and
`/tmp/gh-aw/…`) are gh-aw's own clean-up steps, not ours. The hand-written
code of this target (`src/`, the `wl` that `tools/build-target` writes, the
tests) deletes nothing, and no line of it runs `rm` on a path built from a
variable.

## How the flow maps

| flow | gh-aw |
| --- | --- |
| a role stage | `watchloop-<stage>.md`, a gh-aw workflow started by `workflow_dispatch` only. The prompt is the stage's brief section with the placeholders filled, a section called "In this runtime", the role's skills inline, and the standing rules last |
| `fix` continues `review` | one workflow, `watchloop-review`: one agent run does the review and then the fix pass in the same context |
| `context: fresh` | every dispatch is a new run and a new agent job |
| the `classify` check | `wl route` in the router. It runs the pinned `classify-draft.sh` through `pr-gate.sh`, then dispatches the stage the verdict names, or promotes |
| `promote` (`pr.ready`) | `wl promote` in the router. It classifies again and compares the head twice |
| `claim` (`ticket.claim`) | `wl sweep` in the router: `tracker-linear list`, then `claim`, then a dispatch of `watchloop-implement` |
| `switch` on an agent's verdict | the router reads the PR again after every stage. The agent's `verdict` tool is a safe-output job that only acts on the steward's `route: rework` (on a draft, it dispatches `watchloop-rework`); for the other stages it writes the verdict to the run's summary |
| `to: classify` | the `after` job of every agent workflow dispatches the router for that PR. It runs on success, on failure and on cancellation |
| trigger `pr-comment` | `issue_comment` (created, edited) on a PR → router → `wl route`. A trusted person's unanswered comment dispatches `watchloop-steer`, unless the router holds the PR as `needs-human` (a finished split, an edited log, a log whose edit history was not read whole): `needs-human` comes before `needs-answer`, and the router ends there, so the comment is not answered until a person clears the hold |
| trigger `checks-completed` | `workflow_run` (completed) of the workflows named in `ci_workflows` → router → a router run per PR of that CI run |
| trigger `sweep` | `schedule`, every 30 minutes → a router run per open PR of the loop, then ready tickets |
| trigger `ticket-ready` | the same cron. Linear has no event that reaches Actions without a webhook relay |
| the PR log | `log_entry`, a custom safe-output job that runs the pinned `lo-log.sh` |

The agent workflows:

| workflow | stages | its writes (safe outputs) |
| --- | --- | --- |
| `watchloop-implement` | implement | `create-pull-request`: a draft with `pr_label` on the ticket's branch, into `base_branch` |
| `watchloop-steer` | steer | `redraft` (its own PR only), `ticket`, `log_entry` (kinds `human`, `note`; `human` needs `ack`), `verdict` (route `rework` names its comments in `acks`) |
| `watchloop-rework` | rework | `push-to-pull-request-branch`, `update-pull-request` (body), `log_entry`, `verdict` |
| `watchloop-review` | review, fix | the same; kinds `review`, `fix`, `split`, `note` |
| `watchloop-fix-only` | fix-only | the same; kinds `fix`, `note` |
| `watchloop-merge-base` | merge-base | the same, with `signed-commits: false` because a merge commit cannot be signed through the API; kinds `merge`, `ci`, `note` |
| `watchloop-split` | split | the same, plus `create-pull-request` (stacked, at most 4); kinds `split`, `note` |
| `watchloop-screenshot` | screenshot | `update-pull-request`, `log_entry` (kind `note`). It has no push |

Every agent workflow has the same jobs:

- **`gate`** runs before the agent and uses no model. It runs `wl gate <stage>` from the workflow's own commit.
- **`agent`** has a read-only token.
- **`detection`** is gh-aw's threat detection, which blocks (below).
- **`safe_outputs`** and the custom jobs run one after the other, only after a clean detection.
- **`layers`**, in the split only, runs after them whenever the agent asked for a PR and the run was not cancelled, also when the create-pull-request or `log_entry` job failed or was skipped.
- **`after`** is `detection-gate: status-only` with `if: always()`.

## What protects the loop

- **An agent starts only on the router's dispatch.**
  - The router is a plain workflow: a comment, a CI run and the cron start
    `wl`, never an agent. An agent workflow starts only by
    `workflow_dispatch`.
  - Before every dispatch `wl` writes a dispatch record into the PR's log,
    "Sent to <stage> at <key> [<n>] <nonce>", and passes `key` and `slot` (the
    `<n>`) to the run.
  - The stage's `gate` admits the run only when that record is the newest at
    its stage and key, is younger than `lease`, and no gate took it before. It
    then writes "Started <stage> at <key> [<n>]". A run that someone with
    write access dispatched by hand, or another workflow, has no record and
    gets no agent; one record starts one agent.
  - For a stage the verdict names, the gate also checks that the PR is the
    loop's, that the verdict still names this stage, that the head is the one
    the router saw, and that the PR is not stuck. The steward's gate checks
    that the PR is the loop's, open and not stuck at `steer`, and that a
    trusted person's comment is unanswered; it does not classify. The
    rework's gate checks the same and that the request is the one the record
    was written for; it checks no head, since a request is the person's
    whatever the head.
- **What a model can still see that no one trusted. The grade is degraded:**
  - The steward gets only the ids of trusted people's unanswered comments
    (`asks`), and is told to act on no other. Its `github` tools run at
    `min-integrity: approved` with `trusted-users` set to the loop's App login
    and `feedback_logins`.
  - **In a private repository `approved` passes every item** (gh-aw's
    integrity docs). There, only the ids in the prompt narrow what the
    steward reads, and the agent can still read any comment if it chooses to.
  - **`bash` and the network are outside the integrity filter.** An agent can
    run `curl` against the `network` allowlist (`defaults`) and read what it
    returns.
  - **With `identity=actions`**, `trusted-users` holds `github-actions[bot]`,
    so every other workflow's comment in the repository passes the filter, and
    any of those workflows can forge the loop's log (below).
  - A Linear ticket is read by the implement agent as the task, whoever wrote
    it.
- **The trust filter is `pr-gate.sh`'s.**
  - A PR is the loop's when its body carries the anchored marker, it is not
    from a fork, and the loop's login opened it.
  - A comment is trusted when its author is in `FEEDBACK_LOGINS`, or, when that
    is empty, is the repository's OWNER, a MEMBER or a COLLABORATOR.
  - **How this relates to gh-aw's `roles:`.** gh-aw adds no role check to a
    `workflow_dispatch`-only workflow; the compiled locks have no
    `pre_activation` job. GitHub itself lets only people with write access
    dispatch, and the gate's record check refuses their runs. If a gh-aw
    workflow took `issue_comment` itself, `roles:` (default admin, maintainer,
    write) would check the commenter's *permission*.
  - The router does the same job with the PR author and the comment's
    *association*, before any agent exists. `roles:` would be a second, coarser
    gate. It would not replace `pr-gate.sh`: it cannot tell the loop's PRs from
    others', and it cannot see which comments are answered.
  - A fork's repository runs nothing, and a comment on an issue starts nothing
    (the router's `if:`).
- **The loop's identity: a GitHub App.**
  - `identity=app` (the default) makes every write the App's: the router, the
    gates, the `after` jobs and the custom jobs mint an installation token
    with `actions/create-github-app-token` (v3.3.0, by sha), scoped to this
    repository and to the job's permissions, and gh-aw's built-in writes (the
    push, the PR) run as the App through `safe-outputs.github-app`. The log,
    the PRs and the acks are the App's `<app-slug>[bot]` (`app_login`), which
    no other workflow can write as.
  - The job's own `GITHUB_TOKEN` then has `contents: read` only, for the
    checkout of the pinned scripts.
  - A push or a PR by an App's token starts CI, so `GH_AW_CI_TRIGGER_TOKEN` is
    not needed.
  - **`identity=actions` is the weaker fallback.** It writes as
    `github-actions[bot]` with `GITHUB_TOKEN`, which **every workflow in the
    repository shares**. Any of them that comments can post a forged log (with
    dispatch records that burn the budget, or entries that satisfy a gate and
    get a PR promoted), and `lo-log.sh` writes into the first such comment.
    Use it only in a repository where no other workflow comments.
- **Safe triggers only.**
  - `issue_comment`, `workflow_run`, `schedule` and `workflow_dispatch` run the
    workflow file and the scripts of the default branch, never a PR's copy.
  - `pull_request` would run the PR's own copy, and `pull_request_review` is
    unsafe the same way, so neither is used. A review is read by the next sweep.
  - `check_suite` does not fire for Actions CI, so `workflow_run` stands in for
    it.
  - `classify-draft.sh` and `pr-gate.sh` come from the workflow's own commit:
    a sparse checkout of `.github/watchloop` with `persist-credentials: false`,
    never the PR head.
- **Threat detection blocks.** Every workflow sets
  `safe-outputs.threat-detection` to `continue-on-error: false` and
  `report-as-issue: false`. When detection finds a threat, or the detector
  itself fails:
  - the `detection` job fails, so `safe_outputs` (the push, the body, the PR)
    does not run;
  - every custom job (`redraft`, `log_entry`, `verdict`, `ticket`) also requires
    `needs.detection.outputs.detection_success == 'true'`, so no log entry, no
    re-draft, no rework dispatch and no ticket is written;
  - the `after` job prints an error and, since the evidence is unchanged,
    writes the stuck note at once. The PR waits for a person;
  - no `[aw] Detection Runs` issue is opened.
  - Detection does not block the agent itself, which already ran; it reads
    the agent's output and patch, not what the agent read.
- **Agents write only through safe outputs, and never merge.**
  - The agent job's token has read permissions only.
  - Every write is a safe output that gh-aw runs after the agent ends and after
    detection passes:
    - a push to the PR's branch (`target` is the dispatched PR);
    - a body edit;
    - a draft PR;
    - a log entry.
  - Only the steward changes a PR's draft state, and only to re-draft the
    PR it answers (2a), under its own second standing rule: its `redraft`
    tool is a job that puts the loop's open PR back in draft, with the job's
    token, not the agent's. No agent promotes; the router's `ready` does. A
    failed re-draft does not stop the jobs after it: the `verdict` job finds
    the PR not a draft and starts no rework. No agent closes a PR either: the
    split agent leaves the original open; the `layers` job writes the
    `split` entry `Layers: #<n>, …` from the PRs the create-pull-request job
    opened, found by branch name (that gh-aw keeps the agent's `branch` is
    unverified until a real run); the router then answers `needs-human`, a
    person closes it, and it is never sent to the split again. Until then a
    comment on it is not answered (trigger: a comment, below).
  - No workflow can merge, close or approve: there is no such safe output and
    no write token in the agent job.
  - A custom job runs only when the built-in writes succeeded, so a log entry
    never says `fix` for a push that did not land. The split's `layers` job is
    the exception: it runs after a failed create-pull-request job too, and
    writes a note for each layer it does not find open.
  - A custom job checks what the agent asked for, and drops a bad item with a
    note in the run's log while it writes the rest:
    - the log kinds are the stage's, one word each;
    - a `human` entry's `ack` must be one of the gate's trusted ids, not empty;
    - a summary that holds, anywhere in it, what reads as the router's
      records ("Sent to", "Started", "Expired" … at) or as `pr-gate.sh`'s stuck
      note ("Stuck at") is dropped, so an agent can neither release nor
      hold a PR by forging one;
    - a run writes at most 8 entries and dispatches at most one rework.
- **Protected files are never pushed.** `push-to-pull-request-branch` and
  `create-pull-request` set gh-aw's `protected-files` to `policy: blocked`.
  A patch that touches a top-level dot folder (`.github/`, `.claude/`, …),
  `CLAUDE.md`, `AGENTS.md`, `CODEOWNERS`, `SECURITY.md` or `DESIGN.md` is
  refused whole; the `after` job prints an error that names them and writes
  the stuck note. The package manifests, the lock files, `README.md`,
  `CONTRIBUTING.md` and `CODE_OF_CONDUCT.md` are taken out of gh-aw's list, so
  a ticket may change them. `DESIGN.md` stays protected, since gh-aw counts it
  as security configuration. A ticket that needs a workflow, an agent-guide
  or a design-file change is a person's.
- **One rework per PR per run, and a comment sent to rework is acked only
  when that rework is dispatched.** A `human` entry is the ack that marks a
  comment answered. As the core says, a PR gets one rework per pass: the
  steward re-drafts with its `redraft` tool, writes one `human` entry per
  comment, as 2a says, and answers with one `verdict` that carries every
  request's words in `request` and the ids of their comments in `acks`.
  - Its `log_entry` job holds back the `human` entries of the comments in
    `acks`, and writes the rest. When a rework verdict names an id that is not
    an unanswered comment of a trusted person, or names none, it holds every
    `human` entry of that run: the steward may have answered the wrong
    comment, so every comment of the run comes back to the next one.
  - The `verdict` job dispatches the rework, one record (the key is a checksum
    of the sorted comment ids and the request's words, so an edited comment,
    quoted anew, is a new rework), and only then writes the held entries. It starts none,
    and writes a note "Request not started; comment <id> stays unanswered" for
    each comment, when the PR is not open or not a draft (the re-draft failed),
    when another rework holds it, when the PR is stuck at rework, when the
    verdict has no words or a wrong id, and for a second rework verdict in the
    same run.
  - A request whose rework record has already started but whose comments are
    still unanswered (a write failed) is answered, not sent again: the
    `verdict` job writes its held entries and no second rework runs.
  - Degraded: the entries are written at the dispatch, not when the rework
    runs. A dispatched rework that then never starts (it waited past the
    lease, the PR was closed) leaves its comments answered; a person who sees
    the `Expired rework` record comments again.
- **The log writer writes only its own comment.**
  - `src/lo-log.sh` is a port of the reference's `lo-log.sh`, which carries
    the trust fix (#37); its header names the checksum it was ported from,
    and the build refuses once the reference's copy changes. It writes only
    into the log comment of `LO_GH_LOGIN`, the loop's login, and escapes
    `<!--` in what an entry quotes.
  - It reads the comment back after each write. When the entry is not there
    (another writer's write of an older copy won), it writes it again, up to
    3 times, and then fails.
  - A stranger who posts the log header first gets nothing written into their
    comment. The loop starts its own comment, and `classify-draft.sh` answers
    `needs-human` for the two logs until a person deletes the stranger's
    comment.
  - When the reference's `lo-log.sh` carries the fix, `GHAW_SCRIPTS` can take
    it instead.
- **One writer per PR, a lease and a budget.**
  - **One group per PR.** Every agent workflow on a PR, and every router run
    on that PR, shares the concurrency group `watchloop-pr-<n>`
    (`cancel-in-progress: false`, `queue: max`), so every writer of the PR's
    log waits for the one before it. A CI run and the cron, which name no one
    PR, only dispatch the router once per PR; they write no log.
  - **The lease.** A record younger than `lease` minutes at the same stage
    and key, whose run has not started yet, answers `busy`. Once the run's
    gate wrote its start note, the run is over by the time a router runs
    again on that PR, since both hold the PR's group.
  - **A dispatch that never ran.** When `gh workflow run` fails, or the queue
    cancels the run before it starts (GitHub keeps 100 pending runs in a
    group), the record gets "Unsent <stage> at <key> [<n>]": it is not
    counted and holds no lease. The router finds a cancelled run by its name,
    `watchloop <stage> #<pr> <key> [<n>] <nonce>`, the next time it routes
    the PR. The nonce is the record's own, so a run of the same slot from
    before a stuck note (slots start at [1] again after one) is never taken
    for the new record's.
  - **A late start.** A run that waited in the queue past the lease is
    refused, and its gate writes "Expired <stage> at <key> [<n>] before its
    start". That record ran no agent, so the budget does not count it.
  - **The race check.** After writing its record the router reads the log
    again; when another record took the same `[<n>]` first, it stands down
    (`lost`) and dispatches nothing.
  - **The budget.** At `budget` records at one key (expired and unsent ones
    aside), the next route writes `pr-gate.sh`'s stuck note instead of a
    dispatch. Only records after the stage's own newest stuck note count (one
    labelled with the stage, or with a state the router sends to it), so what
    the note says releases the PR (a trusted person's comment, a push, a body
    edit) also gives it a new budget. Another state's stuck note at the same
    evidence leaves this stage's budget where it was.
  - **The run cap.** Before each dispatch the router also counts the stage's
    `workflow_dispatch` runs of the last 24 hours at this PR and key, from
    the Actions API (paged), by the run name's prefix `watchloop <stage>
    #<pr> <key> [`. At `3 × budget` it writes the stuck note and stops. The
    count does not read the log, so a deleted or edited log comment does not
    reset it.
    - **It fails closed.** When the listing fails, or the API counts more
      runs than it pages (with the `created` and `event` filters the endpoint
      returns at most 1,000 results, across every PR, so a cut list would
      undercount), the route dispatches nothing and writes no record, and
      `wl` says why.
    - **A failed listing is quiet on the PR.** The PR shows nothing: the
      failure is a red router run in the Actions list, with the reason in its
      log. Every router event (a trusted comment, a CI run) and the 30-minute
      sweep try again.
    - **At the cap a key waits up to 24 hours.** A person's comment at the
      same head releases the stuck note, but the next dispatch at that key is
      capped again and gets no run. Only a push (a new key) or time clears
      it.
    - **A writer can reach the cap on purpose.** Someone with `actions:
      write` can dispatch runs by hand whose names start with the PR's
      prefix and hold that key for 24 hours with no agent run. Only writers
      can; it holds a PR, never frees one.
  - **The stuck check.** The `after` job compares the PR's evidence with the
    gate's, read after the gate's start note. When a stage left none, it
    writes the stuck note at once.
  - **Failure paths.** A failed or cancelled agent, or a failed gate, goes
    back to the router, never to a silent end. The lease, the budget and the
    run cap bound how often that repeats.
  - **What remains:**
    - A person's push or comment that lands while an agent runs.
    - Two loops on one repository with the same `owner`.
    - GitHub keeps at most 100 pending runs in one group; more are not
      queued.
    - A write to the log from outside the loop's group (a person editing the
      comment) can still lose an entry after the read-back.
  - **Notes are no progress.** The shared `pr-gate.sh` counts no `note`
    entry as evidence, so the dispatch records, start notes and expiry and
    unsent marks change nothing, and a stage that writes only notes is stuck.
    Its stuck record counts only in the gate's own exact line, in the loop's
    own log, at the current evidence, so a note that only looks like one
    neither holds nor releases a PR. Every exact record at the current
    evidence holds its own state (`stuck_in`): a later record adds a state
    and never releases one, and only new evidence (a push, a trusted person's
    comment or review, a body edit, an entry that is not a note) releases
    them all. The router (`classify`), the steward's comment path and every
    stage's gate check the state against that list. `wl log` refuses a
    summary with the stuck record's words; `pr-gate.sh` writes its record
    through `lo-log.sh` directly. The loop's own login is never a trusted
    person. gh-aw keeps its dispatch records in the log rather than in
    `pr-gate.sh`'s lease comments: the PR's concurrency group already holds
    the PR for one run at a time.
- **The trust boundary is write access to the repository.** A stuck record
  only holds a PR; no record releases one, so an entry written to the log
  cannot free a PR the gate has stopped. But the log is one comment, and
  GitHub lets anyone with write access to the repository edit or delete
  comments on its pull requests, the App's included. So can whatever holds
  the loop's own login: the App's private key (`WATCHLOOP_APP_PRIVATE_KEY`),
  or, with `identity=actions`, the job tokens of the repository's workflows.
  Another workflow's `GITHUB_TOKEN` with `issues` or `pull-requests: write`
  can probably do the same to the App's comment (**unverified**: inferred
  from GitHub's rule, not run). No record format prevents it. Deleting the
  comment takes the stuck records, the dispatch records, the budget and the
  lease with it, since all of them live there. The agent job holds none of
  these credentials: its token reads only, and its writes go through the
  safe-output jobs that `wl` filters. What still bounds the loop after a
  deletion:
  - the run cap, which counts runs in the Actions API, not the log (a person
    with write access can delete runs too);
  - the PR's concurrency group, one run per PR at a time;
  - the rate of router events: trusted comments, CI runs, the sweep.
- **Tickets: a budget per ticket, a breaker, and un-claim.**
  - The implement run's name is `watchloop implement <ticket> <branch>`. The
    implement gate counts those runs (`gh run list`, the newest 100) and
    refuses past `budget` for one ticket.
  - When an implement run opens no PR and the ticket is under its budget,
    `after` moves it back to the ready state (`tracker-linear unclaim`, only
    while it is still as the claim left it) and says so. At the budget it
    stays in progress with a warning: a person looks.
  - A claim whose dispatch fails is moved back at once.
  - **The breaker.** While the newest finished implement run of the last
    `breaker` hours opened no PR, the sweep claims no ticket and says why.
  - At most `max_tickets` claims per sweep.

## Install

Nothing here has been run; these are the steps as the docs describe them.

1. **A GitHub App** for the loop, installed on the one repository, with these
   repository permissions: Contents read and write, Pull requests read and
   write, Issues read and write, Actions read and write (to dispatch the
   workflows), Checks read, Commit statuses read. Note its slug.
2. Build for your repository:
   ```
   tools/build-target gh-aw --set app_login=<app-slug>[bot] --set base_branch=main \
     --set ticket_prefix=ENG --set assignee_tier_ids=<linear-user-id> --set ci_workflows=CI --out <dir>
   ```
   This compiles with `gh aw` v1.2.2, which you install with
   `gh extension install github/gh-aw --pin v1.2.2`. If you add
   `--no-compile`, run `gh aw compile` in your repository yourself.
3. Copy `<dir>/.github/` into the repository and commit it to the default
   branch. `workflow_dispatch` and `workflow_run` use the default branch's
   files.
4. Set the variable and the secrets (next section).
5. Create the label `pr_label` (default `watchloop`).

Every generated job declares its own `permissions:`, so the repository's
default workflow permissions need no change. With `identity=actions` only,
allow GitHub Actions to create pull requests in the repository's Actions
settings; that setting also lets every workflow's token approve PRs.

To stop the loop, disable `watchloop-router` in the Actions tab. No agent
starts without the router's record.

## Secrets and costs

| name | needed | what for |
| --- | --- | --- |
| variable `WATCHLOOP_APP_CLIENT_ID` | with `identity=app` | the App's client ID (`client-id` of gh-aw and of `create-github-app-token` v3, where `app-id` is deprecated) |
| secret `WATCHLOOP_APP_PRIVATE_KEY` | with `identity=app` | the App's private key |
| secret `ANTHROPIC_API_KEY` | yes | The agents run Claude Code on an Anthropic API key, **billed per token**. gh-aw's Claude engine: "Subscription OAuth tokens are unsupported", so a Claude Pro or Max subscription cannot pay for these runs |
| secret `LINEAR_API_KEY` | for tickets | `tracker-linear` in the router (list, claim, unclaim), the implement gate (read), the rework gate (read), the `after` job of implement (unclaim) and the steward's `ticket` job (search, create). Without it the sweep takes no ticket and says so |
| secret `GH_AW_CI_TRIGGER_TOKEN` | with `identity=actions` | A fine-grained PAT with `Contents: Read & Write` on this repository. gh-aw uses it to push an extra empty commit so that CI runs: pushes and PRs made with `GITHUB_TOKEN` start no workflows. Without it, the required check never turns green on the loop's commits and every PR stays a draft until a person pushes |

`GH_AW_GITHUB_TOKEN`, `GH_AW_GITHUB_MCP_SERVER_TOKEN`, `COPILOT_GITHUB_TOKEN`
and the OTLP secrets appear in the lock files' manifest. They are gh-aw's
optional overrides.

What a run costs:

- **Model calls.** Each stage is an agent run plus a threat-detection run on
  the same engine and key. gh-aw caps them with its AI-credit limits: 1000 for
  the agent (`vars.GH_AW_DEFAULT_MAX_AI_CREDITS`) and 400 for detection
  (`vars.GH_AW_DEFAULT_DETECTION_MAX_AI_CREDITS`).
- **Actions minutes, on a private repository.** Every comment on any issue or
  PR starts a router workflow run, and so does every entry the loop writes to
  its own log (an App's comment starts workflows, unlike `GITHUB_TOKEN`'s).
  The router's job `if:` skips, before anything queues, a comment on an
  issue, a comment by the loop's own login, and a comment by anyone the loop
  does not listen to (`feedback_logins`, or else not the repository's owner, a
  member or a collaborator). A skipped job uses no runner; only the skipped
  run shows in the Actions list. The concurrency group is on the job so that
  a skipped job takes no place in the PR's queue: **unverified**, since
  GitHub's docs do not say whether a job's `if:` is evaluated before its
  concurrency group is joined. Should it be the other way round, a skipped
  job holds the PR's place only for the moment it takes to skip. The job runs for a trusted person's
  comment, every 30 minutes, and once per open PR of the loop per sweep and
  per CI run. Each agent workflow runs a gate, the agent job (up
  to `timeout` minutes, 45 by default), detection, the safe outputs, each
  custom job and `after`, each on its own runner. Public repositories pay no
  minutes on GitHub's runners.
- **Writes nobody asked for.** None: report issues, the detection issue and
  gh-aw's footers are off. The dispatch records and start notes are entries in
  the PR's own log.

## Settings

Build-time only, with `--set <key>=<value>` and `--out`. They are written into
`.github/watchloop/settings.env` and into the workflows' frontmatter.

| key | default | meaning |
| --- | --- | --- |
| `identity` | `app` | `app`: every write is the GitHub App's; `actions`: `github-actions[bot]` with `GITHUB_TOKEN`, the weaker fallback |
| `app_login` | `` | the App's bot login, `<app-slug>[bot]`: the log's author, the PRs' author and the only bot in `trusted-users`. Empty with `identity=app`: every step refuses |
| `base_branch` | `main` | the branch to cut from and target |
| `owner` | `` | the tag in the marker (`🌙 lo:<owner>`); required when two loops share one repository |
| `required_check` | `Test` | name prefix of the CI check that proves the workflow ran, or `:required` |
| `feedback_logins` | `` | logins whose comments steer the loop; empty: owner, members and collaborators |
| `feedback_since` | `` | nothing older is read as feedback |
| `ticket_prefix` | `ENG` | the Linear team's key |
| `assignee_tier_ids` | `` | Linear user ids, tier 1 then tier 2; with none, no ticket is taken |
| `allow_unassigned`, `allow_backlog` | `0` | as in ticket-intake |
| `ready_state` | `Todo` | the Linear state that means ready |
| `default_project` | `` | a Linear project id for a claimed ticket without one |
| `ci_workflows` | `CI` | CI workflow names whose completion routes their PRs; empty: the sweep only |
| `pr_label` | `watchloop` | the label on the author's draft PRs |
| `agent_model` | `opus` | `engine.model` |
| `network` | `defaults` | `network.allowed` for the agents (ecosystems or domains) |
| `timeout` | `45` | minutes per agent |
| `max_tickets` | `1` | tickets claimed per sweep |
| `breaker` | `24` | hours the sweep claims nothing after an implement run that opened no PR |
| `budget` | `2` | dispatches of one stage at one key before the PR is held; implement runs per ticket |
| `lease` | `90` | minutes a dispatch record holds its stage and key, and admits its run |
| `stop_after` | `` | gh-aw `stop-after` for the agent workflows (`+30d`) |
| `ui_paths` | `` | `LO_UI_PATHS`, a jq regex of user-visible paths |
| `review_command` | `` | the reviewer's command; empty: it reads the whole diff |

## Capability table

How this target does each capability, graded against the reference: the
`SKILL.md` loop with `cca` agents on the user's machine.
[`../../TARGETS.md`](../../TARGETS.md) has these grades beside Archon's and
Warp's.

| capability | gh-aw | grade |
| --- | --- | --- |
| a stage per role, fresh context | a workflow run per dispatch | 1:1 |
| `fix` continues `review` | one agent run, one prompt | 1:1 |
| the router decides without a model | `wl route` in a plain workflow | 1:1 |
| promote only on `ready` at the verdict's head | `wl promote` | 1:1 |
| the re-draft before a rework, by the steward only; no agent promotes | the steward's `redraft` tool, a job that re-drafts the loop's PR; the `verdict` job dispatches only on a draft | 1:1 |
| the `human` entries of a request routed to rework | held by the `log_entry` job, written by the `verdict` job when the rework is dispatched | degraded (a dispatched rework that never starts has answered its comments) |
| one rework per PR per pass, for all its requests | one `verdict`, every comment's id in `acks`; a second rework verdict in a run starts nothing | 1:1 |
| standing rules; no unfilled placeholder | at build time; also no `${{ }}` but the allowlisted ones | 1:1 |
| an agent starts only on the router's word | the gate admits only a run its dispatch record names, once | 1:1 |
| no model sees an untrusted comment | the router filters first and the steward gets ids only; but `approved` passes everything in a private repository, `bash` and the network are outside the filter, and with `identity=actions` every workflow's bot comment is trusted | degraded |
| the trust filter, and the count of what it left out | `pr-gate.sh` (`left_out`, on stderr in the run's log) | 1:1 |
| the loop's own identity | a GitHub App's `[bot]` login; `github-actions[bot]` only as a fallback | 1:1, not run |
| one log comment | `lo-log.sh`, through a safe-output job after the agent ends. The agent cannot read its own entry back while it runs | degraded |
| the log writer writes only its own comment | the trust-fixed `lo-log.sh`, which reads each write back | 1:1 |
| one agent per PR | one concurrency group per PR for every writer, the lease and the race check in the log | 1:1, not run |
| a stage that leaves no evidence stops | `after`: the stuck note at once; across runs the budget in the log | 1:1 |
| a failed stage goes back to the router | `after` always runs | 1:1 |
| threat detection on the agent's writes | blocks every write; the stage is stuck at once | 1:1 (more than the reference has) |
| trigger: a comment | `issue_comment`; a review only by the sweep. A comment on a PR the router holds as `needs-human` (a finished split, an edited log, a log whose edit history was not read whole) is not answered until a person clears the hold: the comment goes through the router, which ends on `needs-human`. Archon and Warp gate a comment before they classify, so they answer it | degraded |
| trigger: CI done | `workflow_run` of `ci_workflows`, queued, never dropped | 1:1 for Actions CI |
| trigger: a ready ticket | the 30-minute cron | degraded |
| the sweep | the 30-minute cron | 1:1 |
| the tracker (Linear) | `tracker-linear`, validated against a stub only | degraded |
| a draft PR before the code | the PR opens after the agent ends, finished | degraded |
| PR body edits | sanitized by gh-aw: mentions neutralized, URLs outside the allowlist redacted | degraded |
| CI on the agents' pushes | the App's pushes start CI; with `identity=actions` only with `GH_AW_CI_TRIGGER_TOKEN` | 1:1, not run |
| files an agent may change | `.github/`, `.claude/` and the other dot folders, `CLAUDE.md`, `AGENTS.md`, `CODEOWNERS`, `SECURITY.md` are never pushed: the stage fails and holds | degraded |
| the steward files a ticket | the `ticket` job; duplicates checked by exact title only, the agent cannot search | degraded |
| the steward starts the rework | its `verdict` job dispatches `watchloop-rework` with the request and the ids, then writes the held acks | 1:1 |
| split | stacked `create-pull-request`, at most 4 layers, each with its `branch`; the agent leaves the original PR open. The agent cannot know the layers' numbers, so the `layers` job finds this repository's open PR of each branch and writes the `split` entry `Layers: #<n>, …` (a missing one, or a branch name outside `[A-Za-z0-9._/-]`: a note instead), and the `log_entry` job drops a `Layers:` entry the agent wrote. The `layers` job runs whenever the agent asked for a PR, whatever the `log_entry` and create-pull-request jobs did. That gh-aw opens each layer on the agent's `branch` (`preserve-branch-name: true`) is unverified: no real run yet. The router then answers `needs-human`, and a person closes it; a comment on the original is not answered meanwhile (trigger: a comment) | degraded |
| merge the base | a merge commit pushed unsigned (`signed-commits: false`) | 1:1, not run |
| screenshots (a browser, an upload) | none: `Not visual:` or stuck | degraded |
| `REVIEW_COMMAND` | none unless `review_command` is set | degraded |
| capacity: one agent per 2.5 GB | Actions runners; one agent per PR | degraded |
| Step 2's order (feedback, drafts, tickets) | the sweep routes PRs before tickets; events run beside it | degraded |
| a stranded ticket | moved back to ready under its budget, else a warning; the breaker stops claims | degraded (a warning, not a report) |
| pays with a Claude subscription | no: `ANTHROPIC_API_KEY`, per token, two model calls per stage | degraded (an API key) |
| a merge channel | none | missing |
| Step 5: report what landed | the Actions run list only | missing |
| 2b, 2b2 on promoted PRs, 2e, restack, the `invalid` label | not in the flow (`not_in_flow`). The agents' copies of the skills leave out the `invalid` paragraph and the sentence of 2a that points at it, and say that 2b's re-draft is not in this flow | missing |

## HTML comments

gh-aw sanitizes what an agent writes: it removes HTML comments, neutralizes
`@` mentions and redacts URLs to domains outside its allowlist. The log is
HTML comments, so **the agent never writes the log**. `log_entry` hands a
kind, a summary and a detail to a custom safe-output job. That job's step runs
the pinned `lo-log.sh` with `gh api`, which writes the markers, so GitHub stores
them as written. The detail passes the sanitizer first, so a detail's own HTML
comments are gone, as is a quoted marker. `lo-log.sh` escapes what survives.
The PR body goes through `update-pull-request`, which also sanitizes; the
body's marker is plain text (`🌙 lo:<owner> opened by …`), so it survives.
`<details>` and `<summary>` are on gh-aw's allowed list. Unverified: that an
`@`-neutralized login in a `human` entry reads well.

## Documented, and not run

What gh-aw's and GitHub's documentation and source settle, though nothing
here has run on GitHub:

- `concurrency.queue: max` exists (GitHub changelog, 2026-05-07, "concurrency
  groups now allow larger queues"); up to 100 runs can be pending in a group.
- A concurrency group spans workflows: it holds "another job or workflow
  using the same concurrency group in the repository".
- `trusted-users` accepts a `[bot]` login (gh-aw's integrity docs).
- A custom safe-output job's inputs are sanitized like the built-in outputs,
  and a `choice` input is checked against its options
  (`collect_ndjson_output.cjs`, `validateItemWithSafeJobConfig`).
- `safe-outputs.threat-detection.continue-on-error: false` compiles to
  `GH_AW_DETECTION_CONTINUE_ON_ERROR: "false"`, and a custom job's own `if:` is
  added to gh-aw's condition (checked in the compiled lock files).
- `protected-files: {policy: blocked}` compiles to
  `protected_files_policy: blocked` with `protect_top_level_dot_folders`
  (checked in the compiled lock files).

## Validated, and not run

- **`gh aw compile` v1.2.2.** `tools/build-target gh-aw` compiles all 8
  workflows with 0 errors and 0 warnings. It does this offline: the proxy is
  set to a dead port and the token is invalid, with the checked-in
  `.github/aw/actions-lock.json`. The output is byte-identical on every run,
  and `tools/build-target --check` compares it. Without the pinned `gh aw`,
  `--check` checks the lock files against `compiled.txt` instead and says so
  with a WARN; under CI (`CI` set) a missing or other `gh aw` fails instead.
  CI installs the release binary of v1.2.2 and refuses it unless its sha256
  is the one [`gh-aw.sha256`](gh-aw.sha256) records. The compile directory is
  `<base>/watchloop-ghaw-compile-<hash of the checkout's path>`, one per
  checkout, where `<base>` is `$RUNNER_TEMP` in GitHub Actions and
  `${XDG_CACHE_HOME:-~/.cache}/watchloop` elsewhere (the directory is this
  user's own, mode 700; `<base>` itself is left as it is).
- **actionlint 1.7.12** passes the 8 lock files and the router, except for
  three kinds of finding that gh-aw itself writes and actionlint does not know
  yet: `concurrency.queue`, a job's `cache-mode`, and
  `job.workflow_ref`/`workflow_sha`. Shellcheck and pyflakes were off. It ran
  from a release binary (checksum checked) outside the repository. The test
  runs it when `actionlint` is on PATH or `WL_ACTIONLINT` names it, and prints
  a WARN otherwise, as in `tools/check-core` here.
- **`test/ghaw-cases.py`** (in `tools/check-core`), offline, 330 cases
  (one more with actionlint). It runs `wl` and the pinned scripts against a
  fake `gh` and a fake tracker on recorded PRs, with no network and no token.
  Its work directory is `<base>/watchloop-ghaw-cases-<hash of the
  checkout's path>` (the same `<base>`), and it points the fake `gh` at this checkout's on every
  run. The cases:
  - the log writer, a stranger's log header, and a write lost to another
    writer (written again; given up after 3); a read-back that fails after
    a write, and comments that cannot be read at all (the writer stops, and
    the log comment is never doubled);
  - a fork;
  - a stranger's, a member's and a `FEEDBACK_LOGINS` comment;
  - the dispatch record, the lease, the budget, the stuck hold, and two
    routers at once (the second stands down);
  - every gate answer, including a run with no record, a forged key, a record
    taken twice, a record past the lease and one a newer record replaced;
  - the `after` job on success without evidence, with evidence, on failure,
    after refused writes, after a failed detection and after a failed gate;
  - tickets: the claim, a failed dispatch (un-claimed), a run without a PR
    (un-claimed under the budget, held at it), the per-ticket budget and the
    breaker;
  - the review's attack cases: two rework requests at one head, in two runs
    on two comments (both dispatched and acked), the same comments again
    within the lease (no second rework), a rework that waits past the lease
    (expired), a rework verdict on a PR that is not a draft (no rework, no
    ack, a note), a budget-stuck PR released by a trusted comment, a kind with a
    space and an empty ack (dropped, the rest written), a hand dispatch, a
    forged log by another login;
  - the re-verification's cases: a forged stuck line, record or expiry
    inside a summary (dropped; a plain note is written and the hold stands,
    since a note is no progress); two rework verdicts in one run (the first
    dispatched, the second a note), then the started one again with its ack
    lost (acked, not sent twice); a rework verdict with no id (not sent, a
    note); two verdicts with ids in one run (the first acked at its dispatch,
    the second a note and no ack); one verdict that answers two comments (one
    rework with both ids, both acked); acks naming a wrong id beside a valid
    one (no rework, no entry of the steward's written, both comments left
    unanswered, on a draft and on a PR that is not one); two late starts
    (expired, not counted, no stuck); a run without a PR whose ticket someone
    moved (not "back in Todo");
  - `wl log` refuses the stuck record's words;
  - hold-only stuck records: an exact record for another state at the
    current evidence (written past `wl`, as the loop's login) releases
    neither the router's hold nor the steward's, in the router and the gate;
    a member's comment releases every record of the old evidence;
  - a dispatch that never ran: `gh workflow run` failed (unsent, not busy,
    not counted, a late run refused), a run the queue cancelled (found by
    its name, twice, no stuck note), and a rework whose dispatch failed (no
    ack, the not-started note);
  - the re-verification's third round: the run name carries the nonce; an
    old slot's cancelled run does not mark a new record of that slot unsent,
    its own does; another state's stuck note does not reset a stage's budget;
    the run cap holds with the log comment deleted after every dispatch, and
    lets runs older than 24 hours go; the steward sends no rework while
    stuck at `rework`;
  - a runs listing the API cut off (more counted than listed): no record,
    no run, the reason said; a full listing dispatches again;
  - end to end through the fake: a `review` entry written by the
    `log_entry` job moves `classify-draft.sh`'s verdict from the review to the
    fix pass, and the `after` job sees the evidence;
  - the safe-output jobs: kinds, forged records, acks, the cap, route rework
    (the steward's `redraft` job, then the dispatch, then the held ack; none
    on a merged PR; a failed `gh pr ready --undo` lets the later jobs run,
    which start no rework and write a note and no ack), only the steward
    re-drafts and only it has the second standing rule, and a ticket without
    a key;
  - split, as gh-aw's agent output holds it (one `create_pull_request` per
    layer with its branch): the `log_entry` job drops the agent's own
    `Layers:` entry, the `layers` job writes `Layers: #51, #52` from the
    opened PRs and not a fork's PR on the same branch name, and the router
    then dispatches nothing; with only `create_pull_request` items (no
    `log_entry` job) the `layers` job still writes it; after a failed
    create-pull-request job, and for a layer with no open PR, a note and no
    `Layers:` entry; a branch name outside `[A-Za-z0-9._/-]` reaches the note
    as `(invalid branch)`; the lock runs the `layers` job on
    `create_pull_request` output whatever `log_entry` and `safe_outputs` did;
    a `Layers:` entry holds the PR whatever follows;
  - the rework key: the same comments in another order are one rework; a
    comment edited after its rework started is a new rework; the steward's
    answer list names `acks`;
  - promote; the sweep; the router's events; `--set`;
  - the generated workflows' shape: dispatch-only, a read-only agent, the
    gate before the agent, a concurrency group, pinned scripts, no merge,
    `after` on failure, blocking detection on every custom job, the router's
    per-PR queue on the job, its `if:` that skips its own and untrusted
    comments, and per-job permissions;
  - the compiled lock files: detection not warn-only, every custom job on
    `detection_success`, protected files blocked;
  - identity: the checked-in build refuses, `identity=actions` and
    `identity=app` builds;
  - a snapshot of a `--set` build.
- **Not run:** anything on GitHub. A real run needs an account, an App, an
  Anthropic API key and a test repository: that is the user's step. The
  checklist for that one run:
  1. The workflow runs endpoint: that `created=>=` and
     `event=workflow_dispatch` filter as the run cap expects, and that
     `display_title` is the evaluated run name.
  2. That a `workflow_dispatch` with the App's token starts the stage
     workflows.
  3. That a router job its `if:` skips takes no place in the PR's queue
     (concurrency on the job).
  4. That a run the queue cancels shows as `cancelled` under its run name.
  5. That the agent can read the PR's comments by id at
     `min-integrity: approved`.

  Also unverified:
  - that another workflow's `GITHUB_TOKEN` can edit or delete the App's log
    comment;
  - `push-to-pull-request-branch` with a merge commit;
  - `create-pull-request` with `preserve-branch-name` on the claimed branch;
  - stacked layers for `split`;
  - `tracker-linear` against real Linear;
  - the cost of a run.

## Open problems

- **The draft is not a draft before the code.** The reference opens the PR
  first so a person sees work in progress. Here the PR appears when the
  author's run ends.
- **A private repository's integrity filter passes everything**, and `bash`
  and the network are outside it (What protects the loop).
- **Threat detection doubles the model calls**, and a false positive holds a
  stage until a person looks.
- **Lock files are 165 to 181 KB each.** They are gh-aw's output and are
  reviewed through `compiled.txt` and the source, not line by line.
