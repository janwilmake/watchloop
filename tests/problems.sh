#!/usr/bin/env bash
# lo-problem.sh: an agent's report lands in the store with its slot and ticket,
# `new` shows each report once, `grouped` groups the week by kind. The gate
# records an agent that left nothing (`died`) or stopped writing (`hung`) from
# the spawn records lo-spawn.sh writes.
. "$(dirname "$0")/lib.sh"
make_repo dev
board_pr 7 true dev "🌙 opened by the nightly orchestrator."
board_pr 8 true dev "🌙 opened by the nightly orchestrator. Ticket XXX-6."
write_board

jqs() { jq -e -s "$@" >/dev/null; }

# --- an agent's report ---
# Under $T/repo*, which lib.sh leaves alone between runs, so the clone's git
# files survive; the store is emptied here instead.
H=$T/repo-agent; export HOME=$H
clone=$H/.claude/agents/agent-3
mkdir -p "$clone"
git init -q "$clone"; git -C "$clone" checkout -q -B feature/xxx-12-fix-it
store=$H/.claude/watchloop/problems.jsonl
mkdir -p "$H/.claude/watchloop"; : > "$store"; : > "$H/.claude/watchloop/problems-seen"
(cd "$clone" && LO_PREFIX=XXX bash "$skill/lo-problem.sh" credential "the staging login
is refused" >/dev/null)
check "a report is one JSON line with the slot and the ticket from the branch" \
  jqs 'length == 1 and .[0].kind == "credential" and .[0].slot == 3 and .[0].ticket == "XXX-12"
    and .[0].text == "the staging login is refused" and .[0].pr == null' "$store"
(cd "$clone" && bash "$skill/lo-problem.sh" tool "typecheck read another checkout" --pr 40 >/dev/null)
(cd "$clone" && bash "$skill/lo-problem.sh" credential "the staging login is refused" --ticket XXX-13 >/dev/null)
check "an unknown kind is refused" eval '! bash "$skill/lo-problem.sh" whatever x 2>/dev/null'
check "an empty report is refused" eval '! bash "$skill/lo-problem.sh" other " " 2>/dev/null'
check "a --pr that is not a number is refused" eval '! bash "$skill/lo-problem.sh" other x --pr abc 2>/dev/null' 
out=$(bash "$skill/lo-problem.sh" new)
check "new: every report not shown before" eval '[ "$(printf "%s\n" "$out" | grep -c .)" = 3 ]'
check "new: a line names the slot, the PR, the kind and the text" \
  grep -q '· agent-3 · XXX-12 · #40 · tool · typecheck read another checkout$' <<<"$out"
check "new: the second call shows nothing" eval '[ -z "$(bash "$skill/lo-problem.sh" new)" ]'
(cd "$clone" && bash "$skill/lo-problem.sh" other "one more" >/dev/null)
check "new: only what came since" eval '[ "$(bash "$skill/lo-problem.sh" new | grep -c .)" = 1 ]'
check "list: the last 7 days, whatever was shown" eval '[ "$(bash "$skill/lo-problem.sh" list | grep -c .)" = 4 ]'
g=$(bash "$skill/lo-problem.sh" grouped 0 9999999999)
check "grouped: a kind with its count, most first" eval '[ "$(printf "%s\n" "$g" | head -1)" = "  - **credential** (2)" ]'
check "grouped: one text once, with its count and tickets" \
  grep -qx '    - the staging login is refused ×2 (XXX-12, XXX-13)' <<<"$g"
check "grouped: outside the window, nothing" eval '[ -z "$(bash "$skill/lo-problem.sh" grouped 0 1)" ]'
(cd "$clone" && bash "$skill/lo-problem.sh" other "ping <!channel> and <@U123ABC>" >/dev/null)
check "a report can ping nobody in Slack: < and > are neutralised" \
  jqs '.[-1].text == "ping ‹!channel› and ‹@U123ABC›"' "$store"

# An Orca agent works outside ~/.claude/agents: its wrapper names the slot.
: > "$store"; (cd "$T" && LO_SLOT=5 HOME=$H bash "$skill/lo-problem.sh" tool "from a worktree" >/dev/null)
check "LO_SLOT names the slot of an agent in Orca" jqs '.[-1].slot == 5' "$store"

# --- the gate: agents that left nothing ---
# spawn <slot> <record> [old]: a spawn record in the HOME the next run_gate takes.
spawn() {
  local d=$T/home$((runs + 1))/.claude/watchloop/spawned
  mkdir -p "$d"; printf '%s\n' "$2" > "$d/$1"
}
# session <id> [touch -t stamp]: a session file in the HOME the next run_gate takes.
session() {
  local d=$T/home$((runs + 1))/.claude/projects/p
  mkdir -p "$d"; touch ${2:+-t "$2"} "$d/$1.jsonl"
}
gstore() { printf '%s' "$HOME/.claude/watchloop/problems.jsonl"; }
reported() { [ -s "$(gstore)" ] && jq -e -s "$1" "$(gstore)" >/dev/null; }
# Past the 10-minute floor, inside LO_HUNG_MIN (45).
old=$(( $(date +%s) - 1200 ))
# Run from the agent clone: its branch names XXX-12, which the gate's report must not take.
spawn 1 "7 review s1 $old"; cd "$clone"; run_gate; cd - >/dev/null
check "a dead slot sent to a PR that did not change since: died, with the PR" \
  reported 'length == 1 and .[0].kind == "died" and .[0].pr == 7 and .[0].slot == 1'
check "the gate's report takes no branch or ticket from the directory it runs in" \
  reported '.[0].branch == null and .[0].ticket == null'
check "the record is emptied, not deleted" eval '[ -f "$HOME/.claude/watchloop/spawned/1" ] && [ ! -s "$HOME/.claude/watchloop/spawned/1" ]'
check "the notes line says so" grep -q 'agent-1 (review 7) left nothing' <<<"$OUT"
KEEP_STATE=1 run_gate
check "judged once" reported 'length == 1'
spawn 1 "7 review s1 1700000000"; session s1; run_gate
check "the PR changed after the spawn: nothing recorded" not test -s "$(gstore)"
spawn 1 "XXX-5 new s1 $old"; session s1 202001010000; run_gate
check "a session quiet past LO_HUNG_MIN when the gate first sees it dead: not judged, emptied" \
  eval '! test -s "$(gstore)" && ! test -s "$HOME/.claude/watchloop/spawned/1"'
spawn 1 "XXX-5 new s1 $old"; run_gate
check "a ticket with no open PR: died, with the ticket" reported 'length == 1 and .[0].ticket == "XXX-5"'
spawn 1 "XXX-6 new s1 $old"; run_gate
check "a ticket an open PR names: nothing recorded" not test -s "$(gstore)"
spawn 1 "99 fix s1 $old"; run_gate
check "a PR no longer open is not judged" not test -s "$(gstore)"
spawn 1 "7 review s1 $(date +%s)"; run_gate
check "inside the 10-minute floor: not judged, kept" \
  eval '! test -s "$(gstore)" && test -s "$HOME/.claude/watchloop/spawned/1"'
spawn 1 "7 review s1 $old"; GATE_ARG=--peek run_gate
check "--peek records nothing and keeps the record" \
  eval 'grep -q "^load1=\|^NO" <<<"$OUT" && ! test -s "$(gstore)" && test -s "$HOME/.claude/watchloop/spawned/1"'

# A live lock (this shell's pid) whose session file stopped changing.
spawn 1 "7 review sid-hung $old"
h=$T/home$((runs + 1))
mkdir -p "$h/.claude/agents" "$h/.claude/projects/p"
echo $$ > "$h/.claude/agents/agent-1.lock"
touch -t 202001010000 "$h/.claude/projects/p/sid-hung.jsonl"
run_gate
check "a live lock, a session silent past LO_HUNG_MIN: hung" reported 'length == 1 and .[0].kind == "hung" and .[0].pr == 7'
KEEP_STATE=1 run_gate
check "hung is recorded once per spawn" reported 'length == 1'
# The same for an agent in Orca, whose account writes under another folder.
o="$HOME/.claude/launchers/orca/agent-1-x" c="$T/other config"; mkdir -p "$o" "$c/projects/p"
printf 'slot=1\nconfig=%q\n' "$c" > "$o/env"; : > "$c/projects/p/sid-orca.jsonl"
printf '%s\n' "7 review sid-orca $old" > "$HOME/.claude/watchloop/spawned/1"; touch -t 202001010000 "$c/projects/p/sid-orca.jsonl"
: > "$(gstore)"; KEEP_STATE=1 run_gate; check "hung, under another config folder" reported 'length == 1 and .[0].kind == "hung"'
: > "$o/env"
touch "$HOME/.claude/projects/p/sid-hung.jsonl"
spawn_live() { printf '%s\n' "7 review sid-hung $old" > "$HOME/.claude/watchloop/spawned/1"; }
: > "$(gstore)"; spawn_live; KEEP_STATE=1 run_gate
check "a session that still writes: nothing recorded" not test -s "$(gstore)"
# Its own session id: a leftover subagent file of an earlier run can only be newer.
: > "$(gstore)"; printf '%s\n' "7 review sid-sub $old" > "$HOME/.claude/watchloop/spawned/1"
touch -t 202001010000 "$HOME/.claude/projects/p/sid-sub.jsonl"
mkdir -p "$HOME/.claude/projects/p/sid-sub/subagents"; touch "$HOME/.claude/projects/p/sid-sub/subagents/agent-a1.jsonl"
KEEP_STATE=1 run_gate
check "a session waiting on a subagent that still writes: nothing recorded" not test -s "$(gstore)"
: > "$HOME/.claude/agents/agent-1.lock"
finish
