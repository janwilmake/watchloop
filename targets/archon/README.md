# watchloop on Archon

The build flow (`flows/build`) as an [Archon](https://github.com/coleam00/Archon)
workflow pack: a ready ticket becomes a draft pull request, the pack reviews and
finishes it, and promotes it only when `checks/classify-draft.sh` says `ready`.
It never merges.

`pack/` is generated: `tools/build-target archon` writes it from `flows/build`
(flow.yaml, the briefs and the skills) and from `checks/pr-gate.sh`, and
`tools/build-target --check` (run by `tools/check-core`) fails when it is stale.
Edit the flow or `checks/pr-gate.sh`, never the pack.

## What is in the pack

| workflow | started by | what it does |
| --- | --- | --- |
| `build-ticket` | the `ticket` binding, item `ticket-<id>` | claims the ticket through the tracker command, holds its branch, runs the author agent (`implement`), and fires the `pr` binding for the draft it opened |
| `build-pr` | the `pr` binding, item `pr-<number>` | one run per PR at a time: the router (`classify-draft.sh`), then the stage its verdict names, again and again in a `loop_group`, until the flow ends: promoted, waiting for a person or an event, or stuck. Started at `steer` when a person commented on a PR that is not a draft |
| `build-sweep` | the `poll` timer (60 s: tickets, comments) and the `sweep` timer (30 min: drafts) | runs no model: lists ready tickets, the loop's drafts whose verdict names a stage, and the loop's PRs with unanswered comments, and fires `ticket` or `pr` for each |

Each role stage is a command node in a fresh context; the commands are the
briefs' sections with the dispatcher's placeholders filled, the skills named by
path (`$PACK_DIR/.shared/skills/…`), the verdict the node answers with
(`output_format`), and the standing rules appended. The fix pass resumes the
reviewer's session (`context: { resume: review }`); nothing else shares one.

`.shared/bin/pr-gate.sh` is the pack's copy of `checks/pr-gate.sh`, which the
Warp and gh-aw targets share. It is the pack's one program of its own, with no model.
Every node that reads a PR calls it: the polls, the start of `build-pr`, and
the router, which runs the pinned `classify-draft.sh` through it. So they all
apply one definition of "the loop's PR" and of "an unanswered comment".

## What the pack guards on its own

These hold with no setting, on a public repository too.

- **Only the loop's PRs.** A PR is the loop's when `classify-draft.sh`'s own
  tests pass: the marker in the body (anchored, so `lo:night` does not match
  `lo:nightly`), not from a fork, opened by a log author (`log_authors`). The
  drafts poll, the comment poll, the start of `build-pr` (outcome `ignored`)
  and the router (`skip`) apply them, so a fork's PR that carries the marker
  gets no agent, and no agent checks out its code.
- **Only trusted people steer it.** An unanswered comment counts only from
  `feedback_logins` when set, and otherwise only from the repository's owner,
  members and collaborators (GitHub's `author_association`). A stranger's
  comment starts nothing, and the steward is given the exact comments to
  answer and told to act on no other. Set `feedback_logins` on a public
  repository to narrow it to named people.
- **A stage that changes nothing stops.** The router compares each verdict
  with the one before it in the run: the same state, head, log entries,
  newest comment and body means the stage it sent the PR to left nothing the
  check can read. A `note` entry does not count as a log entry here: a stage
  that only writes a note did nothing (`checks/README.md`, the progress rule
  both targets share). The run ends `stuck`, the PR is recorded in
  `$STATE_DIR/watchloop-build/stuck/`, and no run sends it to that stage again
  until something on the PR changes. Archon lists a stuck PR in
  `archon workflow attention`. The screenshot and split agents are told the
  exact entry the router reads in place of the work (`Not visual:`,
  `Indivisible:`).
  - **What releases it:** a push, a new log entry other than a note, a comment or review by a
    trusted person (as above), or an edit of the PR body. A new verdict
    state does too.
  - **What does not:** a stranger's comment or review (so a stranger cannot
    buy agent runs on a stuck PR), a bot's comment, a CI re-run, or a fix on the base branch
    that leaves the verdict's state as it was. A red-CI `needs-mergeable`
    whose flake is fixed on `main` stays stuck until someone touches the PR.
  - **By hand:** comment on the PR, or empty its record,
    `: > ~/.archon/workspaces/<project>/state/watchloop-build/stuck/pr-<n>`
    (`$STATE_DIR` is per project, under `$ARCHON_HOME` when that is set; an
    empty record is no record). The next sweep takes the PR up again.
- **No personal Claude settings.** Every agent node sets
  `settingSources: [project]`. Archon's default is `[project, user]`, which
  loads `~/.claude/CLAUDE.md`, the user's hooks and permission rules into
  unattended agents that run with bypassed permissions. The repository's own
  `.claude/` and agent guide still load. Skills do not load either way (Archon
  passes the node's `skills`, none here), and MCP servers come only from the
  node (`strictMcpConfig`).
- **No merge.** No node merges, and every agent node denies `gh pr merge`, the
  GitHub merge API (`pulls/<n>/merge`, `merges`, GraphQL `mergePullRequest`
  and auto-merge), closing a PR (`gh pr close`, `state=closed`,
  `closePullRequest`), approving one (`gh pr review --approve`/`-a`,
  `APPROVE`), a force-push (`--force`, `-f`, a `+` refspec) and a `git push` to `main`, `master`, `trunk`, `dev`,
  `develop` and the flow's `base_branch` default (`denied_tools`). Archon does
  not fill settings into `denied_tools`, so a configured base branch or a
  repository default branch with another name is denied only in a pack you
  build for it: `tools/build-target archon --protect <base> --protect <default>
  --out <dir>`, and use `<dir>` where these steps name `targets/archon/pack`.
  Without that, such a branch is guarded by the standing rules and the branch
  protection alone. All of it is a speed bump, not a wall: the token can still merge, and `bash -c`, an HTTP
  call with `gh auth token` or a bare `git push` with an upstream set pass the
  rules. The agents' copy of `draft-means-something` leaves out its merge
  procedure.
- **A node's output is data in a bash node.** A bash node takes another
  node's output field only as a whole assignment (`why=$held.output.why`).
  Archon quotes the value itself: a string in single quotes, each `'` as
  `'\''`, a number or boolean raw. So a reason or a request with an
  apostrophe, `$( )` or backticks stays one value and never runs.
  `archon validate` warns about any other form, and the pack has none.
  `test/gate-cases.py` quotes as Archon 0.18.0 does and passes a `why` with
  an apostrophe and shell syntax through.

## Install

Needs Archon 0.18.0 or later with the claude provider, the `claude` CLI logged in,
`gh` logged in to the repository's host, `git`, `jq` and `bash`.

1. **The core, pinned and clean.** Check out a release of watchloop somewhere the
   PRs never touch: `git clone --branch <tag> https://github.com/janwilmake/watchloop ~/watchloop-core`,
   with `<tag>` the first release that has both `checks/` and `targets/archon/`.
   No release has them yet: until one is tagged, clone `main` and check out a
   commit that has them (`git -C ~/watchloop-core checkout <sha>`).
   The router runs its `checks/classify-draft.sh`, and every agent writes the log
   through its `lo-log.sh` (checks/README.md: a pinned copy, never the PR's own
   checkout). Use a clean checkout, not a live watchloop install: `lo-log.sh`
   reads a `.env` from its own folder, which would override the pack's owner and
   repository.
2. **The pack.** Once a release is tagged,
   `archon plugin add janwilmake/watchloop/targets/archon/pack@<tag>`
   installs it for every project as `janwilmake.watchloop-build`. `archon plugin add`
   fetches a tag (`refs/tags/<tag>`) or, with no `@<tag>`, the default branch; it
   takes no commit sha and no local path. Until a release is tagged, install the
   pack from the clean checkout of step 1 as a project pack, the layout the
   recorded run in `test/` used:

   ```sh
   mkdir -p <project>/.archon/workflows
   cp -R ~/watchloop-core/targets/archon/pack <project>/.archon/workflows/watchloop-build
   ```

   Then `archon validate workflows` in the project checks it.
3. **Settings.** In the project, `.archon/packs/janwilmake.watchloop-build.yaml`
   (`.archon/packs/watchloop-build.yaml` for the copy in `.archon/workflows/watchloop-build`):

   ```yaml
   settings:
     repo: acme/widgets
     base_branch: main
     owner: night
     required_check: Test
     feedback_since: '2026-12-01T00:00:00Z'
     feedback_logins: acme-lead,acme-pm   # on a public repository
     core_dir: /home/me/watchloop-core
     tracker: /home/me/bin/tracker
     log_authors: acme-bot
   ```

4. **The model.** Agents run on `['@watchloop-agent', opus]`: Opus, as the
   reference, unless the install defines the alias
   (`archon ai alias set @watchloop-agent claude sonnet`).
5. **Bindings.** For a plugin install:
   `archon pack bindings janwilmake.watchloop-build --repo github.com/acme/widgets`.
   For the copy in the project, the pack is `watchloop-build`:
   `archon pack bindings watchloop-build --repo github.com/acme/widgets`, run in
   the project, or with `--cwd <project>` when the checkout you run it in has no
   remote that matches `--repo`. Either writes four files and prints how to use
   them: `ticket` and `pr` are fire-only (the workflows fire them by path), `poll`
   and `sweep` are timers (`archon trigger schedule install --config <file>`).
   Items need `store: database` and a registered project (`archon project add`).
6. **Stop.** `archon trigger schedule remove --config <file>` for the `poll` and
   `sweep` files stops the timers; `archon trigger schedule status --config <file>`
   says whether one is installed. Then remove the pack: a plugin install with
   `archon plugin remove janwilmake/watchloop/targets/archon/pack`; the copy by
   deleting that one folder, `<project>/.archon/workflows/watchloop-build`, by
   its literal path (`plugin remove` is only for a plugin install). Runs already
   started finish; nothing else is left running.

No personal-settings step is needed: the pack sets `settingSources: [project]`
on every agent node itself.

### The tracker command

The pack reads no tracker itself. `tracker` names a command that answers:

| call | prints | rule it carries |
| --- | --- | --- |
| `<tracker> list` | one ready ticket per line, `<id> <version>`, in the order to take them | `ticket-intake` 2d: ready status, assignee tiers, `ALLOW_UNASSIGNED`, `ALLOW_BACKLOG`, the team and prefix, blockers, priority |
| `<tracker> read <id>` | the ticket as text | what the author and rework agents read instead of "read it in Linear" |
| `<tracker> claim <id>` | `{"claimed": true\|false, "branch": "<gitBranchName>"}` | `ticket-intake` Step 3: claim only a ticket still ready, as a compare-and-set: read it again right before the one write, and take nothing when its status or assignee changed; an empty branch fails the run |
| `<tracker> search <words>` | `<id> <status> <title>` per line, open and recently closed | the steward's duplicate check before any ticket (2a) |
| `<tracker> projects` | `<project-id> <name>: <summary>` per line | the steward picks the ticket's project ("Every ticket has a project") |
| `<tracker> create <title> <body-file> <project-id>` | the new ticket's id | the steward's "a ticket" answer (2a): ready status, in that project |

**For Linear: [`tracker-linear`](../shared/tracker-linear)**, in
`targets/shared/` because the Warp and gh-aw targets ship it too. It
implements the contract against Linear's GraphQL API with a personal API key.
**Validated against a stub only**
(`targets/shared/test/tracker-linear.test.py`): it has not yet been run against real Linear.
One read-only `list`, `read <id>` and `search <words>` by you against your
workspace is the check that remains; read it before you give it a key.

- It sends only to `LINEAR_API_URL` (default `https://api.linear.app/graphql`),
  and only over https: an `http` URL is refused before the key is sent.
- `list` and `projects` read every page, so a team with more than 250 ready
  tickets loses none.
- `claim` reads the ticket again right before its one write and takes nothing
  when the status or assignee changed. Linear has no conditional update, so a
  window of one round trip remains; after the write the reply must show the
  ticket claimed, or the claim fails.
- **The key reaches the agents.** The agents run as you, and they call the
  tracker command themselves (`read`, `search`, `create`), so an agent that a
  ticket or a comment talks into it can use the key through the wrapper. Give
  it the key of a dedicated Linear user who is a member of the one team only,
  not your own key, whose scope is your whole workspace.

It needs:

- `LINEAR_API_KEY`: a secret. Keep it out of the pack's settings and out of any
  repository.
- `LINEAR_TEAM`: the team key, which is also the ticket prefix.
- `LINEAR_TIER_IDS`: the user ids of `ASSIGNEE_TIER_1` and `ASSIGNEE_TIER_2`.
- Optional: `LINEAR_ALLOW_UNASSIGNED`, `LINEAR_ALLOW_BACKLOG`,
  `LINEAR_DEFAULT_PROJECT` (the project a claimed ticket without one gets) and
  `LINEAR_REPO` (owner/name: drop a ticket whose branch already has an open PR).

A scheduled timer passes only `ARCHON_HOME` and `PATH` to the runs it starts,
so point `tracker` at a small wrapper that sets these and runs `tracker-linear`,
and let the wrapper read the key from your keychain or a file only you can
read. `tracker-linear`'s header lists what it leaves out: a ticket that is
only a production write or needs an artifact no agent has (the author agent
stops on it with `## Blocked on`), and a ticket blocked by a draft PR, which
it holds back until the blocker is Done instead of cutting it as a stack layer.

`test/sandbox/bin/tracker` is a small one over markdown files.

## Settings

| pack setting | FLOW.md setting | note |
| --- | --- | --- |
| `repo` | `REPO` | |
| `base_branch` | `BASE_BRANCH` | |
| `owner` | `OWNER` | |
| `required_check` | `REQUIRED_CHECK` | to `classify-draft.sh` as `LO_REQUIRED_CHECK` |
| `feedback_logins` | `FEEDBACK_LOGINS` | empty: the repository's owner, members and collaborators |
| `feedback_since` | `FEEDBACK_SINCE` | |
| `tracker` | `TRACKER_TEAM`, `TICKET_PREFIX`, `ASSIGNEE_TIER_1/2`, `ASSIGNEE_TIER_1/2_ID`, `ALLOW_UNASSIGNED`, `ALLOW_BACKLOG` | those six are the tracker command's to apply |
| — | `ADOPT_AUTHORS`, `ADOPT_SINCE` | unused: 2e is not in the flow |
| — | `MERGE_LIST` | unused: the pack has no merge channel, so it never merges |
| `core_dir` | — | the pinned core (install step 1) |
| `log_authors` | — | `LO_LOG_AUTHORS`: the logins that open the loop's PRs and write its log; empty: the token's login |
| `ui_paths` | — | `LO_UI_PATHS`; empty: the check's default |
| `review_command` | `REVIEW_COMMAND` (fixed: "the runtime's code-review command") | Archon has none to name; empty: the reviewer reviews the whole diff itself |

## Capability table

What the flow asks for, and how the pack does it.

**1:1**

| flow | Archon |
| --- | --- |
| a stage with one role, `context: fresh` | a `command:` node, `context: fresh` |
| `fix` continues `review` | `context: { resume: review }` in the same loop iteration |
| flat verdicts | `output_format` (JSON schema) on every routing node |
| `switch` on one field | one `when:` per case on the parent's field; the stages of a pass form a tree, so a guard reads only a node that ran |
| `to: classify` (the cycle) | the next iteration of a `loop_group` in the same run |
| the router check | a `bash:` node running the pinned `classify-draft.sh` through `pr-gate.sh`; exit 2 or 3 is `unknown`, which ends the pass |
| `promote` only at the verdict's head | a `bash:` node: reads the head again, `gh pr ready` only when it is the verdict's `head` |
| `redraft` (`pr.draft`), between the steward's `route: rework` and the rework | a `bash:` node: `pr-gate.sh pr` reads the PR again; only an open PR of the loop's goes back in draft (`gh pr ready --undo`), and only `drafted: true` starts the rework. No agent changes a draft state: the standing rules forbid it, and the steward's prompt and skills say this node re-drafts. The steward writes no entry for the comments it routes to rework; it names them in `acks` and says in `understood`, in one line, what it took them to ask. This node writes their `human` entries with `--ack` once the PR is a draft, only for ids `pr-gate.sh` lists as unanswered: the summary is that line, the detail quotes the comment as `pr-gate.sh` read it. A PR that is not open, a failed `gh pr ready --undo` or no valid id writes a `note` and no ack, so the comments stay unanswered for the next steward; when nothing else on the PR changed since the steward started, it also writes the stuck record (at `steer` or `needs-answer`), so an hourly steward does not answer the same comment again until something moves. A PR that is not the loop's gets nothing |
| the standing rules on every prompt; refuse unfilled placeholders | appended to every command at build time; `tools/build-target` fails on a placeholder left |
| the record (one log comment) | `lo-log.sh` from the pinned core; Archon keeps no state the next run needs but the stuck record, which only holds a PR back |
| fresh PR state before a promote | every iteration starts with the router, which reads the forge |
| the unanswered comments | one definition in `pr-gate.sh`, for the router (as `LO_FEEDBACK_LOGINS`), the comment poll and the steward's start |
| a stranded ticket shown to the user | `build-ticket` outcome `no-pr` stops its item, so `archon workflow attention` lists it |

**Degraded**

| flow | Archon | why |
| --- | --- | --- |
| one agent per PR, across every stage | Archon runs one `build-pr` per item `pr-<n>`; `build-ticket` holds the branch in `$STATE_DIR` while its author agent works, and `build-pr` checks that hold | two different workflows may share an item, so the hold is the pack's own file, freed by emptying it; a crash of `build-ticket` leaves it until that run is no longer active |
| Step 2's strict order: feedback, then drafts, then new tickets, filled from the top | two independent pools: `tickets` (capacity 2) and `prs` (capacity 4) | Archon admits by resource, not by a ranked list across workflows, so a new ticket can start while a draft or a comment waits for a `prs` slot |
| triggers `issue.ready`, `pr.commented`, `checks.completed` | polls in `build-sweep`: tickets and comments every 60 s, drafts every 30 min | no tracker source in Archon; GitHub events need its webhook source plugin, which the pack does not configure. A check that settles waits for the next sweep |
| a failed start is tried again on the next tick | each poll's delivery id carries the hour: a start that failed is fired again in the next hour | Archon drops a repeated delivery id for good, so a retry needs a new one |
| the tracker (Linear) | the `tracker` command contract; `tracker-linear` for Linear, validated against a stub only. **Not yet run against real Linear: one read-only `list`, `read` and `search` by the user is the remaining check** | Archon has no tracker integration; ticket-intake's rules live in that command, and a few judgements (above) stay with the agent |
| the reviewer's `REVIEW_COMMAND` | the reviewer reads the whole diff | Archon has no code-review command to name |
| capacity: one agent per 2.5 GB of free RAM | fixed: 2 tickets and 4 PRs at once (`capacity` on the bindings) | Archon admits by resource capacity, not by memory |
| keep fixing while each try changes code, with at most two CI-fix tries per head | the router's two-tries rule (`needs-human`), and at most 12 router-plus-stage passes per run (`MAX_PASSES`), then outcome `exhausted`; a stage that left no evidence ends the run `stuck` at once | a `loop_group` needs a bound, and a hot loop costs a model run per pass |
| the agent's tools: a browser, an upload tool, a media tool | whatever the claude provider gives the agent | the `screenshot` stage runs, but without a browser and `gh-attach` it can only answer `Not visual:` or leave the gate shut, and then the run ends `stuck` |
| `cca` agents in their own windows and Chrome sessions | Claude Agent SDK sessions in Archon worktrees | each run has its own worktree, which the router resets and cleans (`git reset --hard`, `git clean -fd`) before every stage, so a stage reads no file or note the one before it left; ignored files (installed dependencies) stay. It never cleans a live checkout |
| the steward starts the rework | the steward answers `route: rework` and the person's words, and the `rework` node runs next | Archon nodes do not spawn agents; the route is the flow's own |
| no web fetch or search, and no tool that sends to a customer | `WebFetch` and `WebSearch` denied on every agent node; MCP servers only from the node (none) | `curl` in the shell remains, as `standing-rules.md` says. That claude.ai connectors stay out rests on Claude Code honouring `strictMcpConfig`, which this pack does not prove |

**Missing**

| flow | why |
| --- | --- |
| a merge channel (a person's order, e.g. in Slack, from `MERGE_LIST`) | nothing in the pack can tell a person apart from the accounts the loop posts through, so it never merges. Archon's attention queue answered by a signed-in person could be one later |
| Step 5: report what landed | no report of merged PRs, promotions or stuck PRs is sent or written; `archon workflow runs` and `archon workflow attention` are where a person reads them |
| 2b (re-draft a promoted PR), 2b2 on promoted PRs, 2e (adopted PRs), restack, the `invalid` label | not in the flow (`flow.yaml`, `not_in_flow`): `classify-draft.sh` skips promoted PRs. The agents' copies of the skills leave out the `invalid` paragraph and the sentence of 2a that points at it, and say that 2b's re-draft is not in this flow |
| `needs-human` and `waiting` told to a person | the pass ends; nothing is sent (no messages). The PR body and log say what the person owes |

## Verified

- `test/gate-cases.py`, offline: the pack's own node scripts on recorded
  replies. A fork's PR with the marker is ignored by both polls and by a
  comment's start; a stranger's comment dispatches nothing while a member's
  fires the steward once; a stage that left no evidence, or only a note, ends the run `stuck`,
  and the record holds the PR in the router, the drafts poll and a comment's
  start until a push or a member's comment, while a stranger's comment and
  review leave it in force; an unchanged draft keeps its delivery id within
  the hour; a steward's start with nothing left to answer runs no agent
  (outcome `stopped`); the log author's own plain comment is a request; a
  note that copies a stuck record neither holds nor releases a PR; the
  `redraft` node puts the PR back in draft and only then acks the unanswered
  comments the steward named, each with its line and the comment quoted, and
  on a failed `gh pr ready --undo`, a merged PR or no valid id writes a note
  and no ack (and the stuck record, when nothing else changed; not when the
  steward's pass changed something); an ack whose write fails leaves only
  that comment unanswered, and the rework still runs; acks and a line holding
  `$(…)` run nothing; a fork's PR gets nothing; a pack built with `--protect`
  denies that branch too.
- `targets/shared/test/tracker-linear.test.py`, offline: `tracker-linear` against a stub of
  Linear's API: the order of `list`, every page past 250, a claim that a
  person beats between the reads, https only.
- `test/replay.sh`: both, plus the recorded router verdicts and `--check`.
- `test/` also holds a run of an earlier build of this pack (with a
  `classify-draft.sh` from before the rework rule, the run's pinned `core_dir`)
  end to end on a sandbox: real Archon, real Claude Code
  agents on the local login, a fake `gh` and a markdown tracker. `gh` and
  `git` cannot reach GitHub; an agent's `curl` is not blocked. `pr-gate.sh`
  and the denied tools changed after that run, which was not repeated; the
  offline tests above cover the current pack. `test/README.md` says what ran
  and how to run it again.

`tools/check-core` runs the first three and `tools/build-target --check`.
