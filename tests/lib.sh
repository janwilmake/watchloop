# Shared by the tests in this folder: a sandbox HOME, a fake checkout, and the
# `gh` stand-in in gh-stub. Nothing here reaches GitHub, Linear or an agent.
# The scripts under test run from a copy in the sandbox ($skill), so the .env
# beside the real ones (LO_REPO, LO_BASE, ...) is never read.
# The sandbox is one fixed folder per checkout and test file,
# $TMPDIR/watchloop-tests/<key>/<name>, where <key> is a short hash of this
# checkout's path, so the tests of two checkouts (two worktrees, or a worktree
# and main) never share a folder, even when they run at the same time. Every
# run of that file in that checkout reuses it: a run first empties each file
# the last one left (the fake checkouts aside, which it reuses), and points the
# gh link at this checkout's stub again, so repeated runs do not grow it, and
# the tests delete nothing. Each probe gets a HOME of its own inside it.
#
#   . tests/lib.sh
#   board_pr <number> <isDraft> <baseRefName> <body> [author|app/<bot>] [isCrossRepository]
#   write_board                       # the board.json the gate reads
#   run_gate [LO_X=value ...]         # one gate.sh probe; output in $OUT
#   check "<what>" <command...>       # one assertion
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
root=$(dirname "$here")
key=$(printf '%s' "$root" | cksum | awk '{ printf "%08x", $1 }')
base=${TMPDIR:-/tmp}; base=${base%/}/watchloop-tests/$key/$(basename "$0" .sh)
mkdir -p "$base" && T=$(cd "$base" && pwd -P) || exit 1
# An empty file reads as a missing one everywhere: in the gate's state, and in
# gh-stub, which answers an empty fixture as no fixture.
find "$T" -path "$T/repo*" -prune -o -type f -exec sh -c 'for f do : > "$f"; done' sh {} +
export FIX=$T/fix GH_CALLS=$T/gh-calls HOME=$T/home0
skill=$T/skill
unset CLAUDE_CONFIG_DIR   # the settings of the session that runs the tests
mkdir -p "$FIX" "$T/bin" "$HOME" "$skill"
runs=0
cp "$root"/*.sh "$root"/*.py "$skill/"
[ ! -e "$skill/.env" ] || { echo "a .env reached the sandbox" >&2; exit 1; }
# A link, not a copy, so the run always uses this checkout's stub. -n and -f
# point a link that is there already at it again (find above skips links).
ln -sfn "$here/gh-stub" "$T/bin/gh"
# The gate reaps the dev servers of dead agent slots with `pgrep -f
# /.claude/agents/agent-N/` and kills what it finds. In a sandbox HOME every
# slot looks dead, and a real pgrep would find the real agents. Stub it.
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"
chmod +x "$T/bin/pgrep"
export PATH="$T/bin:$PATH"
[ "$(command -v pgrep)" = "$T/bin/pgrep" ] || { echo "pgrep stub not first on PATH" >&2; exit 1; }
[ "$(command -v gh)" = "$T/bin/gh" ] || { echo "gh stub not first on PATH" >&2; exit 1; }
echo '{"login":"loopbot"}' > "$FIX/user.json"
echo '[]' > "$FIX/comments.json"
echo '[]' > "$FIX/linecomments.json"
echo '{"data":{"repository":{"pullRequests":{"nodes":[]}}}}' > "$FIX/reviews.json"
echo '{"data":{"search":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}}}' > "$FIX/search.json"

fails=0
check() {
  local what=$1; shift
  if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi
}
finish() { [ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }; }

: > "$T/board"
# board_pr <number> <isDraft> <baseRefName> <body> [author] [isCrossRepository]
board_pr() {
  jq -nc --argjson n "$1" --argjson d "$2" --arg b "$3" --arg body "$4" \
    --arg a "${5:-loopbot}" --argjson x "${6:-false}" '{
      number: $n, isDraft: $d, mergeable: "MERGEABLE", body: $body,
      headRefName: "feature/b\($n)", baseRefName: $b, createdAt: "2026-11-01T00:00:00Z", updatedAt: "2026-11-01T00:00:00Z",
      isCrossRepository: $x,
      author: (if ($a | startswith("app/")) then {login: $a[4:], __typename: "Bot"} else {login: $a, __typename: "User"} end),
      labels: {nodes: []}, commits: {nodes: [{commit: {statusCheckRollup: {state: "PENDING"}}}]}}' >> "$T/board"
}
write_board() {
  jq -sc '{data: {repository: {pullRequests: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}}' \
    "$T/board" > "$FIX/board.json"
}
# ctx <number> <JSON array of context nodes>
ctx() {
  jq -nc --argjson n "$1" --argjson c "$2" '{data: {repository: {pullRequest: {number: $n,
    commits: {nodes: [{commit: {statusCheckRollup: {contexts: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: $c}}}}]}}}}}' \
    > "$FIX/ctx-$1.json"
}
# A fake checkout: the gate reads the repo slug off its origin URL (o/r), and
# a URL that is a missing local path makes every fetch fail at once, offline.
repos=0
make_repo() {
  repos=$((repos + 1)); REPO_DIR=$T/repo$repos
  # A checkout from an earlier run is reused as it is.
  git init -q "$REPO_DIR"
  git -C "$REPO_DIR" checkout -q -B "$1"
  git -C "$REPO_DIR" rev-parse -q --verify HEAD >/dev/null \
    || git -C "$REPO_DIR" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m init
  git -C "$REPO_DIR" remote add origin "$T/nowhere/github.com/o/r.git" 2>/dev/null \
    || git -C "$REPO_DIR" remote set-url origin "$T/nowhere/github.com/o/r.git"
}
# run_gate [LO_X=value ...]: one plain probe in a fresh HOME (KEEP_STATE=1
# keeps the last probe's HOME and its files; GATE_ARG=--peek makes it a peek);
# output in $OUT.
run_gate() {
  if [ -z "${KEEP_STATE:-}" ]; then
    runs=$((runs + 1)); export HOME=$T/home$runs; mkdir -p "$HOME"
  fi
  : > "$GH_CALLS"
  OUT=$(env LO_REPO="$REPO_DIR" LO_BASE=dev LO_SLOT_SCAN=1 LO_OWNER= LO_ADOPT_AUTHORS= \
    LO_FEEDBACK_SINCE=2000-01-01T00:00:00Z LO_FEEDBACK_LOGINS= LO_SLACK=0 LO_INBOX_EMAIL= LO_SWEEP=0 \
    AGENT_CODEMODE="$T/no-agent-codemode" "$@" bash "$skill/gate.sh" ${GATE_ARG:-} 2>&1)
}
# The verdict the gate kept for each draft (the drafts fingerprint).
draft_ci() { jq -r --argjson n "$1" '.[] | select(.pr == $n) | .ci' "$HOME/.claude/watchloop/gate-drafts-state"; }
line() { printf '%s\n' "$OUT" | sed -n "s/^$1: //p"; }
# on <LINE> <jq test>: the gate printed LINE, and the test holds on its JSON.
on() { local l; l=$(line "$1"); [ -n "$l" ] && printf '%s' "$l" | jq -e "$2" >/dev/null; }
called() { grep -q -- "$1" "$GH_CALLS"; }
not() { ! "$@"; }
