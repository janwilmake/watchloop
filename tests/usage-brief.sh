#!/usr/bin/env bash
# lo-usage.sh effort and brief: the defaults per kind, LO_KIND_BUDGET, and the
# plan usage that the last full run left in now.json.
set -u
root=$(cd "$(dirname "$0")/.." && pwd -P)
key=$(printf '%s' "$root" | cksum | awk '{ printf "%08x", $1 }')
base=${TMPDIR:-/tmp}; base=${base%/}/watchloop-tests/$key/usage-brief
mkdir -p "$base" && T=$(cd "$base" && pwd -P) || exit 1
find "$T" -type f -exec sh -c 'for f do : > "$f"; done' sh {} +
export HOME=$T/home
mkdir -p "$HOME/.claude/watchloop/usage" "$T/skill"
cp "$root/lo-usage.sh" "$T/skill/"
now=$HOME/.claude/watchloop/usage/now.json
fails=0
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
u() { env "$@" bash "$T/skill/lo-usage.sh" "${cmd[@]}" 2>"$T/err"; }
has() { grep -qF -- "$1" <<<"$out"; }

cmd=(effort new); check "new: xhigh by default" [ "$(u)" = xhigh ]
cmd=(effort followups); check "followups: medium by default" [ "$(u)" = medium ]
cmd=(effort new); check "LO_KIND_BUDGET sets one field, keeps the rest" [ "$(u LO_KIND_BUDGET='merge=20 new=/max')" = max ]
cmd=(effort new); u LO_KIND_BUDGET='new=soon' >/dev/null
check "a bad override is refused, not guessed" grep -q "want <minutes>" "$T/err"
cmd=(effort nonsense); u >/dev/null
check "an unknown kind is refused" grep -q "unknown kind" "$T/err"

cmd=(brief merge); out=$(u LO_KIND_BUDGET='merge=20')
check "brief: the overridden deadline" has "(20 min)"
check "brief: no usage file, usage unknown" has "Plan usage: unknown."
check "brief: merge verifies by default" has "use the time to verify"
check "brief: cca's limits, default" has "with nothing running, the session ends 2 min after your turn ends. Hard limit: 120 min after your last turn ended, or after the start while no turn has ended"
out=$(u CCA_GRACE=300 CCA_MAX_BUSY=3600)
check "brief: cca's limits from CCA_GRACE and CCA_MAX_BUSY" has "the session ends 5 min after your turn ends. Hard limit: 60 min after"

echo '{"week_pct": 42.5, "week_resets": "Mon 09:00"}' > "$now"
cmd=(brief followups); out=$(u)
check "brief: the week's usage and its reset" has "Plan usage: 42.5% of this week's budget (an estimate; it resets Mon 09:00)."
check "brief: followups finish quickly" has "Pace: finish quickly. Do what"
echo '{"week_pct": 91, "week_resets": null}' > "$now"
cmd=(brief new); out=$(u)
check "brief: near the limit, every kind finishes quickly" has "near its weekly limit"
check "brief: no reset, none named" has "budget (an estimate)."
touch -t 202001010000 "$now"
out=$(u)
check "brief: a stale usage file is not shown" has "Plan usage: unknown."

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
