#!/usr/bin/env bash
# lo-spawn.sh: the guard it appends per kind, and the ticket pattern setting.
# Runs a copy of the script with a fake `cca` that records its prompt and
# starts nothing, and a `lo-usage.sh` that records its arguments.
set -u
root=$(cd "$(dirname "$0")/.." && pwd -P)
# One fixed sandbox per checkout, reused by every run, as in lib.sh: its key is
# a short hash of this checkout's path, so two checkouts' runs never share it;
# each run first empties the files the last one left, and deletes nothing.
key=$(printf '%s' "$root" | cksum | awk '{ printf "%08x", $1 }')
base=${TMPDIR:-/tmp}; base=${base%/}/watchloop-tests/$key/spawn-guard
mkdir -p "$base" && T=$(cd "$base" && pwd -P) || exit 1
find "$T" -type f -exec sh -c 'for f do : > "$f"; done' sh {} +
export HOME=$T/home
mkdir -p "$HOME" "$T/skill" "$T/scratch" "$T/repo" "$T/bin"
cp "$root/lo-spawn.sh" "$root/lo-research.sh" "$root/lo-account.sh" "$T/skill/"
cat > "$T/skill/lo-usage.sh" <<EOF
#!/bin/sh
case "\$1" in
  effort) echo "high-\$2" ;;
  brief) echo "Resources: brief for \$2." ;;
  *) echo "\$*" >> "$T/usage" ;;
esac
EOF
# Some machines have no `timeout`; the script only needs it to run the command.
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$T/bin/timeout"
# `lo-research.sh deny` reads the MCP servers from `claude mcp list`: one here,
# or none while $T/no-claude holds anything. The cca stub records the deny list.
printf '#!/bin/sh\n[ -s "%s" ] && exit 1\necho "mail.example: https://mail.example/mcp - ok"\n' "$T/no-claude" > "$T/bin/claude"
# A cca whose watchdog keeps a session that is in a turn installs a
# UserPromptSubmit hook; cca-old is one from before that.
printf '#!/bin/sh\nprintf %%s "$1" > "%s"\nprintf %%s "$*" > "%s"\necho "agent-7 -> somewhere"\n' "$T/prompt" "$T/args" > "$T/bin/cca-old"
{ cat "$T/bin/cca-old"; echo '# hooks: UserPromptSubmit Stop StopFailure'; } > "$T/bin/cca"
chmod +x "$T/skill/lo-usage.sh" "$T/bin/cca" "$T/bin/cca-old" "$T/bin/timeout" "$T/bin/claude"
export PATH="$T/bin:$PATH"
fails=0
not() { ! "$@"; }
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
spawn() {  # spawn <target> <kind> <prompt text> [VAR=value ...]
  local target=$1 kind=$2; printf '%s\n' "$3" > "$T/scratch/p"; shift 3
  : > "$T/prompt"; : > "$T/usage"
  env LO_REPO="$T/repo" LO_BASE=dev LO_SPAWN_PROMPT_ROOT="$T/scratch" CCA_BIN="$T/bin/cca" "$@" \
    bash "$T/skill/lo-spawn.sh" "$target" "$kind" "$T/scratch/p" >/dev/null 2>"$T/err"
}
has() { grep -qF -- "$1" "$T/prompt"; }
not_has() { ! has "$1"; }
default='- Never merge a PR, never push to dev or the default branch, never force-push, never rebase a branch with an open PR. Leave every PR you open a draft, and never change the draft state of a PR you did not open: only the orchestrator promotes.'

for k in review fix rework merge new runbook followups; do
  spawn 12 "$k" "Work on PR #12."
  check "$k: the push rule as before; drafts its own PRs, leaves others' draft state" has "$default"
done
check "the guard says how to report a problem with the task or the environment" \
  has "$T/skill/lo-problem.sh <missing|credential|tool|instructions|other> \"<one line>\""
check "the slot's spawn record holds the target, the kind, the session and the time" \
  grep -qE '^12 followups [0-9A-Fa-f-]+ [0-9]+$' "$HOME/.claude/watchloop/spawned/7"
spawn 12 fix "Work on PR #12." LO_SPAWN_ONLY='ABC-1|123'
check "LO_SPAWN_ONLY: another target gets no agent, also one that is part of an allowed one" \
  test ! -s "$T/prompt" -a -s "$T/err"
spawn 123 fix "Work on PR #123." LO_SPAWN_ONLY='ABC-1|123'
check "LO_SPAWN_ONLY: an allowed target gets its agent" has "Work on PR #123."
spawn 12 restack "Restack the stack, top layer PR #12."
check "restack: the guard allows force-pushing the stack's own layers" has "force-push those layers and nothing else"
check "restack: the guard no longer says never force-push" not_has "never force-push"
check "restack: the guard does not ask for drafts" not_has "Leave every PR you open a draft"
spawn 12 adopt-review "Review the adopted PR #12."
check "adopt-review: never force-push still holds" has "never force-push, never rebase a branch with an open PR"
check "adopt-review: the person's PR keeps its draft state" has "leave its draft state as you found it"
check "adopt-review: not the default line" not_has "$default"

# The resource brief ends the prompt, after the guard, and the effort level
# for the kind goes to cca.
spawn 12 review "Work on PR #12."
check "the brief for the kind is the last line of the prompt" [ "$(tail -n 1 "$T/prompt")" = "Resources: brief for review." ]
check "the effort level for the kind goes to cca" grep -q -- "--effort high-review " "$T/args"
# The prompts and the brief rely on cca keeping a session that is in a turn;
# an older cca ends it mid-turn, so it starts no agent.
spawn 12 review "Work on PR #12." CCA_BIN="$T/bin/cca-old"
check "an older cca starts no agent" [ ! -s "$T/prompt" ]
check "an older cca: the error says to update multiclaude" grep -q "update multiclaude" "$T/err"

# The ticket pattern: LO_SPAWN_TICKET_RE, else LO_PREFIX-<digits>, LO_PREFIX
# being XXX when unset, as in gate.sh.
both_empty="LO_PREFIX= LO_SPAWN_TICKET_RE="
spawn ENG-42 new "Work this ticket." LO_PREFIX=ENG LO_SPAWN_TICKET_RE=
check "LO_PREFIX: a ticket its prompt never names is refused" grep -q "prompt never names ENG-42" "$T/err"
spawn ENG-42 new "Work ticket ENG-42." LO_PREFIX=ENG LO_SPAWN_TICKET_RE=
check "LO_PREFIX: a ticket its prompt names is spawned and tagged" grep -q "^tag [0-9A-Fa-f-]* ENG-42 --kind new$" "$T/usage"
spawn 12 review "Review PR #12 for ENG-42." LO_PREFIX=ENG LO_SPAWN_TICKET_RE=
check "LO_PREFIX: a PR spawn tags the ticket its prompt names" grep -q "^tag [0-9A-Fa-f-]* ENG-42 --kind review --pr 12$" "$T/usage"
spawn OPS-7 new "Work this ticket." LO_PREFIX=ENG LO_SPAWN_TICKET_RE=
check "LO_PREFIX: another prefix is a label, not checked" [ -s "$T/prompt" ]
spawn OPS-7 new "Work this ticket." LO_PREFIX=ENG LO_SPAWN_TICKET_RE='OPS-[0-9]+'
check "LO_SPAWN_TICKET_RE wins over LO_PREFIX" grep -q "prompt never names OPS-7" "$T/err"
spawn OPS-7 new "Work ticket OPS-7." LO_PREFIX= LO_SPAWN_TICKET_RE='OPS-[0-9]+'
check "LO_SPAWN_TICKET_RE alone: the usage tag gets the ticket" grep -q "^tag [0-9A-Fa-f-]* OPS-7 --kind new$" "$T/usage"
spawn ENG-42 new "Work this ticket." $both_empty
check "both empty: a ticket-shaped target is a label, spawned" [ -s "$T/prompt" ]
check "both empty: a label spawn writes no usage tag" not [ -s "$T/usage" ]
spawn 12 review "Review PR #12 for ENG-42." $both_empty
check "both empty: a PR spawn still runs and tags no ticket" grep -q "^tag [0-9A-Fa-f-]* none --kind review --pr 12$" "$T/usage"
spawn 12 review "Review it." $both_empty
check "both empty: a PR prompt must still name its PR" grep -q "prompt never names PR #12" "$T/err"
spawn XXX-5 new "Work this ticket." $both_empty
check "both empty: the placeholder prefix XXX is the ticket prefix, as in gate.sh" grep -q "prompt never names XXX-5" "$T/err"
spawn AxB-1 new "Work this ticket." LO_PREFIX=A.B LO_SPAWN_TICKET_RE=
check "LO_PREFIX is taken literally: A.B does not match AxB-1" [ -s "$T/prompt" ]
spawn A.B-1 new "Work this ticket." LO_PREFIX=A.B LO_SPAWN_TICKET_RE=
check "LO_PREFIX is taken literally: A.B matches A.B-1" grep -q "prompt never names A.B-1" "$T/err"
# The prompts in references/ name ~/.claude/skills/watchloop/; the agent gets the
# folder the skill is installed in, whatever its name.
spawn 12 review "Review PR #12, then run ~/.claude/skills/watchloop/lo-log.sh 12 note x f."
check "the skill's path in a prompt is the folder it is installed in" has "run $T/skill/lo-log.sh 12 note"
check "no ~/.claude/skills/watchloop/ is left in the prompt" not_has "~/.claude/skills/watchloop/"
check "the agent loses the host's servers outside the allowlist" grep -qF 'mcp__mail_example__*' "$T/args"
echo 1 > "$T/no-claude"; : > "$HOME/.claude/watchloop/mcp-servers"
spawn 12 review "Review PR #12."
check "no list of MCP servers: no agent" not [ -s "$T/prompt" ]
check "no list of MCP servers: it says why" grep -q "no deny list" "$T/err"
: > "$T/no-claude"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
