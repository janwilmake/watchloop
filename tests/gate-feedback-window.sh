#!/usr/bin/env bash
# Comments on the loop's PRs are read per PR, so no volume of comments
# elsewhere hides one, and a PR is read only when it changed or still holds an
# unanswered comment.
. "$(dirname "$0")/lib.sh"
M="🌙 opened by the nightly orchestrator."
c() { jq -nc --argjson id "$1" --arg who "$2" --argjson pr "$3" --arg body "$4" --arg as "${5:-MEMBER}" \
  '{id: $id, body: $body, user: {login: $who, type: "User"}, author_association: $as,
    issue_url: "https://api.github.com/repos/o/r/issues/\($pr)"}'; }
prv() { jq -nc --argjson n "$1" --arg a "$2" --arg st "${3:-OPEN}" --arg m "$M" \
  '{number: $n, body: $m, state: $st, author: {login: $a}, isCrossRepository: false}' > "$FIX/pr-$1.json"; }
# sr <number> <author> <updatedAt> [User|Bot]: a merged PR the search by the loop's login returns
sr() { jq -nc --argjson n "$1" --arg a "$2" --arg u "$3" --arg m "$M" --arg t "${4:-User}" \
  '{number: $n, state: "MERGED", updatedAt: $u, body: $m, isCrossRepository: false, author: {login: $a, __typename: $t}}'; }
fcache() { jq -c ".prs | $1" "$HOME/.claude/watchloop/gate-feedback-read"; }
reads() { grep -c "^api repos/o/r/issues/$1/comments" "$GH_CALLS"; }
make_repo dev
board_pr 1 true dev "$M"; board_pr 2 true dev "$M"; write_board
prv 1 loopbot; prv 2 loopbot; prv 9 loopbot MERGED
# 100 newer comments elsewhere, then a teammate's on loop PR 1.
{ for i in $(seq 1 100); do c $((1000 + i)) stranger 50 "spam $i" NONE; done
  c 10 alice 1 'please rename this'; } | jq -sc . > "$FIX/comments.json"
c 10 alice 1 'please rename this' | jq -sc . > "$FIX/comments-1.json"
echo '[]' > "$FIX/comments-2.json"
c 90 alice 9 'this broke the export' | jq -sc . > "$FIX/comments-9.json"
c 80 mallory 8 'not the loop PR' | jq -sc . > "$FIX/comments-8.json"
{ sr 9 loopbot 2026-11-02T00:00:00Z; sr 8 mallory 2026-11-02T00:00:00Z; } \
  | jq -sc '{data: {search: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}' > "$FIX/search.json"
run_gate
check "100 comments elsewhere do not hide a teammate's comment on a loop PR" on FEEDBACK 'any(.[]; .id == 10 and .pr == 1)'
check "a comment on the loop's merged PR is found through the search" on FEEDBACK 'any(.[]; .id == 90 and .state == "MERGED")'
check "the search asks only for the loop's own closed PRs" called 'is:pr is:closed author:loopbot updated:>='
check "a PR the search returns that is not the loop's is not read" not called 'issues/8/comments'
check "no repo-wide comment page is read" not called 'api repos/o/r/issues/comments'

# Kept state: PR 1 still holds an unanswered comment, so it is read again; PR 2
# is quiet and costs nothing.
: > "$GH_CALLS"
KEEP_STATE=1 run_gate
check "an unanswered comment's PR is read again, a quiet PR is not" eval '[ "$(reads 1)" = 1 ] && [ "$(reads 2)" = 0 ]'
# The loop answers comment 10 in its log.
{ c 10 alice 1 'please rename this'; c 11 loopbot 1 "<!-- 🌙 log -->
<!-- 🌙 entry kind=human at=2026-11-02T00:00:00Z sha=abc1234 ack:10 -->
renamed" OWNER; } | jq -sc . > "$FIX/comments-1.json"
: > "$GH_CALLS"
KEEP_STATE=1 run_gate
check "once acked, the comment is no longer unanswered" eval '[ "$(fcache '"'"'.["1"].items | length'"'"')" = 0 ]'
: > "$GH_CALLS"
KEEP_STATE=1 run_gate
check "nothing changed: only the PR still holding an unanswered comment is read" \
  eval '[ "$(grep -c "issues/[0-9]*/comments" "$GH_CALLS")" = 1 ] && [ "$(reads 9)" = 1 ]'
# A new comment moves the PR's updatedAt.
jq -c '.data.repository.pullRequests.nodes |= map(if .number == 2 then .updatedAt = "2026-11-03T00:00:00Z" else . end)' \
  "$FIX/board.json" > "$T/b.json"; cp "$T/b.json" "$FIX/board.json"
c 20 alice 2 'one more thing' | jq -sc . > "$FIX/comments-2.json"
: > "$GH_CALLS"
KEEP_STATE=1 run_gate
check "a PR whose updatedAt moved is read, and its new comment is found" \
  eval '[ "$(reads 2)" = 1 ] && [ "$(fcache '"'"'.["2"].items[0].id'"'"')" = 20 ]'

# The cap: with one read per probe, the unanswered PR goes first, the rest wait.
run_gate LO_FEEDBACK_READS=1
check "LO_FEEDBACK_READS=1: one PR read on the first probe" eval '[ "$(fcache '"'"'keys | length'"'"')" = 1 ]'
KEEP_STATE=1 run_gate LO_FEEDBACK_READS=1
KEEP_STATE=1 run_gate LO_FEEDBACK_READS=1
check "LO_FEEDBACK_READS=1: an unanswered PR does not starve the others" eval '[ "$(fcache '"'"'keys | length'"'"')" = 3 ]'

# The search fails: the open PRs are still read, and the notes say so.
echo '{"errors":[{"message":"rate limited"}]}' > "$FIX/search.json"
run_gate
check "a failed search: open PRs are still read, the notes say so" \
  eval 'on FEEDBACK "any(.[]; .id == 20)" && grep -q "the search for closed loop PRs failed" <<<"$OUT"'

# The cache is kept per settings. A teammate the token sees as a CONTRIBUTOR
# comments on the merged PR 9, which never moves again. The notes advise
# LO_FEEDBACK_LOGINS; once set, the comment counts on the next probe.
sr 9 loopbot 2026-11-02T00:00:00Z | jq -sc '{data: {search: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}' > "$FIX/search.json"
c 91 bob 9 'the export lost a column' CONTRIBUTOR | jq -sc . > "$FIX/comments-9.json"
run_gate
check "a CONTRIBUTOR's comment on a merged loop PR is left out" on FEEDBACK 'all(.[]; .id != 91)'
KEEP_STATE=1 run_gate LO_FEEDBACK_LOGINS=alice,bob
check "LO_FEEDBACK_LOGINS set after a read: the merged PR's comment counts at once" on FEEDBACK 'any(.[]; .id == 91 and .state == "MERGED")'
KEEP_STATE=1 run_gate LO_FEEDBACK_LOGINS=alice,bob
check "the same settings again: the cache stands, the quiet PR 1 is not read" eval '[ "$(reads 1)" = 0 ]'
KEEP_STATE=1 run_gate LO_FEEDBACK_LOGINS=alice,bob LO_GH_LOGIN=otherbot
KEEP_STATE=1 run_gate LO_FEEDBACK_LOGINS=alice,bob
check "a login change starts the cache again: the quiet PR 1 is read" eval '[ "$(reads 1)" = 1 ] && on FEEDBACK "any(.[]; .id == 91)"'

# A stack's bottom layer landed on main while the trunk is dev: still the
# loop's PR, still read.
board_pr 3 true main "$M"; write_board
c 30 alice 3 'why main?' | jq -sc . > "$FIX/comments-3.json"
prv 3 loopbot
run_gate
check "a loop PR into main under LO_BASE=dev is read" on FEEDBACK 'any(.[]; .id == 30 and .pr == 3 and .state == "OPEN")'

# Twelve thread replies on a person's own PR cost no call; a review on a loop
# PR still counts.
r() { jq -nc --argjson id "$1" --arg b "$2" --argjson n "$3" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  '{databaseId: $id, submittedAt: $at, body: $b, state: "COMMENTED", comments: {totalCount: $n},
    authorAssociation: "MEMBER", author: {login: "alice", __typename: "User"}}'; }
{ for i in 1 2 3 4 5 6 7 8 9 10 11 12; do r $((3100 + i)) '' 1; done; } | jq -sc '{number: 50, reviews: {nodes: .}}' > "$T/r50"
r 3001 'rename the flag' 0 | jq -sc '{number: 1, reviews: {nodes: .}}' > "$T/r1"
jq -sc '{data: {repository: {pullRequests: {nodes: .}}}}' "$T/r50" "$T/r1" > "$FIX/reviews.json"
run_gate
check "12 thread replies on a person's PR: no ack check, no pr view" eval \
  'not called "issues/50/comments" && not called "pr view 50" && on FEEDBACK "all(.[]; .pr != 50)"'
check "a review on a loop PR still counts, with no pr view" eval \
  'on FEEDBACK "any(.[]; .id == 3001 and .pr == 1)" && not called "pr view"'
: > "$FIX/reviews.json"

# An app's login: the search names it app/<name>, and its PRs are found.
sr 9 loopbot 2026-11-02T00:00:00Z Bot | jq -sc '{data: {search: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}' > "$FIX/search.json"
run_gate LO_GH_LOGIN='loopbot[bot]'
check "LO_GH_LOGIN=name[bot]: the search asks for author:app/name, and finds its PR" eval \
  'called "author:app/loopbot " && [ "$(reads 9)" = 1 ]'
sr 9 loopbot 2026-11-02T00:00:00Z | jq -sc '{data: {search: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}' > "$FIX/search.json"

# LO_FEEDBACK_READS that reads nothing: the default, with a note.
for v in 0 abc; do
  run_gate LO_FEEDBACK_READS=$v
  check "LO_FEEDBACK_READS=$v: the default 20 is used, and stderr says so" eval \
    'grep -q "LO_FEEDBACK_READS=$v is not a whole number above 0; using 20" <<<"$OUT" && [ "$(fcache "keys | length")" -ge 4 ]'
done

# The search stops after 5 pages: newest first, partial, and nothing is pruned.
run_gate
jq -c '.data.search.pageInfo = {hasNextPage: true, endCursor: "c"} | .data.search.nodes = []' "$FIX/search.json" > "$T/s.json"
cp "$T/s.json" "$FIX/search.json"
KEEP_STATE=1 run_gate
check "more than 5 search pages: 5 read, newest first, the notes say so, PR 9 is kept" eval \
  '[ "$(grep -c "search(query" "$GH_CALLS")" = 5 ] && called "sort:updated-desc" \
   && grep -q "more than 500 closed loop PRs" <<<"$OUT" && [ "$(fcache "has(\"9\")")" = true ]'

# No board at all: the open PRs' entries and their unanswered comments stay.
printf '#!/bin/sh\nexit 0\n' > "$T/bin/sleep"; chmod +x "$T/bin/sleep"
cp "$FIX/board.json" "$T/board.good"; : > "$FIX/board.json"
KEEP_STATE=1 run_gate LO_PR_CACHE_MAX=0
check "board unreadable, no board to fall back on: open PRs' entries and comments stay" eval \
  'grep -q "PR lines left out" <<<"$OUT" && [ "$(fcache "has(\"1\")")" = true ] && on FEEDBACK "any(.[]; .id == 30)"'
cp "$T/board.good" "$FIX/board.json"

# A flood on one loop PR: 15 pages of comments in the window. Page 1 holds a
# teammate's comment and the loop's log that answers it; the pages between are
# a stranger's spam; the last page holds a teammate's newest comment. The read
# takes page 1 and the newest 9 pages: the answered comment stays answered,
# and the newest one counts.
spam() { for i in $(seq 1 "$2"); do c $(($1 + i)) stranger 1 "spam $i" NONE; done; }
{ c 10 alice 1 'please rename this'; c 11 loopbot 1 "<!-- 🌙 log -->
<!-- 🌙 entry kind=human at=2026-11-02T00:00:00Z sha=abc1234 ack:10 -->
renamed" OWNER; spam 3000 98; } | jq -sc . > "$FIX/comments-1-p1.json"
spam 4000 100 | jq -sc . > "$FIX/comments-1.json"
{ spam 5000 99; c 9999 alice 1 'the newest ask'; } | jq -sc . > "$FIX/comments-1-p15.json"
echo 15 > "$FIX/comments-1.pages"
run_gate
pages_read() { grep "^api repos/o/r/issues/1/comments" "$GH_CALLS" | sed -n 's/.*[?&]page=\([0-9]*\).*/\1/p' | tr '\n' ' '; }
check "over 1000 comments: page 1 and the newest 9 pages are read, 10 calls, none between" \
  eval '[ "$(reads 1)" = 10 ] && [ "$(pages_read)" = "1 7 8 9 10 11 12 13 14 15 " ] && [ "$(reads 2)" = 1 ]'
check "over 1000 comments: the newest comment counts, the one answered on page 1 does not" \
  on FEEDBACK 'any(.[]; .id == 9999 and .pr == 1) and all(.[]; .id != 10)'
check "over 1000 comments: the notes name the PR, the entry is marked" eval \
  'grep -q "more than 1000 comments since [0-9-]* on #1; the first page and the newest are read, the pages between are not" <<<"$OUT" \
   && [ "$(fcache ".[\"1\"].capped")" = true ] && [ "$(fcache ".[\"2\"].capped")" = false ]'
# The same, with page= first in each Link URL's query: the last page is still found.
echo reorder > "$FIX/comments-1.links"
run_gate
check "page= not the last parameter in the Link URLs: still page 1 and the newest 9" \
  eval '[ "$(pages_read)" = "1 7 8 9 10 11 12 13 14 15 " ] && on FEEDBACK "any(.[]; .id == 9999)"'
# A Link header with next but no last: the pages are walked by next, as main
# did, up to the cap, and the note says the rest wait.
echo nolast > "$FIX/comments-1.links"
run_gate
check "next but no last, 15 pages: pages 1 to 10 walked by next, the entry capped, the notes say so" eval \
  '[ "$(pages_read)" = "1 2 3 4 5 6 7 8 9 10 " ] && [ "$(fcache ".[\"1\"].capped")" = true ] \
   && grep -q "more than 1000 comments since [0-9-]* on #1" <<<"$OUT" && not on FEEDBACK "any(.[]; .id == 10)"'
echo 3 > "$FIX/comments-1.pages"
run_gate
check "next but no last, 3 pages: all 3 read, not capped" eval \
  '[ "$(pages_read)" = "1 2 3 " ] && [ "$(fcache ".[\"1\"].capped")" = false ]'
: > "$FIX/comments-1.links"
: > "$FIX/comments-1.pages"; : > "$FIX/comments-1-p1.json"; : > "$FIX/comments-1-p15.json"

# LO_OWNER is part of the cache's settings: which acks count depends on it.
# Under no owner, the bare-tag log answers comment 10 and PR 1 is quiet; under
# LO_OWNER=x that ack is not this loop's, so PR 1 must be read again, though
# its updatedAt did not move.
: > "$T/board"; board_pr 1 true dev "🌙 lo:x opened by the nightly orchestrator."; write_board
{ c 10 alice 1 'please rename this'; c 11 loopbot 1 "<!-- 🌙 log -->
<!-- 🌙 entry kind=human at=2026-11-02T00:00:00Z sha=abc1234 ack:10 -->
renamed" OWNER; } | jq -sc . > "$FIX/comments-1.json"
run_gate
check "no owner: the bare-tag ack answers comment 10" eval '[ "$(fcache ".[\"1\"].items | length")" = 0 ]'
KEEP_STATE=1 run_gate LO_OWNER=x
check "LO_OWNER changed: the cache starts again, PR 1 is read, the bare-tag ack no longer answers" \
  eval '[ "$(reads 1)" = 1 ] && on FEEDBACK "any(.[]; .id == 10 and .pr == 1)"'
finish
