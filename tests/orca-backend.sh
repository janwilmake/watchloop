#!/bin/bash
# LO_BACKEND: the default stays cca, and orca starts agents through
# lo-orca-spawn.sh and lo-orca-agent.sh, with every limit or not at all.
. "$(dirname "$0")/orca-lib.sh"

# --- the setting ---
fresh; spawn
check "LO_BACKEND unset: cca starts the agent" test "$OUT" = "ENG-42 new slot=7"
check "LO_BACKEND unset: Orca is never called" untouched
fresh; spawn LO_BACKEND=cca;  check "LO_BACKEND=cca: cca" test "$(grep -c -- --disallowedTools "$CCA_CALLS")" = 2
fresh; : > "$CCA_CALLS"; spawn LO_BACKEND=docker
check "another value starts nothing" eval 'untouched && [ ! -s "$CCA_CALLS" ] && says "LO_BACKEND is cca or orca"'
OUT=$(LO_BACKEND=docker bash "$skill/lo-research.sh" run --channel C012345678 --thread 1791729000.000200 --kind 2s 2>&1 <<<hi); check "nor does it for a research agent" says "LO_BACKEND is cca or orca"
OUT=$(LO_BACKEND=docker bash "$skill/lo-schedule.sh" run hello --force 2>&1); check "nor for a scheduled job" says "LO_BACKEND is cca or orca"

# --- it fails closed ---
ok=(--non-interactive --session-id "$U" --dangerously-skip-permissions)
fresh; raw hi "${ok[@]}";                              check "no deny list: no agent" eval 'untouched && says "no deny list"'
raw hi "${ok[@]}" --disallowedTools=;                  check "an empty deny list: no agent" eval 'untouched && says "no deny list"'
raw hi "${ok[@]}" --disallowedTools=X --add-dir /;     check "an unknown flag: no agent" eval 'untouched && says "unknown flag"'
raw hi --non-interactive --session-id "$U";            check "no limits at all: no agent" untouched
echo '{"permissions":{"allow":[]}}' > "$T/half.json"
raw hi --non-interactive --session-id "$U" --allowlist "$T/half.json"; check "half an allowlist: no agent" eval 'untouched && says "not a settings file"'
echo '{}' > "$HOME/.claude.json"
raw hi "${ok[@]}" --disallowedTools=X;                 check "a repo Claude Code does not trust: no agent" eval 'untouched && says "does not trust"'
jq -nc --arg r "$(dirname "$REPO")" '{projects: {($r): {hasTrustDialogAccepted: true}}}' > "$HOME/.claude.json"
raw hi "${ok[@]}" --disallowedTools=X;                 check "only a folder above it is trusted: no agent, Claude Code would ask" eval 'untouched && says "does not trust"'
fresh; : > "$R/orca-down"; spawn LO_BACKEND=orca
check "Orca is not running: the spawn fails, the slot is free" eval 'says "Orca is not running" && free && [ ! -s "$CLAUDE_ARGS" ]'
unlink "$R/orca-down"
fresh; : > "$R/no-terminal"; spawn LO_BACKEND=orca LO_ORCA_START_WAIT=1
check "a terminal that never runs: failed, slot free, worktree gone" eval 'says "never started" && free && [ -z "$(ls "$WTS")" ]'
unlink "$R/no-terminal"

fresh; : > "$R/no-deny"; spawn LO_BACKEND=orca
check "the deny list is gone when the terminal starts: no agent" eval 'says "deny list is gone" && [ ! -s "$CLAUDE_ARGS" ]'
unlink "$R/no-deny"
fresh; : > "$R/other-claims"; spawn LO_BACKEND=orca
check "a start that fails leaves another spawn's mutex alone" eval 'says "no room" && rmdir "$HOME/.claude/agents/.cca-claim"'
unlink "$R/other-claims"
fresh; : > "$R/no-terminal"; : > "$R/no-rm"; spawn LO_BACKEND=orca LO_ORCA_START_WAIT=1
W=$(wt); touch -t 202001010000 "$O"/agent-1-*/slot; unlink "$R/no-rm"
sweep; check "a failed start that Orca did not clean up: left for now" test -d "$W"
OUT=$(LO_ORCA_CLAIM_MAX=0 "$skill/lo-orca-spawn.sh" --sweep 2>&1); check "and settled later" eval 'says "removed worktree" && [ ! -d "$W" ]'
unlink "$R/no-terminal"

# --- the slot ---
fresh; echo $$ > "$HOME/.claude/agents/agent-1.lock"; spawn LO_BACKEND=orca
check "a slot whose agent lives is not taken" says "slot=2"
unlink "$HOME/.claude/agents/agent-1.lock"; until_ok 30 eval '! ls "$HOME"/.claude/agents/agent-2.lock >/dev/null 2>&1'; sweep
fresh; mkdir "$HOME/.claude/agents/.cca-claim"; (spawn LO_BACKEND=orca) & sleep 2
check "while another spawn chooses, this one waits" untouched
rmdir "$HOME/.claude/agents/.cca-claim"; wait $!; check "and then goes on" held; until_ok 30 free; sweep
fresh; : > "$R/slow-close"
(cd "$REPO" && exec "$skill/lo-orca-spawn.sh" hi "${ok[@]}" --disallowedTools=X) > "$T/early" 2>&1 & p=$!
until_ok 16 grep -q '^agent-1 -> ' "$T/early"; check "the answer comes before the last calls to Orca" kill -0 "$p"
wait "$p"; unlink "$R/slow-close"; until_ok 30 free; sweep
fresh; spawn LO_BACKEND=orca LO_SPAWN_ONLY=ENG-7; check "LO_SPAWN_ONLY: no other ticket" untouched
OUT=$(LO_SPAWN_ONLY=ENG-7 LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force 2>&1); check "no scheduled job" eval 'untouched && says LO_SPAWN_ONLY'
OUT=$(LO_SPAWN_ONLY=ENG-7 LO_BACKEND=orca bash "$skill/lo-research.sh" run --channel C012345678 --thread 1791729000.000200 --kind 2s 2>&1 <<<hi); check "no Slack agent" eval 'untouched && says LO_SPAWN_ONLY'

# --- a coding agent, from start to end ---
fresh; spawn LO_BACKEND=orca
check "lo-spawn reports the slot" test "$OUT" = "ENG-42 new slot=1"
check "the slot is held by a live process" held
W=$(wt)
check "the deny list arrives whole, as one argument" \
  grep -qxF -- "--disallowedTools=$(cd "$REPO" && bash "$skill/lo-research.sh" deny),Bash(git stash:*),Bash(git -C * stash*)" "$CLAUDE_ARGS"
check "with the MCP server this host has beside the kept ones" grep -q '^--disallowedTools=.*mcp__mail_example__\*' "$CLAUDE_ARGS"
sid=$(awk '{print $3}' "$HOME/.claude/watchloop/spawned/1")
check "model, effort and session id arrive" eval 'arg opus && arg high && arg "$sid" && arg --dangerously-skip-permissions'
check "the agent knows its slot" arg slot=1
check "Orca cannot name the session, so it cannot restart it without the limits" arg pane=
check "it works in a worktree on origin/dev, on no branch" \
  eval '[ "$(git -C "$W" rev-parse HEAD)" = "$(git rev-parse origin/dev)" ] && [ -z "$(git -C "$W" branch --show-current)" ]'
check "the ignored files came along, build output did not" eval 'grep -q KEY= "$W/.env" && [ -L "$W/node_modules" ] && [ ! -e "$W/build" ]'
check "gate.sh --slot-dir names the worktree" test "$(bash "$skill/gate.sh" --slot-dir 1)" = "$W"
check "the plain shell Orca opens is closed" grep -q 'terminal close --terminal shell0' "$ORCA_CALLS"
sweep; check "a sweep leaves a running agent alone" test -d "$W"
sleep 2; [ -s "$PLAN.turn" ] || check "longer than the grace time in one turn: still there" held
check "it ends by itself, Claude Code's own helper shell or not" until_ok 30 free
check "not before its turn was over" grep -q turn-over "$PLAN.turn"
sweep
check "a clean worktree is removed" eval 'says "removed worktree" && [ ! -d "$W" ] && [ -d "$REPO/node_modules/x" ]'
check "and its state too" test -z "$(ls "$O")"

# --- the allowlist agents ---
fresh; OUT=$(LO_BACKEND=orca bash "$skill/lo-research.sh" run --channel C012345678 --thread 1791729000.000200 --kind 2s 2>&1 <<<"Look it up.")
set_=$(grep -A1 -x -- --settings "$CLAUDE_ARGS" | tail -1)
check "research: started in Orca" says "agent-1 -> "
check "research: dontAsk, never skipped permissions" eval 'arg dontAsk && ! arg --dangerously-skip-permissions'
check "research: its rules are in the settings, beside the hooks" \
  jq -e '(.permissions.allow | length > 0) and (.permissions.deny | length > 0) and (.hooks.Stop | length > 0)' "$set_" >/dev/null
until_ok 30 free; sweep
fresh; OUT=$(LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force 2>&1)
set_=$(grep -A1 -x -- --settings "$CLAUDE_ARGS" | tail -1)
check "a scheduled job: started in Orca" says "in agent-1"
check "with the job's own rules and model" eval 'arg haiku && arg dontAsk && jq -e ".permissions.deny | index(\"Bash(git push:*)\")" "$set_" >/dev/null'
until_ok 30 free; sweep
check "nothing ever used --force" not grep -rq -- --force "$ORCA_CALLS"
finish
