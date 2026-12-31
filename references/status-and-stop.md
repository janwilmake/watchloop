# Mode: status and Mode: stop

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

## Mode: status

Report, and change nothing.

```bash
for n in $(seq 1 "${LO_SLOT_SCAN:-8}"); do
  p=$(cat ~/.claude/agents/agent-$n.lock 2>/dev/null)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
    echo "agent-$n busy (pid $p) $(git -C "$(~/.claude/skills/watchloop/gate.sh --slot-dir $n)" branch --show-current 2>/dev/null)"
  fi
done
gh pr list --state open --base <BASE_BRANCH> --json number,title,headRefName,isDraft
```

Also list the claimed tickets
(`list_issues(team: TRACKER_TEAM, state: CLAIMED_STATUS)`) paired with their PRs —
a claimed ticket with no open PR and no live agent is stranded. The gate records
one whose agent it spawned as a `died` problem; this list also shows the rest. Report both caches' entry counts and `builtAt` age, and
the count of open PRs carrying `INVALID_LABEL`, the output of `lo-usage.sh`
(the week's usage and this week's spend per project), and the output of
`lo-schedule.sh list` (each scheduled job, its next run, its last result), and
the output of `lo-problem.sh list` (the problem reports of the last 7 days), and
with `accounts.json` the output of `lo-account.sh list`.
Rebuild nothing.

## Mode: stop

1. Kill the waiter (`TaskStop`, or `pkill -f "gate.sh --wait"`) **and** stop the
   `/loop` heartbeat. Both, or the loop restarts itself.
2. Delete `QUEUE_CACHE` and `WORK_CACHE`.
3. Leave the running agents alone unless the user asks — each still has a PR to
   open.
4. List what the run produced. `gh pr list` has no body filter, so read the
   bodies and keep the ones with the marker:
   `gh pr list --state open --base <BASE_BRANCH> --json number,title,isDraft,body`.
