---
name: watch-ticket
description: Watch Linear tickets from this session, and the PRs linked to them in any repo, and say when they move — a status or assignee change, a new PR, draft to ready, CI turning green or red, a review, a comment, a conflict, a merge. A shell gate checks once a minute with no model call; the session wakes only on a change. It reports and keeps the Roost notes true; it never merges, comments or changes a ticket. Tickets this session creates are added by a hook. Use when the user says "/watch-ticket [ID…]", "watch these tickets", "watch-ticket status", "stop watching tickets", or asks to follow the tickets or PRs that a planning session made.
---

# watch-ticket

A planning session ends with tickets. The orchestrator turns them into PRs, and this skill brings
what happens to them back to the session that holds the context.

**Report, never act.** Never merge, push, comment, review, re-draft, or change a ticket's status
or description because of a wake. Do those only on the user's own order in this chat, under the
repository's rules. The orchestrator does the work; this session tells the user.

`$DIR` below is the folder of this file. Session id: `jq -r .sessionId ~/.claude/sessions/$PPID.json`.

## Modes

- `/watch-ticket ID [ID…]`: `python3 $DIR/gate.py add <session> ID…`. It prints each ticket, its
  PRs and the waiter. Then arm the waiter (below), unless the waiter line says it runs.
- `/watch-ticket` with no id: the tickets this session created are on the watch already (the hook
  adds them). Run `python3 $DIR/gate.py status <session>`, show it, and arm the waiter if none runs.
- `status`: `gate.py status <session>`. Show it as it prints.
- `remove ID…`: `gate.py remove <session> ID…`.
- `stop`: `gate.py stop <session>`. It ends the waiter too.

## The waiter

Arm it as the last tool call of the turn, with `run_in_background: true`:

```bash
python3 $DIR/gate.py wait <session>
```

- Never with a shell `&`, never behind a `sleep`, never in a loop of your own. The exit of the
  background command is what wakes this session.
- The gate refuses a second waiter for one session (exit 3, "a waiter already runs"). Then do
  nothing: the running one wakes you.
- It gives up after 40 minutes with "re-arm". Re-arm at once and say nothing to the user.

## On a wake

The output starts with `CHANGES <time>` and lists, per ticket, what moved since the last report.
New commits ride along with the next change; they never wake on their own.

1. Read what you need to judge it. For a PR that went ready, or a ticket that went to To Review
   or Done, read the PR body's **Needs human verification** and **Post-merge runbook**
   (`gh pr view <url> --json body`). For a red CI, read which check failed
   (`gh pr checks <url>`). Read nothing more.
2. Report in one or two lines per ticket, with full URLs. Say what changed and what it asks of the
   user, if anything. Example: "ENG-42: https://github.com/o/r/pull/12 is ready, CI green; it
   needs a device test before a merge order."
3. Update the Roost notes (roost skill). An item goes under **Waiting for you** only when the user
   must act: a ready PR that waits for a merge order or a test only a person can do, a review that
   asks the user a question, a ticket in To Review whose PR says a person must verify. Everything
   still in the orchestrator's hands goes under **Waiting for others**, with the PR.
4. Re-arm the waiter, unless the output says `ALL-DONE`.

`ALL-DONE` means every ticket is Done or Canceled and every PR is merged or closed. Report it in
one line, take the tickets out of the Roost notes, and do not re-arm.

## The hook: tickets this session creates

`hook-add.sh` runs after every `mcp__linear__save_issue`. On a create, it puts the new ticket on
this session's watch and tells you whether a waiter runs. Arm one at the end of the turn if none
does, and tell the user in one line that the ticket is watched.

An unattended agent (an orchestrator author or reviewer, a `cca` slot) cannot wait: an idle
session exits and its work is lost. Start such agents with `WATCH_TICKET_AUTO=0`, and never arm a
waiter in one.

## Files

| Path | Holds |
| --- | --- |
| `~/.ticket-watch/sessions/<session>/watch.json` | the ticket ids this session watches |
| `~/.ticket-watch/sessions/<session>/shown.json` | the state at the last report; the gate writes it |
| `~/.ticket-watch/sessions/<session>/waiter.json` | the pid of the running waiter |
| `~/.ticket-watch/cache/linear/<ID>.json` | the last Linear read, shared by every session, at most one a minute |

`$WATCH_TICKET_HOME` moves the home. Linear is read through `agent-codemode` (Claude Code's own
Linear MCP login), GitHub through `gh api graphql`, one query for every watched PR per probe. A
source that cannot be read keeps its last state, so an outage never reads as a change.

## Install

```bash
ln -sfn "$WATCHLOOP/watch-ticket" ~/.claude/skills/watch-ticket
f=~/.claude/settings.json; [ -f "$f" ] || echo '{}' > "$f"
jq --arg cmd "$WATCHLOOP/watch-ticket/hook-add.sh" \
  'if any(.hooks.PostToolUse[]?.hooks[]?; .command == $cmd) then . else .hooks.PostToolUse += [{matcher: "mcp__linear__save_issue", hooks: [{type: "command", command: $cmd, timeout: 30}]}] end' \
  "$f" > "$f.tmp" && mv "$f.tmp" "$f"
```

It needs `python3`, `jq`, `gh` (logged in) and `agent-codemode` with the Linear MCP logged in.
