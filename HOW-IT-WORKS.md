# How it works

Two mechanisms carry the whole loop. Neither is something you have to know to run
it — read this when a run looks wrong, or when you want to change it.

## The gate — one `bash` call, no model

```
$ /watchloop
waiting for work - probe every 60s, give up after 40m
17:22Z NO - slots=1, nothing to take; no drafts; linear ready column empty
17:41Z NO - no slot: ram 2.2gb free, 2.5gb per agent, busy=1; 1 draft(s) waiting
load1=1.80 freegb=2.5 diskgb=855 busy=0 slots=1
FEEDBACK: [{"pr":768,"id":5327779919,"who":"a-teammate","state":"MERGED"}]
DRAFTS: [772]
--- woke after 26m ---
```

`gate.sh` answers "is there anything to do?" in one shot and prints either a `NO`
line **with its reason** or a compact context block. It covers capacity, reaps
leaked dev servers, re-checks the PRs it already promoted, finds comments nobody
has answered, and — the part that used to be impossible from a shell — **reads the
Linear ready column directly**, through the
[`agent-codemode`](https://github.com/janwilmake/agent-codemode) CLI.

`agent-codemode` inherits Claude Code's [Linear MCP](https://linear.app/docs/mcp)
OAuth from the Keychain, so the gate queries Linear with **no token, no model and
no cost**.

Run it as `gate.sh --wait` and it blocks until work exists, then exits — and that
exit is what wakes the model. A night with nothing to do costs zero turns instead
of one every five minutes.

## The draft gates as one check

`checks/classify-draft.sh <owner/repo> <pr>` applies the five draft gates of
2c (and the unanswered-comment test of 2a) to one PR, and prints a flat JSON
verdict. The tick does not need it: it exists so another runtime (Archon, Warp
Factories, GitHub Agentic Workflows) can drive the same flow from the evidence
on the PR. [`checks/README.md`](checks/README.md) says what each state asks of
the caller and how to call it.

## One flow, several runtimes

The loop above is the reference: `SKILL.md`, its `references/` and its scripts at the repo root,
run by Claude Code on your machine. Nothing in it reads the other folders, so
it runs as it did before they came.

- **`flows/`** holds what is true on any runtime: `flows/build/` from the
  root `SKILL.md` and its `references/`, and `flows/customer/` from `runtime/customer/SKILL.md`.
  The units (`FLOW.md`, the briefs, the skills, `ledger.md`) are generated
  from each `SKILL.md` by `tools/extract-core`; `flow.yaml` and each
  `extract.yaml` are written by hand. `flows/build/flow.yaml` is the build
  flow as data: stages, the flat verdict each stage answers with, switches on
  one field of a verdict, triggers, the record.
- **`checks/`** holds the decisions no model makes. `classify-draft.sh` is
  the router: which stage a draft needs next, or `ready`. `pr-gate.sh` wraps
  it for the targets: only the loop's PRs (the marker, not a fork, opened by
  a log author), only trusted people's comments, and the stuck record. A
  stage that leaves no new evidence (no push, no log entry but a note, no
  trusted comment, no body edit) is recorded as stuck, and no run sends the
  PR there again until it changes. A runtime whose runs keep no disk takes
  each PR in a lease comment, so two runs never work one PR.
- **`targets/`** holds the flow built for Archon, Warp Factories and GitHub
  Agentic Workflows by `tools/build-target`. Each runs a pinned copy of the
  checks, never the PR's own checkout, so a PR's code never decides what
  happens to it.
  [`TARGETS.md`](./TARGETS.md) says what each does as this loop does, what
  it does less well, and what it cannot do.
- **`runtime/customer/`** is the customer flow's runtime, customer-watch,
  byte-identical to its upstream at the commit `runtime/upstream.txt` pins.
- **`tools/`** keeps it honest: `tools/check-core` runs the extraction, the
  pin, the private-term scan, `tools/check-flow`, `tools/build-target
  --check` and every offline suite.

## How it tells your comments from its own

Every agent posts through your own `gh`, so every comment on every PR carries
**your** GitHub login. The author field can never separate a person from a
machine. So the loop marks its own instead:

- The loop writes **one comment per PR, its log**, marked `<!-- 🌙 log -->`.
  Every action — a review, a fix pass, a merge of the base, an answer to you — is
  one collapsed entry with a one-line summary, oldest at the top and newest at
  the bottom. `lo-log.sh` is its only writer. Promoting and re-drafting write
  nothing: the draft state is the record.
- An unmarked comment on a PR the loop opened is a person talking to it. A 🌙
  inside a quote is no mark: quoting the log is still you talking.
- The marker counts only from your login. A teammate who pastes `🌙` or
  `ack:<id>` into a comment answers nothing, and a PR from another login or from
  a fork is never the loop's, whatever its body says. An ack counts only on the
  hidden marker line of a log entry, with this loop's own tag (`🌙 lo:<LO_OWNER>`,
  or the bare `🌙` when `LO_OWNER` is empty); the log escapes any marker in what
  it quotes.
- The agents post as your login too. An agent that breaks its no-comment rule
  and posts a raw marker line could ack a comment; nothing can tell it from the
  loop, since they share the login.
- Feedback comes from people the repo trusts. With `LO_FEEDBACK_LOGINS` empty,
  that is its owner, members and collaborators (GitHub's author association): on
  a public repo, a stranger's comment does not steer the loop. This is a change:
  before, every non-bot login counted. Set `LO_FEEDBACK_LOGINS` to name the
  logins yourself; then exactly those count, as before. The gate's notes line
  counts the comments on the loop's PRs that this leaves out: a teammate whose
  membership your token cannot see reads as an outsider.
- Its answer is one `human` entry in the log that quotes your comment and names
  its id — `ack:<comment-id>` in the entry's hidden marker — so "already handled"
  is a fact recorded on GitHub, not in a cache that a `/clear` can lose. Nothing
  is answered twice, and nothing is answered never.
- Every comment gets an answer, including the ones that need no work. Silence is
  the one wrong reply.
- It reads the comments of each of its own PRs, open or closed, not one page of
  the repo's newest comments, so no amount of talk elsewhere hides yours. A PR
  is read again only when it changed or still holds an unanswered comment, or
  when `LO_GH_LOGIN`, `LO_OWNER`, `LO_FEEDBACK_LOGINS` or `LO_FEEDBACK_SINCE`
  changed. Only reviews on its own PRs count, and one on anybody else's PR costs
  no call. One read takes at most 10 pages of 100 comments: the first page,
  which holds the loop's log, and the newest. Past that, the notes line names
  the PR, and the pages between go unread; the newest comments never do.

Set `LO_FEEDBACK_SINCE` to the day you install this. Comments older than it were
written before marking began, so they carry no marker and would all read as
instructions.

## Scheduled jobs — a file in the repo, an allowlist per job

```
$ lo-schedule.sh list
security-weekly   0 7 * * mon   Europe/Amsterdam   next 2026-10-26T06:00Z · last 2026-10-19T06:00Z · done: 3 tickets, #2601
```

A job is `.agents/schedules/<name>.md` in your repo: YAML front matter
(`schedule`, `timezone`, `late`, `model`, `permissions`, `outputs`) and the
prompt as the body. The shape follows GitHub Agentic Workflows. There is no
timer and no cron daemon: the gate already probes every minute, so it asks
`lo-schedule.sh due` on each probe. That is shell and a short Python, no
model.

Three rules keep it safe to leave running:

- **The job is read from `origin/<base>`, never the working tree.** An edit
  nobody merged cannot change what an agent may do.
- **The run is written down before the agent starts.** The state file records
  the run time it was started for, so the next probe never starts it again,
  also when the agent dies. A run that found no free slot inside its `late`
  window is skipped, not caught up.
- **The agent gets an allowlist, not skipped permissions.** `lo-allowlist.sh`
  turns the job's `permissions` into a settings file, and
  `cca --allowlist` runs the agent with it in `dontAsk` mode: a tool call
  outside the list is refused at once and never waits for an answer. The front
  matter parser takes only a small, strict part of YAML; a file it does not
  understand does not run at all, because a deny rule read wrong is a hole.

The agent's last command is `lo-schedule.sh done <name> "<one line>"`, and the
weekly report lists each job's last run with that line.

## Research agents — an allowlist, and one thread to post in

A research agent answers a Slack thread, an Intercom conversation or an inbox
item. Its prompt carries text that a customer or another outside person wrote,
and that text can try to steer it. So the prompt is not what limits it:

```
$ lo-research.sh run --channel C0C9KG12WUU --thread 1792000000.000100 --kind 2t --intercom --data <<<"…"
agent-4 -> /Users/you/.claude/agents/agent-4
```

- **It reads, and posts in one thread.** `lo-research.sh` builds an allowlist
  with `lo-allowlist.sh`: the read tools of Linear, Slack and Hyre staging, the
  repo copy, read-only `git` and `gh`. Production and Axiom come only with
  `--data`, Intercom only with `--intercom`. The one post is
  `lo-research.sh reply <channel> <thread> <run dir> <file>`, and its allow rule
  names the channel and the thread, so no other post can pass.
- **It has no way out.** No WebFetch, no browser, no `curl`, no send to a
  customer, no draft, no `.env`. An ordered Intercom reply and a draft are the
  tick's, which reads the order itself.
- **`git` goes through a wrapper.** `git grep -O<cmd>` runs a program and
  `git diff --no-index` reads any file, so `lo-research.sh git` refuses those
  flags.

Coding agents keep skipped permissions, because they need `npm`, `git push` and
a browser. They lose WebFetch, WebSearch, every customer-facing send, and every
MCP server outside `LO_MCP_ALLOW`, through
`--disallowedTools="$(lo-research.sh deny)"`. The servers are denied under the
names the host gives them, so a server added later is denied until it is
allowed. A kept server that reaches production (`LO_MCP_READ_ONLY`) loses its
write tools: an agent reads production and tests on staging.

## Problem reports — what blocked an agent, kept in one place

```
$ lo-problem.sh new
2026-12-09 03:12Z · agent-4 · XXX-812 · credential · the staging login in the guide is refused
2026-12-09 04:40Z · agent-2 · #771 · died · agent-2 (review 771) exited without a PR or a log entry
```

An agent that finds the task or the environment in its way, and not its own
code, runs `lo-problem.sh <kind> "<one line>"`: a missing file or access, a
credential that fails, a tool that fails silently, two instructions that
contradict. `lo-spawn.sh` puts that line in every coding agent's standing
rules, and `lo-research.sh` allows the command and says when to use it. Each
report is one JSON line in `~/.claude/watchloop/problems.jsonl` on the host,
with the time, the slot, the ticket from the branch, and the PR when given.

The gate adds what no agent can report: from `spawned/<slot>`, which
`lo-spawn.sh` writes, it records an agent whose slot is free while its PR did
not change since the spawn or its ticket has no open PR (`died`), and one whose
lock lives while its session file has not changed for `LO_HUNG_MIN` minutes
(`hung`). The tick prints the new reports each time, `status` the last 7 days,
and the weekly report groups the week's by kind. So the harness gets fixed
once, instead of each agent working around it.

## When a run looks wrong

[`TROUBLESHOOTING.md`](./TROUBLESHOOTING.md) carries the failure modes seen on
real runs — a tick that spawns nothing, `slots` stuck at 0, `mergeable: UNKNOWN`,
a screenshot committed as a file.

## Tests — a sandbox, no GitHub

`bash tests/<name>.sh` runs one test file. Each runs copies of the scripts in a
sandbox: its own `HOME`, a fake checkout, and a `gh` stand-in (`tests/gh-stub`)
that answers from fixtures. No test reads your `.env`, touches your checkout,
calls GitHub or starts an agent.

The sandbox is in `$TMPDIR` (`/tmp` when it is unset), at
`watchloop-tests/<key>/<name>`: `<key>` is a short hash of the checkout's path
and `<name>` is the test file's. So each checkout, a worktree or the main one,
has a folder per test file of its own, and the tests of two checkouts can run
at the same time. Every run of a file reuses its folder: the run empties the
files the last one left, points the `gh` link at this checkout's stub again,
and deletes nothing, so the folder does not grow however often you run it.
Within one checkout, run one test file at a time: two runs of the same file
share its folder.
