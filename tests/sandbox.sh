#!/bin/bash
# lo-sandbox.sh: an agent on an account without a DPA reads no shared history.
# The settings only; that Claude Code holds to them was tried by hand.
. "$(dirname "$0")/accounts-lib.sh"
reset; mkdir -p "$HOME/.claude/projects" "$(A one)" "$(A two)"; ln -sfn "$HOME/.claude/projects" "$(A two)/projects"
touch "$HOME/.claude/history.jsonl"
SET() { ls "$O"/agent-1-*/settings.json; }
q() { jq -e --arg h "$(cd "$HOME" && pwd -P)" --arg w "$W" --arg s "$skill" --arg t "$(cd /tmp && pwd -P)" --arg two "$(A two)" "$@" >/dev/null; }

spawn LO_BACKEND=orca; W=$(wt); S=$(SET); L=$W/.claude/settings.local.json; RUN=$(dirname "$S")
check "without a DPA: the file tools stay in the worktree" q '.permissions.blockReadsOutsideWorkingDirectories' "$S"
check "nothing waits for an answer" q '.permissions.denyInsteadOfPrompting' "$S"
check "every command is in the sandbox, and none leaves it" q '.sandbox | .enabled and .failIfUnavailable and .allowUnsandboxedCommands == false and (has("excludedCommands") | not)' "$S"
check "the history is closed by name" q '.sandbox.filesystem.denyRead as $d | ["projects", "transcripts", "history.jsonl", "file-history", "paste-cache", "plans", "tasks", "todos"] | all("\($h)/.claude/\(.)" as $p | $d | index($p))' "$S"
check "also through the folder of another account" q '.sandbox.filesystem.denyRead | index("\($two)/projects")' "$S"
check "and the temp folder all agents share" q '.sandbox.filesystem.denyRead | index($t)' "$S"
check "nothing opens the home folder, the history or the loop's own folder" q '
  [.sandbox.filesystem.allowRead[], .sandbox.filesystem.allowWrite[], .permissions.additionalDirectories[]]
  | all(. != $h and . != "/" and . != "\($h)/.claude" and . != "\($h)/.claude/projects" and . != "\($h)/.claude/watchloop" and . != "\($h)/.claude/launchers" and . != "\($h)/Library")' "$S"
check "but its own session it reads" q '.sandbox.filesystem.allowRead | map(select(test("/projects/[^/]+/[^/]+$"))) | length > 0' "$S"
check "Orca shows it no other terminal or chat" q '.permissions.deny | index("Bash(orca:*)") and index("ListAgents")' "$S"
check "the scripts of the loop stay as they are" q '(.sandbox.filesystem.denyWrite | index("\($s)/gate.sh")) and (.permissions.deny | index("Edit(/\($s)/gate.sh)"))' "$S"
check "the hooks are still there" q '.hooks | has("Stop") and has("PreToolUse")' "$S"
check "a session opened again has the limits too" q '.permissions.blockReadsOutsideWorkingDirectories and .sandbox.failIfUnavailable and (.sandbox.filesystem.denyRead | index("\($h)/.claude/projects"))' "$L"
check "with its denied tools" q '.permissions.deny | index("WebFetch") and index("ListAgents")' "$L"
TMP_=$(cat "$RUN/tmp"); check "it has a temp folder of its own" grep -qx "tmp=$TMP_" "$CLAUDE_ARGS"
until_ok 30 free; check "which goes with the agent" test ! -e "$TMP_"; sweep

plain() { S=$(SET); L=$(wt)/.claude/settings.local.json; check "$1: no limits" eval 'jq -e "(has(\"sandbox\") or (.permissions // {} | has(\"blockReadsOutsideWorkingDirectories\"))) | not" "$S" "$L" >/dev/null'; until_ok 30 free; sweep; }
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" --account two --reason r 2>&1); plain "a DPA account"
reset; spawn -u LO_ACCOUNTS LO_BACKEND=orca; S=$(SET); check "a host without accounts: no limits" eval 'jq -e "has(\"sandbox\") | not" "$S" >/dev/null'; until_ok 30 free; sweep

untouched_claude() { ! grep -q -- --session-id "$CLAUDE_ARGS" 2>/dev/null; }
reset; : > "$CLAUDE_ARGS"; FAKE_OS=Linux spawn LO_BACKEND=orca; check "on Linux it does not start" eval 'untouched_claude && says "macOS only"'; sweep
reset; : > "$CLAUDE_ARGS"; FAKE_NO_SANDBOX=71 spawn LO_BACKEND=orca; check "nor when the sandbox cannot start" eval 'untouched_claude && says "cannot start"'; sweep
reset; : > "$CLAUDE_ARGS"; mv "$skill/lo-sandbox.sh" "$T/kept"; spawn LO_BACKEND=orca; check "nor when the limits cannot be made" untouched_claude; mv "$T/kept" "$skill/lo-sandbox.sh"; sweep
reset; : > "$CLAUDE_ARGS"; OUT=$(LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force --account tri --reason r 2>&1); check "nor on an allowlist" eval 'untouched_claude && says "allowlist"'; sweep
finish
