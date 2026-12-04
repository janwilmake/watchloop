#!/usr/bin/env bash
# gate.sh reads CI for PRs into main only when main is the trunk (LO_BASE=main).
. "$(dirname "$0")/lib.sh"
red='[{"__typename":"CheckRun","name":"Test (shard 1/2)","conclusion":"SUCCESS","databaseId":1},
      {"__typename":"CheckRun","name":"Test (shard 2/2)","conclusion":"SUCCESS","databaseId":2},
      {"__typename":"CheckRun","name":"Lint","conclusion":"FAILURE","databaseId":3}]'

# The trunk is main: a promoted loop PR into main with red CI is a de-gate.
make_repo main
board_pr 5 false main "🌙 opened by the nightly orchestrator."
write_board; ctx 5 "$red"
run_gate LO_BASE=main
check "LO_BASE=main: the CI of a PR into main is read" called '-F num=5 '
check "LO_BASE=main: red CI on a promoted PR is on REGATE" on REGATE 'any(.[]; .pr == 5 and .ci == "failing")'

# The trunk is dev: a release PR into main stays out, a PR into dev is read.
make_repo dev
: > "$T/board"
board_pr 6 false main "🌙 opened by the nightly orchestrator."
board_pr 7 false dev "🌙 opened by the nightly orchestrator."
write_board; ctx 6 "$red"; ctx 7 "$red"
run_gate LO_BASE=dev
check "LO_BASE=dev: the CI of a release PR into main is not read" not called '-F num=6 '
check "LO_BASE=dev: red CI on a PR into dev is on REGATE, the release PR is not" \
  on REGATE 'any(.[]; .pr == 7 and .ci == "failing") and all(.[]; .pr != 6)'
finish
