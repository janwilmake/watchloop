#!/usr/bin/env bash
# How gate.sh turns a PR's checks into its `ci` verdict: green, failing or not-run.
. "$(dirname "$0")/lib.sh"
# run <name> <conclusion|-> <id> [required] [workflow] [event]
run() { jq -nc --arg n "$1" --arg c "$2" --argjson id "$3" --argjson r "${4:-false}" \
  --arg w "${5:-CI}" --arg e "${6:-pull_request}" '{name: $n, conclusion: (if $c == "-" then null else $c end),
  databaseId: $id, isRequired: $r, checkSuite: {workflowRun: {event: $e, workflow: {name: $w}}}}'; }
# status <context> <state> [required]
status() { jq -nc --arg n "$1" --arg s "$2" --argjson r "${3:-false}" '{context: $n, state: $s, isRequired: $r}'; }
pr() {  # pr <number> <context node>...
  local n=$1; shift
  board_pr "$n" true dev "🌙 opened by the nightly orchestrator."
  ctx "$n" "$(printf '%s\n' "$@" | jq -sc .)"
}
S1=$(run 'Test (shard 1/2)' SUCCESS 1); S2=$(run 'Test (shard 2/2)' SUCCESS 2)
make_repo dev
pr 1 "$S1" "$S2" "$(run Lint SUCCESS 3)"
pr 2 "$S1" "$(run 'Test (shard 2/2)' - 2)"
pr 3 "$S1" "$S2" "$(run 'Test (shard 2/2)' - 5)"
pr 4 "$(run Lint FAILURE 3 true)" "$(run Typecheck SUCCESS 4)"
pr 5 "$(run Lint FAILURE 3)" "$(run Typecheck SUCCESS 4)"
pr 6 "$(run Lint FAILURE 3)" "$(run 'Test (shard 1/2)' - 4)"
pr 7 "$(run Lint FAILURE 3 true)" "$(run 'Test (shard 1/2)' - 4)"
pr 8 "$S1" "$(run Lint FAILURE 3)" "$(run 'Test (shard 2/2)' - 4)"
pr 9 "$S1" "$S2" "$(status ci/external FAILURE true)"
pr 10 "$S1" "$S2" "$(status codecov/patch FAILURE)"
pr 11 "$(status ci/external ERROR true)"
pr 12 "$S1" "$S2" "$(status ci/external PENDING)" "$(run Lint CANCELLED 3)" "$(run Deploy - 9)"
pr 13 "$(run 'Test (shard 1/2)' CANCELLED 1)" "$(run 'Test (shard 1/2)' SUCCESS 7)" "$(run Lint FAILURE 2)" "$(run Lint SUCCESS 8)"
pr 14 "$(run Build SUCCESS 1)"
pr 15 "$(run Lint CANCELLED 1)" "$(run 'Test (shard 1/2)' CANCELLED 2)"
pr 16 "$S1" "$S2" "$(run build FAILURE 3 false Release)" "$(run build SUCCESS 9 false CI)"
pr 17 "$S1" "$S2" "$(run build FAILURE 3 false CI push)" "$(run build SUCCESS 9 false CI pull_request)"
pr 18 "$S1" "$(run 'Test (shard 2/2)' CANCELLED 2)"
write_board
run_gate
is() { [ "$(draft_ci "$1")" = "$2" ]; }
check "every shard and check green: green" is 1 green
check "one shard green, another still running: not-run" is 2 not-run
check "a shard re-run still running beside its older green run: not-run" is 3 not-run
check "a required Lint red, no shard at all: failing" is 4 failing
check "an optional Lint red, no shard at all: not-run (as before)" is 5 not-run
check "an optional Lint red, the only shard still running: not-run (as before)" is 6 not-run
check "a required Lint red, the only shard still running: failing" is 7 failing
check "an optional Lint red, one shard finished: failing (as before)" is 8 failing
check "a required commit status failed beside green shards: failing" is 9 failing
check "an optional commit status failed beside green shards: green (as before)" is 10 green
check "a required status in error, nothing else: failing" is 11 failing
check "pending status, cancelled Lint, queued deploy, green shards: green (as before)" is 12 green
check "the latest run of each check counts, not an older one: green" is 13 green
check "no proof check: not-run" is 14 not-run
check "everything cancelled: not-run" is 15 not-run
check "two checks named build in two workflows, one red: failing" is 16 failing
check "one build on push and on pull_request, the older red: failing" is 17 failing
check "a shard whose latest run was cancelled: not-run, not green" is 18 not-run
stalled() { printf '%s\n' "$OUT" | grep '^notes:' | grep -o 'CI stalled on [#0-9, ]*'; }
check "the notes name the drafts whose cancelled shard nothing re-runs" eval '[ "$(stalled)" = "CI stalled on #15, #18" ]'
run_gate LO_CI_PROOF=Build
check "LO_CI_PROOF=Build: a green Build proves the run" is 14 green
check "LO_CI_PROOF=Build: Test shards alone prove nothing" is 1 not-run
finish
