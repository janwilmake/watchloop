#!/bin/bash
# Go once through the Slack messages the loop missed while it was off.
#
#   lo-slack-catchup.sh line [--peek]   what is left, as one JSON line; prints
#                                       nothing when off or finished. gate.sh
#                                       runs this and prints SLACK-CATCHUP.
#   lo-slack-catchup.sh done <channel>[/<thread ts>] …
#                                       these conversations are handled
#   lo-slack-catchup.sh newer [taken]   once, for gate.sh: the conversations with
#                                       a message from after the end moment. The
#                                       usual watch starts from what it finds,
#                                       and would take these for read.
#   lo-slack-catchup.sh old <ts>        exit 0: a message from before the end
#                                       moment, so an order in it is never
#                                       carried out. This holds for good.
#
# LO_SLACK_CATCHUP_SINCE is the start moment, and LO_SLACK=1 must be set too.
# The end moment is the first run. Between the two, one paged search lists
# every conversation in which a person wrote. The usual watch cannot do this:
# it reads the newest 30 messages of a channel, and a reply in an older thread
# shows in none of them.
#
# The script only lists. What the tick may do with an old message is in
# "Catch up once" in references/slack.md.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
[ -f "$here/.env" ] && . "$here/.env"

PREFIX="${LO_PREFIX:-XXX}"
AC="${AGENT_CODEMODE:-$(command -v agent-codemode 2>/dev/null || echo "$HOME/.local/node/bin/agent-codemode")}"
SERVER="${LO_SLACK_SERVER:-slack}"
PAGES="${LO_SLACK_CATCHUP_PAGES:-10}"          # search calls per run; Slack allows about 20 a minute
# Slack's search shows a message only after a while. The end moment lies this
# many seconds back; what came later is new for the normal watch.
LAG=120
DIR=~/.claude/watchloop
STATE=$DIR/${PREFIX}-slack-catchup.json
RECORD=$DIR/${PREFIX}-slack.json               # the tick's own Slack record
CHANLIST=$DIR/gate-slack-channels              # the channels the gate watches
SHOWN=$DIR/gate-slack-catchup-shown            # when the model last saw the line

if [ "${1:-}" = old ]; then
  [[ "${2:-}" =~ ^[0-9]+\.[0-9]+$ ]] || { echo "usage: lo-slack-catchup.sh old <ts>" >&2; exit 2; }
  # No state: there was no catch-up. One that cannot be read may hide an end
  # moment, so everything counts as old then.
  [ -s "$STATE" ] || exit 1
  jq -e --arg t "$2" '($t | tonumber) > .until + 1' "$STATE" >/dev/null 2>&1 && exit 1
  exit 0
fi

[ "${LO_SLACK:-0}" = 1 ] && [ -n "${LO_SLACK_CATCHUP_SINCE:-}" ] || exit 0
mkdir -p "$DIR"

mode=${1:-}
# The gate passes the reason on; a person or the tick sees it as an error.
fail() {
  [ "$mode" = line ] && { jq -nc --arg e "$1" '{error: $e}'; exit 0; }
  echo "slack catch-up: $1" >&2; exit 1
}
save() {   # save <jq filter> [jq args...]: change the state file, or stop
  local f=$1 new; shift
  new=$(jq -c "$@" "$f" "$STATE") && [ -n "$new" ] && printf '%s\n' "$new" > "$STATE.tmp" \
    && mv "$STATE.tmp" "$STATE" || fail "cannot write $STATE"
}
# The conversations that are left, the oldest message first. A reply belongs to
# its thread, and so does the message that started it; any other message
# belongs to its channel. The loop's own messages and
# channels it does not watch do not count.
left() {
  jq -c --rawfile cl "$CHANLIST" --arg self "$(jq -r '.self // ""' "$RECORD" 2>/dev/null)" '
    ($cl | split("\n")) as $watched | .done as $done
    | [ .rows[] | select(.by != $self and (.ch as $c | $watched | index($c))) ]
    | ([ .[] | select(.th != "") | [.ch, .th] ] | unique) as $threads
    | map(. as $r | if .th == "" and ($threads | index([[$r.ch, $r.ts]])) then .th = .ts else . end)
    | group_by([.ch, .th])
    | map({channel: .[0].ch} + (if .[0].th == "" then {} else {thread: .[0].th} end)
          + {n: length, first: (map(.ts) | min), last: (map(.ts) | max)})
    | map(select((.channel + (if .thread then "/" + .thread else "" end)) as $k | $done | index($k) | not))
    | sort_by(.first)' "$STATE"
}
# search <from> <until> <cursor>: one page of that time. Sets rows, cursor and
# end, or returns 1 when Slack gave neither a next page nor an end.
search() {
  local args out text info
  # "after:" excludes its own day, so the filter names two days earlier; the
  # exact bounds are the two timestamps. Bot messages are left out by default.
  args=$(jq -nc --argjson f "$1" --argjson u "$2" --arg c "$3" '
    {query: ("after:" + ($f - 172800 | todate[:10])), after: ($f | tostring), before: ($u | tostring),
     sort: "timestamp", sort_dir: "asc", limit: 20, include_context: false}
    + (if $c == "" then {} else {cursor: $c} end)')
  out=$("$AC" call "$SERVER" slack_search_public_and_private --json "$args" --text 2>/dev/null </dev/null)
  text=$(printf '%s' "$out" | jq -r '.results // empty' 2>/dev/null)
  info=$(printf '%s' "$out" | jq -r '.pagination_info // empty' 2>/dev/null)
  cursor=$(printf '%s' "$info" | sed -n 's/.*cursor `\([^`]*\)`.*/\1/p' | head -1)
  end=false; case "$info" in *"End of results"*) end=true ;; esac
  [ -n "$text" ] && { [ -n "$cursor" ] || [ "$end" = true ]; } || return 1
  # Message text is quoted with "> ", so it cannot pass for one of these lines.
  rows=$(printf '%s\n' "$text" | awk '
    function flush() { if (ts != "" && !bot) print ts "\t" ch "\t" th "\t" by; ts = ""; ch = ""; th = ""; by = ""; bot = 0 }
    /^### Result / { flush(); next }
    /^Channel: / { c = $0; sub(/^.*\(ID: /, "", c); sub(/\).*$/, "", c); ch = c; next }
    /^From: / { a = $0; bot = (a ~ /@slack-bots\.com> / || a ~ /\) *\[BOT\] *$/)
                sub(/^.*\(ID: /, "", a); sub(/\).*$/, "", a); by = a
                if (a ~ /^B/ || a == "USLACKBOT") bot = 1; next }
    /^Message_ts: / { ts = $2; next }
    /^Permalink: / { if (match($0, /thread_ts=[0-9]+\.[0-9]+/)) th = substr($0, RSTART + 10, RLENGTH - 10); next }
    END { flush() }' | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t")
      | {ts: .[0], ch: .[1], th: (if .[2] == .[0] then "" else .[2] end), by: .[3]})')
}
# Finished: the usual watch takes over from the end moment.
finish() {
  local new
  if [ -s "$RECORD" ]; then
    new=$(jq --arg u "$(jq -r .until "$STATE").000000" '
      def lift: if (. // "0" | tonumber) < ($u | tonumber) then $u else . end;
      .since = $u | .channels = ((.channels // {}) | map_values(lift))
      | .threads = [ (.threads // [])[] | if .handled then .handled |= lift else . end ]' "$RECORD") \
      && [ -n "$new" ] && printf '%s\n' "$new" > "$RECORD.tmp" && mv "$RECORD.tmp" "$RECORD" \
      || fail "cannot write $RECORD"
  fi
  save '.finished = true'
}

since=$(date -u -d "$LO_SLACK_CATCHUP_SINCE" +%s 2>/dev/null \
  || date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$LO_SLACK_CATCHUP_SINCE" +%s 2>/dev/null)
case "$since" in ''|*[!0-9]*) fail "LO_SLACK_CATCHUP_SINCE is not a time like 2026-01-31T09:00:00Z" ;; esac
known=$(jq -r '.since // empty' "$STATE" 2>/dev/null)
[ -s "$STATE" ] && [ -z "$known" ] && fail "$STATE is not readable"

case "${1:-}" in
  done)
    shift
    [ "$known" = "$since" ] || fail "no catch-up is open"
    # More of the same conversation can still come in, and would be lost.
    [ "$(jq -r .listed "$STATE")" = true ] || fail "the list is not complete yet; take nothing off"
    [ $# -gt 0 ] || fail "name the conversations: done <channel>[/<thread ts>] …"
    keys=$(left | jq -c '[ .[] | .channel + (if .thread then "/" + .thread else "" end) ]')
    for k in "$@"; do
      printf '%s' "$keys" | jq -e --arg k "$k" 'index($k)' >/dev/null || fail "$k is not on the list"
    done
    save '.done = (.done + $k | unique)' --argjson k "$(jq -nc '$ARGS.positional' --args "$@")"
    printf 0 > "$SHOWN"          # progress: the next probe may wake at once
    n=$(left | jq length)
    [ "$n" = 0 ] && [ "$(jq -r .listed "$STATE")" = true ] && finish
    echo "slack catch-up: $n conversation(s) left"
    exit 0 ;;
  newer)
    [ "$known" = "$since" ] && [ "$(jq -r '.listed and (.taken != true)' "$STATE")" = true ] || exit 0
    if [ "${2:-}" = taken ]; then save '.taken = true | del(.newer)'; exit 0; fi
    # Not before the search shows what was written until the first run.
    now=$(date +%s); [ $(( now - $(jq .until "$STATE") )) -ge $(( 2 * LAG )) ] || exit 0
    jq -e .newer "$STATE" >/dev/null || save '.newer = {before: $n, cursor: "", rows: [], end: false}' --argjson n "$now"
    page=0
    while [ "$(jq .newer.end "$STATE")" != true ]; do
      [ "$page" -lt "$PAGES" ] || exit 0          # the next run goes on
      page=$((page + 1))
      search "$(jq .until "$STATE")" "$(jq .newer.before "$STATE")" "$(jq -r .newer.cursor "$STATE")" \
        || { save 'del(.newer)'; jq -nc --arg s "$SERVER" '{error: "slack search failed (claude mcp login \($s)?)"}'; exit 0; }
      save '.newer.rows = (.newer.rows + $r | unique) | .newer.cursor = $c | .newer.end = $e' \
        --argjson r "${rows:-[]}" --arg c "$cursor" --argjson e "$end"
    done
    jq -c --rawfile cl "$CHANLIST" --arg self "$(jq -r '.self // ""' "$RECORD" 2>/dev/null)" '
      ($cl | split("\n")) as $watched
      | {keys: ([.newer.rows[] | select(.by != $self and (.ch as $c | $watched | index($c)))
                 | if .th == "" then .ch else "\(.ch)/\(.th)" end] | unique)}' "$STATE"
    exit 0 ;;
  line) ;;
  *) sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

peek=${2:-}
if [ "$known" != "$since" ]; then
  [ "$peek" = --peek ] && fail "the list is not made yet"
  jq -nc --argjson s "$since" --argjson u "$(( $(date +%s) - LAG ))" \
    '{since: $s, until: $u, from: $s, cursor: "", rows: [], done: [], listed: false, finished: false}' > "$STATE"
fi
[ "$(jq -r .finished "$STATE")" = true ] && exit 0
[ -s "$CHANLIST" ] || fail "the channel list was not read yet"

err=""; page=0
while [ "$peek" != --peek ] && [ "$(jq -r .listed "$STATE")" != true ] && [ "$page" -lt "$PAGES" ]; do
  page=$((page + 1))
  # No answer: start again from the newest message listed so far, on the next run.
  if ! search "$(jq .from "$STATE")" "$(jq .until "$STATE")" "$(jq -r .cursor "$STATE")"; then
    save '.cursor = "" | .from = ([.from] + [.rows[].ts | tonumber | floor] | max)'
    err="slack search failed (claude mcp login $SERVER?)"; break
  fi
  save '.rows = (.rows + $r | unique) | .cursor = $c | .listed = $e' \
    --argjson r "${rows:-[]}" --arg c "$cursor" --argjson e "$end"
done

items=$(left); n=$(printf '%s' "$items" | jq length)
if [ "$n" = 0 ] && [ "$(jq -r .listed "$STATE")" = true ]; then
  [ "$peek" = --peek ] || finish
  exit 0
fi
# At most 20 at a time, so one tick is not shown more than it can do, and none
# before the list is complete.
jq -c --argjson i "$items" --arg err "$err" \
  '{since: (.since | todate), until: "\(.until).000000", listed, left: ($i | length)}
   + (if .listed then {next: $i[:20]} else {} end) + (if $err == "" then {} else {error: $err} end)' "$STATE"
