#!/bin/bash
# How an agent in Orca ends, and what happens to its worktree: removed when it
# is clean and pushed, else kept and reported.
. "$(dirname "$0")/orca-lib.sh"

fresh job; spawn LO_BACKEND=orca
check "background work: it ends" until_ok 40 free
check "but only after that work" grep -q job-over "$PLAN.job"
W=$(wt); git -C "$W" checkout -q -b feature/x; echo 1 > "$W/x"; git -C "$W" add x; git -C "$W" commit -qm x
sweep
check "commits nobody pushed: kept and said" eval 'says "kept worktree" && says "1 commit(s) not pushed" && [ -e "$W/x" ]'
check "the branch is free for the next agent" eval 'git rev-parse -q --verify feature/x >/dev/null && [ -z "$(git -C "$W" branch --show-current)" ]'
check "a problem report is written" grep -q 'not pushed' "$HOME/.claude/watchloop/problems.jsonl"
sweep; check "said once" test -z "$OUT"

fresh; spawn LO_BACKEND=orca; W=$(wt); kill -9 "$(lock)"
check "a killed agent leaves a lock with a dead pid, which the gate reads as died" eval '[ -n "$(lock)" ] && ! held'
until_ok 10 eval '! kill -0 "$(cat "$O"/agent-1-*/claude.pid)" 2>/dev/null' || kill "$(cat "$O"/agent-1-*/claude.pid)"
echo new > "$W/new"
sweep; check "a new file: kept" eval 'says "1 changed or new file(s)" && [ -e "$W/new" ]'

fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free
git -C "$W" checkout -q -b feature/y; echo 1 > "$W/y"; git -C "$W" add y; git -C "$W" commit -qm y; git -C "$W" push -q -u origin feature/y
OUT=$(LO_SLOT_SCAN=1 LO_BACKEND=orca LO_SLACK=0 LO_SWEEP=0 LO_FEEDBACK_SINCE=2000-01-01T00:00:00Z AGENT_CODEMODE=/none bash "$skill/gate.sh" 2>&1)
check "pushed: the gate's own sweep removes it" eval '[ ! -d "$W" ] && says "removed worktree"'
check "with the local branch" not git rev-parse -q --verify feature/y

fresh silent; spawn LO_BACKEND=orca LO_ORCA_START_MAX=2
check "no turn ever starts: ended" until_ok 20 free
check "and reported" grep -q 'never started its turn' "$HOME/.claude/watchloop/problems.jsonl"
sweep

check "nothing ever used --force" not grep -rq -- --force "$ORCA_CALLS"
finish
