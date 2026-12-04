#!/usr/bin/env bash
# The scripts delete nothing. gate.sh empties a dispatch marker whose PR is free
# again and the forge-down count, and an empty one reads as none. lo-log.sh
# writes no temp file.
. "$(dirname "$0")/lib.sh"
red='[{"__typename":"CheckRun","name":"Test (shard 1/1)","conclusion":"SUCCESS","databaseId":1},
      {"__typename":"CheckRun","name":"Lint","conclusion":"FAILURE","databaseId":3}]'
# gh_retry waits 5s and 20s between tries; the sandbox does not wait.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
make_repo dev
board_pr 7 false dev "🌙 opened by the nightly orchestrator."
write_board; ctx 7 "$red"
cp "$FIX/board.json" "$T/board.good"
regate7() { on REGATE 'any(.[]; .pr == 7)'; }

# --- dispatch markers ---
# marker <content> [touch -t stamp]: a marker for PR 7 in the HOME the next
# run_gate takes (a fresh one, so the probe reports in full).
marker() {
  d=$T/home$((runs + 1))/.claude/watchloop/dispatched
  mkdir -p "$d"; printf '%s' "$1" > "$d/7"
  [ -z "${2:-}" ] || touch -t "$2" "$d/7"
}
run_gate
check "no marker: the PR with red CI is on REGATE" regate7
marker 99; run_gate
check "a fresh marker holds its PR" not regate7
marker 99 202001010000; run_gate
check "a marker past 10 minutes with a dead slot: the PR is free" regate7
check "that marker is emptied, not deleted" eval '[ -f "$d/7" ] && [ ! -s "$d/7" ]'
marker ''; run_gate
check "an empty marker, though just written, holds nothing" regate7

# --- the forge-down count ---
: > "$FIX/board.json"
for i in 1 2 3; do KEEP_STATE=1 run_gate LO_PR_CACHE_MAX=0; done
check "three failed board reads in a row: FORGE-DOWN" grep -q '^FORGE-DOWN' <<<"$OUT"
f=$HOME/.claude/watchloop/gate-forge-state
check "the count is kept" test -s "$f"
cp "$T/board.good" "$FIX/board.json"
KEEP_STATE=1 run_gate
check "the board reads again: FORGE-UP" grep -q '^FORGE-UP' <<<"$OUT"
check "the count is emptied, not deleted" eval '[ -f "$f" ] && [ ! -s "$f" ]'
KEEP_STATE=1 run_gate
check "an emptied count says FORGE-UP no more" not grep -q '^FORGE-UP' <<<"$OUT"

# --- lo-log.sh: no temp file, and the write keeps an entry another writer added ---
echo '{"number": 7, "headRefOid": "abc1234def"}' > "$FIX/pr-7.json"
jq -nc '[{id: 70, user: {login: "loopbot", type: "User"}, body: "<!-- 🌙 log -->\n**watchloop log**\n\n<!-- 🌙 entry kind=fix at=2026-11-02T00:00:00Z sha=abc1234 -->\n<details>\n\n<summary>by the other writer</summary>\n\nx\n\n</details>\n"}]' \
  > "$FIX/comments-7.json"
# The folder is write-protected for the run, so a temp file would fail it.
mkdir -p "$T/tmpdir"; chmod 555 "$T/tmpdir"
: > "$FIX/writes"; : > "$FIX/sent-body"
printf 'detail\n' | env TMPDIR="$T/tmpdir" LO_LOG_REPO=o/r LO_OWNER= bash "$skill/lo-log.sh" 7 note "a note" - >/dev/null 2>"$T/log.err"
rc=$?
chmod 755 "$T/tmpdir"
# Both at once: a script that needs a temp file fails here, so an empty folder
# alone would prove nothing.
check "lo-log.sh: TMPDIR write-protected and empty: the log is written, the folder stays empty" \
  eval '[ "$rc" = 0 ] && grep -qx "PATCH repos/o/r/issues/comments/70" "$FIX/writes" && [ -s "$FIX/sent-body" ] && [ -z "$(ls -A "$T/tmpdir")" ]'
kept() { grep -qx 'PATCH repos/o/r/issues/comments/70' "$FIX/writes" \
  && grep -qx '<summary>by the other writer</summary>' "$FIX/sent-body" \
  && grep -q '^<!-- 🌙 entry kind=note at=.* sha=abc1234 -->$' "$FIX/sent-body" && grep -q '^<summary>.* · a note</summary>$' "$FIX/sent-body" \
  && [ "$(tail -c 1 "$FIX/sent-body" | wc -l)" -eq 1 ]; }
check "lo-log.sh: the body sent keeps the other writer's entry, adds its own, ends in a newline" kept
printf 'detail\n' | LO_LOG_REPO=o/r LO_OWNER= bash "$skill/lo-log.sh" 7 note "a note" - --dry-run > "$T/dry.txt"
check "lo-log.sh --dry-run: prints the body, writes nothing" eval \
  'grep -qx "<summary>by the other writer</summary>" "$T/dry.txt" && [ "$(grep -c "^PATCH" "$FIX/writes")" = 1 ]'
finish
