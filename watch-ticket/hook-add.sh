#!/bin/bash
# Claude Code PostToolUse hook on mcp__linear__save_issue.
# A ticket this session creates goes on its ticket watch, so the session that planned the work
# hears when the ticket or its PRs move. An update (the call carries an "id") adds nothing.
# Set WATCH_TICKET_AUTO=0 for a session that must not watch, such as an unattended agent.
[ "${WATCH_TICKET_AUTO:-1}" = 0 ] && exit 0
input=$(cat)
sid=$(jq -r '.session_id // empty' <<<"$input")
[ -n "$sid" ] || exit 0
[ "$(jq -r '.tool_input.id // empty' <<<"$input")" = "" ] || exit 0
# The response is the MCP result: a JSON string, or a list of text parts that hold one.
tid=$(jq -r '.tool_response | if type == "string" then . elif type == "array" then (map(.text? // empty) | join("")) else tojson end' <<<"$input" |
  grep -oE '"id" ?: ?"[A-Z][A-Z0-9]*-[0-9]+"' | head -1 | grep -oE '[A-Z][A-Z0-9]*-[0-9]+')
[ -n "$tid" ] || exit 0
dir=$(cd "$(dirname "$0")" && pwd)
state=$(python3 "$dir/gate.py" add "$sid" "$tid" 2>&1)
msg="$tid is now on this session's ticket watch (watch-ticket skill).
$state
If the waiter line says none, arm one as the last step of this turn, with run_in_background: python3 $dir/gate.py wait $sid
Mention the watch to the user in one line."
jq -n --arg m "$msg" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $m}}'
