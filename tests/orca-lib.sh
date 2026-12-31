#!/bin/bash
# Sourced by the orca-*.sh tests. A fake `orca` makes real git worktrees of a
# scratch repo and runs the terminal's command; a fake `claude` runs the turn
# hooks as Claude Code does.
. "$(dirname "$0")/lib.sh"
export ORCA_PANE_KEY=pane ORCA_AGENT_PANE=pane ORCA_CALLS=$T/orca-calls CLAUDE_ARGS=$T/claude-args CCA_CALLS=$T/cca-calls PLAN=$T/plan
: > "$CCA_CALLS"

# lib.sh leaves folders named repo* alone, and worktrees need a fresh one.
R=$(mktemp -d "$T/repo-XXXXXX"); REPO=$R/work; export WTS=$R/wts; mkdir -p "$WTS"
git init -q --bare "$R/remote.git"
git init -q "$REPO"; cd "$REPO" || exit 1
git config user.name t; git config user.email t@t.invalid
git checkout -q -b dev; printf '.env\nnode_modules\nbuild\n' > .gitignore
mkdir -p .agents/schedules node_modules/x build
printf -- '---\nschedule: "0 7 * * 1"\ntimezone: Europe/Amsterdam\nmodel: haiku\npermissions:\n  allow:\n    - Bash(git log:*)\n  deny:\n    - Bash(git push:*)\n---\nSay hello.\n' > .agents/schedules/hello.md
git add .gitignore .agents; git commit -qm init; git remote add origin "$R/remote.git"; git push -q -u origin dev
echo 'KEY=x' > .env; echo b > build/b; echo m > node_modules/x/m

cat > "$T/bin/orca" <<'SH'
#!/bin/bash
echo "$*" >> "$ORCA_CALLS"
opt() { local want=$1; shift; while [ $# -gt 0 ]; do [ "$1" = "$want" ] && { printf '%s' "$2"; return; }; shift; done; }
[ ! -e "$WTS/../orca-down" ] || { echo '{"ok":false,"error":{"message":"Orca is not running"}}'; exit 1; }
case "$1 $2" in
  "worktree create")
    # Another spawn takes the mutex, then this one fails.
    [ ! -e "$WTS/../other-claims" ] || { mkdir "$HOME/.claude/agents/.cca-claim"; echo '{"ok":false,"error":{"message":"no room"}}'; exit 1; }
    repo=$(opt --repo "$@"); repo=${repo#path:}; name=$(opt --name "$@")
    git -C "$repo" worktree add -q -b "$name" "$WTS/$name" "$(opt --base-branch "$@")" 2>/dev/null || exit 1
    jq -nc --arg p "$WTS/$name" '{ok: true, result: {worktree: {id: ("id::" + $p), path: $p}}}' ;;
  "worktree rm")
    [ ! -e "$WTS/../no-rm" ] || { echo '{"ok":false,"error":{"message":"Orca is busy"}}'; exit 1; }
    wt=$(opt --worktree "$@"); wt=${wt#id:id::}
    git -C "$wt" worktree remove "$wt" 2>/dev/null && echo '{"ok":true,"result":{}}' \
      || echo '{"ok":false,"error":{"message":"has changes"}}' ;;
  "terminal create")
    wt=$(opt --worktree "$@"); wt=${wt#id:id::}
    [ ! -e "$WTS/../no-deny" ] || unlink "$HOME"/.claude/launchers/orca/agent-*/deny
    if [ ! -e "$WTS/../no-terminal" ]; then
      (cd "$wt" && exec nohup bash -c "$(opt --command "$@")") </dev/null > "$WTS/../terminal.log" 2>&1 &
    fi
    echo '{"ok":true,"result":{"terminal":{"handle":"t1"}}}' ;;
  "terminal close") [ ! -e "$WTS/../slow-close" ] || sleep 6; echo '{"ok":true,"result":{}}' ;;
  "terminal list") echo '{"ok":true,"result":{"terminals":[{"handle":"shell0"}]}}' ;;
  *) echo '{"ok":true,"result":{}}' ;;
esac
SH
# The plan is one word: turn (3 s), job (a 4 s background job after the turn),
# silent (no hook ever runs), again (a second turn), sent-on (a Stop hook made
# it go on: no new prompt, only a tool call).
cat > "$T/bin/claude" <<'SH'
#!/bin/bash
# An account of the accounts test: its folder holds what each command answers.
c=${CLAUDE_CONFIG_DIR:-/nonexistent}
[ "$1 $2" = "auth status" ] && { cat "$c/status.json" 2>/dev/null; exit; }
[ "$1" = -p ] && { jq -nc --rawfile r "$c/usage.txt" '{result: $r}'; exit; }
[ "$1 $2" = "mcp list" ] && [ -s "$c/mcp.txt" ] && { cat "$c/mcp.txt"; exit 0; }
[ "$1 $2" = "mcp list" ] && { echo "mail.example: https://mail.example/mcp - ok"; exit 0; }
printf '%s\n' "$@" > "$CLAUDE_ARGS"; echo "slot=$LO_SLOT" >> "$CLAUDE_ARGS"; echo "pane=${ORCA_PANE_KEY-}${ORCA_AGENT_PANE-}" >> "$CLAUDE_ARGS"
echo "config=${CLAUDE_CONFIG_DIR:-}" >> "$CLAUDE_ARGS"; echo "key=${ANTHROPIC_API_KEY:-}" >> "$CLAUDE_ARGS"; echo "tmp=${CLAUDE_CODE_TMPDIR:-}" >> "$CLAUDE_ARGS"
[ ! -s "$c/swap.json" ] || cp "$c/swap.json" "$c/status.json"
prev=""; for a in "$@"; do [ "$prev" = --settings ] && set=$a; prev=$a; done
hook() { jq -r --arg h "$1" '.hooks[$h][].hooks[].command' "$set" | sh; }
own() { perl -e 'setpgrp(0,0); exec @ARGV' "$@" & }
# The shell Claude Code itself keeps for the whole session.
own /bin/sh -c 'watcher=$!; (read -r _ <&3; kill 0) 2>/dev/null; sleep 60; :'
plan=$(cat "$PLAN"); [ "$plan" = silent ] && { sleep 60; exit; }
env | grep '^GIT_CONFIG_' > "$PLAN.env"
hook UserPromptSubmit
[ ! -s "$c/no-start" ] || exit 0
if [ "$plan" = limit ]; then
  jq -r '.hooks.StopFailure[].hooks[].command' "$set" | while read -r h; do echo '{"error":"rate_limit"}' | sh -c "$h"; done; sleep 60; exit
fi
sleep 3; echo turn-over > "$PLAN.turn"
[ "$plan" = job ] && own /bin/sh -c "sleep 4; echo job-over > '$PLAN.job'; :"
hook Stop
case "$plan" in again|sent-on)
  sleep 1; hook "$([ "$plan" = again ] && echo UserPromptSubmit || echo PreToolUse)"; sleep 6; echo second-over > "$PLAN.job"; hook Stop ;;
esac
sleep 60 & wait
SH
printf '#!/bin/sh\n# UserPromptSubmit --allowlist\necho "$*" >> "$CCA_CALLS"\necho "agent-7 -> $HOME/.claude/agents/agent-7"\n' > "$T/bin/cca"
printf '#!/bin/sh\ncase "$1" in effort) echo high ;; brief) echo "Resources: brief." ;; esac\n' > "$skill/lo-usage.sh"
# macOS has none; the default backend needs it, as in spawn-guard.sh.
printf '#!/bin/sh\nshift\nexec "$@"\n' > "$T/bin/timeout"
chmod +x "$T/bin/timeout" "$T/bin/orca" "$T/bin/claude" "$T/bin/cca" "$skill/lo-usage.sh"
export LO_REPO=$REPO LO_BASE=dev LO_PREFIX=ENG LO_SPAWN_PROMPT_ROOT=$T/scratch LO_ORCA_BIN=$T/bin/orca \
  LO_ORCA_POLL=1 CCA_GRACE=2 CCA_BIN=$T/bin/cca LO_CCA=$T/bin/cca LO_MAX_AGENTS=4
unset CLAUDE_CONFIG_DIR LO_BACKEND LO_SLOT
mkdir -p "$T/scratch"; echo "Work ticket ENG-42." > "$T/scratch/p"
U=0A1B2C3D-0000-4000-8000-000000000001

fresh() { runs=$((runs + 1)); export HOME=$R/home$runs; mkdir -p "$HOME/.claude/agents"; O=$HOME/.claude/launchers/orca
  jq -nc --arg r "$REPO" '{projects: {($r): {hasTrustDialogAccepted: true}}}' > "$HOME/.claude.json"
  : > "$ORCA_CALLS"; : > "$CLAUDE_ARGS"; : > "$PLAN.turn"; : > "$PLAN.job"; echo "${1:-turn}" > "$PLAN"; }
raw() { OUT=$(cd "$REPO" && "$skill/lo-orca-spawn.sh" "$@" 2>&1); }
spawn() { OUT=$(env "$@" bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" 2>&1); }
untouched() { [ ! -s "$ORCA_CALLS" ] && [ ! -s "$CLAUDE_ARGS" ] && [ ! -e "$HOME/.claude/agents/agent-1.lock" ]; }
says() { grep -qF -- "$1" <<<"$OUT"; }
arg() { grep -qxF -- "$1" "$CLAUDE_ARGS"; }
lock() { cat "$HOME/.claude/agents/agent-1.lock" 2>/dev/null; }
held() { local p; p=$(lock); [ -n "$p" ] && kill -0 "$p" 2>/dev/null; }
until_ok() { local n=$1; shift; while [ "$n" -gt 0 ]; do "$@" && return 0; sleep 0.5; n=$((n - 1)); done; return 1; }
free() { [ ! -e "$HOME/.claude/agents/agent-1.lock" ]; }
wt() { cat "$O"/agent-1-*/worktree; }
# as_agent <git arguments…>: git in the worktree, as the agent there runs it.
as_agent() { (set -a; while IFS= read -r l; do export "$l"; done < "$PLAN.env"; OUT=$(git -C "$W" "$@" 2>&1); r=$?; printf '%s' "$OUT" > "$T/git-out"; exit $r); }
git_says() { grep -qF -- "$1" "$T/git-out"; }
sweep() { OUT=$("$skill/lo-orca-spawn.sh" --sweep 2>&1); }
