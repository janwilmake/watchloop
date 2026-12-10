# Comments on the loop's PRs, and new tickets (2a)

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

#### 2a — Act on what a person said

**The loop writes one comment per PR: its log.** Every action the loop or its
agents take on a PR becomes one entry in that comment, never a comment of its
own. The comment starts with `<!-- 🌙 lo:<OWNER> log -->`; each entry is one
collapsed `<details>` whose summary is a date, a time and one line
(`2026-09-29 17:25 · Review: 0 blockers, 3 follow-ups`), oldest at the top and
newest at the bottom, like GitHub's own comment order. A person reads the
summary lines and opens only what they need.

**`lo-log.sh` beside this skill is the only writer**:

```bash
~/.claude/skills/watchloop/lo-log.sh <PR#> <kind> "<one-line summary>" <detail-file|-> [--ack <comment-id>]
```

It creates the comment on first use, appends the entry, writes a hidden
`<!-- 🌙 lo:<OWNER> entry kind=… at=… sha=… -->` marker above it, and trims the
oldest entries to their summary line when GitHub's size limit comes near. The
log is the comment with that header written by the loop's own GitHub login
(`LO_GH_LOGIN`, else `gh api user`, else the last good login the gate cached
when GitHub fails); a copy by anybody else is not the log.
`lo-log.sh` escapes `<!--` in what an entry quotes (inside fenced code only
`<!-- 🌙`), so the only marker in an entry is the line it writes itself. Kinds:
`review`, `fix`, `merge`, `ci`, `rework`, `human`, `adopt-review`, `split`,
`restack`, `note`.

* **Promoting and re-drafting get no entry.** The draft state is the record.
  What a person must still do before the merge lives in the body's **Needs human
  verification** title, not in a comment.
* **An entry the loop writes on its own has no Human Input section.** Nobody
  asked, so there is nothing to quote.
* **A human comment gets exactly one entry**, kind `human`, with `--ack <its id>`.
  Its summary line is bold and reads
  `**YYYY-MM-DD HH:MM - 🧍 Request (Human Input) - <the request in a few words>**`,
  so a person's request stands out among the loop's own lines (`lo-log.sh`
  writes it). Its detail quotes the comment verbatim, then says what the loop did
  about it. The `ack:<id>` in the marker is
  how the gate knows the comment is answered: only in a comment by the loop's
  own login, and only for that exact id. A name that belongs to a candidate
  or a customer is replaced by the role (`[a candidate]`).
* **Every person's comment gets a `human` entry, including one that needs no
  work.** A comment a person typed stays where it is; the log only adds its line.
  A comment that carries its own **Human Input** and **AI written** sections was
  written by an AI session on a person's behalf: once the loop has acted on it,
  fold it into the log — the `human` entry quotes its Human Input verbatim and
  holds its AI written text — read the log back, then delete the original
  comment. Bot comments (CI, Linear, deploy previews) get no entry.
* **A `## Blocked on` notice lives in the PR body**, never in the log.
* An unmarked comment on a loop PR is a person talking to it (a 🌙 inside a
  quote, a line starting with `>`, is no mark). Old PRs keep the separate
  comments they already have; new actions go to the log.

Linear renders no raw HTML, so a Linear ticket description keeps its own `+++`
sections; this log is GitHub only.

Take PRs oldest entry first, and read **every** entry of one PR before acting
on any of them. Read the body with
`gh api repos/<owner>/<repo>/issues/comments/<id> --jq .body`, or
`…/pulls/<pr>/reviews/<id> --jq .body` for an entry with `kind: "review"`, plus
its line comments with
`…/pulls/<pr>/reviews/<id>/comments?per_page=100 --jq '.[] | {path, line: (.line // .original_line), in_reply_to_id, diff_hunk, body}'`.
A review's body can be empty: the request is then a "Request changes" or the
line comments alone. A line comment whose `line` is null is outdated: the code
it points at has changed, so read it against its `diff_hunk`. One with an
`in_reply_to_id` answers that comment in its thread: read that one too
(`…/pulls/comments/<in_reply_to_id>`) to know what "yes, do that" agrees to.

**One rework per PR per tick.** All of a PR's unanswered entries go into one
dispatch, each quoted verbatim, and each id gets its own `human` entry with
`--ack <that id>`. A person who answers five review threads gets one rework,
not five. An `invalid` label on the same PR (below) joins that one rework: its
reclaim and the feedback are one dispatch. Then route on the PR state:

1. **`OPEN`** — re-draft (`gh pr ready --undo <PR#>`), write a `human` entry for
   each id with what you understood, and dispatch the one rework with every
   comment quoted verbatim. The rework agent adds its own `rework` entry when
   it is done.
2. **`MERGED` / `CLOSED`** — create a ticket in `READY_STATUS` per change asked
   for, with the comments that ask for it quoted and the PR linked: entries
   that ask for one change share its ticket, and entries that ask for separate
   changes get one each. Each id's `human` entry names its ticket id.
3. **Neither** — the `human` entry holds the answer; invent no work.

An entry with `own: true` is the loop's own reply in a review thread, made by
an agent that broke the rule against PR comments. Ack it, and do nothing else:
`lo-log.sh <PR#> note "own review-thread reply" - --ack <id>`.

"Stop", "leave it", "this is fine" — a `human` entry that says so, and nothing else. Never argue with a
person on a PR.

**A comment naming numbers is a ticket order.** The numbers are the PR body's
`## Out of scope & Suggestions` items, or a research PR's numbered options. Read
the named items out of the body, create one ticket each in `READY_STATUS` with
the item **quoted verbatim** and the PR linked, and name the ids in the `human` entry. Never
renumber the section; when a PR carries both lists, say which you read.

**Before creating any ticket, check it does not exist.** Other loops write to
these PRs — the screenless loop marks its comments `<!-- ☎️ -->` and lists what
it already opened under `Already ticketed:`. Link those and create nothing. Then
search anyway:
`list_issues(team: TRACKER_TEAM, query: "<subject>", includeArchived: false)`.

**Every ticket has a project.** `lo-usage.sh` books an agent's cost on the
Linear project of its ticket, so a ticket without one is cost nobody can place.
Every ticket the loop creates (2a, 2s, a build-break fix, a follow-up) gets its
project in the same `save_issue` that creates it. Every ticket the loop takes
without one gets it at the claim (step 3). Pick the project from
`list_projects(team: TRACKER_TEAM, includeArchived: false)`: the one whose
summary covers the ticket's subject; for a follow-up, the project of the ticket
or PR it follows. A defect that no topic owns goes to the team's catch-all
project for bugs; any other ticket that fits none goes to its catch-all for the
rest. Never leave the project empty, and never create a project for one ticket.

**The `invalid` label**, per PR it names — find the ticket (branch name and body
carry the id), move it back to `READY_STATUS`, `gh pr ready --undo`, log a `note`
entry that it was picked up, and **remove the label only once the rework is actually
spawned** (`gh pr edit <PR#> --remove-label`). The label is the durable record
that a reclaim is owed, so a PR that got no slot keeps it. Spawn the rework on
this tick ahead of any draft, claiming the ticket as in step 3 first, ordered by
priority. **Pass the user's PR comments into the spawn prompt** — they are not in
the ticket, and a rerun without them earns the same label again. As in 2a, the
rework agent writes a `rework` entry when it is done: that entry is what sends
the reworked PR back through review in 2c.
