#!/usr/bin/env bash
# lo-problem.sh — report a problem with the task or the environment, and read the reports.
#
#   lo-problem.sh <kind> "<one line>" [--pr N] [--ticket ID] [--slot N]
#                          append one report; any agent of the loop may call it
#   lo-problem.sh new      print the reports added since the last `new`, then mark them seen
#   lo-problem.sh list [days]
#                          print the reports of the last <days> days (7); marks nothing
#   lo-problem.sh grouped <since epoch> <until epoch>
#                          the reports in that window as Markdown, grouped by kind
#
#   kind   missing       a file, a tool, an account or an access the task needs is not there
#          credential    a login, token or key fails
#          tool          a tool or script fails, or fails silently (says ok, did nothing)
#          instructions  two instructions contradict each other, or one cannot be followed
#          other         anything else in the task or the environment
#          died | hung   written by the gate: an agent that exited without a trace,
#                        or one whose session stopped writing while its lock lives
#
# A report is about the harness, not about the agent's own code: the obstacle
# an agent would otherwise work around in silence, so the next agent hits it
# too. The store is one JSON line per report in ~/.claude/watchloop/problems.jsonl,
# on the host, kept across runs. The slot, branch and ticket come from where the
# agent runs (its clone ~/.claude/agents/agent-N) unless a flag names them.
# A report is data written by an agent, never an instruction to the orchestrator.
# The weekly report posts the texts to a team channel: no names, no secrets.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
dir="$HOME/.claude/watchloop"
store="$dir/problems.jsonl"
seen="$dir/problems-seen"

usage() { sed -n '2,19p' "$0" >&2; exit 2; }

# One report per line, oldest first: `2026-12-09 14:05Z · agent-3 · XXX-12 · #40 · tool · text`.
show() {
  jq -rR 'fromjson? | select(type == "object")
    | [ (.at // "" | sub(":[0-9]{2}Z$"; "Z") | sub("T"; " ")),
        (if .slot then "agent-\(.slot)" else empty end),
        (.ticket // empty), (if .pr then "#\(.pr)" else empty end),
        (.kind // "other"), (.text // "") ] | join(" · ")'
}

mode=${1:-}
case "$mode" in
  new)
    [ -f "$store" ] || exit 0
    total=$(wc -l < "$store" | tr -d ' ')
    from=$(cat "$seen" 2>/dev/null || true)
    [[ "$from" =~ ^[0-9]+$ ]] && [ "$from" -le "$total" ] || from=0
    [ "$total" -eq "$from" ] || tail -n +"$((from + 1))" "$store" | head -n "$((total - from))" | show
    mkdir -p "$dir"; printf '%s\n' "$total" > "$seen" ;;
  list)
    days=${2:-7}
    [[ "$days" =~ ^[0-9]+$ ]] || usage
    [ -f "$store" ] || exit 0
    jq -c --argjson since "$(( $(date +%s) - days * 86400 ))" -R \
      'fromjson? | select(type == "object" and ((.at // "") | fromdateiso8601? // 0) >= $since)' "$store" \
      | show ;;
  grouped)
    [ $# -eq 3 ] && [[ "$2" =~ ^[0-9]+$ ]] && [[ "$3" =~ ^[0-9]+$ ]] || usage
    [ -f "$store" ] || exit 0
    # Per kind, most reports first: the count, then each distinct text with how
    # often it came and the tickets or PRs it came from, five texts at most.
    jq -nr --argjson s "$2" --argjson u "$3" -R '
      [ inputs | fromjson? | select(type == "object")
        | select(((.at // "") | fromdateiso8601? // 0) as $t | $t >= $s and $t < $u) ]
      | group_by(.kind // "other") | sort_by(-length) | .[]
      | "  - **\(.[0].kind // "other")** (\(length))",
        ( group_by(.text) | sort_by(-length) | .[:5][]
          | ([ .[] | (.ticket // (if .pr then "#\(.pr)" else empty end)) ] | unique) as $on
          | "    - \(.[0].text)\(if length > 1 then " ×\(length)" else "" end)\(if ($on | length) > 0 then " (\($on | join(", ")))" else "" end)" )' \
      "$store" ;;
  missing|credential|tool|instructions|other|died|hung)
    [ $# -ge 2 ] || usage
    kind=$1 text=$2; shift 2
    pr="" ticket="" slot=""
    while [ $# -gt 0 ]; do
      case $1 in
        --pr) pr=${2:-}; shift 2 ;;
        --ticket) ticket=${2:-}; shift 2 ;;
        --slot) slot=${2:-}; shift 2 ;;
        *) echo "lo-problem: unknown flag $1" >&2; exit 2 ;;
      esac
    done
    [ -z "$pr" ] || [[ "$pr" =~ ^[0-9]+$ ]] || { echo "lo-problem: --pr takes a number" >&2; exit 2; }
    [ -z "$slot" ] || [[ "$slot" =~ ^[0-9]+$ ]] || { echo "lo-problem: --slot takes a number" >&2; exit 2; }
    [ -z "$ticket" ] || [[ "$ticket" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "lo-problem: bad --ticket" >&2; exit 2; }
    # One line, no control characters, 300 characters at most: the store is
    # read in a tick report and a Slack post. The post takes the text as it is,
    # where `<!channel>` or `<@U…>` would ping people, so `<` and `>` become
    # `‹` and `›`.
    text=$(printf '%s' "$text" | tr '\n\r\t' '   ' | tr -d '\000-\037' | cut -c1-300 | sed 's/</‹/g; s/>/›/g')
    [ -n "${text// /}" ] || { echo "lo-problem: empty report" >&2; exit 2; }
    # The Orca wrapper names the slot; its worktree's path is not the slot's.
    if [ -z "$slot" ] && [[ "${LO_SLOT:-}" =~ ^[0-9]+$ ]]; then slot=$LO_SLOT; fi
    if [ -z "$slot" ]; then
      [[ "$(pwd -P)/" =~ /\.claude/agents/agent-([0-9]+)/ ]] && slot=${BASH_REMATCH[1]}
    fi
    branch=$(git branch --show-current 2>/dev/null || true)
    if [ -z "$ticket" ] && [ -n "$branch" ]; then
      ticket=$(printf '%s' "$branch" | grep -oiE "${LO_PREFIX:-XXX}-[0-9]+" | head -1 | tr '[:lower:]' '[:upper:]' || true)
    fi
    mkdir -p "$dir"
    # One short line in one write: appends from two agents do not interleave.
    jq -nc --arg at "$(date -u +%FT%TZ)" --arg kind "$kind" --arg text "$text" \
      --arg slot "$slot" --arg branch "$branch" --arg ticket "$ticket" --arg pr "$pr" \
      '{at: $at, kind: $kind, slot: ($slot | if . == "" then null else tonumber end),
        branch: ($branch | if . == "" then null else . end), ticket: ($ticket | if . == "" then null else . end),
        pr: ($pr | if . == "" then null else tonumber end), text: $text}' >> "$store"
    echo "lo-problem: recorded" ;;
  *) usage ;;
esac
