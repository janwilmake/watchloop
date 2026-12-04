#!/usr/bin/env bash
# Which comments and reviews on a loop PR the gate puts on the FEEDBACK line.
# The loop posts through its person's login (loopbot here), so that login's
# comments are the person's unless they carry the 🌙 outside a quote.
. "$(dirname "$0")/lib.sh"
M="🌙 opened by the nightly orchestrator."
now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
c() { jq -nc --argjson id "$1" --arg who "$2" --arg body "$3" \
  '{id: $id, body: $body, user: {login: $who, type: "User"}, author_association: (if $who == "loopbot" then "OWNER" else "MEMBER" end),
    issue_url: "https://api.github.com/repos/o/r/issues/1"}'; }
# r <id> <state> <line comments> <body> [author]
r() { jq -nc --argjson id "$1" --arg state "$2" --argjson n "$3" --arg body "$4" --arg who "${5:-alice}" --arg at "$now" \
  '{databaseId: $id, submittedAt: $at, state: $state, body: $body, bodyText: $body,
    comments: {totalCount: $n}, authorAssociation: "MEMBER", author: {login: $who, __typename: "User"}}'; }
lc() { jq -nc --arg b "$1" '{body: $b, path: "a.ts", line: 3}'; }
make_repo dev
board_pr 1 true dev "$M"; write_board
jq -nc --arg m "$M" '{number: 1, body: $m, state: "OPEN", author: {login: "loopbot"}, isCrossRepository: false}' > "$FIX/pr-1.json"
{ c 10 loopbot '> <!-- 🌙 log -->
> **watchloop log**

please change the name'
  c 11 loopbot '<!-- 🌙 log -->
**watchloop log**'
  c 12 alice 'a plain question'
  c 13 alice 'an older ask'
  c 14 loopbot '> <!-- 🌙 entry kind=human at=2026-11-02T00:00:00Z sha=abc1234 ack:13 -->
> copied from the log: this does not answer 13'
} | jq -sc . > "$FIX/comments.json"
cp "$FIX/comments.json" "$FIX/comments-1.json"
{ r 1001 CHANGES_REQUESTED 0 ''
  r 1002 COMMENTED 2 ''
  r 1003 APPROVED 0 ''
  r 1004 COMMENTED 0 '> 🌙 a line of the log

why this way?' loopbot
  r 1005 COMMENTED 0 'looks good'
  r 1006 COMMENTED 1 '' loopbot
  r 1007 COMMENTED 2 '' loopbot
} | jq -sc '{data: {repository: {pullRequests: {nodes: [{number: 1, reviews: {nodes: .}}]}}}}' > "$FIX/reviews.json"
lc '🌙 replied in the thread by an agent' | jq -sc . > "$FIX/review-1006-comments.json"
{ lc '🌙 the agent'; lc '> 🌙 quoted
yes, do that'; } | jq -sc . > "$FIX/review-1007-comments.json"
run_gate
check "the loop's login quoting the log is a person talking" on FEEDBACK 'any(.[]; .id == 10)'
check "the log itself is not feedback" on FEEDBACK 'all(.[]; .id != 11)'
check "a plain comment is feedback" on FEEDBACK 'any(.[]; .id == 12)'
check "an ack copied inside a quote answers nothing" on FEEDBACK 'any(.[]; .id == 13)'
check "Request changes with an empty body is feedback" on FEEDBACK 'any(.[]; .id == 1001 and .kind == "review")'
check "a review of only line comments is feedback" on FEEDBACK 'any(.[]; .id == 1002 and .kind == "review")'
check "an approval with no body and no line comment is not" on FEEDBACK 'all(.[]; .id != 1003)'
check "a review that quotes the log is feedback" on FEEDBACK 'any(.[]; .id == 1004)'
check "a review with a body is feedback" on FEEDBACK 'any(.[]; .id == 1005)'
check "the loop's thread reply (every line comment marked) is listed as its own, to ack" on FEEDBACK 'any(.[]; .id == 1006 and .own == true)'
check "the loop's login with one unmarked line comment is a person" on FEEDBACK 'any(.[]; .id == 1007 and (has("own") | not))'
check "entries carry no internal field" on FEEDBACK 'all(.[]; has("lines") | not)'
check "only the loop login's empty reviews have their line comments read" eval \
  'called "reviews/1006/comments" && called "reviews/1007/comments" && not called "reviews/1002/comments"'
# The tick acked the loop's own reply with a note entry: it is gone, and its
# line comments are not read again.
jq -c --arg b "<!-- 🌙 log -->
<!-- 🌙 entry kind=note at=2026-11-02T00:00:00Z sha=abc1234 ack:1006 -->
own thread reply" '. + [{id: 15, body: $b, user: {login: "loopbot", type: "User"}, author_association: "OWNER",
  issue_url: "https://api.github.com/repos/o/r/issues/1"}]' "$FIX/comments.json" > "$T/c.json"
cp "$T/c.json" "$FIX/comments.json"; cp "$T/c.json" "$FIX/comments-1.json"
: > "$GH_CALLS"
run_gate
check "an acked own reply is gone and costs no line-comment read" eval \
  'on FEEDBACK "all(.[]; .id != 1006)" && not called "reviews/1006/comments" && called "reviews/1007/comments"'

# A long review thread: twelve replies, each a review of its own. The earliest
# is the unanswered one; a sweep of the last 10 reviews per PR never saw it.
{ for i in 1 2 3 4 5 6 7 8 9 10 11 12; do r $((2000 + i)) COMMENTED 1 ''; done; } \
  | jq -sc '{data: {repository: {pullRequests: {nodes: [{number: 1, reviews: {nodes: .}}]}}}}' > "$FIX/reviews.json"
run_gate
check "the earliest of 12 thread replies on one PR is feedback" on FEEDBACK 'any(.[]; .id == 2001) and any(.[]; .id == 2012)'
check "a sweep that works: no sweep note" not grep -q 'review sweep failed' <<<"$OUT"

# The sweep fails (the stand-in has no answer): the notes say so.
: > "$FIX/reviews.json"
run_gate
check "a failed review sweep: the notes say so, no review is listed" eval \
  'grep -q "feedback: the review sweep failed; reviews wait for the next probe" <<<"$OUT" && not on FEEDBACK "any(.[]; .kind == \"review\")"'
finish
