#!/usr/bin/env bash
# replay.sh [classify-draft.sh] — replay the recorded end-to-end run offline.
#
# No model, no Archon, no network. Four checks:
#
#   1. The router: each GraphQL reply the gh stub gave classify-draft.sh during
#      the run (recorded/graphql/NNN.json) goes through classify-draft.sh again,
#      with the sandbox's settings, and must give the state the run recorded
#      (recorded/classify.tsv), in the same order.
#   2. The pack: tools/build-target --check, so the pack the run used is the one
#      the flow generates (the run's pack was generated from this commit's flow).
#   3. gate-cases.py: the pack's node scripts on recorded replies (forks,
#      strangers' comments, a stuck stage).
#   4. targets/shared/test/tracker-linear.test.py: tracker-linear against a
#      stub of Linear.
#
# classify-draft.sh defaults to the core's checks/classify-draft.sh; pass the
# path of a pinned copy to use that one. Exit 0 when every verdict matches.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
rec="$here/recorded"
classify=${1:-$root/checks/classify-draft.sh}
[ -x "$classify" ] || { echo "replay.sh: no classify-draft.sh at $classify; pass its path" >&2; exit 2; }
command -v jq >/dev/null || { echo "replay.sh: needs jq" >&2; exit 2; }

export LO_BASE=main LO_OWNER=sandbox LO_REQUIRED_CHECK=Test LO_LOG_AUTHORS=sandbox-bot
export LO_FEEDBACK_SINCE=2026-12-01T00:00:00Z
# What pr-gate.sh gave the router: the sandbox's people with an association to
# the repository (the gh stub: its login is the owner, a person's comment a
# collaborator's). The stranger of step 2b has none, so the router never heard it.
export LO_FEEDBACK_LOGINS=sandbox-bot,acme-pm
# A verdict that a rule added after the run changes, named here with that rule,
# is reported but does not fail: "<reply> <recorded> <now>".
later_rule() {
  case "$1 $2 $3" in
    # The fix stack's rule that a rework entry after the latest review sends
    # the PR back to review: the run's classify-draft.sh predates it, so it let
    # the reworked PR go ready unreviewed.
    "005.json ready needs-review") return 0 ;;
  esac
  return 1
}
fail=0 n=0 later=0
exec 3< <(tail -n +2 "$rec/classify.tsv")
for f in "$rec"/graphql/*.json; do
  IFS=$'\t' read -r run want head <&3 || { echo "FAIL more replies than recorded verdicts: $f"; fail=1; break; }
  # The clock of the call: the latest time in the reply, so the 14-day window
  # reads the same as it did then.
  now=$(jq -r '[.. | strings | select(test("^20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$"))] | max' "$f")
  got=$(CLASSIFY_FIXTURE="$f" CLASSIFY_NOW="$now" "$classify" acme/widgets "$(jq -r .data.repository.pullRequest.number "$f")")
  state=$(jq -r .state <<<"$got")
  n=$((n + 1))
  if [ "$state" = "$want" ]; then
    echo "ok   $(basename "$f")  run $run  $state"
  elif later_rule "$(basename "$f")" "$want" "$state"; then
    echo "ok   $(basename "$f")  run $run  recorded $want, now $state: a rule added after the run (later_rule)"
    later=$((later + 1))
  else
    echo "FAIL $(basename "$f")  run $run  recorded $want, replayed $state: $(jq -r .reasons <<<"$got")"
    fail=1
  fi
done
exec 3<&-
"$root/tools/build-target" --check || fail=1
# The pack's own decisions (B1, B2) and the Linear tracker, offline.
python3 "$here/gate-cases.py" || fail=1
python3 "$here/../../shared/test/tracker-linear.test.py" || fail=1
[ "$fail" = 0 ] && echo "replay: $n verdicts match ($later of them as a later rule changed them); the gate cases and the tracker pass" || echo "replay: FAILED"
exit "$fail"
