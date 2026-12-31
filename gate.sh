#!/bin/bash
# One gate for the whole tick. Prints a "NO" line with its reason when there is
# nothing for the model to do, otherwise prints a compact context block.
#
# Two modes:
#   gate.sh            one probe, print, exit — for a fixed-interval loop.
#   gate.sh --peek     the same probe, but never writes the state file — for a
#                      heartbeat tick that only wants to LOOK while a --wait
#                      waiter is alive. A plain run rewrites the hash the waiter
#                      compares against, so the waiter's next probe sees no
#                      change and the "world-changed: yes" it owed the model is
#                      swallowed. Use --peek whenever a waiter is running.
#   gate.sh --wait [s] block until there IS work, then print and exit — for an
#                      event-driven loop. Run it with run_in_background: the
#                      exit is what wakes the model, so a quiet night costs no
#                      turns at all instead of one every 5 minutes.
#   gate.sh --permissions  print the permissions file as merged on origin/BASE.
#   gate.sh --slot-dir N   print the folder the agent in slot N works in.
#
# Why a state hash: 94 consecutive ticks one night printed the same numbers and
# changed nothing. The model only needs to wake when the *world* changed, not
# when the clock did.
#
# Linear is included cheaply: only when slots > 0 (a new ticket the machine
# cannot start is not worth waking for), through the agent-codemode CLI, which
# inherits Claude Code's Linear OAuth (the macOS Keychain, or
# ~/.claude/.credentials.json on Linux) — no token, no model.
# The eligible-ticket ids fold into the state hash, so a new Urgent is seen on
# the next gate, not only on the 30-minute queue rebuild.

# --- config: put your values in .env next to this file (gitignored; see .env.example) ---
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$SELF/.env" ] && set -a && . "$SELF/.env" && set +a
REPO="${LO_REPO:-/path/to/your/repo}"
BASE="${LO_BASE:-dev}"
TEAM="${LO_TEAM:-Your Team}"        # Linear team name
PREFIX="${LO_PREFIX:-XXX}"          # ticket id prefix, e.g. HYR2
TIER1="${LO_TIER1:-}"               # preferred assignee DISPLAY name
TIER2="${LO_TIER2:-}"               # fallback assignee display name
# The same two people by Linear user id. A display name is a free text field:
# a member who renames to the loop's assignee would get tickets taken. When an
# id is set, the gate matches the id and ignores the name of that tier.
TIER1_ID="${LO_TIER1_ID:-}"
TIER2_ID="${LO_TIER2_ID:-}"
# Two opt-in widenings, both OFF by default. Unassigned and Backlog are work
# nobody handed to this loop: somebody who moves a ticket to Todo and puts a
# name on it has decided it is ready, and that decision is the whole signal.
# Taking either without being asked is how an orchestrator starts work its owner
# never queued — so each is a deliberate switch, not a default.
ALLOW_UNASSIGNED="${LO_ALLOW_UNASSIGNED:-0}"  # 1 = unassigned tickets count too
ALLOW_BACKLOG="${LO_ALLOW_BACKLOG:-0}"        # 1 = fall to Backlog when Todo is empty
# Which PRs are THIS loop's. Every watchloop writes the same bare 🌙
# marker, so on a repo with two of them running the marker cannot tell them
# apart: each reads the other's PRs as its own and reviews, re-drafts and
# answers feedback on them. LO_OWNER puts a per-instance tag in the marker and
# the gate matches on that. Empty keeps the bare marker — correct only when a
# single orchestrator touches the repo.
OWNER="${LO_OWNER:-}"
PR_MARKER="🌙${OWNER:+ lo:$OWNER}"
RAM_PER_AGENT="${LO_RAM_PER_AGENT:-2.5}"
# Ceiling on concurrent agents. 0 = unlimited, and unlimited is the default: the
# tick spawns every slot free RAM allows, so the loop reaches full capacity on
# the first tick with work instead of climbing one agent at a time.
MAX_AGENTS_CAP="${LO_MAX_AGENTS:-0}"
# --- platform: macOS and Linux report the same numbers through these ---
if [ "$(uname -s)" = Darwin ]; then
  mtime()      { stat -f %m "$1"; }
  ram_bytes()  { sysctl -n hw.memsize; }
  load1()      { sysctl -n vm.loadavg | awk '{print $2}'; }
  # Free + speculative + purgeable + inactive: what macOS hands out without swapping.
  free_gb()    { vm_stat | awk '/page size of/{ps=$8} /Pages free/{f=$3}
    /Pages speculative/{s=$3} /Pages purgeable/{p=$3} /Pages inactive/{i=$3}
    END{gsub("\\.","",f); gsub("\\.","",s); gsub("\\.","",p); gsub("\\.","",i)
        printf "%.1f", (f+s+p+i)*ps/1073741824}'; }
  iso_epoch()  { date -j -u -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s; }
  days_ago()   { date -u -v-"$1"d +%Y-%m-%dT%H:%M:%SZ; }
  hash16()     { shasum | cut -c1-16; }
else
  mtime()      { stat -c %Y "$1"; }
  ram_bytes()  { awk '/^MemTotal:/{print $2*1024}' /proc/meminfo; }
  load1()      { awk '{print $1}' /proc/loadavg; }
  free_gb()    { awk '/^MemAvailable:/{printf "%.1f", $2/1048576}' /proc/meminfo; }
  iso_epoch()  { date -u -d "$1" +%s; }
  days_ago()   { date -u -d "$1 days ago" +%Y-%m-%dT%H:%M:%SZ; }
  hash16()     { sha1sum | cut -c1-16; }
fi
cpu_cores()    { getconf _NPROCESSORS_ONLN; }
disk_free_gb() { df -Pk / | awk 'NR==2{print int($4/1048576)}'; }

# How many agent slots to probe for liveness. This must cover the most agents
# that can run at once or a busy agent above the scan reads as a free slot and
# the loop double-spawns onto it. Defaults to what total RAM allows, floor 8.
SLOT_SCAN="${LO_SLOT_SCAN:-$(awk -v r="$(( $(ram_bytes) / 1073741824 ))" \
  -v a="${LO_RAM_PER_AGENT:-2.5}" 'BEGIN{m=int(r/a); print (m<8?8:m)}')}"
WAIT_INTERVAL="${LO_WAIT_INTERVAL:-60}"   # --wait: seconds between probes
WAIT_MAX="${LO_WAIT_MAX:-2400}"           # --wait: give up and let the model re-arm
GATE_ERR_WAKE="${LO_GATE_ERR_WAKE:-3}"    # failed board reads in a row before FORGE-DOWN
# Comments written before the loop started marking its own carry no marker, so
# they would all read as human. This floor is the day marking began: nothing
# before it is ever treated as feedback.
FEEDBACK_SINCE="${LO_FEEDBACK_SINCE:-2026-08-18T17:00:00Z}"
# Whose comments count as feedback. Comma-separated GitHub logins, case
# insensitive. Empty means the repo's owner, members and collaborators (GitHub's
# author association), so a stranger on a public repo cannot steer the loop.
FEEDBACK_LOGINS="${LO_FEEDBACK_LOGINS:-}"
# Most changed loop PRs whose comments one probe reads, besides those still
# holding an unanswered comment. It bounds a burst (the first probe after an
# install, a busy minute); a quiet probe reads none.
FEEDBACK_READS="${LO_FEEDBACK_READS:-20}"
# 0 would read no new PR ever, and a word would read none silently.
case $FEEDBACK_READS in
  ''|*[!0-9]*) FEEDBACK_READS=0 ;;
  *) FEEDBACK_READS=$((10#$FEEDBACK_READS)) ;;
esac
if [ "$FEEDBACK_READS" -lt 1 ]; then
  echo "gate: LO_FEEDBACK_READS=${LO_FEEDBACK_READS:-} is not a whole number above 0; using 20" >&2
  FEEDBACK_READS=20
fi
# Most pages of 100 comments one read of one PR takes (see the feedback read).
FEEDBACK_PAGES=10
# The checks whose result proves that the test workflow ran: the name prefix of
# the test jobs. CI reads green only once every one of them has a result.
CI_PROOF="${LO_CI_PROOF:-Test (shard}"
# Spawn ceiling as a fraction of cores: refuse new agents when load1 exceeds
# cores*this. 0.7 was the conservative default; agents are mostly think-bound,
# so 1.0 trades transient build slowdown for throughput. RAM stays the bound.
LOAD_FACTOR="${LO_LOAD_FACTOR:-0.7}"

# One Linear read, filtered to the tickets this instance is allowed to take.
# $1 is the status TYPE, not the column name — `state:"Backlog"` also returns
# every other backlog-type status (Planned, Ideas, To Discuss on some
# workspaces), so this is a cheap shortlist and the model still filters to the
# exact column before it spawns anything.
#
# Assignee is the separation between two orchestrators on one tracker: each
# takes only its own tiers, so neither can claim the other's tickets. That is
# why an empty tier is dropped rather than matched — an unset LO_TIER2 would
# otherwise equal the empty assignee string and quietly re-admit every
# unassigned ticket that ALLOW_UNASSIGNED is meant to gate.
LINEAR_ERR=""
linear_ids() {
  local tj
  tj=$("$AC" call linear list_issues \
    --json "{\"team\":\"$TEAM\",\"state\":\"$1\",\"includeArchived\":false,\"fields\":[\"assignee\",\"assigneeId\",\"archivedAt\",\"status\"]}" \
    --text 2>/dev/null)
  if [ -z "$tj" ]; then
    LINEAR_ERR="linear query failed (token expired? claude mcp login linear)"
    return 0
  fi
  printf '%s' "$tj" | jq -r --arg t1 "$TIER1" --arg t2 "$TIER2" \
    --arg i1 "$TIER1_ID" --arg i2 "$TIER2_ID" \
    --argjson unassigned "$([ "$ALLOW_UNASSIGNED" = 1 ] && echo true || echo false)" '
    # Per tier: its id when set, else its name. An empty tier matches nothing.
    ([ (if $i1 != "" then {id: $i1} elif $t1 != "" then {name: $t1} else empty end),
       (if $i2 != "" then {id: $i2} elif $t2 != "" then {name: $t2} else empty end) ]) as $tiers
    | [ .issues[]?
        | select(.archivedAt == null)
        | (.assignee // "") as $a
        | (.assigneeId // "") as $ai
        | select( ($unassigned and $a == "" and $ai == "")
                  or ($tiers | any(.id == $ai and $ai != "" or .name == $a and $a != "")) )
        | .id ] | sort | join(",")' 2>/dev/null
}

mkdir -p ~/.claude/watchloop
STATE=~/.claude/watchloop/gate-state
# The drafts fingerprint lives apart from the main hash on purpose. The main
# hash covers the whole world, so anything at all moving it — an agent pushing
# a commit on an unrelated branch, CI starting on somebody else's PR — makes
# every open draft look new again. A draft is only work when something about
# THAT draft moved.
DSTATE=~/.claude/watchloop/gate-drafts-state
# Per loop PR: the updatedAt it was last read at, the acks and the unanswered
# comments that read found, under the settings it was read with. It saves
# reads only: delete it and the next probes read every PR again.
FREAD=~/.claude/watchloop/gate-feedback-read
# Same reasoning for the de-gate list. REGATE normally clears itself: the model
# acts, the PR goes back to draft, and it drops off. It only persists when the
# model looks and deliberately declines — a conflict GitHub reports that does not
# exist, a layer whose base is mid-repair — and nothing in the gate records that
# decision, so an unconditional work=yes re-wakes on the entry forever.
RSTATE=~/.claude/watchloop/gate-regate-state
# Every open PR that conflicts with its base, whoever opened it and draft or not.
# REGATE covers only the loop's promoted PRs; this line is the full count, so a
# conflict on a draft or an adopted PR is never silent. It wakes once per change.
CSTATE=~/.claude/watchloop/gate-conflicts-state
# Adopted PRs: PRs a person opened, not the loop, that the loop still looks
# after. LO_ADOPT_AUTHORS lists the GitHub logins (comma separated, case
# insensitive); LO_ADOPT_SINCE keeps it to PRs created after that instant, so
# turning the feature on does not sweep up a backlog nobody asked about. The
# loop reviews such a PR once, and only when no person reviewed it first; it
# merges the base in when the PR conflicts, and fixes a red CI. It never
# promotes, re-drafts, merges or rewrites the body of an adopted PR.
ADOPT_AUTHORS="${LO_ADOPT_AUTHORS:-}"
ADOPT_SINCE="${LO_ADOPT_SINCE:-}"
# The adopt fingerprint, kept apart for the same reason as DSTATE: an adopted PR
# wakes the loop only when what it needs changed.
ASTATE=~/.claude/watchloop/gate-adopt-state
QUEUE=~/.claude/watchloop/${PREFIX}-queue.json
AC="${AGENT_CODEMODE:-$(command -v agent-codemode 2>/dev/null || echo "$HOME/.local/node/bin/agent-codemode")}"

# --- Slack intake (off until LO_SLACK=1) ---
# The gate does not understand Slack. It takes a fingerprint of each watched
# channel and of each thread the tick left open, and names the ones whose
# fingerprint moved since the tick last acknowledged them. The tick reads those
# and decides what a message is. Parsing the message text here would tie the
# gate to the MCP server's output format.
#
# The read goes through agent-codemode, like Linear, so the server must be one
# Claude Code itself is logged in to (`claude mcp add`). A claude.ai connector
# is invisible here.
# There is no channel list to configure: the loop watches every channel, DM and
# group DM its Slack account is a member of. Invite the account to a channel to
# have it watched; remove it to stop.
SLACK_ON="${LO_SLACK:-0}"
SLACK_CHANLIST=~/.claude/watchloop/gate-slack-channels   # membership, refreshed hourly
SLACK_SERVER="${LO_SLACK_SERVER:-slack}"      # MCP server name in Claude Code
SLACK_INTERVAL="${LO_SLACK_INTERVAL:-300}"    # seconds between real reads; --wait probes every 60s
# Between full reads, one search call names the channels and threads with a
# new message, and only those are read again. A full read costs one call per
# channel and per open thread (hundreds), so it runs this often as a safety net
# for a message the search index missed.
SLACK_FULL_EVERY="${LO_SLACK_FULL_EVERY:-1800}"
SLACK_PROBE=~/.claude/watchloop/gate-slack-probe.json   # the message ts the last search returned
SLACK_PROBE_LIMIT=20
# --wait looks at Slack this often while it sleeps, and cuts the sleep short
# when a person wrote: the rest of a probe (the forge, Linear) takes about a
# minute, so a message would otherwise wait for the sleep and then that minute.
SLACK_PEEK_EVERY="${LO_SLACK_PEEK_EVERY:-5}"
SLACK_THREADS=~/.claude/watchloop/${PREFIX}-slack.json   # the tick's own record of threads
SLACK_SEEN=~/.claude/watchloop/gate-slack-seen.json      # key -> fingerprint the tick acknowledged
# A person's top-level message is watched as a thread for this many days, so a
# reply under it wakes the loop by name even after the message scrolls out of
# the channel's newest 30. 0 turns the auto-watch off.
SLACK_AUTOWATCH_DAYS="${LO_SLACK_AUTOWATCH_DAYS:-3}"
# Present once the thread keys that the channel reads derive were baselined.
SLACK_TKEYS_V1=~/.claude/watchloop/gate-slack-threadkeys-v1
SLACK_NOW=~/.claude/watchloop/gate-slack-now.json        # the last read, with its time
# What the model was last shown, kept apart for the same reason as DSTATE: a
# thread the tick failed to acknowledge wakes the loop once, not on every probe.
SLSTATE=~/.claude/watchloop/gate-slack-state
# The keys of the last SLACK line the model was shown. An ack covers these keys
# only: a channel that moved while the tick worked on another one was never
# read, and acknowledging it would hide a person's message for good.
SLACK_SHOWN=~/.claude/watchloop/gate-slack-shown.json
# The same for the FEEDBACK line: what the model was last shown.
FSTATE=~/.claude/watchloop/gate-feedback-state
# The messages missed before the watch was switched on (LO_SLACK_CATCHUP_SINCE):
# when the model last saw the line. It wakes for it again at once after
# progress, else this many seconds later.
SLACK_CATCHUP_SHOWN=~/.claude/watchloop/gate-slack-catchup-shown
SLACK_CATCHUP_REWAKE=1800   # doubles with every wake that took nothing off, up to 16 hours
SLACK_ERR=""
SLACK_SIGS='{}'
SLACK_NEWKEYS='[]'   # thread keys the auto-watch added or dropped on this read

# slack_read_channel <channel> <auto-watch cut-off>: put the channel's key, and
# a key per thread line in its newest 30 messages, into SLACK_SIGS. Recent
# top-level messages of people go to SLACK_AUTO when the cut-off is above 0.
slack_read_channel() {
  local ch=$1 watch=$2 out rows kind t line quiet
  out=$("$AC" call "$SLACK_SERVER" slack_read_channel \
    --json "{\"channel_id\":\"$ch\",\"limit\":30}" --text 2>/dev/null </dev/null)
  # An answer without messages is an error text, such as a rate limit. It must
  # not count as a change, or every refused read would wake the loop.
  if ! printf '%s' "$out" | grep -q '"messages"'; then
    SLACK_ERR="slack read failed (claude mcp login $SLACK_SERVER?)"
    return 0
  fi
  # A reply changes only the "Thread: N replies (latest: …)" line of its
  # parent, so the channel key alone says that something moved, not where.
  # Give each such line a key of its own, "<channel>/<parent ts>", at no
  # extra read. "T" rows are those keys; "P" rows are recent top-level
  # messages from people, for the auto-watch below. A bot's thread gets no
  # key: an alert bot replies "repeated N times" under its own alerts, and
  # the channel key still moves when a person replies there.
  # A DM keeps few messages, so its newest 30 already cover its threads: the
  # auto-watch, which costs a read per thread, is for channels only.
  case "$ch" in D*) watch=0 ;; esac
  rows=$(printf '%s' "$out" | jq -r '.messages // empty' 2>/dev/null | awk -v newer="$watch" '
    /^=== Message from / {
      ts = ""; bot = 0
      if (match($0, /(<[^<>]*> )?\([A-Z0-9]+\) at [^()<>]*===[ ]*$/)) {
        tail = substr($0, RSTART, RLENGTH)
        id = tail; sub(/^.*\(/, "", id); sub(/\).*$/, "", id)
        bot = (id ~ /^B/ || id == "USLACKBOT" || tail ~ /^<[^<>]*@slack-bots\.com> /)
      }
      next
    }
    /^Message TS: [0-9]+\.[0-9]+/ {
      ts = $3
      if (!bot && newer > 0 && ts + 0 >= newer) print "P\t" ts
      next
    }
    /^Thread: / && ts != "" && !bot { print "T\t" ts "\t" $0 }')
  while IFS=$'\t' read -r kind t line; do
    case "$kind" in
      T) SLACK_SIGS=$(printf '%s' "$SLACK_SIGS" | jq -c --arg k "$ch/$t" \
           --arg v "$(printf '%s' "$line" | hash16)" '.[$k] = $v') ;;
      P) SLACK_AUTO=$(printf '%s' "$SLACK_AUTO" | jq -c --arg c "$ch" --arg t "$t" '. + [{channel: $c, ts: $t}]') ;;
    esac
  done <<< "$rows"
  # A message from a bot is not news: an alert channel would wake the loop on
  # every alert, for the tick to skip it. Drop bot messages from the
  # fingerprint, but keep their "Thread:" line, so a person who replies under
  # an alert is still seen.
  # The header is "=== Message from <display name> [<email>] (<id>) at <time> ===".
  # Judge the author by the id and the email at the END of the line only: the
  # display name is free text, and a person who puts "botuser-" or
  # "slack-bots.com" in it must not drop out of the fingerprint. A bot is a
  # B… id, Slackbot, or a bot user, whose email Slack sets on slack-bots.com.
  quiet=$(printf '%s' "$out" | jq -r '.messages // empty' 2>/dev/null | awk '
    /^=== Message from / {
      bot = 0
      if (match($0, /(<[^<>]*> )?\([A-Z0-9]+\) at [^()<>]*===[ ]*$/)) {
        tail = substr($0, RSTART, RLENGTH)
        id = tail; sub(/^.*\(/, "", id); sub(/\).*$/, "", id)
        bot = (id ~ /^B/ || id == "USLACKBOT" || tail ~ /^<[^<>]*@slack-bots\.com> /)
      }
    }
    !bot || /^Thread: / { print }')
  [ -n "$quiet" ] && out="$quiet"
  SLACK_SIGS=$(printf '%s' "$SLACK_SIGS" | jq -c --arg k "$ch" \
    --arg v "$(printf '%s' "$out" | hash16)" '.[$k] = $v')
}

# slack_read_thread <channel> <thread ts>: put the thread's key into SLACK_SIGS.
slack_read_thread() {
  local out
  out=$("$AC" call "$SLACK_SERVER" slack_read_thread \
    --json "{\"channel_id\":\"$1\",\"message_ts\":\"$2\"}" --text 2>/dev/null </dev/null)
  printf '%s' "$out" | grep -q '"messages"' || return 0
  SLACK_SIGS=$(printf '%s' "$SLACK_SIGS" | jq -c --arg k "$1/$2" \
    --arg v "$(printf '%s' "$out" | hash16)" '.[$k] = $v')
}

# slack_open_threads: "<channel> <ts>" per thread the watch reads in full.
slack_open_threads() {
  [ -f "$SLACK_THREADS" ] && jq -r '.threads[]? | select(.status != "closed") | "\(.channel) \(.ts)"' \
    "$SLACK_THREADS" 2>/dev/null
}

# slack_probe: one search for the newest messages. Sets SLACK_PROBE_KEYS to the
# keys of each message from a person that the last probe did not return: its
# channel, and "<channel>/<thread ts>" for a reply. Returns 1 when the search
# fails, or when every result is new, so more may lie past the page: the caller
# then reads everything.
SLACK_PROBE_KEYS='[]'
slack_probe() {
  local out rows prev
  SLACK_PROBE_KEYS='[]'
  # "after:" excludes its own day, so name the day before yesterday: a message
  # just after midnight is still in range.
  out=$("$AC" call "$SLACK_SERVER" slack_search_public_and_private \
    --json "{\"query\":\"after:$(date -d '-2 day' +%F 2>/dev/null || date -v-2d +%F)\",\"sort\":\"timestamp\",\"sort_dir\":\"desc\",\"limit\":$SLACK_PROBE_LIMIT}" \
    --text 2>/dev/null </dev/null | jq -r '.results // empty' 2>/dev/null)
  printf '%s' "$out" | grep -q '^Message_ts: ' || return 1
  # One row per result: ts, channel, thread ts, bot. The author is judged by the
  # id and the email only, as in slack_read_channel. "- From:" lines are context.
  rows=$(printf '%s\n' "$out" | awk '
    function flush() { if (ts != "") print ts "\t" ch "\t" th "\t" bot; ts = ""; ch = ""; th = ""; bot = 0 }
    /^### Result / { flush(); next }
    /^Channel: / { c = $0; sub(/^.*\(ID: /, "", c); sub(/\).*$/, "", c); ch = c; next }
    /^From: / { a = $0; bot = (a ~ /@slack-bots\.com> /); sub(/^.*\(ID: /, "", a); sub(/\).*$/, "", a)
                if (a ~ /^B/ || a == "USLACKBOT") bot = 1; next }
    /^Message_ts: / { ts = $2; next }
    /^Permalink: / { if (match($0, /thread_ts=[0-9]+\.[0-9]+/)) th = substr($0, RSTART + 10, RLENGTH - 10); next }
    END { flush() }')
  [ -n "$rows" ] || return 1
  prev=$(cat "$SLACK_PROBE" 2>/dev/null); [ -n "$prev" ] || prev='[]'
  local all new
  all=$(printf '%s\n' "$rows" | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t")
    | {ts: .[0], ch: .[1], th: .[2], bot: (.[3] == "1")})')
  new=$(jq -nc --argjson a "$all" --argjson p "$prev" '[ $a[] | select(.ts as $t | $p | index($t) | not) ]')
  [ "$PEEK" = 1 ] || printf '%s' "$all" | jq -c 'map(.ts)' > "$SLACK_PROBE"
  # No earlier probe: this one is the starting point, and nothing is new yet.
  [ "$prev" = '[]' ] && return 0
  # A full page of new messages: more may lie past it, so read every channel.
  [ "$(jq -n --argjson a "$all" --argjson n "$new" '$a | length == ($n | length)')" = true ] && return 1
  # The search also finds public channels the account is not in: only the
  # watched ones count.
  SLACK_PROBE_KEYS=$(printf '%s' "$new" | jq -c --rawfile cl "$SLACK_CHANLIST" \
    '($cl | split("\n")) as $watched | [ .[] | select((.bot | not) and (.ch as $c | $watched | index($c)))
    | .ch, (if .th != "" and .th != .ts then "\(.ch)/\(.th)" else empty end) ] | unique')
  return 0
}

# slack_peek_new: 0 when the search names a new message from a person. The
# starting point stays where it is, so the next real probe still reads it.
slack_peek_new() {
  [ "$SLACK_ON" = 1 ] && [ -s "$SLACK_PROBE" ] || return 1
  local keep=$PEEK rc
  PEEK=1; slack_probe; rc=$?; PEEK=$keep
  [ "$rc" = 0 ] && [ "$SLACK_PROBE_KEYS" != '[]' ]
}

# slack_read_keys <JSON array of keys>: read those channels and their open
# threads again, on top of the last read.
slack_read_keys() {
  local ch t newf
  SLACK_SIGS=$(jq -c '.sigs // {}' "$SLACK_NOW" 2>/dev/null || echo '{}')
  for ch in $(printf '%s' "$1" | jq -r '.[] | split("/")[0]' | sort -u); do
    slack_read_channel "$ch" 0
  done
  while read -r ch t; do
    [ -n "$ch" ] && [ -n "$t" ] || continue
    printf '%s' "$1" | jq -e --arg k "$ch/$t" 'index($k)' >/dev/null && slack_read_thread "$ch" "$t"
  done < <(slack_open_threads)
  # The new file is written only once jq succeeded, then moved over the old
  # one, so a failure leaves no .tmp behind and nothing has to be deleted.
  if [ "$PEEK" != 1 ]; then
    newf=$(jq --argjson sigs "$SLACK_SIGS" '.sigs = $sigs' "$SLACK_NOW" 2>/dev/null) && [ -n "$newf" ] \
      && printf '%s\n' "$newf" > "$SLACK_NOW.tmp" && mv "$SLACK_NOW.tmp" "$SLACK_NOW"
  fi
}

# slack_read [fresh]: fill SLACK_SIGS with {key: fingerprint}. A key is a
# channel id, or "<channel>/<thread ts>" for an open thread. A read that
# returns nothing leaves its key out, so an outage never reads as a change.
slack_read() {
  local now at out ch t key newf
  SLACK_ERR=""; SLACK_SIGS='{}'; SLACK_NEWKEYS='[]'; SLACK_FRESH=0
  now=$(date +%s)
  if [ "$1" != fresh ] && [ -f "$SLACK_NOW" ]; then
    at=$(jq -r '.at // 0' "$SLACK_NOW" 2>/dev/null)
    if [ $(( now - ${at:-0} )) -lt "$SLACK_FULL_EVERY" ] && slack_probe; then
      if [ "$SLACK_PROBE_KEYS" = '[]' ]; then
        SLACK_SIGS=$(jq -c '.sigs // {}' "$SLACK_NOW" 2>/dev/null || echo '{}')
      else
        slack_read_keys "$SLACK_PROBE_KEYS"
      fi
      return 0
    fi
    if [ $(( now - ${at:-0} )) -lt "$SLACK_INTERVAL" ]; then
      SLACK_SIGS=$(jq -c '.sigs // {}' "$SLACK_NOW" 2>/dev/null || echo '{}')
      return 0
    fi
  fi
  if [ ! -s "$SLACK_CHANLIST" ] || [ $(( now - $(mtime "$SLACK_CHANLIST") )) -gt 3600 ]; then
    # The text content is one JSON string, so its line breaks arrive as a
    # literal backslash-n. Turn them into lines before picking out the ids.
    out=$("$AC" call "$SLACK_SERVER" slack_list_user_channels \
      --json '{"types":"public_channel,private_channel,im,mpim","format":"ids_only","exclude_archived":true,"limit":200}' \
      --text 2>/dev/null </dev/null | sed 's/\\n/\n/g' | grep -oE '^[CDG][A-Z0-9]{8,}' | sort -u)
    [ -n "$out" ] && printf '%s\n' "$out" > "$SLACK_CHANLIST"
  fi
  if [ ! -s "$SLACK_CHANLIST" ]; then
    SLACK_ERR="slack channel list failed (claude mcp login $SLACK_SERVER?)"
    return 0
  fi
  local newer=0
  SLACK_AUTO='[]'; SLACK_FRESH=1
  slack_probe >/dev/null 2>&1
  [ "$SLACK_AUTOWATCH_DAYS" -gt 0 ] 2>/dev/null && newer=$(( now - SLACK_AUTOWATCH_DAYS * 86400 ))
  for ch in $(cat "$SLACK_CHANLIST"); do
    slack_read_channel "$ch" "$newer"
  done
  # The auto-watch: record each recent top-level message of a person as an open
  # thread, and drop an auto entry once its parent is older than the window. The
  # tick's own entries are never touched. A peek writes nothing.
  if [ "$PEEK" != 1 ] && [ "$newer" -gt 0 ]; then
    [ -f "$SLACK_THREADS" ] || echo '{"threads":[]}' > "$SLACK_THREADS"
    SLACK_NEWKEYS=$(jq -c --argjson add "$SLACK_AUTO" '(.threads // []) as $t
      | [ $add[] | select(. as $a | $t | all(.channel != $a.channel or .ts != $a.ts)) | "\(.channel)/\(.ts)" ]' \
      "$SLACK_THREADS" 2>/dev/null || echo '[]')
    # An expired auto entry goes back to the cheap fingerprint of its channel
    # line, which differs from the full read: baseline it too, or it wakes once.
    SLACK_NEWKEYS=$(jq -c --argjson n "$SLACK_NEWKEYS" --argjson newer "$newer" \
      '$n + [ (.threads // [])[] | select(.auto == true and (.ts | tonumber) < $newer) | "\(.channel)/\(.ts)" ]' \
      "$SLACK_THREADS" 2>/dev/null || printf '%s' "$SLACK_NEWKEYS")
    # Written only once jq succeeded, so a failure leaves no .tmp behind.
    newf=$(jq --argjson add "$SLACK_AUTO" --argjson newer "$newer" '
      ((.threads // []) | map(select((.auto != true) or ((.ts | tonumber) >= $newer)))) as $kept
      | .threads = $kept + [ $add[] | select(. as $a | $kept | all(.channel != $a.channel or .ts != $a.ts))
                              | . + {status: "watching", auto: true} ]' \
      "$SLACK_THREADS" 2>/dev/null) && [ -n "$newf" ] \
      && printf '%s\n' "$newf" > "$SLACK_THREADS.tmp" && mv "$SLACK_THREADS.tmp" "$SLACK_THREADS"
  fi
  # The open threads cost a read each, hundreds of them, and the probe already
  # names a thread with a new reply. So only a fresh read, or a first one,
  # reads them all; a routine read keeps their fingerprints from the last read.
  local last='{}'
  [ "$1" != fresh ] && last=$(jq -c '.sigs // {}' "$SLACK_NOW" 2>/dev/null || echo '{}')
  while read -r ch t; do
    [ -n "$ch" ] && [ -n "$t" ] || continue
    if [ "$(printf '%s' "$last" | jq -r --arg k "$ch/$t" 'has($k)')" = true ]; then
      SLACK_SIGS=$(jq -nc --argjson n "$SLACK_SIGS" --argjson l "$last" --arg k "$ch/$t" '$n + {($k): $l[$k]}')
    else
      slack_read_thread "$ch" "$t"
    fi
  done < <(slack_open_threads)
  [ "$PEEK" = 1 ] || jq -nc --argjson at "$now" --argjson sigs "$SLACK_SIGS" \
    '{at: $at, sigs: $sigs}' > "$SLACK_NOW"
}

# --- Inbox watch: one person's new emails, meetings and calls in Hyre ---
# Off until LO_INBOX_EMAIL names the mailbox. Same shape as the Slack watch: the
# gate fingerprints the newest rows through agent-codemode and names the kinds
# that moved; the tick reads them, decides what is relevant and tells the person
# in a Slack DM. Fingerprints hold ids only, never a subject or a name.
INBOX_EMAIL="${LO_INBOX_EMAIL:-}"            # the mailbox to watch
INBOX_USER_ID="${LO_INBOX_USER_ID:-}"        # that person's Hyre user id, for meetings and calls
INBOX_SERVER="${LO_INBOX_SERVER:-hyre}"      # MCP server name in Claude Code
INBOX_INTERVAL="${LO_INBOX_INTERVAL:-120}"   # seconds between real reads
INBOX_SEEN=~/.claude/watchloop/gate-inbox-seen.json
INBOX_NOW=~/.claude/watchloop/gate-inbox-now.json
ISTATE=~/.claude/watchloop/gate-inbox-state
INBOX_SHOWN=~/.claude/watchloop/gate-inbox-shown.json   # the kinds of the last INBOX line shown
INBOX_ERR=""
INBOX_SIGS='{}'

# --- Schedules: recurring agent jobs declared in the repo ---
# lo-schedule.sh reads `.agents/schedules/*.md` from origin/<BASE> and says which
# jobs are due; the gate only passes that on. What the model was last shown is
# kept apart, like DSTATE: a due job wakes the loop once, not on every probe.
SCSTATE=~/.claude/watchloop/gate-schedules-state

# inbox_read [fresh]: fill INBOX_SIGS with {emails, meetings, calls: fingerprint}.
# A read that fails leaves its key out, so an outage never reads as a change.
inbox_read() {
  local now at out
  INBOX_ERR=""; INBOX_SIGS='{}'
  now=$(date +%s)
  if [ "$1" != fresh ] && [ -f "$INBOX_NOW" ]; then
    at=$(jq -r '.at // 0' "$INBOX_NOW" 2>/dev/null)
    if [ $(( now - ${at:-0} )) -lt "$INBOX_INTERVAL" ]; then
      INBOX_SIGS=$(jq -c '.sigs // {}' "$INBOX_NOW" 2>/dev/null || echo '{}')
      return 0
    fi
  fi
  inbox_one() {  # $1 key, $2 tool, $3 json args, $4 jq filter that lists the ids
    out=$("$AC" call "$INBOX_SERVER" "$2" --json "$3" --text 2>/dev/null </dev/null \
      | jq -c "$4" 2>/dev/null)
    if [ -z "$out" ] || [ "$out" = null ]; then
      INBOX_ERR="hyre read failed (claude mcp login $INBOX_SERVER?)"
      return 0
    fi
    INBOX_SIGS=$(printf '%s' "$INBOX_SIGS" | jq -c --arg k "$1" \
      --arg v "$(printf '%s' "$out" | hash16)" '.[$k] = $v')
  }
  inbox_one emails emails \
    "{\"method\":\"get_emails\",\"response_format\":\"json\",\"params\":{\"user_email\":\"$INBOX_EMAIL\",\"perPage\":10}}" \
    '[.emails[] | select(.direction == "inbound") | .id]'
  if [ -n "$INBOX_USER_ID" ]; then
    # Ordered by updated_at: a meeting shows up here when its transcript lands,
    # which is later than its start and later than a shorter meeting after it.
    inbox_one meetings meetings \
      "{\"method\":\"get_meetings\",\"response_format\":\"json\",\"params\":{\"user_id\":\"$INBOX_USER_ID\",\"perPage\":10,\"order_by\":\"updated_at\"}}" \
      '[.meetings[] | .id]'
    inbox_one calls phone_calls \
      "{\"method\":\"get_calls\",\"response_format\":\"json\",\"params\":{\"user_id\":\"$INBOX_USER_ID\",\"perPage\":10}}" \
      '[.calls[] | [.id, .call_status, (.summary != null)]]'
  fi
  [ "$PEEK" = 1 ] || jq -nc --argjson at "$now" --argjson sigs "$INBOX_SIGS" \
    '{at: $at, sigs: $sigs}' > "$INBOX_NOW"
}

# --- Sweep: mail, messages and calendar once an hour (off until LO_SWEEP=1) ---
# Slack wants an answer within minutes; mail and the calendar are fine read once
# an hour. So the gate does not read them: it keeps the time of the last sweep,
# says SWEEP-DUE on any wake once an hour has passed, and in --wait wakes for the
# sweep alone when nothing else did. The model sweeps with whatever tools the
# session has (Hyre, Gmail, Outlook...) and marks it with `gate.sh --swept`, so
# the gate needs no code per mail provider, and an interrupted sweep is asked
# for again.
SWEEP_ON="${LO_SWEEP:-0}"
SWEEP_EVERY="${LO_SWEEP_EVERY:-3600}"   # seconds between sweeps
SWEEP_AT=~/.claude/linear-orchestrator/gate-sweep-at        # last sweep the model finished
SWEEP_SHOWN=~/.claude/linear-orchestrator/gate-sweep-shown  # last wake for the sweep alone
# A wake for the sweep alone at most this often: a model that never runs
# --swept must not turn every re-arm into a wake.
SWEEP_REWAKE=900

sweep_age() {  # seconds since the last sweep; a large number when there was none
  local at; at=$(cat "$SWEEP_AT" 2>/dev/null)
  echo $(( $(date +%s) - ${at:-0} ))
}
sweep_due() { [ "$SWEEP_ON" = 1 ] && [ "$(sweep_age)" -ge "$SWEEP_EVERY" ]; }
sweep_line() {
  local age; age=$(sweep_age)
  local when="never swept"; [ "$age" -lt 31536000 ] && when="last sweep $(( age / 60 ))m ago"
  echo "SWEEP-DUE: $when - check mail, messages and the calendar, then run gate.sh --swept"
}

if [ "$1" = "--swept" ]; then
  mkdir -p ~/.claude/linear-orchestrator
  date +%s > "$SWEEP_AT"
  echo "sweep marked done; next one due in $(( SWEEP_EVERY / 60 ))m"
  exit 0
fi

# --- Permissions: the merged file, never the working tree ---
# The permissions file must change only through a PR that a person merges. A
# checkout is a working copy: a branch checked out by hand, or an edit nobody
# committed, would widen who may ask for what at once. So when the file lies in
# a git checkout, read it from that checkout's origin/BASE, after a fetch. A
# fetch leaves the working tree alone, so it is safe on a dirty checkout too. A
# file outside any checkout is the operator's own, like .env: read it as is.
PERMISSIONS="${LO_PERMISSIONS:-$REPO/.agents/permissions.md}"

# permissions_show: print the file and return 0, or print the reason on stderr
# and return 1. A 1 means: fall back to the LO_SLACK_*_EMAILS lists.
permissions_show() {
  local dir rel
  dir=$(dirname "$PERMISSIONS")
  [ -d "$dir" ] || { echo "permissions: $PERMISSIONS is missing" >&2; return 1; }
  # Git resolves symlinks itself, so a link into a checkout still reads as one.
  if ! rel=$(git -C "$dir" rev-parse --show-prefix 2>/dev/null); then
    [ -f "$PERMISSIONS" ] || { echo "permissions: $PERMISSIONS is missing" >&2; return 1; }
    cat "$PERMISSIONS"; return 0
  fi
  rel="$rel$(basename "$PERMISSIONS")"
  # A failed fetch keeps the last origin/BASE: that is still a merged file.
  git -C "$dir" fetch --quiet origin "$BASE" 2>/dev/null \
    || echo "permissions: fetch of origin/$BASE failed; using the last one fetched" >&2
  git -C "$dir" show "origin/$BASE:$rel" 2>/dev/null \
    || { echo "permissions: $rel is not on origin/$BASE" >&2; return 1; }
}

if [ "$1" = "--permissions" ]; then
  permissions_show; exit $?
fi

# slot_dir <slot> <pid of its lock>: the folder that slot's agent works in: the
# worktree of the Orca agent that runs as that pid, else the clone of `cca`.
slot_dir() {
  local r
  for r in ~/.claude/launchers/orca/agent-"$1"-*/; do
    [ "$(cat "${r}pid" 2>/dev/null)" = "$2" ] && [ -s "${r}worktree" ] && { cat "${r}worktree"; return; }
  done
  printf '%s' ~/.claude/agents/agent-"$1"
}
if [ "$1" = "--slot-dir" ]; then
  slot_dir "$2" "$(cat ~/.claude/agents/agent-"$2".lock 2>/dev/null)"; echo; exit 0
fi

# With accounts on this host, the tick runs on the one the settings name.
if ! wrong=$("$SELF/lo-account.sh" orchestrator 2>&1); then
  echo "WRONG-ACCOUNT: ${wrong#lo-account: }"; exit 3
fi

# The sessions that run the loop, for the merge hook (`lo-merge.sh guard`).
if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
  mkdir -p ~/.claude/watchloop
  me=$(printf '%s' "$CLAUDE_CODE_SESSION_ID" | tr 'A-Z' 'a-z'); f=~/.claude/watchloop/loop-sessions
  grep -qxF -- "$me" "$f" 2>/dev/null || echo "$me" >> "$f"
fi

# Reading Slack while the loop may not post there: the merge guard has to be in
# this session's settings, or only words keep it from posting.
if [ "$SLACK_ON" = 1 ] && [ "${LO_SLACK_POST:-0}" != 1 ]; then
  conf=${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json guarded=""
  while IFS= read -r hook; do
    script=${hook%%lo-merge.sh*}lo-merge.sh; script=${script#[\"\']}
    case "$script" in "~/"*) script=$HOME/${script#"~/"} ;; '$HOME/'*) script=$HOME/${script#'$HOME/'} ;; esac
    [ ! -x "$script" ] || guarded=1
  done < <(jq -r 'select(.disableAllHooks != true) | .hooks.PreToolUse[]?
    | (.matcher // "" | if . == "" or . == "*" then ".*" else . end) as $m
    | select(["Bash", "mcp__slack__slack_send_message", "mcp__claude_ai_Slack__slack_send_message"] | all(test("^(?:" + $m + ")$")))
    | .hooks[]? | select(.type == "command") | .command | strings
    | select(test("lo-merge\\.sh[\"\u0027]? +guard *($|[|;&])"))' "$conf" 2>/dev/null)
  if [ -z "$guarded" ]; then
    SLACK_ON=0
    echo "SLACK-ERROR: Slack is not read. LO_SLACK=1 without LO_SLACK_POST=1 needs the hook \`$SELF/lo-merge.sh guard\` in $conf: PreToolUse, matcher \`Bash|mcp__.*\`. Tell the user"
    [ "$1" != --slack-ack ] || exit 1
  fi
fi

MODE=once
PEEK=0
[ "$1" = "--peek" ] && PEEK=1

# Every state write goes through here. --peek makes it a no-op, so a look never
# moves the world forward for the waiter that is watching it.
save_state() { [ "$PEEK" = 1 ] || printf '%s' "$1" > "$STATE"; }
# Written from the same places as save_state, so the two never drift: a probe
# the model did not see must move neither of them.
save_drafts_state() { [ "$PEEK" = 1 ] || printf '%s' "$1" > "$DSTATE"; }
save_regate_state() { [ "$PEEK" = 1 ] || printf '%s' "$1" > "$RSTATE"; }
save_adopt_state() { [ "$PEEK" = 1 ] || printf '%s' "$1" > "$ASTATE"; }

# --slack-ack: the tick has read Slack and acted. Read it again, because the
# tick's own replies moved the fingerprints, and record that as seen.
if [ "$1" = "--slack-ack" ]; then
  [ "$SLACK_ON" = 1 ] || { echo "slack: off (LO_SLACK is not 1)"; exit 0; }
  seen=$(cat "$SLACK_SEEN" 2>/dev/null); [ -n "$seen" ] || seen='{}'
  shift
  if [ "$1" = all ] || [ ! -f "$SLACK_NOW" ]; then
    # The baseline, on the day the watch is switched on: everything is seen.
    slack_read fresh
    keys=$(printf '%s' "$SLACK_SIGS" | jq -c 'keys')
  else
    # What the last SLACK line showed, plus any key named here (a thread the
    # tick just opened, as "<channel>/<ts>"). Only those are read again: the
    # tick's own replies moved them, and nothing else is acknowledged.
    shown=$(cat "$SLACK_SHOWN" 2>/dev/null); [ -n "$shown" ] || shown='[]'
    keys=$(jq -nc --argjson a "$shown" '$a + $ARGS.positional' --args "$@")
    slack_read_keys "$keys"
  fi
  # This fresh read may have added or dropped auto-watch threads: they start
  # from what they hold now, as on a probe, or each would wake the loop once.
  keys=$(jq -nc --argjson a "$keys" --argjson b "$SLACK_NEWKEYS" '$a + $b')
  jq -nc --argjson s "$seen" --argjson n "$SLACK_SIGS" --argjson k "$keys" \
    '$s + ($n | with_entries(select(.key as $x | $k | index($x))))' > "$SLACK_SEEN"
  echo '[]' > "$SLACK_SHOWN"
  left=$(jq -nc --argjson n "$SLACK_SIGS" --slurpfile s "$SLACK_SEEN" '[ $n | to_entries[] | select($s[0][.key] != .value) | .key ] | length')
  echo "slack: acknowledged $(printf '%s' "$keys" | jq 'length') key(s); $left still unread${SLACK_ERR:+; $SLACK_ERR}"
  exit 0
fi

# --inbox-ack: the tick has read the inbox watch and told the person.
if [ "$1" = "--inbox-ack" ]; then
  [ -n "$INBOX_EMAIL" ] || { echo "inbox: off (LO_INBOX_EMAIL is empty)"; exit 0; }
  inbox_read fresh
  seen=$(cat "$INBOX_SEEN" 2>/dev/null); [ -n "$seen" ] || seen='{}'
  if [ "$2" = all ]; then
    keys=$(printf '%s' "$INBOX_SIGS" | jq -c 'keys')
  else
    keys=$(cat "$INBOX_SHOWN" 2>/dev/null); [ -n "$keys" ] || keys='[]'
  fi
  jq -nc --argjson s "$seen" --argjson n "$INBOX_SIGS" --argjson k "$keys" \
    '$s + ($n | with_entries(select(.key as $x | $k | index($x))))' > "$INBOX_SEEN"
  echo '[]' > "$INBOX_SHOWN"
  echo "inbox: acknowledged $keys${INBOX_ERR:+; $INBOX_ERR}"
  exit 0
fi
# --- The board: every open PR, read in pages ---
# One call for the whole board timed out for good once the repo held ~200 open
# PRs: GitHub ends a GraphQL query at ~10s, and 100 PRs with their bodies and
# every check context took longer (19 Nov 2026: a 504 on every probe for two
# hours, at N=100 and N=200, while N=50 answered in 7s). So the board comes in
# pages of PR_PAGE with only the rollup state of each PR, and the check contexts
# come from a second query, for the few PRs whose `ci` verdict the gate reads.
# The board is read newest first, so a limit that binds drops the OLDEST open
# PRs, and an invisible PR is absent from REGATE, DRAFTS and RESTACK alike —
# which reads exactly like a clean board. GATE-WARN says when it binds.
PR_LIMIT="${LO_PR_LIMIT:-400}"
PR_PAGE="${LO_PR_PAGE:-50}"
# The last good board, for a probe that cannot read the forge (seconds).
PR_CACHE_MAX="${LO_PR_CACHE_MAX:-7200}"
BOARD_CACHE=~/.claude/watchloop/gate-board-cache.json
# "<failed probes in a row> <epoch of the first> <epoch of the last FORGE-DOWN>"
FORGE_STATE=~/.claude/watchloop/gate-forge-state
BOARD_Q='query($owner:String!,$name:String!,$first:Int!,$after:String){repository(owner:$owner,name:$name){pullRequests(states:OPEN,first:$first,after:$after,orderBy:{field:CREATED_AT,direction:DESC}){pageInfo{hasNextPage endCursor} nodes{number isDraft mergeable body headRefName baseRefName createdAt updatedAt isCrossRepository author{login __typename} labels(first:100){nodes{name}} commits(last:1){nodes{commit{statusCheckRollup{state}}}}}}}}'
# The loop's closed PRs: a search by its own login, which nobody else can fill.
SEARCH_Q='query($q:String!,$after:String){search(query:$q,type:ISSUE,first:100,after:$after){pageInfo{hasNextPage endCursor} nodes{... on PullRequest{number state updatedAt body isCrossRepository author{login __typename}}}}}'
CTX_Q='query($owner:String!,$name:String!,$num:Int!,$after:String){repository(owner:$owner,name:$name){pullRequest(number:$num){number commits(last:1){nodes{commit{statusCheckRollup{contexts(first:100,after:$after){pageInfo{hasNextPage endCursor} nodes{... on CheckRun{name conclusion databaseId isRequired(pullRequestNumber:$num) checkSuite{workflowRun{event workflow{name}}}} ... on StatusContext{context state isRequired(pullRequestNumber:$num)}}}}}}}}}}'

# gh_retry <gh args...>: one gh call, up to three attempts; the reply is in
# GH_OUT and GH_OK is the jq test that makes it a good one, because `gh` exits 0
# on some of the failures. Keep stderr: a discarded one makes every GATE-ERROR
# undiagnosable. Three attempts over ~25s, because the failure arrives in
# clusters rather than singly: api.github.com resolves to a NAT64 address as
# well as an IPv4 one, and while that path is down every call inside the same
# few seconds times out together. One retry at 5s sat inside one cluster and
# woke the loop a minute after arming.
gh_retry() {
  local d
  for d in 0 5 20; do
    [ "$d" -gt 0 ] && sleep "$d"
    GH_OUT=$(gh "$@" 2>&1)
    printf '%s' "$GH_OUT" | jq -e "$GH_OK" >/dev/null 2>&1 && return 0
  done
  return 1
}

# fetch_board: fill BOARD with the open PRs in the shape of
# `gh pr list --json number,isDraft,mergeable,body,labels,statusCheckRollup,headRefName,baseRefName,author,createdAt`,
# plus `ciDetail`: true when statusCheckRollup holds the PR's check runs and
# commit statuses, false when it was not asked for. Returns 1 with the reply in
# BOARD_ERR on failure.
fetch_board() {
  # rows and ctxs collect one JSON line per PR and per page of checks in
  # memory: no temp files, so nothing is left to delete.
  local owner=${slug%%/*} name=${slug##*/} count=0 first page n after next rows="" ctxs=""
  local -a cur
  BOARD=""; BOARD_ERR=""
  cur=(-F after=null)
  while [ "$count" -lt "$PR_LIMIT" ]; do
    first=$PR_PAGE; [ $(( PR_LIMIT - count )) -lt "$first" ] && first=$(( PR_LIMIT - count ))
    GH_OK='.data.repository.pullRequests.nodes | type == "array"'
    if ! gh_retry api graphql -f owner="$owner" -f name="$name" -F first="$first" "${cur[@]}" -f query="$BOARD_Q"; then
      BOARD_ERR="$GH_OUT"; return 1
    fi
    page=$(printf '%s' "$GH_OUT" | jq -c '.data.repository.pullRequests')
    # gh names a bot author "app/<login>"; keep that, the adopt list compares it.
    rows="$rows$(printf '%s' "$page" | jq -c '.nodes[] | {number, isDraft, mergeable, body, headRefName, baseRefName, createdAt, updatedAt, isCrossRepository,
        author: (if .author == null then null
                 else {login: ((if .author.__typename == "Bot" then "app/" else "" end) + .author.login)} end),
        labels: [ .labels.nodes[]? | {name} ],
        rollupState: (.commits.nodes[0].commit.statusCheckRollup.state // null)}')
"
    count=$(( count + $(printf '%s' "$page" | jq '.nodes | length') ))
    [ "$(printf '%s' "$page" | jq -r '.pageInfo.hasNextPage')" = true ] || break
    cur=(-f after="$(printf '%s' "$page" | jq -r '.pageInfo.endCursor')")
  done
  # The PRs whose `ci` something reads: the loop's own (REGATE, the drafts
  # fingerprint; the marker, its login, a branch of this repo, as `mine` in
  # `verdicts`) and the adopt candidates, both only off the base `main` while
  # the trunk is another branch, as in `verdicts` below. A PR with no rollup has
  # no checks at all, which needs no second call: its verdict is "not-run" with
  # an empty list.
  for n in $(printf '%s' "$rows" | jq -r --arg m "$PR_MARKER" --arg who "$ADOPT_AUTHORS" --arg b "$BASE" --arg me "$SELF_LOGIN" "$JQ_NORM"'
      ($who | ascii_downcase | split(",") | map(gsub("^ +| +$";"")) | map(select(length>0))) as $w
      | select(($b == "main" or .baseRefName != "main") and .rollupState != null)
      | select(((.body // "") | contains($m)) and $me != ""
                 and ((.author.login // "") | norm) == $me and .isCrossRepository != true
               or (((.author.login // "") | ascii_downcase) as $a | $w | index($a) != null))
      | .number'); do
    after=null; next=true
    while [ "$next" = true ]; do
      GH_OK='.data.repository.pullRequest.number | type == "number"'
      if [ "$after" = null ]; then cur=(-F after=null); else cur=(-f after="$after"); fi
      if ! gh_retry api graphql -f owner="$owner" -f name="$name" -F num="$n" "${cur[@]}" -f query="$CTX_Q"; then
        BOARD_ERR="$GH_OUT"; return 1
      fi
      page=$(printf '%s' "$GH_OUT" | jq -c '.data.repository.pullRequest.commits.nodes[0].commit.statusCheckRollup.contexts // {nodes: [], pageInfo: {hasNextPage: false}}')
      # A check run keeps what tells one check from another (its name, its
      # workflow and its event), its id, which orders the runs of one check,
      # and whether the base branch requires it. A commit status
      # (StatusContext) carries its context as the name, its state, and the same.
      ctxs="$ctxs$(printf '%s' "$page" | jq -c --argjson n "$n" '{n: $n, ctx: [ .nodes[]
          | if .context != null then {name: .context, state, required: .isRequired}
            elif .name != null then {name, conclusion, databaseId, required: .isRequired,
                workflow: .checkSuite.workflowRun.workflow.name, event: .checkSuite.workflowRun.event}
            else empty end ]}')
"
      next=$(printf '%s' "$page" | jq -r '.pageInfo.hasNextPage')
      after=$(printf '%s' "$page" | jq -r '.pageInfo.endCursor // "null"')
    done
  done
  BOARD=$(printf '%s' "$rows" | jq -s -c --arg m "$PR_MARKER" --arg who "$ADOPT_AUTHORS" --arg b "$BASE" --arg me "$SELF_LOGIN" \
      --slurpfile ctx <(printf '%s' "$ctxs") "$JQ_NORM"'
      ($who | ascii_downcase | split(",") | map(gsub("^ +| +$";"")) | map(select(length>0))) as $w
      | (reduce $ctx[] as $c ({}; .[$c.n | tostring] += $c.ctx)) as $runs
      | map(. + (if ($b == "main" or .baseRefName != "main")
                    and (((.body // "") | contains($m)) and $me != ""
                           and ((.author.login // "") | norm) == $me and .isCrossRepository != true
                         or (((.author.login // "") | ascii_downcase) as $a | $w | index($a) != null))
                 then {ciDetail: true, statusCheckRollup: ($runs[.number | tostring] // [])}
                 else {ciDetail: false, statusCheckRollup: null} end))')
  printf '%s' "$BOARD" | jq -e 'type == "array"' >/dev/null 2>&1 || { BOARD_ERR="board merge failed"; return 1; }
}

# forge_down / forge_up: count failed probes in a row across probes, waiters and
# ticks. One failure is a blip and stays quiet in --wait; GATE_ERR_WAKE in a row
# is an outage, said once with FORGE-DOWN and again once an hour while it lasts,
# and FORGE-UP says once that it ended. A --peek reads the count, never writes it.
FORGE_LINE=""
forge_down() {
  local now f=0 s=0 a=0
  now=$(date +%s)
  [ -s "$FORGE_STATE" ] && read -r f s a < "$FORGE_STATE"
  f=$(( ${f:-0} + 1 )); [ "${s:-0}" -gt 0 ] 2>/dev/null || s=$now
  if [ "$f" -ge "$GATE_ERR_WAKE" ] && [ $(( now - ${a:-0} )) -ge 3600 ]; then
    FORGE_LINE="FORGE-DOWN $(( (now - s) / 60 ))m: $(printf '%s' "$BOARD_ERR" | tr '\n' ' ' | cut -c1-200)"
    a=$now
  fi
  [ "$PEEK" = 1 ] || printf '%s %s %s\n' "$f" "$s" "${a:-0}" > "$FORGE_STATE"
}
forge_up() {
  local f=0 s=0 a=0
  [ -s "$FORGE_STATE" ] || return 0
  read -r f s a < "$FORGE_STATE"
  [ "${a:-0}" -gt 0 ] 2>/dev/null && FORGE_LINE="FORGE-UP after $(( ($(date +%s) - ${s:-0}) / 60 ))m"
  # Emptied, not deleted: an empty file reads as no failures.
  [ "$PEEK" = 1 ] || : > "$FORGE_STATE"
}

NOREASON=""

# The loop's own GitHub login, lower case, spelt as GitHub's REST API spells it
# (`name[bot]` for an app; gh writes that `app/name`). Every agent posts through
# the same `gh`, so the loop's PRs and its log carry it; a PR or a comment from
# any other login is never the loop's, whatever marker it carries.
# LO_GH_LOGIN sets it outright: a GitHub App token cannot ask `gh api user`.
# Otherwise every process asks GitHub once. An answer counts only when gh exits
# 0 with a login-shaped value: on an HTTP error gh prints the error body on
# stdout. Only such a login is kept in LOGIN_CACHE. When GitHub fails, the last
# good cached login stands in, and the next probe asks again.
LOGIN_CACHE=~/.claude/watchloop/gh-login
LOGIN_RE='^[a-z0-9][a-z0-9_-]*(\[bot\])?$'
SELF_LOGIN=""
SELF_LOGIN_FROM=""   # setting | github | cache | empty when unknown
SELF_LOGIN_GH=""     # what `gh api user` says when it differs from LO_GH_LOGIN
login_norm() {
  local l
  l=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case $l in app/*) l="${l#app/}[bot]" ;; esac
  printf '%s' "$l"
}
self_login() {
  case $SELF_LOGIN_FROM in setting|github) return 0 ;; esac
  local l
  if [ -n "${LO_GH_LOGIN:-}" ]; then
    l=$(login_norm "$LO_GH_LOGIN")
    if [[ $l =~ $LOGIN_RE ]]; then SELF_LOGIN=$l; else SELF_LOGIN=""; fi
    SELF_LOGIN_FROM=setting
    # When gh can say who it posts as too and that is someone else, the
    # setting is most likely wrong: the loop would own none of its PRs.
    SELF_LOGIN_GH=""
    if [ -n "$SELF_LOGIN" ] && l=$(gh api user --jq .login 2>/dev/null) && l=$(login_norm "$l") \
       && [[ $l =~ $LOGIN_RE ]] && [ "$l" != "$SELF_LOGIN" ]; then SELF_LOGIN_GH=$l; fi
    return 0
  fi
  if l=$(gh api user --jq .login 2>/dev/null) && l=$(login_norm "$l") && [[ $l =~ $LOGIN_RE ]]; then
    SELF_LOGIN=$l; SELF_LOGIN_FROM=github
    [ "$PEEK" = 1 ] || printf '%s\n' "$l" > "$LOGIN_CACHE"
    return 0
  fi
  l=$(login_norm "$(head -1 "$LOGIN_CACHE" 2>/dev/null)")
  if [[ $l =~ $LOGIN_RE ]]; then SELF_LOGIN=$l; SELF_LOGIN_FROM=cache
  else SELF_LOGIN=""; SELF_LOGIN_FROM=""; fi
}
# jq: a login as `self_login` spells it.
JQ_NORM='def norm: ascii_downcase | if startswith("app/") then .[4:] + "[bot]" else . end;'
# The one place an ack lives: the hidden marker line lo-log.sh writes above an
# entry, at the start of a line. An `ack:<id>` anywhere else is quoted text.
# A log edited in the browser comes back with CRLF line ends: allow the \r.
# Only this instance's own tag answers (PR_MARKER, LO_OWNER taken literally):
# two loops that share a login must not answer each other's comments.
ACK_TAG=$(printf '%s' "$PR_MARKER" | sed 's/[][\.*^$+?(){}|]/\\&/g')
ACK_RE='(?m)^<!-- '"$ACK_TAG"' entry kind=[a-z-]+ at=[^ >]+ sha=[0-9a-f]* ack:([0-9]+)(?: '"$ACK_TAG"' adopt-review)? -->\r?$'

# link_page <reply of gh api -i> <rel>: the page number in the URL of that rel
# in the Link header, or nothing. Each link is `<url>; rel="x"`, split on the
# commas between them; `page=` may stand anywhere in the URL's query, and
# per_page is not it.
link_page() {
  printf '%s\n' "$1" | awk '/^$/ { exit } { print }' | grep -i '^link:' | tr ',' '\n' \
    | grep "rel=\"$2\"" | head -1 | sed -n 's/.*<\([^>]*\)>.*/\1/p' \
    | grep -o '[?&]page=[0-9][0-9]*' | head -1 | grep -o '[0-9][0-9]*$'
}

# probe: measure the world once. Prints the context block and returns 0 when
# there is work; prints nothing and returns 1 when there is not, leaving the
# reason in $NOREASON for the caller to print or swallow.
# slack_newer: once, after the catch-up began. The watch above took everything it
# found for read, also a message from after the end moment. Put those back: the
# thread is watched, and its key and that of a channel count as not read.
slack_newer() {
  local out keys newf
  out=$("$SELF/lo-slack-catchup.sh" newer 2>/dev/null) || out='{"error":"lo-slack-catchup.sh failed"}'
  keys=$(printf '%s' "$out" | jq -r '.error // empty' 2>/dev/null); [ -z "$keys" ] || notes="$notes${notes:+; }$keys"
  keys=$(printf '%s' "$out" | jq -c '.keys // empty' 2>/dev/null); [ -n "$keys" ] || return 0
  if [ "$keys" != '[]' ]; then
    [ -s "$SLACK_THREADS" ] || echo '{"threads":[]}' > "$SLACK_THREADS"
    newf=$(jq --argjson k "$keys" '(.threads // []) as $t | .threads = $t + [ $k[] | select(contains("/")) | split("/")
      | {channel: .[0], ts: .[1]} | select(. as $a | $t | all(.channel != $a.channel or .ts != $a.ts)) | . + {status: "watching"} ]' \
      "$SLACK_THREADS" 2>/dev/null) && [ -n "$newf" ] \
      && printf '%s\n' "$newf" > "$SLACK_THREADS.tmp" && mv "$SLACK_THREADS.tmp" "$SLACK_THREADS" || return 0
    slack_read_keys "$keys"
    # One that could not be read would not show: the next probe tries again.
    printf '%s' "$SLACK_SIGS" | jq -e --argjson k "$keys" --slurpfile t "$SLACK_THREADS" '. as $n
      | $k | all(. as $x | $n[$x] != null or ($t[0].threads | any("\(.channel)/\(.ts)" == $x and .status == "closed")))' >/dev/null || return 0
    slack_seen=$(printf '%s' "$slack_seen" | jq -c --argjson k "$keys" 'with_entries(select(.key as $x | $k | index($x) | not))')
    printf '%s\n' "$slack_seen" > "$SLACK_SEEN"
  fi
  "$SELF/lo-slack-catchup.sh" newer taken >/dev/null 2>&1
}
# slack_check: set slack (the keys that moved since the tick's last ack),
# n_slack, slacksig and prevslack. probe() runs it, and so does the waiter's
# fast path for a Slack message.
slack_check() {
  # Read at any slot count: a ticket order in a thread needs no agent.
  slack='[]'
  if [ "$SLACK_ON" = 1 ]; then
    if [ -x "$AC" ] || command -v "$AC" >/dev/null 2>&1; then
      slack_read
      slack_seen=$(cat "$SLACK_SEEN" 2>/dev/null); [ -n "$slack_seen" ] || slack_seen='{}'
      # A thread key that the auto-watch just added or dropped, and on the first
      # run every thread key nobody acknowledged yet, starts from what it holds
      # now. A new message is already named by its channel key; only a later
      # reply is news.
      if [ "$PEEK" != 1 ]; then
        if [ -f "$SLACK_TKEYS_V1" ] || [ "$SLACK_FRESH" != 1 ]; then base="$SLACK_NEWKEYS"
        else base=$(printf '%s' "$SLACK_SIGS" | jq -c '[keys[] | select(contains("/"))]'); fi
        if [ "$(printf '%s' "$base" | jq 'length' 2>/dev/null)" != 0 ]; then
          slack_seen=$(jq -nc --argjson s "$slack_seen" --argjson n "$SLACK_SIGS" --argjson b "$base" \
            --argjson first "$([ -f "$SLACK_TKEYS_V1" ] && echo false || echo true)" '
            reduce $b[] as $k ($s; if ($n[$k] != null) and ($first == false or .[$k] == null)
                                   then .[$k] = $n[$k] else . end)')
          printf '%s\n' "$slack_seen" > "$SLACK_SEEN"
        fi
        [ "$SLACK_FRESH" = 1 ] && [ -z "$SLACK_ERR" ] && touch "$SLACK_TKEYS_V1"
        [ -z "${LO_SLACK_CATCHUP_SINCE:-}" ] || [ -n "$SLACK_ERR" ] || slack_newer
      fi
      slack=$(jq -nc --argjson n "$SLACK_SIGS" --argjson s "$slack_seen" '
        [ $n | to_entries[] | select($s[.key] != .value)
          | (.key | split("/")) as $p
          | if ($p | length) > 1 then {channel: $p[0], thread: $p[1]} else {channel: $p[0]} end ]' \
        2>/dev/null || echo '[]')
      [ -n "$SLACK_ERR" ] && notes="$notes${notes:+; }$SLACK_ERR"
    else
      notes="$notes${notes:+; }agent-codemode CLI not found; Slack check skipped"
    fi
  fi
  n_slack=$(printf '%s' "$slack" | jq 'length')
  # The wake signature holds the fingerprints, not only the names: a second
  # message in the channel or thread the model was just shown leaves the names
  # the same, and must still wake the loop.
  slacksig=$(jq -nc --argjson n "$SLACK_SIGS" --argjson l "$slack" \
    '[ $l[] | (if .thread then "\(.channel)/\(.thread)" else .channel end) as $k | [$k, $n[$k]] ]' \
    2>/dev/null | hash16)
  prevslack=$(cat "$SLSTATE" 2>/dev/null)
  catchup=""; catchup_due=no
  if [ "$SLACK_ON" = 1 ] && [ -n "${LO_SLACK_CATCHUP_SINCE:-}" ]; then
    catchup=$("$SELF/lo-slack-catchup.sh" line $([ "$PEEK" = 1 ] && echo --peek) 2>/dev/null) \
      || catchup='{"error":"lo-slack-catchup.sh failed"}'
    local shown times rewake; read -r shown times 2>/dev/null < "$SLACK_CATCHUP_SHOWN"
    rewake=$(( SLACK_CATCHUP_REWAKE << (${times:-0} > 1 ? (${times:-0} > 6 ? 5 : times - 1) : 0) ))
    # A list that is still being read, without an error, is not work yet.
    [ -n "$catchup" ] && printf '%s' "$catchup" | jq -e '.listed or .error' >/dev/null \
      && [ $(( $(date +%s) - ${shown:-0} )) -ge "$rewake" ] \
      && catchup_due=yes
  fi
}
# Printed with every SLACK line: it says which messages are old.
# Reading Slack and posting in it are two settings.
post_line() { [ "${LO_SLACK_POST:-0}" = 1 ] || { [ "$n_slack" = 0 ] && [ -z "$catchup" ]; } || echo "SLACK-POST: off. Read, and post nothing: no message, no reaction, no draft"; }
catchup_line() {
  [ -n "$catchup" ] || return 0
  echo "SLACK-CATCHUP: $catchup"
  local shown times
  [ "$PEEK" = 1 ] && return 0
  read -r shown times 2>/dev/null < "$SLACK_CATCHUP_SHOWN"
  # Shown beside other work counts too, but only once per wait.
  [ "$catchup_due" = yes ] || [ -z "${shown:-}" ] || [ "$shown" = 0 ] || return 0
  echo "$(date +%s) $(( ${times:-0} + 1 ))" > "$SLACK_CATCHUP_SHOWN"
}

# --- agents that left nothing behind ---
# An agent that dies, or hangs, cannot report that itself. lo-spawn.sh writes
# what each slot was sent to: spawned/<slot> holds `<target> <kind> <session
# id> <epoch>`. Past the 10-minute floor, a record whose slot is dead is judged
# once and then emptied: a PR it was sent to must have changed since the spawn
# (a push, a log entry and a body edit all move updatedAt), and a ticket must
# have an open PR that names it. One that left nothing is recorded with
# lo-problem.sh as `died`. A slot whose lock lives but whose session has not
# written for HUNG_MIN minutes is recorded as `hung`, once per spawn. A PR
# that closed meanwhile, and a label target, are not judged. Neither is an
# agent whose session went quiet more than HUNG_MIN minutes ago: the gate did
# not see it die (the loop was stopped), and its PR may have merged since.
HUNG_MIN="${LO_HUNG_MIN:-45}"
# The last write of a session, in epoch seconds, or nothing when it has no
# file. A subagent writes its own file under <session id>/subagents/, and the
# session's file waits until it returns. uuidgen prints upper case on macOS;
# the files may be named either way.
session_last() {
  local f t best="" lo d dirs=("$HOME/.claude")
  # An agent in Orca writes under the config folder it runs on, which is not
  # always this one.
  [ -z "${CLAUDE_CONFIG_DIR:-}" ] || dirs+=("$CLAUDE_CONFIG_DIR")
  while IFS= read -r d; do [ -z "$d" ] || dirs+=("$d"); done < <(
    for f in "$HOME"/.claude/launchers/orca/*/env; do [ ! -f "$f" ] || (config=""; . "$f"; printf '%s\n' "$config"); done | sort -u)
  lo=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  for d in "${dirs[@]}"; do
    for f in "$d"/projects/*/{"$1","$lo"}.jsonl "$d"/projects/*/{"$1","$lo"}/subagents/*.jsonl; do
      [ -f "$f" ] || continue
      t=$(mtime "$f")
      { [ -z "$best" ] || [ "$t" -gt "$best" ]; } && best=$t
    done
  done
  printf '%s' "$best"
}
spawn_check() {
  local f slot tgt kind sid at flag lp left last where
  for f in "$HOME/.claude/watchloop/spawned"/*; do
    [ -f "$f" ] && [ -s "$f" ] || continue
    slot=$(basename "$f")
    tgt="" kind="" sid="" at="" flag=""
    read -r tgt kind sid at flag < "$f" || true
    [[ "$slot" =~ ^[0-9]+$ && "$at" =~ ^[0-9]+$ ]] || { : > "$f"; continue; }
    [ $(( now_s - at )) -ge 600 ] || continue
    where=()
    if [[ "$tgt" =~ ^[0-9]+$ ]]; then where=(--pr "$tgt")
    elif [ "${tgt%-*}" = "$PREFIX" ] && [[ "${tgt##*-}" =~ ^[0-9]+$ ]]; then where=(--ticket "$tgt"); fi
    lp=$(cat ~/.claude/agents/agent-$slot.lock 2>/dev/null)
    if [ -n "$lp" ] && kill -0 "$lp" 2>/dev/null; then
      [ "$flag" = hung ] && continue
      last=$(session_last "$sid")
      [ -n "$last" ] && [ $(( now_s - last )) -ge $(( HUNG_MIN * 60 )) ] || continue
      (cd / && "$SELF/lo-problem.sh" hung "agent-$slot ($kind $tgt): its session wrote nothing for ${HUNG_MIN}m while its lock lives" \
        --slot "$slot" ${where[@]+"${where[@]}"}) >/dev/null 2>&1 || true
      echo "$tgt $kind $sid $at hung" > "$f"
      notes="$notes${notes:+; }agent-$slot hung: recorded with lo-problem.sh"
      continue
    fi
    left=unknown
    last=$(session_last "$sid")
    if [ $(( now_s - ${last:-$at} )) -ge $(( HUNG_MIN * 60 )) ]; then :
    elif [ "${where[0]:-}" = --pr ]; then
      left=$(printf '%s' "$prs" | jq -r --argjson n "$tgt" --argjson t "$at" '[ .[] | select(.number == $n) ]
        | if length == 0 then "unknown" elif ((.[0].updatedAt // "") | fromdateiso8601? // 0) > $t then "yes" else "no" end')
    elif [ "${where[0]:-}" = --ticket ]; then
      left=$(printf '%s' "$prs" | jq -r --arg id "$(printf '%s' "$tgt" | tr '[:upper:]' '[:lower:]')" \
        'if any(.[]; ((.headRefName // "") | ascii_downcase | contains($id)) or ((.body // "") | ascii_downcase | contains($id)))
         then "yes" else "no" end')
    fi
    if [ "$left" = no ]; then
      (cd / && "$SELF/lo-problem.sh" died "agent-$slot ($kind $tgt) exited without a PR or a log entry" \
        --slot "$slot" "${where[@]}") >/dev/null 2>&1 || true
      notes="$notes${notes:+; }agent-$slot ($kind $tgt) left nothing: recorded with lo-problem.sh"
    fi
    : > "$f"
  done
}

probe() {
  # Set when the forge could not be read at all. It is not work, and in --wait
  # the caller decides whether an outage has lasted long enough to wake for.
  GATE_ERR=""
  FORGE_LINE=""

  # --- hourly base-branch refresh (refuses, never forces) ---
  stamp=~/.claude/watchloop/last-fetch
  notes=""
  if [ ! -f "$stamp" ] || [ $(( $(date +%s) - $(mtime "$stamp") )) -gt 3600 ]; then
    if [ -z "$(git -C $REPO status --porcelain --untracked-files=no)" ] \
       && [ "$(git -C $REPO branch --show-current)" = "$BASE" ]; then
      before=$(git -C $REPO rev-parse --short HEAD)
      git -C $REPO pull --ff-only --quiet origin $BASE 2>/dev/null
      after=$(git -C $REPO rev-parse --short HEAD)
      [ "$before" != "$after" ] && notes="dev $before -> $after"
      touch "$stamp"
    else
      notes="dev NOT refreshed: repo is dirty or not on $BASE"
    fi
  fi

  # --- Orca agents that ended (LO_BACKEND=orca) ---
  # Reaps what they left running and removes their worktrees; a worktree with
  # changes or commits nobody pushed is kept and named here once. It runs while
  # any is left, whatever the backend is now.
  if [ "$PEEK" != 1 ] && [ -n "$(ls -A ~/.claude/launchers/orca 2>/dev/null)" ]; then
    swept=$("$SELF/lo-orca-spawn.sh" --sweep 2>/dev/null | paste -sd';' - | sed 's/;/; /g')
    [ -z "$swept" ] || notes="$notes${notes:+; }$swept"
  fi

  # --- reap leaked dev servers from dead slots ---
  for n in $(seq 1 "$SLOT_SCAN"); do
    p=$(cat ~/.claude/agents/agent-$n.lock 2>/dev/null)
    if [ -z "$p" ] || ! kill -0 "$p" 2>/dev/null; then
      pids=$(pgrep -f "/.claude/agents/agent-$n/" 2>/dev/null)
      if [ -n "$pids" ]; then
        notes="$notes${notes:+; }reaped agent-$n"
        kill $pids 2>/dev/null
      fi
    fi
  done
  sleep 2

  # --- capacity ---
  cores=$(cpu_cores)
  ramgb=$(( $(ram_bytes) / 1073741824 ))
  load=$(load1)
  freegb=$(free_gb)
  diskgb=$(disk_free_gb)
  # A live agent's branch is not work: it is work in progress. Collect the
  # branches here so the PR lists below can drop them, or the waiter exits the
  # instant an agent drafts its own PR and every re-arm spins on the same PR.
  busy=0
  live_branches=""
  for n in $(seq 1 "$SLOT_SCAN"); do
    p=$(cat ~/.claude/agents/agent-$n.lock 2>/dev/null)
    if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then
      busy=$((busy+1))
      b=$(git -C "$(slot_dir "$n" "$p")" branch --show-current 2>/dev/null)
      [ -n "$b" ] && live_branches="$live_branches$b
"
    fi
  done
  held=$(printf '%s' "$live_branches" | jq -Rsc 'split("\n") | map(select(length>0))')

  # --- PRs already in an agent's hands ---
  # The branch test above cannot see an agent that has not run `gh pr checkout`
  # yet, and "yet" can be half an hour: an agent sent to answer a question reads
  # the code long before it touches the branch. Guessing a grace period was
  # wrong twice, so the marker names the exact fact instead — a dispatch writes
  # the agent's SLOT into a file named after the PR, and the PR is in hand for
  # precisely as long as that slot's lock is alive. An agent that dies frees its
  # PR on the next probe; one that finishes frees it the moment its lock goes.
  # The 10-minute floor covers only the seconds between the spawn and the marker.
  # A marker whose PR is free again is emptied, not deleted: an empty marker
  # holds nothing, and the next dispatch to that PR writes it again.
  dispatch_dir="$HOME/.claude/watchloop/dispatched"
  mkdir -p "$dispatch_dir"
  now_s=$(date +%s)
  inhand=""
  for f in "$dispatch_dir"/*; do
    [ -f "$f" ] && [ -s "$f" ] || continue
    slot=$(cat "$f" 2>/dev/null)
    lp=$(cat ~/.claude/agents/agent-$slot.lock 2>/dev/null)
    if { [ -n "$lp" ] && kill -0 "$lp" 2>/dev/null; } \
       || [ $(( now_s - $(mtime "$f") )) -lt 600 ]; then
      inhand="$inhand$(basename "$f")
"
    else
      : > "$f"
    fi
  done
  inhand=$(printf '%s' "$inhand" | jq -Rsc '[ split("\n")[] | select(length>0) | tonumber ]')

  # c=0 is "no ceiling": total RAM is then the only bound on how many can run.
  max_agents=$(awk -v r=$ramgb -v a=$RAM_PER_AGENT -v c=$MAX_AGENTS_CAP 'BEGIN{m=int(r/a); print (c>0 && m>c?c:m)}')
  # What the ceiling is doing, in words, for the lines that report capacity.
  if [ "$MAX_AGENTS_CAP" -gt 0 ] 2>/dev/null; then capnote=" (LO_MAX_AGENTS=$MAX_AGENTS_CAP)"; else capnote=" (uncapped)"; fi
  slots=$(awk -v m=$max_agents -v b=$busy -v f=$freegb -v a=$RAM_PER_AGENT -v l=$load \
              -v c=$cores -v d=$diskgb -v lf=$LOAD_FACTOR 'BEGIN{
    if (l > c*lf || d < 10) { print 0; exit }
    byram = int(f/a); bycap = m-b; s = (byram<bycap?byram:bycap)
    print (s<0?0:s) }')

  # Every `gh` call below names the repo. Without --repo, gh reads the CALLER's
  # working directory, so a gate run from anywhere but the checkout silently
  # reports on a different repo — and reports it as an empty, healthy board.
  slug=$(git -C "$REPO" remote get-url origin 2>/dev/null \
         | sed -e 's#.*github.com[:/]##' -e 's#\.git$##')

  # --- the world: every open PR (fetch_board) ---
  # NOT filtered by --base: a stacked layer's base is the layer below it, never
  # $BASE, so filtering here made every layer above the first invisible to the
  # gate — it would sit open and unreviewed until a human found it by hand.
  # `.mine` below is what keeps this to the loop's own PRs, and `main` is
  # excluded so a release PR is never mistaken for work.
  STALE_M=""; NOBOARD=""
  self_login
  if [ -z "$SELF_LOGIN" ] && [ "$SELF_LOGIN_FROM" = setting ]; then
    notes="$notes${notes:+; }LO_GH_LOGIN is not a GitHub login: no PR counts as the loop's"
  elif [ -z "$SELF_LOGIN" ]; then
    notes="$notes${notes:+; }gh login unknown (gh api user failed, none cached; LO_GH_LOGIN sets it): no PR counts as the loop's"
  elif [ "$SELF_LOGIN_FROM" = cache ]; then
    notes="$notes${notes:+; }gh api user failed: using the last good login, $SELF_LOGIN"
  elif [ -n "$SELF_LOGIN_GH" ]; then
    notes="$notes${notes:+; }LO_GH_LOGIN is $SELF_LOGIN but gh posts as $SELF_LOGIN_GH: PRs and logs by $SELF_LOGIN_GH are not the loop's"
  fi
  if fetch_board; then
    prs="$BOARD"
    if [ "$PEEK" != 1 ]; then
      jq -nc --argjson at "$(date +%s)" --slurpfile b <(printf '%s' "$prs") \
        '{at: $at, board: $b[0]}' > "$BOARD_CACHE.tmp" && mv "$BOARD_CACHE.tmp" "$BOARD_CACHE"
    fi
    forge_up
  else
    GATE_ERR="PR board read failed — $(printf '%s' "$BOARD_ERR" | tr '\n' ' ' | cut -c1-200)"
    [ "$MODE" != "wait" ] && echo "GATE-ERROR: $GATE_ERR"
    forge_down
    # Degraded, not stopped: the forge being down does not stop Linear, Slack,
    # mail and the schedules. Work from the last good board while it is young
    # enough to trust for dedup and for what the loop already has in hand, and
    # from no board at all after that.
    cache_at=$(jq -r '.at // 0' "$BOARD_CACHE" 2>/dev/null || echo 0)
    cache_age=$(( $(date +%s) - ${cache_at:-0} ))
    if [ "${cache_at:-0}" -gt 0 ] && [ "$cache_age" -lt "$PR_CACHE_MAX" ] \
       && prs=$(jq -c '.board | select(type == "array")' "$BOARD_CACHE" 2>/dev/null) && [ -n "$prs" ]; then
      STALE_M=$(( cache_age / 60 ))
      notes="$notes${notes:+; }forge unreadable: PR lines are from the board of ${STALE_M}m ago"
    else
      prs='[]'; NOBOARD=1
      notes="$notes${notes:+; }forge unreadable: no board younger than $(( PR_CACHE_MAX / 60 ))m, PR lines left out"
    fi
  fi

  # Judged on this probe's board only: a cached one lacks the PR an agent just opened.
  [ "$PEEK" != 1 ] && [ -z "$STALE_M" ] && [ -z "$NOBOARD" ] && spawn_check

  # And say so if it ever binds again, rather than truncating quietly.
  pr_count=$(printf '%s' "$prs" | jq 'length')
  if [ -z "$GATE_ERR" ] && [ "$pr_count" -ge "$PR_LIMIT" ]; then
    echo "GATE-WARN: open PRs hit the query limit ($pr_count >= $PR_LIMIT) — the oldest are invisible. Raise LO_PR_LIMIT."
  fi

  # `ci` is null on a PR whose verdict nothing reads (ciDetail false, see
  # fetch_board): no line and no decision below looks at it.
  verdicts=$(printf '%s' "$prs" | jq -c --arg m "$PR_MARKER" --arg b "$BASE" --arg proof "$CI_PROOF" --arg me "$SELF_LOGIN" "$JQ_NORM"'[ .[] | {
      pr: .number, draft: .isDraft, merge: .mergeable, head: .headRefName,
      base: .baseRefName, author: ((.author.login // "") | ascii_downcase),
      created: (.createdAt // ""),
      # The marker counts only on a PR that the login of this loop opened from
      # a branch of this repo: anybody can paste it into a PR body or a fork.
      mine: (((.body // "") | contains($m)) and $me != ""
             and ((.author.login // "") | norm) == $me
             and (.isCrossRepository != true)),
      invalid: ([.labels[]?.name] | index("invalid") != null),
      waiting: (((.body // "") | test("(?m)^## Blocked on")) or ([.labels[]?.name] | index("needs human") != null)),
      # Only a real verdict counts. Three things look like one and are not:
      #   ""         a run still QUEUED or IN_PROGRESS. GitHub returns an empty
      #              string here, NOT null, so a `!= null` guard lets it through
      #              and every in-flight check reads as a failure.
      #   CANCELLED  a run superseded by a newer push. A force-push cancels the
      #              runs in flight and starts fresh ones, and the rollup returns
      #              BOTH for the same check name. Cancelled is "no verdict yet",
      #              never "failed" — treating it as failure re-drafts a healthy PR.
      #   SKIPPED / NEUTRAL — never ran, or ran and declined to judge.
      # Both of the first two were found on 26 Aug, when a restack force-pushed
      # five promoted PRs and the gate reported them as failing CI.
      #
      # Only the latest run of each check counts, a check being its name, its
      # workflow and its event, as `gh pr checks` counts them: a re-run leaves
      # the older run in the rollup too. Green needs every CI_PROOF check run
      # finished with a result (a cancelled run is none), not one shard of
      # several. Red reads as before (a proof check finished, and any check
      # red), with one addition: a check or commit status that the base branch
      # REQUIRES and that failed is failing at once, proof or not. A failure
      # nobody requires never reads failing without a proof check, so no agent
      # is sent after a red that no change to the code can fix.
      ci: ( if (.ciDetail | not) then null else
            ([ .statusCheckRollup[]? | select(.state == null) ]
             | group_by([(.name // ""), (.workflow // ""), (.event // "")])
             | map(max_by(.databaseId // 0))) as $runs
            | [ .statusCheckRollup[]? | select(.state != null) ] as $statuses
            | [ $runs[] | select((.name // "") | startswith($proof)) ] as $proof_runs
            | [ $runs[] | select(.conclusion != null and .conclusion != ""
                and .conclusion != "SKIPPED" and .conclusion != "NEUTRAL"
                and .conclusion != "CANCELLED") ] as $c
            | [ $c[] | select((.name // "") | startswith($proof)) ] as $proved
            | [ $c[] | select(.conclusion != "SUCCESS") ] as $red
            | if   ([ $red[] | select(.required == true) ] | length) > 0
                  or ([ $statuses[] | select(.required == true
                        and (.state == "FAILURE" or .state == "ERROR")) ] | length) > 0 then "failing"
              elif ($proved | length) == 0 then "not-run"
              elif ($red | length) > 0 then "failing"
              elif ([ $proof_runs[] | select(.conclusion == null or .conclusion == ""
                        or .conclusion == "CANCELLED") ] | length) > 0 then "not-run"
              else "green" end end ),
      # A proof check whose latest run was cancelled, with none still running:
      # nothing re-runs it, so the draft waits at not-run until someone does.
      ci_cancelled: ( if (.ciDetail | not) then false else
            [ .statusCheckRollup[]? | select(.state == null)
              | select((.name // "") | startswith($proof)) ]
            | group_by([(.name // ""), (.workflow // ""), (.event // "")])
            | map(max_by(.databaseId // 0))
            | any(.[]; .conclusion == "CANCELLED")
              and all(.[]; .conclusion != null and .conclusion != "") end ) } ]
      # A release PR from the trunk into main is no work of the loop while the
      # trunk is another branch. Once the trunk IS main, every PR targets it.
      # fetch_board uses the same rule twice, to pick the PRs whose CI it reads.
      | map(select($b == "main" or .base != "main")) | sort_by(.pr)')

  # A stale board never re-drafts: the PR may have been fixed since, and a
  # re-draft takes a promoted PR out of review.
  if [ -n "$STALE_M" ]; then regate='[]'; else
  regate=$(printf '%s' "$verdicts" | jq -c --argjson held "$held" --argjson inhand "$inhand" '[ .[]
            | select(.draft==false and .mine)
            | select(.merge=="CONFLICTING" or .ci=="failing")
            | .pr as $p | select($inhand | index($p) | not)
            | .head as $h | select($held | index($h) | not) ]')
  fi
  # invalid is deliberately NOT filtered by $held: the label is the only durable
  # record that a reclaim is owed, and steps 2a.1-4 need no slot.
  invalid=$(printf '%s' "$verdicts" | jq -c '[ .[] | select(.invalid and .mine) | .pr ]')
  # .mine matters as much as $held here: a human's draft PR is not the loop's to
  # push commits to.
  # A layer whose base is itself an unpromoted draft is not work: 2c promotes a
  # stack bottom-up, so the model declines it every time and the wake is spent.
  # Seen on 1 Sep: #1088 sat behind #1082 and woke the waiter six times in three
  # minutes, each wake a model turn that decided nothing.
  drafts=$(printf '%s' "$verdicts" | jq -c --argjson held "$held" --argjson inhand "$inhand" '. as $all | [ .[]
            | select(.draft and .mine)
            | .pr as $p | select($inhand | index($p) | not)
            | .head as $h | select($held | index($h) | not)
            | select(.base as $b | ($all | map(select(.head == $b and .draft)) | length) == 0) | .pr ]')
  stalled=$(printf '%s' "$verdicts" | jq -r '[ .[] | select(.draft and .mine and .ci_cancelled) | "#\(.pr)" ] | join(", ")')
  [ -n "$stalled" ] && notes="$notes${notes:+; }CI stalled on $stalled: the latest \"$CI_PROOF…\" run was cancelled and nothing re-runs it (re-run it or push)"

  # A layer whose base is another branch is part of a stack. It appears in DRAFTS
  # like any other draft, but the model cannot review a stack in an arbitrary
  # order — layer 2 is unreadable before layer 1 — so name the base here and let
  # it sort them bottom-up.
  # A stack BOTTOM (base == $BASE) belongs here too: nothing refreshes a layer
  # against $BASE on its own, so a bottom that falls behind blocks its whole
  # stack while every per-PR signal still reads green. Including it hands the
  # RESTACK sweep below a dev...bottom compare, which is the only thing that
  # notices.
  stack=$(printf '%s' "$verdicts" | jq -c --arg b "$BASE" '. as $all | [ .[]
            | select(.mine)
            | select(.base != $b or (.head as $h | ($all | map(select(.base == $h)) | length) > 0))
            | {pr, base, draft, head} ]')

  # A layer goes stale the moment its base layer takes a commit — and NOTHING
  # else here notices. `mergeable` compares the layer against its base and stays
  # MERGEABLE, because being behind is not a conflict. So a fix pass on layer 1
  # silently leaves layers 2..6 built on a head that no longer exists, and the
  # forge refuses to merge the stack while every gate here still reads green.
  # Seen on the HYR2-993 stack: one fix commit on layer 1 put four layers behind.
  #
  # `behind_by` from the compare API is the only signal that says so. One call
  # per layer, and only when a stack exists at all — which is almost never, so
  # the common probe pays nothing. Failures leave the layer out rather than
  # inventing a zero: a restack claimed on a failed lookup is worse than silence.
  restack="[]"
  if [ "$(printf '%s' "$stack" | jq 'length')" -gt 0 ]; then
    restack=$(printf '%s' "$stack" | jq -c '.[] | [.pr, .base, .head] | @tsv' -r | while IFS=$'\t' read -r p b h; do
      # A stack BOTTOM is behind the trunk constantly — the trunk moves all day — and that
      # only blocks a merge where the strict up-to-date rule is on. GitHub says so itself:
      # `mergeStateStatus` reads BEHIND exactly then, and CLEAN when being behind costs
      # nothing. Without this the bottom of every stack sits on RESTACK forever and the
      # waiter wakes the loop on it every probe, which is what it did.
      #
      # Asked per bottom rather than in the bulk list above: `mergeStateStatus` computes
      # mergeability, and adding it to a 400-PR query answers
      # "Resource limits for this query exceeded". A stack is rare, so this costs nothing
      # on the common probe.
      if [ "$b" = "$BASE" ]; then
        ms=$(gh pr view "$p" --repo "$slug" --json mergeStateStatus --jq '.mergeStateStatus' 2>/dev/null)
        [ "$ms" = "BEHIND" ] || continue
      fi
      cmp=$(gh api "repos/$slug/compare/$b...$h" --jq '.behind_by' 2>/dev/null)
      # A non-numeric answer is a failed lookup, and [ -gt ] returns false for it
      # rather than treating it as a number. `case` cannot be used here: bash
      # mis-parses a case pattern's `)` inside a command substitution.
      if [ -n "$cmp" ] && [ "$cmp" -gt 0 ] 2>/dev/null; then
        printf '{"pr":%s,"base":"%s","behind":%s}\n' "$p" "$b" "$cmp"
      fi
    done | jq -s -c '.')
  fi

  # --- human feedback: comments on the loop's PRs that nobody answered ---
  # The agents post through the user's own `gh`, so every comment carries the
  # user's login and the author field can never separate a person from a machine.
  # So the loop marks its OWN instead — every comment it writes contains "🌙" —
  # and an unmarked comment on one of its PRs is a person talking to it.
  #
  # "Already answered" is not a local flag either: the reply carries
  # "ack:<comment-id>", so the record lives on GitHub and survives a deleted
  # cache, a /clear, a restart and a compaction. The id in the ack is what makes
  # it safe — without it, an agent posting its own fix-pass comment would mask a
  # question the user asked while that agent was working.
  #
  # The read is per loop PR, never one repo-wide page: 100 comments anywhere
  # (an issue, someone else's PR) pushed a comment on a loop PR out of the
  # newest-100 page for good. The loop's open PRs come from the board, its
  # closed ones (a comment on a merged PR is a ticket order) from one search
  # by its own login, so nobody else's activity can crowd them out. Ordinary
  # review chatter between two people on their own PR is not an instruction to
  # a machine, so other PRs are not read.
  #
  # A PR is read again only when its updatedAt moved (a new comment moves it)
  # or it still holds an unanswered comment; FREAD keeps what each read found.
  # Cost per probe: one GraphQL search per 100 closed loop PRs updated in the
  # window (5 at most), one REST read (100 comments a page, FEEDBACK_PAGES pages
  # at most) per PR holding an unanswered comment, and at most FEEDBACK_READS
  # more for PRs that changed.
  # A quiet probe reads none.
  #
  # FEEDBACK_LOGINS narrows it further: only those logins steer the loop. Set it
  # when the repo has people who comment but must not dispatch work, or a
  # machine account that posts reviews as a user (a linter run with a personal
  # token posts again after every push). Leave it empty and the repo's owner,
  # members and collaborators count.
  #
  # The 🌙 test skips quoted lines (those that start with `>`): the loop posts
  # through its person's login, so when that person quote-replies the log they
  # copy its marker, and are still a person talking.
  since="$FEEDBACK_SINCE"
  win=$(days_ago 14)
  # ISO-8601 sorts lexically, so the later of the two is just the bigger string.
  [ "$win" \> "$since" ] && since="$win"
  # fbprs: the loop's PRs, {pr, updated, state}. The open ones come from the
  # board with the same test as `mine` (the marker, the loop's login, a branch
  # of this repo), whatever their base: a stack's bottom layer can land on
  # `main` while the trunk is another branch, and its comments still count.
  # fwhole: the list is complete, so what is not on it is not the loop's.
  fbprs='[]'; fsearch=none; fwhole=""
  if [ -n "$SELF_LOGIN" ]; then
    fsearch=ok
    fbprs=$(printf '%s' "$prs" | jq -c --arg m "$PR_MARKER" --arg me "$SELF_LOGIN" "$JQ_NORM"'[ .[]
        | select(((.body // "") | contains($m)) and ((.author.login // "") | norm) == $me
                 and .isCrossRepository != true)
        | {pr: (.number | tostring), updated: (.updatedAt // ""), state: "OPEN"} ]')
    q_author=$SELF_LOGIN
    case $q_author in *"[bot]") q_author="app/${q_author%\[bot\]}" ;; esac
    # Newest first, so when more than 5 pages match, the oldest are the ones
    # left out.
    q="repo:$slug is:pr is:closed author:$q_author updated:>=${since%%T*} sort:updated-desc"
    after=null; spage=0
    while :; do
      spage=$((spage + 1))
      if [ "$after" = null ]; then cur=(-F after=null); else cur=(-f after="$after"); fi
      page=$(gh api graphql -f q="$q" "${cur[@]}" -f query="$SEARCH_Q" --jq '.data.search' 2>/dev/null)
      printf '%s' "$page" | jq -e '.nodes | type == "array"' >/dev/null 2>&1 || { fsearch=failed; break; }
      fbprs=$(jq -c -s --arg m "$PR_MARKER" --arg me "$SELF_LOGIN" "$JQ_NORM"'.[0] + [ .[1].nodes[]
          | select(.number != null and ((.body // "") | contains($m)) and .isCrossRepository != true)
          | select(((if .author.__typename == "Bot" then "app/" else "" end) + (.author.login // "")) | norm == $me)
          | {pr: (.number | tostring), updated: (.updatedAt // ""), state: (.state // "CLOSED")} ] | unique_by(.pr)' \
          <(printf '%s' "$fbprs") <(printf '%s' "$page"))
      [ "$(printf '%s' "$page" | jq -r '.pageInfo.hasNextPage')" = true ] || break
      [ "$spage" -lt 5 ] || { fsearch=partial; break; }
      after=$(printf '%s' "$page" | jq -r '.pageInfo.endCursor')
    done
    case $fsearch in
      failed) notes="$notes${notes:+; }feedback: the search for closed loop PRs failed, their comments wait a probe" ;;
      partial) notes="$notes${notes:+; }feedback: more than 500 closed loop PRs changed since ${since%%T*}; the comments of the oldest are not read" ;;
    esac
    # The board must be this probe's: a stale one lacks PRs opened since.
    [ "$fsearch" = ok ] && [ -z "$NOBOARD" ] && [ -z "$STALE_M" ] && fwhole=1
  fi
  # The cache holds what was read under one set of settings: the login (the
  # acks and the 🌙 test), the marker (LO_OWNER: which acks count, ACK_RE),
  # FEEDBACK_LOGINS (whose comments count) and FEEDBACK_SINCE. When any of
  # them changes, it starts empty, so a setting the notes line advises takes
  # effect on the next probe, also on a merged PR whose updatedAt never moves
  # again. v: 2 since the page cap began to keep the newest pages.
  fsig=$(jq -nc --arg me "$SELF_LOGIN" --arg m "$PR_MARKER" --arg allow "$FEEDBACK_LOGINS" --arg since "$FEEDBACK_SINCE" \
      '{v: 2, me: $me, marker: $m, since: $since,
        logins: ($allow | ascii_downcase | split(",") | map(sub("^ +";"") | sub(" +$";"")) | map(select(length > 0)) | unique)}')
  fcache=$(jq -c --argjson sig "$fsig" 'if type == "object" and .sig == $sig and (.prs | type) == "object" then .prs else {} end' \
      "$FREAD" 2>/dev/null)
  [ -n "$fcache" ] || fcache='{}'
  # The PRs to read: every one holding an unanswered comment (its ack may have
  # landed; there are few, and each is answered within a tick), and up to
  # FEEDBACK_READS of those never read or changed since, newest first.
  toread=$(printf '%s' "$fcache" | jq -r --argjson p "$fbprs" --argjson cap "$FEEDBACK_READS" '. as $c
      | [ $p[] | . as $x | ($c[$x.pr] // null) as $e
          | . + {open: ((($e.items // []) | length) > 0), changed: ($e == null or $e.updated != $x.updated)} ]
      | ([ .[] | select(.open) ] + ([ .[] | select(.changed and (.open | not)) ] | sort_by(.updated) | reverse | .[:$cap]))
      | .[] | "\(.pr) \(.updated)"')
  while read -r n up; do
    [ -n "$n" ] || continue
    # At most FEEDBACK_PAGES pages of 100: a flood on one PR (a stranger's
    # spam moves updatedAt too) costs that many calls, not one per 100. The
    # pages run oldest first. Page 1 is always read, and its Link header names
    # the last page. Past the cap the newest pages are read and the middle
    # ones skipped, so the newest comments are never the ones left out; the
    # entry says so, and the notes line names the PR. With a `next` but no
    # readable `last`, the pages are walked by `next` from page 1, as main
    # did, and past the cap it is the newest that wait, with the same note.
    fcapped=false
    resp=$(gh api "repos/$slug/issues/$n/comments?since=$since&per_page=100&page=1" -i 2>/dev/null) || continue
    resp=$(printf '%s' "$resp" | tr -d '\r')
    raw=$(printf '%s\n' "$resp" | awk 'body { print; next } /^$/ { body = 1 }')
    flast=$(link_page "$resp" last)
    if [ -n "$flast" ]; then
      ffirst=2
      if [ "$flast" -gt "$FEEDBACK_PAGES" ]; then
        fcapped=true; ffirst=$(( flast - FEEDBACK_PAGES + 2 ))
      fi
      fpage=$ffirst
      while [ "$fpage" -le "$flast" ]; do
        pg=$(gh api "repos/$slug/issues/$n/comments?since=$since&per_page=100&page=$fpage" 2>/dev/null) || continue 2
        raw="$raw$pg"
        fpage=$((fpage + 1))
      done
    else
      fnext=$(link_page "$resp" next) fpage=1
      while [ -n "$fnext" ]; do
        [ "$fpage" -lt "$FEEDBACK_PAGES" ] || { fcapped=true; break; }
        resp=$(gh api "repos/$slug/issues/$n/comments?since=$since&per_page=100&page=$fnext" -i 2>/dev/null) || continue 2
        resp=$(printf '%s' "$resp" | tr -d '\r')
        raw="$raw$(printf '%s\n' "$resp" | awk 'body { print; next } /^$/ { body = 1 }')"
        fpage=$((fpage + 1))
        fnext=$(link_page "$resp" next)
      done
    fi
    # Only the loop's own comments answer (its login, which may be an app), and
    # only through the marker line of a log entry: anybody can type 🌙 and
    # ack:<id>, and the log quotes what people wrote. The acks are read from
    # every page read, not only page 1: the log is usually the loop's first
    # comment, but it can sit on any page.
    # Feedback is a comment by a person: not a bot, and not the loop itself (its
    # login AND a 🌙; a 🌙 from anybody else is a person talking). With
    # FEEDBACK_LOGINS empty, only the repo owner, its members and collaborators
    # count (GitHub author_association): on a public repo a stranger must not
    # steer the loop. Those left out are counted for the notes line.
    entry=$(printf '%s' "$raw" | jq -sc --arg me "$SELF_LOGIN" --arg re "$ACK_RE" --arg allow "$FEEDBACK_LOGINS" --arg up "$up" --argjson capped "$fcapped" '
        [ (add // [])[] | { id, body: (.body // ""), who: (.user.login // ""), bot: ((.user.type // "") == "Bot"),
                            assoc: (.author_association // "") } ] as $c
        | ($allow | ascii_downcase | split(",") | map(sub("^ +";"") | sub(" +$";"")) | map(select(length > 0))) as $who
        | ([ $c[] | select($me != "" and (.who | ascii_downcase) == $me) | .body | [ scan($re) | .[0] ] ]
           | flatten | map(tonumber) | unique) as $acks
        | [ $c[]
            | select(.bot | not)
            | select(((.who | ascii_downcase) == $me
                and (.body | gsub("(?m)^[ \\t]*>.*$"; "") | test("🌙"))) | not)
            | select(($who | length) == 0 or ((.who | ascii_downcase) as $w | $who | index($w) != null))
            | .id as $i | select($acks | index($i) | not)
            | . + {untrusted: (($who | length) == 0
                and (.assoc as $a | ["OWNER", "MEMBER", "COLLABORATOR"] | any(.[]; . == $a) | not))} ] as $all
        | { updated: $up, acks: $acks, capped: $capped,
            items: [ $all[] | select(.untrusted | not) | {id, who} ],
            untrusted: ([ $all[] | select(.untrusted) ] | length) }') || continue
    fcache=$(printf '%s' "$fcache" | jq -c --arg n "$n" --argjson e "$entry" '.[$n] = $e')
  done <<<"$toread"
  # A PR that left the list (closed long ago, or no longer the loop's) is
  # forgotten, but only when the list is whole: with no board, a stale one or
  # a search that failed or stopped early, an entry is kept.
  [ -n "$fwhole" ] && fcache=$(printf '%s' "$fcache" | jq -c --argjson p "$fbprs" \
      'with_entries(select(.key as $k | $p | any(.[]; .pr == $k)))')
  # With no login known nothing was read; the cache waits for the login.
  [ "$PEEK" = 1 ] || [ -z "$SELF_LOGIN" ] \
    || jq -c -s '{sig: .[0], prs: .[1]}' <(printf '%s' "$fsig") <(printf '%s' "$fcache") > "$FREAD"
  acked=$(printf '%s' "$fcache" | jq -c '[ .[].acks[]? ] | unique')
  # Ordered by PR and id, so the FEEDBACK fingerprint does not move with the
  # order of the cache's keys.
  pending=$(printf '%s' "$fcache" | jq -c '[ to_entries[] | .key as $k | .value.items[]? | . + {pr: $k} ]
      | sort_by((.pr | tonumber), .id)')
  untrusted=$(printf '%s' "$fcache" | jq -c '[ to_entries[] | .key as $k | range(.value.untrusted // 0) | {pr: $k} ]')
  fcapped=$(printf '%s' "$fcache" | jq -r '[ to_entries[] | select(.value.capped == true) | "#\(.key)" ] | join(" ")')
  [ -z "$fcapped" ] || notes="$notes${notes:+; }feedback: more than $((FEEDBACK_PAGES * 100)) comments since ${since%%T*} on $fcapped; the first page and the newest are read, the pages between are not"

  # SUBMITTED REVIEWS are a second human surface the comments endpoint never
  # returns: a review submitted from the Files-changed tab is not an issue
  # comment, so a reviewer can write twenty of them and the loop sees nothing.
  # Seen on a real run (2026-08-31): 29 reviews in one morning, zero surfaced.
  # There is no repo-wide reviews endpoint, so one GraphQL query sweeps the 100
  # most recently updated open+merged PRs and their last 100 reviews each.
  # A review by the loop cannot exist — agents post plain comments by rule — so
  # the 🌙 test is only a guard. It reads the body, and for a review by the
  # loop's login with an empty body, its line comments: a reply to a review
  # thread is such a review. Those few are read one by one below, once they
  # are known to be unanswered, since asking for every review's line comments
  # here costs many times the query.
  # Acks reuse the same ack:<id> comment mechanism
  # (review ids and comment ids are both numeric and never collide in practice).
  # FEEDBACK entries from here carry kind:"review": the tick reads the body via
  # `gh api repos/<slug>/pulls/<pr>/reviews/<id>`, not the comments endpoint,
  # and its line comments via `…/reviews/<id>/comments`. A review counts when
  # it has a body, requests changes, or carries line comments: a line comment
  # on the diff is always part of a review, often one with an empty body.
  # Every reply in a review thread is a review of its own, so a busy PR holds
  # many: read the last 100 of each PR (one page). Rate-limit cost is one
  # point per probe at 10 or at 100 (GitHub counts one request per PR's
  # reviews connection, whatever its size); with fewer, the earliest replies
  # of a long thread fell off the page and were never seen.
  rowner=${slug%%/*}; rname=${slug##*/}
  rpending=$(gh api graphql \
    -f owner="$rowner" -f name="$rname" \
    -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){pullRequests(states:[OPEN,MERGED],first:100,orderBy:{field:UPDATED_AT,direction:DESC}){nodes{number reviews(last:100){nodes{databaseId submittedAt body state comments{totalCount} authorAssociation author{login __typename}}}}}}}' \
    --jq '.data.repository.pullRequests.nodes' 2>/dev/null)
  # A failed sweep (an error, a timeout) must not drop review feedback without
  # a word: the notes say so, and the reviews are read on the next probe.
  if ! printf '%s' "$rpending" | jq -e 'type == "array"' >/dev/null 2>&1; then
    rpending='[]'
    notes="$notes${notes:+; }feedback: the review sweep failed; reviews wait for the next probe"
  fi
  rpending=$(printf '%s' "$rpending" | jq -c --argjson acked "$acked" \
      --arg allow "$FEEDBACK_LOGINS" --arg since "$since" --arg me "$SELF_LOGIN" '
      ($allow | ascii_downcase | split(",") | map(sub("^ +";"") | sub(" +$";""))
        | map(select(length > 0))) as $who
      | [ .[] | .number as $n | .reviews.nodes[]?
      | select((.body // "") != "" or .state == "CHANGES_REQUESTED" or (.comments.totalCount // 0) > 0)
      | select(.author != null and .author.__typename != "Bot")
      | select(.submittedAt >= $since)
      | select(((.author.login | ascii_downcase) == $me
          and ((.body // "") | gsub("(?m)^[ \\t]*>.*$"; "") | test("🌙"))) | not)
      | select(($who | length) == 0 or ((.author.login | ascii_downcase) as $w | $who | index($w) != null))
      | .databaseId as $i | select($acked | index($i) | not)
      | { id: $i, who: .author.login, pr: ($n|tostring), kind: "review",
          lines: ((.author.login | ascii_downcase) == $me and (.body // "") == ""
                  and (.comments.totalCount // 0) > 0),
          untrusted: (($who | length) == 0
            and ((.authorAssociation // "") as $a | ["OWNER", "MEMBER", "COLLABORATOR"] | any(.[]; . == $a) | not)) } ]' 2>/dev/null)
  [ -z "$rpending" ] && rpending='[]'
  # Only reviews on the loop's PRs go on: the sweep covers everybody's PRs,
  # and every review left here costs a REST ack check on each probe until it
  # leaves the window. Nobody acks a thread reply on a person's own PR, so
  # without this an active team made that many calls every probe. With the
  # list incomplete, every review goes on and `gh pr view` decides below.
  if [ -n "$fwhole" ]; then
    rpending=$(jq -c -s '(.[1] | map(.pr)) as $p | [ .[0][] | select(.pr as $x | $p | any(.[]; . == $x)) ]' \
      <(printf '%s' "$rpending") <(printf '%s' "$fbprs"))
  fi
  untrusted=$(jq -c -s '.[0] + [ .[1][] | select(.untrusted) | {pr} ]' <(printf '%s' "$untrusted") <(printf '%s' "$rpending"))
  rpending=$(printf '%s' "$rpending" | jq -c '[ .[] | select(.untrusted | not) | del(.untrusted) ]')
  # A teammate whose membership the token cannot see reads as CONTRIBUTOR or
  # NONE, and their words would vanish without a trace. Count what was left
  # out on the loop's open PRs (the board knows them, so this costs no call).
  n_untrusted=$(jq -s '.[1] as $v
      | [ .[0][] | .pr as $x | select($v | any(.[]; .state == "OPEN" and .pr == $x)) ] | length' \
      <(printf '%s' "$untrusted") <(printf '%s' "$fbprs") 2>/dev/null)
  [ "${n_untrusted:-0}" -gt 0 ] && notes="$notes${notes:+; }ignored $n_untrusted comment(s) on the loop's PRs from logins that are not the repo's owner, members or collaborators; set LO_FEEDBACK_LOGINS to count them"
  # Through files, not --argjson: pending carries comment bodies, and 100 of
  # them pass the kernel's 128 KB limit on one argument ("Argument list too long").
  pending=$(jq -c -s '.[0] + .[1]' <(printf '%s' "$pending") <(printf '%s' "$rpending"))

  # `acked` holds the acks of the loop PRs read above. A review on a PR that
  # is not among them (an old one) is verified against ITS OWN PR's comments,
  # where the ack lives — seen flapping on a real run (2026-08-31) when acks
  # came from one repo-wide page. Comments were read per PR just now.
  if [ "$(printf '%s' "$pending" | jq 'length')" -gt 0 ]; then
    # id:pr pairs carry no spaces, so the for-loop word-split is safe — the
    # first version iterated whole JSON rows, and comment bodies shattered.
    ackdrop=""
    for pair in $(printf '%s' "$pending" | jq -r '.[] | select(.kind == "review") | "\(.id):\(.pr)"'); do
      vid=${pair%%:*}; vpr=${pair##*:}
      # The same rule as `acked`, and the id must match whole: ack:100 does
      # not answer comment 10.
      if gh api "repos/$slug/issues/$vpr/comments?per_page=100" 2>/dev/null \
           | jq -e --arg me "$SELF_LOGIN" --arg id "$vid" --arg re "$ACK_RE" 'any(.[];
               $me != "" and ((.user.login // "") | ascii_downcase) == $me
               and ([ (.body // "") | scan($re) | .[0] ] | any(.[]; . == $id)))' >/dev/null 2>&1; then
        ackdrop="$ackdrop $vid"
      fi
    done
    if [ -n "$ackdrop" ]; then
      pending=$(printf '%s' "$pending" | jq -c --arg drop "$ackdrop" \
        '($drop | split(" ") | map(select(length>0))) as $d
         | [ .[] | select((.id|tostring) as $i | ($d | index($i)) | not) ]')
    fi
  fi

  # A review by the loop's login with an empty body is a reply in a review
  # thread. When every line comment carries the 🌙 outside a quote, it is the
  # loop's own: it stays on FEEDBACK marked `own`, and the tick acks it with a
  # `note` entry. Only unanswered ones get here, so each costs one REST call
  # on one tick, not one per probe for the whole feedback window.
  own=""
  for pair in $(printf '%s' "$pending" | jq -r '.[] | select(.lines == true) | "\(.id):\(.pr)"'); do
    rid=${pair%%:*}; rpr=${pair##*:}
    if gh api "repos/$slug/pulls/$rpr/reviews/$rid/comments?per_page=100" 2>/dev/null \
         | jq -e 'length > 0 and all(.[]; (.body // "") | gsub("(?m)^[ \\t]*>.*$"; "") | test("🌙"))' >/dev/null 2>&1; then
      own="$own $rid"
    fi
  done
  pending=$(printf '%s' "$pending" | jq -c --arg own "$own" \
    '($own | split(" ") | map(select(length > 0))) as $o
     | [ .[] | (if (.id | tostring) as $i | $o | index($i) then . + {own: true} else . end) | del(.lines) ]')

  feedback='[]'
  if [ "$(printf '%s' "$pending" | jq 'length')" -gt 0 ]; then
    # Only now is it worth asking which PRs are the loop's. Ask per PR, not via
    # a newest-100 page: a review on an old PR joined against that page matched
    # nothing and was dropped without a trace — Studioraodev's blocker review on
    # #964 sat unanswered for hours that way (31 Aug). Pending is tiny, so one
    # `gh pr view` per unique PR is cheap, reaches merged PRs, and the 🌙 body
    # test still keeps a human's own PR out.
    # The loop's PRs listed above need no call: their state is known. Only a
    # PR off that list is asked about, and only while the list is incomplete.
    minepr=$(printf '%s' "$fbprs" | jq -c '[ .[] | {pr, state} ]')
    for vpr in $(jq -r -s '(.[1] | map(.pr)) as $p | [ .[0][].pr | select(. as $x | $p | any(.[]; . == $x) | not) ]
                 | unique | .[]' <(printf '%s' "$pending") <(printf '%s' "$fbprs")); do
      [ -z "$fwhole" ] || continue
      row=$(gh pr view "$vpr" --repo "$slug" --json number,body,state,author,isCrossRepository 2>/dev/null \
        | jq -c --arg m "$PR_MARKER" --arg me "$SELF_LOGIN" "$JQ_NORM"'select((.body // "") | contains($m))
            | select($me != "" and ((.author.login // "") | norm) == $me and .isCrossRepository != true)
            | { pr: (.number|tostring), state }')
      [ -n "$row" ] && minepr=$(printf '%s' "$minepr" | jq -c --argjson r "$row" '. + [$r]')
    done
    feedback=$(printf '%s' "$pending" | jq -c --argjson mine "$minepr" '[ .[]
      | .pr as $p | ($mine[] | select(.pr == $p)) as $m
      | { pr: ($p|tonumber), id, who, kind: (.kind // "comment"), state: $m.state }
        + (if .own then {own: true} else {} end) ]')
  fi
  n_feedback=$(printf '%s' "$feedback" | jq 'length')

  n_regate=$(printf '%s' "$regate"  | jq 'length')
  # GitHub computes `mergeable` lazily: after the base moves, a PR reads UNKNOWN
  # until something asks. The board query is that ask, so an UNKNOWN turns into a
  # verdict on a later probe; the count says how many are still out.
  conflicts=$(printf '%s' "$prs" | jq -c '[ .[] | select(.mergeable == "CONFLICTING") | .number ] | sort')
  n_conflicts=$(printf '%s' "$conflicts" | jq 'length')
  n_unknown=$(printf '%s' "$prs" | jq '[ .[] | select(.mergeable == "UNKNOWN") ] | length')
  n_invalid=$(printf '%s' "$invalid" | jq 'length')
  n_drafts=$(printf '%s' "$drafts"  | jq 'length')
  n_stack=$(printf '%s' "$stack"   | jq 'length')
  n_restack=$(printf '%s' "$restack" | jq 'length')

  # --- adopted PRs (LO_ADOPT_AUTHORS) ---
  # Candidates come from the one board read above; only they cost a second call,
  # for their reviews and comments. "Reviewed" means a formal review, or a
  # comment, from a person who is not the author, not a bot and not this loop.
  # The loop's own review carries `adopt-review` in its marker line, so it
  # counts once and the PR is never reviewed twice.
  adopt='[]'
  # Without the loop's login nothing tells its own review from a person's, so
  # adopted PRs wait, as the loop's own PRs do.
  if [ -n "$ADOPT_AUTHORS" ] && [ -z "$SELF_LOGIN" ]; then
    notes="$notes${notes:+; }adopted PRs skipped: the loop's login is unknown"
  elif [ -n "$ADOPT_AUTHORS" ]; then
    cands=$(printf '%s' "$verdicts" | jq -c --arg who "$ADOPT_AUTHORS" --arg since "$ADOPT_SINCE" \
        --argjson held "$held" --argjson inhand "$inhand" '
        ($who | ascii_downcase | split(",") | map(gsub("^ +| +$";"")) | map(select(length>0))) as $w
        | [ .[] | select(.mine | not) | select(.author as $a | $w | index($a) != null)
            | select($since == "" or .created >= $since)
            | .pr as $p | select($inhand | index($p) | not)
            | .head as $h | select($held | index($h) | not) ]')
    for row in $(printf '%s' "$cands" | jq -c '.[]'); do
      n=$(printf '%s' "$row" | jq -r .pr)
      au=$(printf '%s' "$row" | jq -r .author)
      detail=$(gh pr view "$n" --repo "$slug" --json reviews,comments 2>/dev/null) || continue
      # A person reviewed it when somebody the repo trusts did: its owner, a
      # member or a collaborator (authorAssociation), or a login in
      # FEEDBACK_LOGINS. A stranger who writes "lgtm" does not stop the review.
      reviewed=$(printf '%s' "$detail" | jq -r --arg au "$au" --arg m "$PR_MARKER" --arg me "$SELF_LOGIN" \
          --arg allow "$FEEDBACK_LOGINS" "$JQ_NORM"'
        ($allow | ascii_downcase | split(",") | map(gsub("^ +| +$";"")) | map(select(length>0))) as $w
        | def trusted: ((.authorAssociation // "") as $a | ["OWNER", "MEMBER", "COLLABORATOR"] | any(.[]; . == $a))
                       or (((.author.login // "") | norm) as $l | $w | any(.[]; . == $l));
        ([ .reviews[]? | select((.author.login // "" | ascii_downcase) != $au)
             | select((.author.login // "") | test("\\[bot\\]$") | not) | select(trusted) ]
         + [ .comments[]? | select((.author.login // "" | ascii_downcase) != $au)
             | select((.author.login // "") | test("\\[bot\\]$|^(github-actions|linear|blacksmith-sh|traces-github-app)"; "i") | not)
             | select((((.author.login // "") | norm) as $l | $l == $me or $l + "[bot]" == $me)
                 and ((.body // "") | contains($m)) | not)
             | select(trusted) ]) | length > 0')
      # The loop reviewed it when its own login wrote an adopt-review entry: the
      # marker line, at the start of a line, in a comment by that login. Read
      # from the REST comments, whose login says `name[bot]` for an app (gh's
      # drops the suffix, so a person named `name` would pass for it).
      rest=$(gh api "repos/$slug/issues/$n/comments?per_page=100" --paginate 2>/dev/null) || continue
      loopreviewed=$(printf '%s' "$rest" | jq -sr --arg m "$PR_MARKER" --arg me "$SELF_LOGIN" '
        [ (add // [])[] | select($me != "" and ((.user.login // "") | ascii_downcase) == $me)
          | (.body // "") | split("\n")[] | select(startswith("<!-- " + $m + " entry kind=adopt-review ")) ]
        | length > 0')
      needs=$(printf '%s' "$row" | jq -c --arg r "$reviewed" --arg l "$loopreviewed" '
        [ (if .merge == "CONFLICTING" then "mergeable" else empty end),
          (if .ci == "failing" then "ci" else empty end),
          (if $r == "false" and $l == "false" then "review" else empty end) ]')
      [ "$needs" = "[]" ] && continue
      adopt=$(printf '%s' "$adopt" | jq -c --argjson r "$row" --argjson nd "$needs" \
        '. + [ { pr: $r.pr, head: $r.head, author: $r.author, merge: $r.merge, ci: $r.ci, needs: $nd } ]')
    done
  fi
  n_adopt=$(printf '%s' "$adopt" | jq 'length')

  slack_check

  # --- Inbox watch: which of emails, meetings, calls moved since the last ack ---
  inbox='[]'
  if [ -n "$INBOX_EMAIL" ]; then
    if [ -x "$AC" ] || command -v "$AC" >/dev/null 2>&1; then
      inbox_read
      inbox_seen=$(cat "$INBOX_SEEN" 2>/dev/null); [ -n "$inbox_seen" ] || inbox_seen='{}'
      inbox=$(jq -nc --argjson n "$INBOX_SIGS" --argjson s "$inbox_seen" \
        '[ $n | to_entries[] | select($s[.key] != .value) | .key ]' 2>/dev/null || echo '[]')
      [ -n "$INBOX_ERR" ] && notes="$notes${notes:+; }$INBOX_ERR"
    fi
  fi
  n_inbox=$(printf '%s' "$inbox" | jq 'length')
  # Fingerprints too, as for Slack: a second new email is still news.
  inboxsig=$(jq -nc --argjson n "$INBOX_SIGS" --argjson l "$inbox" '[ $l[] | [., $n[.]] ]' \
    2>/dev/null | hash16)
  previnbox=$(cat "$ISTATE" 2>/dev/null)

  # --- Schedules: jobs whose run time has come (lo-schedule.sh) ---
  # Read at any slot count, so a NO line can say a job waits for a slot. A peek
  # does not fetch: it reads origin/<BASE> as the last fetch left it.
  sched='[]'
  sjson=$("$SELF/lo-schedule.sh" due $([ "$PEEK" = 1 ] && echo --no-fetch) 2>&1)
  if printf '%s' "$sjson" | jq -e '.due | type == "array"' >/dev/null 2>&1; then
    sched=$(printf '%s' "$sjson" | jq -c '.due')
    serr=$(printf '%s' "$sjson" | jq -r '.errors | join("; ")')
    [ -n "$serr" ] && notes="$notes${notes:+; }schedules: $serr"
  else
    notes="$notes${notes:+; }schedules unreadable: $(printf '%s' "$sjson" | tail -1 | cut -c1-120)"
  fi
  n_sched=$(printf '%s' "$sched" | jq 'length')
  schedsig=$(printf '%s' "$sched" | hash16)
  prevsched=$(cat "$SCSTATE" 2>/dev/null)

  # --- Linear ready column, but only when a slot could take it ---
  # Cheap pre-filter (assignee tier + not archived); the model still applies the
  # judgment drop-rules and dedups against open PRs. New candidate -> hash change.
  todo_ids=""
  todo_source=""
  if [ "$slots" -gt 0 ]; then
    if [ -x "$AC" ] || command -v "$AC" >/dev/null 2>&1; then
      LINEAR_ERR=""
      todo_ids=$(linear_ids Todo)
      [ -n "$todo_ids" ] && todo_source=Todo
      # Backlog is opt-in AND strictly second. A Todo ticket outranks a Backlog
      # one at any priority, because somebody deliberately moved it to Todo — so
      # the fall happens only when Todo yields nothing eligible at all. Reading
      # it here rather than leaving it to the model is what lets the gate WAKE
      # on backlog-only work: the wake conditions below all need a non-empty
      # candidate list, so a backlog pass the gate never saw could not run on an
      # otherwise idle night.
      if [ -z "$todo_ids" ] && [ "$ALLOW_BACKLOG" = 1 ] && [ -z "$LINEAR_ERR" ]; then
        todo_ids=$(linear_ids Backlog)
        [ -n "$todo_ids" ] && todo_source=Backlog
      fi
      [ -n "$LINEAR_ERR" ] && notes="$notes${notes:+; }$LINEAR_ERR"
    else
      notes="$notes${notes:+; }agent-codemode CLI not found; Linear check skipped"
    fi
    # Subtract the ids the model has already judged un-runnable. They live in
    # QUEUE's `skipped` list, written by the last rebuild. Without this a ticket
    # the loop will never take stays in todo_ids forever, and the rule below
    # ("ids present AND the world hash moved") then fires on every commit, CI
    # transition and PR comment that the running agents produce — a wake every
    # couple of minutes with nothing to do. Seen on a real run with HYR2-972.
    if [ -n "$todo_ids" ] && [ -f "$QUEUE" ]; then
      skipped=$(jq -r '[.skipped[]?.id] | join(",")' "$QUEUE" 2>/dev/null)
      if [ -n "$skipped" ]; then
        todo_ids=$(printf '%s' "$todo_ids" | tr ',' '\n' \
          | grep -vxF -f <(printf '%s' "$skipped" | tr ',' '\n') \
          | paste -sd, - )
      fi
    fi
  fi

  # The tick dedups the candidates against the open PRs with its own forge
  # calls, and those fail with the forge. So on a stale board the gate does it:
  # a ticket whose id is in the head branch of a PR on that board is left out.
  if [ -n "$GATE_ERR" ] && [ -z "$NOBOARD" ] && [ -n "$todo_ids" ]; then
    todo_ids=$(printf '%s' "$prs" | jq -r --arg ids "$todo_ids" '
      [ .[].headRefName | ascii_downcase ] as $h
      | $ids | split(",") | map(select(ascii_downcase as $t
          | $h | any(test("(^|/)" + $t + "(-|$)")) | not)) | join(",")')
  fi

  # queue staleness only matters when there is somewhere to put an agent
  queue_stale=no
  if [ "$slots" -gt 0 ]; then
    if [ ! -f "$QUEUE" ]; then queue_stale=yes
    else
      built=$(jq -r '.builtAt // ""' "$QUEUE" 2>/dev/null)
      age=$(( $(date +%s) - $(built="${built%Z}"; iso_epoch "${built%.*}Z" 2>/dev/null || echo 0) ))
      [ "$age" -gt 1800 ] && queue_stale=yes
    fi
  fi

  # --- did anything change since last tick? (PR verdicts + eligible ticket ids) ---
  hash=$(printf '%s|%s|%s' "$verdicts" "$todo_ids" "$feedback" | hash16)
  prev=$(cat "$STATE" 2>/dev/null)

  # A fingerprint of the DRAFTS only, so a draft wakes the loop when something
  # about that draft moved and not when the world moved around it. It carries
  # the verdict fields a draft is judged on, not just the numbers: a draft whose
  # CI turned green or whose `mergeable` flipped must still wake, or a PR that
  # became promotable would sit unnoticed until the next unrelated change.
  # A held draft (a `## Blocked on` notice or the `needs human` label) waits for a
  # person, so its verdict moving is not news: a `dev` merge flips every
  # `mergeable` and would wake the loop for drafts it must leave alone. It still
  # shows on the DRAFTS line, so a wake for anything else still reviews it.
  draftsig=$(printf '%s' "$verdicts" | jq -Sc --argjson d "$drafts" \
      '[ .[] | select(.pr as $p | $d | index($p)) | select(.waiting | not) | {pr,draft,merge,ci,base} ]' \
      2>/dev/null)
  prevdrafts=$(cat "$DSTATE" 2>/dev/null)
  # A draft is news when it is new on the list or its verdict moved. A list that
  # only got shorter is not: the tick just dispatched one, and waking for that
  # costs a tick with nothing to do after every single dispatch.
  drafts_news=$(jq -nc --argjson n "${draftsig:-[]}" --arg p "$prevdrafts" \
    '($p | try fromjson catch []) as $prev | [ $n[] | select(. as $e | $prev | index($e) | not) ] | length' \
    2>/dev/null || echo 1)

  # The same fingerprint for the de-gate list, over the fields a REGATE entry is
  # judged on. A PR that goes red or starts conflicting still wakes the model at
  # once, because its verdict changed; only an entry already seen and unchanged
  # stops re-waking.
  regatesig=$(printf '%s' "$regate" | jq -Sc '[ .[] | {pr,draft,merge,ci,invalid} ]' \
      2>/dev/null | hash16)
  prevregate=$(cat "$RSTATE" 2>/dev/null)
  conflictsig=$(printf '%s' "$conflicts" | hash16)
  prevconflicts=$(cat "$CSTATE" 2>/dev/null)
  adoptsig=$(printf '%s' "$adopt" | jq -Sc '[ .[] | {pr,merge,ci,needs} ]' 2>/dev/null | hash16)
  prevadopt=$(cat "$ASTATE" 2>/dev/null)
  # A board the probe could not read moves none of the three fingerprints, or
  # the first good board after the outage re-wakes on entries already seen.
  if [ -n "$GATE_ERR" ]; then
    regatesig="$prevregate"
    conflictsig="$prevconflicts"
    [ -n "$NOBOARD" ] && { draftsig="$prevdrafts"; adoptsig="$prevadopt"; }
  fi

  # --- decide ---
  work=no
  # An outage that outlasted GATE_ERR_WAKE probes, and its end, are news.
  [ -n "$FORGE_LINE" ] && work=yes
  # Still acted on at slots 0 — a de-gate needs no agent — but only once per
  # change. See RSTATE above for why the unconditional form spun.
  [ "$n_regate"  -gt 0 ] && [ "$regatesig" != "$prevregate" ] && work=yes
  # A new conflict is work at any slot count: its fix is queued even when the
  # machine is full. A set that only shrank is not news. While GitHub still
  # reports UNKNOWN, the set is partial: it shrinks and grows back as the
  # verdicts arrive, so only a settled set (no UNKNOWN) is compared and saved.
  [ "$n_unknown" -eq 0 ] && [ "$n_conflicts" -gt 0 ] && [ "$conflictsig" != "$prevconflicts" ] \
    && [ -n "$(jq -n --argjson n "$conflicts" --argjson p "$(cat "$CSTATE.list" 2>/dev/null || echo '[]')" '$n - $p | .[]?')" ] && work=yes
  [ "$n_invalid" -gt 0 ] && work=yes
  # Feedback needs no slot to act on: a reply, a re-draft and a follow-up ticket
  # are all free. Only the rework behind it needs an agent.
  # Once per change, like REGATE. A comment the tick cannot answer (a hook
  # denies the post, a ticket write fails) stays on the FEEDBACK line, and the
  # unconditional form then wakes the waiter on every probe, one tick a minute.
  fbsig=$(printf '%s' "$feedback" | hash16)
  prevfb=$(cat "$FSTATE" 2>/dev/null)
  [ "$n_feedback" -gt 0 ] && [ "$fbsig" != "$prevfb" ] && work=yes
  # Slack wakes once per change. The tick clears it with --slack-ack.
  [ "$n_slack" -gt 0 ] && [ "$slacksig" != "$prevslack" ] && work=yes
  [ "$catchup_due" = yes ] && work=yes
  [ "$n_inbox" -gt 0 ] && [ "$inboxsig" != "$previnbox" ] && work=yes
  # A due job is agent work: it waits for a slot, and wakes once per change.
  [ "$slots" -gt 0 ] && [ "$n_sched" -gt 0 ] && [ "$schedsig" != "$prevsched" ] && work=yes
  # A draft already surfaced on a prior probe is not work again on its own — only
  # a draft whose verdict actually changed since the state file was last saved.
  # Without the hash check, a draft the model has already looked at and can do
  # nothing more with (still `CONFLICTING` against a base that has not moved,
  # blocked on another PR to merge first) reports "work=yes" on every probe
  # forever: `--wait` never sleeps its `WAIT_INTERVAL`, and instead re-runs the
  # full forge-reading probe back to back. Seen for real on HYR2-1339's stack:
  # a held draft woke the waiter roughly every 28s (the probe's own runtime)
  # for as long as it sat there.
  [ "$slots" -gt 0 ] && [ "$n_drafts" -gt 0 ] && [ "${drafts_news:-1}" -gt 0 ] && work=yes
  # An adopted PR is agent work, so it waits for a slot like a draft does.
  [ "$slots" -gt 0 ] && [ "$n_adopt" -gt 0 ] && [ "$adoptsig" != "$prevadopt" ] && work=yes
  # A stale queue is only work when Linear has something to rebuild it FROM.
  # Without this the loop wakes every 30 minutes on an empty ready column, to
  # rebuild an empty file into an identical empty file.
  [ "$slots" -gt 0 ] && [ "$queue_stale" = yes ] && [ -n "$todo_ids" ] && work=yes
  [ "$slots" -gt 0 ] && [ -n "$todo_ids" ] && [ "$hash" != "$prev" ] && work=yes
  # A note is NOT work. A reap frees RAM, which the slot count already shows; an
  # hourly `dev` refresh matters only through what it breaks, which REGATE finds
  # on its own; and a refused refresh would otherwise wake the model every hour
  # for the rest of the night. The note still reaches the user either way — the
  # block prints it below, and the NO line carries it.

  if [ "$work" = no ]; then
    # Say WHY there is nothing to wake for. A bare "NO" hides the difference
    # between "the board is empty" and "the board has work the machine cannot
    # start", and those two want opposite responses from the user.
    # No extra calls: every number below is already measured above.
    if [ "$slots" -eq 0 ]; then
      bycap=$(( max_agents - busy ))
      if awk -v l=$load -v c=$cores -v lf=$LOAD_FACTOR 'BEGIN{exit !(l > c*lf)}'; then
        why="load $load over $(awk -v c=$cores -v lf=$LOAD_FACTOR 'BEGIN{printf "%.1f", c*lf}')"
      elif [ "$diskgb" -lt 10 ]; then
        why="disk ${diskgb}gb free, under 10"
      elif [ "$bycap" -le 0 ]; then
        why="all $max_agents agent slots busy$capnote"
      else
        why="ram ${freegb}gb free, ${RAM_PER_AGENT}gb per agent, busy=$busy"
      fi
      why="no slot: $why"
      [ "$n_drafts" -gt 0 ] && why="$why; $n_drafts draft(s) waiting"
      [ "$n_adopt" -gt 0 ] && why="$why; $n_adopt adopted PR(s) waiting"
      [ "$n_sched" -gt 0 ] && why="$why; $n_sched schedule(s) due"
      # Linear is queried only when a slot exists, so at slots=0 a new ticket is
      # invisible to this gate by design. Say so, or the NO reads as "no work".
      why="$why; linear not read"
    else
      why="slots=$slots, nothing to take"
      [ "$n_drafts" -eq 0 ] && why="$why; no drafts"
      if [ -z "$todo_ids" ]; then
        why="$why; linear Todo empty for ${TIER1:-<no tier set>}"
        [ "$ALLOW_UNASSIGNED" = 1 ] || why="$why, unassigned off"
        [ "$ALLOW_BACKLOG" = 1 ] || why="$why, backlog off"
      elif [ "$hash" = "$prev" ]; then why="$why; same todo ids as last tick"; fi
    fi
    NOREASON="$why"
    [ -n "$notes" ] && NOREASON="$NOREASON; notes: $notes"
    [ "$hash" != "$prev" ] && NOREASON="$NOREASON; board changed, nothing actionable"

    # A changed hash with no work is not work. The fixed-interval mode still
    # shows the block below — the model is awake anyway and the numbers are
    # free. The waiter must not exit on it: CI flipping on a draft it has no
    # slot for would wake the model every few minutes, which is the whole cost
    # --wait exists to remove.
    #
    # Only a probe the MODEL saw may move the state forward. In --wait the
    # quiet probes leave it alone, so a world that changed while the machine
    # was full is still "changed" on the probe that finally wakes.
    [ "$MODE" != once ] && return 1
    if [ "$hash" = "$prev" ]; then
      save_state "$hash"
      save_drafts_state "$draftsig"
      save_regate_state "$regatesig"
      [ "$PEEK" = 1 ] || [ "$n_unknown" -gt 0 ] || { printf '%s' "$conflictsig" > "$CSTATE"; printf '%s' "$conflicts" > "$CSTATE.list"; }
      save_adopt_state "$adoptsig"
      [ "$PEEK" = 1 ] || printf '%s' "$slacksig" > "$SLSTATE"
      [ "$PEEK" = 1 ] || printf '%s' "$fbsig" > "$FSTATE"
      [ "$PEEK" = 1 ] || printf '%s' "$inboxsig" > "$ISTATE"
      [ "$PEEK" = 1 ] || printf '%s' "$schedsig" > "$SCSTATE"
      return 1
    fi
  fi

  save_state "$hash"
  save_drafts_state "$draftsig"
  save_regate_state "$regatesig"
  [ "$PEEK" = 1 ] || [ "$n_unknown" -gt 0 ] || { printf '%s' "$conflictsig" > "$CSTATE"; printf '%s' "$conflicts" > "$CSTATE.list"; }
  save_adopt_state "$adoptsig"
  [ "$PEEK" = 1 ] || printf '%s' "$slacksig" > "$SLSTATE"
  [ "$PEEK" = 1 ] || printf '%s' "$fbsig" > "$FSTATE"
  [ "$PEEK" = 1 ] || printf '%s' "$inboxsig" > "$ISTATE"
  [ "$PEEK" = 1 ] || printf '%s' "$schedsig" > "$SCSTATE"

  # --- otherwise: everything the model needs, nothing it does not ---
  echo "load1=$load freegb=$freegb diskgb=$diskgb busy=$busy slots=$slots max=$max_agents$capnote"
  [ -n "$notes" ]           && echo "notes: $notes"
  [ "$hash" != "$prev" ]    && echo "world-changed: yes"
  [ "$MODE" = wait ] && [ -n "$GATE_ERR" ] && echo "GATE-ERROR: $GATE_ERR"
  [ -n "$FORGE_LINE" ]      && echo "$FORGE_LINE"
  # Every line read off a cached board says how old that board is.
  sm="${STALE_M:+ (stale ${STALE_M}m)}"
  [ "$n_regate"  -gt 0 ]    && echo "REGATE: $regate"
  { [ "$n_conflicts" -gt 0 ] || [ "$n_unknown" -gt 0 ]; } \
    && echo "CONFLICTS: $n_conflicts $conflicts (still UNKNOWN: $n_unknown)"
  [ "$n_feedback" -gt 0 ]   && echo "FEEDBACK: $feedback"
  catchup_line
  [ "$n_slack" -gt 0 ]      && echo "SLACK: $slack"
  post_line
  if [ "$n_slack" -gt 0 ] && [ "$PEEK" != 1 ]; then
    printf '%s' "$slack" | jq -c '[ .[] | if .thread then "\(.channel)/\(.thread)" else .channel end ]' > "$SLACK_SHOWN"
  fi
  [ "$n_inbox" -gt 0 ]      && echo "INBOX: $inbox"
  [ "$n_inbox" -gt 0 ] && [ "$PEEK" != 1 ] && printf '%s' "$inbox" > "$INBOX_SHOWN"
  [ "$n_invalid" -gt 0 ]    && echo "INVALID: $invalid$sm"
  [ "$n_drafts"  -gt 0 ]    && echo "DRAFTS: $drafts$sm"
  [ "$n_stack"   -gt 0 ]    && echo "STACK: $stack$sm"
  [ "$n_restack" -gt 0 ]    && echo "RESTACK: $restack$sm"
  [ "$n_adopt"   -gt 0 ]    && echo "ADOPT: $adopt$sm"
  [ "$n_sched"   -gt 0 ]    && echo "SCHEDULES-DUE: $sched"
  [ "$slots" -gt 0 ] && [ -n "$todo_ids" ] && {
    tnote=""
    [ -n "$STALE_M" ] && tnote=" (stale ${STALE_M}m: deduped against the cached board)"
    [ -n "$NOBOARD" ] && tnote=" (no board: not deduped against open PRs)"
    echo "TODO-CANDIDATES: $todo_ids (from ${todo_source:-Todo})$tnote"; }
  [ "$queue_stale" = yes ]  && echo "queue: stale, rebuild before 2d"
  sweep_due && sweep_line
  return 0
}

# seconds -> "45s" / "12m", so a short test does not report "0m"
dur() { [ "$1" -lt 60 ] && echo "${1}s" || echo "$(( $1 / 60 ))m"; }

# --- one probe, the fixed-interval mode ---
if [ "$1" != "--wait" ]; then
  probe || { echo "NO - $NOREASON"; sweep_due && sweep_line; }
  exit 0
fi

# --- block until there is work, the event-driven mode ---
# Print a heartbeat when the CAUSE changes, and once every 10 minutes anyway.
# The dedup key drops the digits: load and free memory drift on every probe, so
# a literal comparison prints every line and the trace is unreadable. What the
# user needs to see is "still the load" turning into "still the ram", plus a
# pulse often enough to prove the waiter is alive.
MODE=wait
[ -n "$2" ] && WAIT_MAX="$2"
started=$(date +%s)
echo "waiting for work - probe every ${WAIT_INTERVAL}s, give up after $(dur $WAIT_MAX)"
lastkey=""; lastprint=0; gate_errs=0
while :; do
  # A forge that cannot be read is not work on its own: `probe` has already
  # tried three times, and a hand-run `gh` a minute later usually succeeds. So
  # an unreadable board does not stop the probe — it runs on the cached board —
  # and wakes only through what else it found, or through the FORGE-DOWN line
  # that forge_down writes once GATE_ERR_WAKE probes in a row failed.
  if probe; then
    echo "--- woke after $(dur $(( $(date +%s) - started ))) ---"
    exit 0
  else
    if [ -n "$GATE_ERR" ]; then
      gate_errs=$(( gate_errs + 1 ))
      [ "$gate_errs" -eq 1 ] && echo "$(date -u +%H:%MZ) forge unreadable, still waiting - $GATE_ERR"
    else
      gate_errs=0
    fi
    key=$(printf '%s' "$NOREASON" | tr -d '0-9.')
    if [ "$key" != "$lastkey" ] || [ $(( $(date +%s) - lastprint )) -ge 600 ]; then
      echo "$(date -u +%H:%MZ) NO - $NOREASON"
      lastkey="$key"; lastprint=$(date +%s)
    fi
  fi
  now=$(date +%s)
  # The hour is up and nothing else woke the model: wake for the sweep alone,
  # unless one such wake went unanswered in the last SWEEP_REWAKE seconds.
  if sweep_due && [ $(( now - $(cat "$SWEEP_SHOWN" 2>/dev/null || echo 0) )) -ge "$SWEEP_REWAKE" ]; then
    printf '%s' "$now" > "$SWEEP_SHOWN"
    sweep_line
    echo "--- sweep due after $(dur $(( now - started ))) ---"
    exit 0
  fi
  if [ $(( now - started )) -ge "$WAIT_MAX" ]; then
    # Never wait forever. A bounded waiter that dies costs one idle turn; an
    # unbounded one that dies costs the whole night.
    sweep_due && sweep_line
    echo "--- still nothing after $(dur $(( now - started ))), re-arm ---"
    exit 0
  fi
  waited=0
  while [ "$waited" -lt "$WAIT_INTERVAL" ]; do
    sleep "$SLACK_PEEK_EVERY"; waited=$(( waited + SLACK_PEEK_EVERY ))
    slack_peek_new || continue
    # A person wrote. Wake on Slack alone: the forge and Linear take most of a
    # probe, and the next wake reads them. A message that changes nothing the
    # tick has not seen (its own reply) only moves the starting point.
    notes=""; slack_check
    if [ "$n_slack" -gt 0 ] && [ "$slacksig" != "$prevslack" ]; then
      printf '%s' "$slacksig" > "$SLSTATE"
      printf '%s' "$slack" | jq -c '[ .[] | if .thread then "\(.channel)/\(.thread)" else .channel end ]' > "$SLACK_SHOWN"
      catchup_line
      echo "SLACK: $slack"
      post_line
      [ -n "$notes" ] && echo "notes: $notes"
      echo "--- woke for Slack after $(dur $(( $(date +%s) - started ))); the board was not read ---"
      exit 0
    fi
  done
done
