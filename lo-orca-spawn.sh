#!/usr/bin/env bash
# lo-orca-spawn.sh — start one agent in an Orca worktree and an Orca terminal.
#
#   lo-orca-spawn.sh "<prompt>" --non-interactive --session-id <uuid>
#                    (--dangerously-skip-permissions --disallowedTools=<list> | --allowlist <settings.json>)
#                    [--model <model>] [--effort <level>] [--account <name>]
#   lo-orca-spawn.sh --sweep     settle the worktrees of agents that ended; one line per worktree
#
# `LO_BACKEND=orca` makes lo-spawn.sh, lo-schedule.sh and lo-research.sh call
# this script where they call `cca` otherwise. It keeps what they and the gate
# rely on: the last line is `agent-N -> <folder>`, the slot is held by
# ~/.claude/agents/agent-N.lock with the pid of a live process, and the slots
# are the ones `cca` counts, so both can run on one machine.
#
# It fails closed. It takes only the flags above, so a limit it does not know
# is refused, never dropped; an agent without a deny list or an allowlist does
# not start; and lo-orca-agent.sh, which runs in the terminal, checks again.
#
# A worktree is removed after its agent ended, and only when it is clean, every
# commit is on a remote and no copied file such as .env was changed. Any other one is kept, and reported once. There
# is no --force anywhere: Orca itself refuses a worktree with changes, but it
# does remove one with commits nobody pushed, so that check is here.
#
# State: one folder per agent, ~/.claude/launchers/orca/<worktree name>/.
# The turn hooks (UserPromptSubmit, Stop, StopFailure) are in lo-orca-agent.sh.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
die() { echo "lo-orca-spawn: $*" >&2; exit 1; }
# shellcheck disable=SC1091
[ -f "$here/.env" ] && . "$here/.env"
BASE=${LO_BASE:-dev}
A="$HOME/.claude/agents"
RUNS="$HOME/.claude/launchers/orca"

# On Linux `orca` is GNOME's screen reader; Orca's CLI is `orca-ide` there.
if [ -n "${LO_ORCA_BIN:-}" ]; then ORCA=$LO_ORCA_BIN
elif [ "$(uname -s)" = Linux ]; then ORCA=orca-ide
else ORCA=orca; fi

# limit <seconds> <command…>: macOS has no `timeout`; perl is on both.
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
# The slots, the locks and the checkout are on this machine, so the Orca must
# be too: a selected remote server would get a worktree nobody here can see.
orca_cli() { limit "${LO_ORCA_TIMEOUT:-40}" env -u ORCA_ENVIRONMENT -u ORCA_PAIRING_CODE -u ORCA_REMOTE_PAIRING "$ORCA" "$@" </dev/null; }
# orca_json <command…>: its JSON in $reply; false, with $why, when it failed.
orca_json() {
  local rc=0
  reply=$(orca_cli "$@" --json 2>/dev/null) || rc=$?
  [ "$(jq -r '.ok // false' <<<"$reply" 2>/dev/null)" = true ] && return 0
  why=$(jq -r '.error.message // empty' <<<"$reply" 2>/dev/null) || why=""
  [ -n "$why" ] || why="exit $rc and no answer: is Orca running?"
  return 1
}
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || date +%s; }
live() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }
get() { cat "$1/$2" 2>/dev/null || true; }

# --- settle the agents that ended -------------------------------------------
# unsafe <worktree> [run]: why it must stay, or nothing when it may go. A git
# command that fails is a reason too.
unsafe() {
  local dirty ahead left out="" sum f n=0 sha from tip own=()
  # The local settings are the wrapper's; a change to them counts below.
  [ ! -s "${2:-/nonexistent}/local.json" ] || own=(-- . ':(exclude).claude/settings.local.json')
  dirty=$(git -C "$1" status --porcelain --untracked-files=all ${own[@]+"${own[@]}"} 2>/dev/null) || { echo "git cannot read it"; return; }
  # HEAD, and what the agent switched away from: a commit made on no branch is
  # held by nothing else once the worktree and its reflog are gone. A branch
  # counts as it is now, since the agent can have come back to amend or rebase
  # it, and not at all while it is where it was before the agent.
  left=""
  while read -r sha from; do
    tip=$(git -C "$1" rev-parse -q --verify "refs/heads/$from" 2>/dev/null) || tip=$sha
    grep -qxF -- "$tip refs/heads/$from" "${2:-/nonexistent}/tips" 2>/dev/null || left="$left $tip"
  done < <(git -C "$1" reflog show --format='%H %gs' HEAD 2>/dev/null | awk 'was != "" { print $1, was; was = "" } $2 == "checkout:" { was = $5 }' | sort -u)
  # shellcheck disable=SC2086
  ahead=$(git -C "$1" rev-list HEAD $left --not --remotes 2>/dev/null) || { echo "git cannot read its commits"; return; }
  [ -z "$dirty" ] || out="$(wc -l <<<"$dirty" | tr -d ' ') changed or new file(s)"
  [ -z "$ahead" ] || out="$out${out:+, }$(wc -l <<<"$ahead" | tr -d ' ') commit(s) not pushed"
  # The files git ignores that were copied in, .env first of all.
  while IFS=$'\t' read -r sum f; do
    [ -n "$f" ] && [ -f "$1/$f" ] && [ "$(cksum < "$1/$f")" != "$sum" ] && n=$((n + 1))
  done < <(get "${2:-/nonexistent}" copied)
  [ "$n" = 0 ] || out="$out${out:+, }$n changed file(s) that git ignores"
  printf '%s' "$out"
}
# remove <run> <worktree> <id>: Orca refuses a folder with a file git counts as
# new, and the wrapper's local settings can be one. They come back when it stays.
remove() {
  local f="$2/.claude/settings.local.json"
  [ ! -s "$1/local.json" ] || unlink "$f" 2>/dev/null || true
  orca_json worktree rm --worktree "id:$3" && return 0
  [ ! -s "$1/local.json" ] || [ ! -d "$2" ] || cp "$1/local.json" "$f" 2>/dev/null || true
  return 1
}
# forget <run>: drop its state, once its worktree is gone.
forget() {
  local f
  for f in "$1"/hooks/* "$1"/*; do [ ! -L "$f" ] && [ ! -f "$f" ] || unlink "$f"; done
  rmdir "$1/hooks" 2>/dev/null || true
  rmdir "$1/claimed" 2>/dev/null || true
  rmdir "$1" 2>/dev/null || true
}
# started_by <run folder>: the processes that carry this agent's mark in their
# environment: what it left running, such as a dev server, and never an editor
# a person opened on its folder. macOS hides the environment of its own
# programs (/bin/sh, /bin/sleep), so those are left alone.
started_by() {
  local f
  if [ -d /proc/self ]; then
    for f in /proc/[0-9]*/environ; do
      tr '\0' '\n' < "$f" 2>/dev/null | grep -qxF "LO_ORCA_RUN=$1" && f=${f%/environ} && echo "${f#/proc/}"
    done 2>/dev/null
  else
    # `-E` puts the environment behind the arguments; a mark that is in the
    # arguments themselves is not one.
    { ps -A -ww -o pid=,command= | sed 's/^/A /'; ps -A -ww -E -o pid=,command= | sed 's/^/E /'; } | awk -v m=" LO_ORCA_RUN=$1 " '
      index($0 " ", m) { if ($1 == "A") args[$2] = 1; else if (!($2 in args)) print $2 }'
  fi
  return 0
}
# busy_git <worktree>: a merge, rebase or the like stopped half way.
busy_git() {
  local f
  for f in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-merge rebase-apply BISECT_LOG; do
    [ ! -e "$(git -C "$1" rev-parse --path-format=absolute --git-path "$f" 2>/dev/null)" ] || return 0
  done
  return 1
}
sweep() {
  local run name slot pid wt id repo reason branch pids link tries
  for run in "$RUNS"/*/; do
    run=${run%/}; [ -s "$run/slot" ] || continue
    [ ! -e "$run/kept" ] || { [ -d "$(get "$run" worktree)" ] || forget "$run"; continue; }
    name=$(basename "$run"); slot=$(get "$run" slot); pid=$(get "$run" pid)
    if [ -n "$pid" ]; then ! live "$pid" || continue
    # No pid yet: a spawn on its way, or one that died before the terminal ran.
    elif [ $(( $(date +%s) - $(mtime "$run/slot") )) -lt 300 ]; then continue
    # Take the start away from a terminal that would still come up. A claim
    # as old as this with no pid is one of a start that failed, or of an
    # earlier sweep that Orca refused.
    else mkdir "$run/claimed" 2>/dev/null || [ $(( $(date +%s) - $(mtime "$run/claimed") )) -ge "${LO_ORCA_CLAIM_MAX:-300}" ] || continue; fi
    wt=$(get "$run" worktree); id=$(get "$run" id); repo=$(get "$run" repo)
    [ -n "$wt" ] && [ -d "$wt" ] || { forget "$run"; continue; }
    # What the agent left running.
    pids=$(started_by "$run")
    # shellcheck disable=SC2086
    [ -z "$pids" ] || { kill $pids 2>/dev/null || true; sleep 1; echo "reaped $name"; }
    # The links to node_modules are ours, and git counts them as new files.
    while IFS= read -r link; do
      [ -n "$link" ] && [ -L "$wt/$link" ] && unlink "$wt/$link"
    done < <(get "$run" links)
    branch=$(git -C "$wt" branch --show-current 2>/dev/null || true)
    reason=$(unsafe "$wt" "$run")
    if [ -z "$reason" ]; then
      if remove "$run" "$wt" "$id"; then
        # The agent's own branch, never one that was there before it. `-d`
        # refuses a branch whose commits its upstream does not have.
        if [ -n "$branch" ] && ! grep -qxF -- "$branch" "$run/branches"; then
          git -C "$repo" branch -q -d "$branch" >/dev/null 2>&1 || true
        fi
        forget "$run"; echo "removed worktree $name"; continue
      fi
      # Orca may be closed or busy: try again on the next sweeps, then keep it.
      tries=$(( $(get "$run" tries | grep -E '^[0-9]+$' || echo 0) + 1 )); echo "$tries" > "$run/tries"
      [ "$tries" -ge 5 ] || continue
      reason="Orca did not remove it: $why"
    fi
    # A branch is checked out in one worktree at a time, so a kept worktree
    # lets go of it: HEAD stays on the same commit, and no file changes. Not in
    # the middle of a merge, which that would forget.
    if [ -n "$branch" ]; then
      if busy_git "$wt"; then reason="$reason, in the middle of a merge or rebase"
      else git -C "$wt" checkout -q --detach 2>/dev/null || true; fi
    fi
    printf '%s\n' "$reason" > "$run/kept"
    orca_json worktree set --worktree "id:$id" --comment "watchloop kept this: $reason${branch:+ (branch $branch)}" || true
    (cd / && "$here/lo-problem.sh" other "agent-$slot ended and its worktree $name was kept: $reason${branch:+, branch $branch}" \
      --slot "$slot") >/dev/null 2>&1 || true
    echo "kept worktree $wt: $reason${branch:+ (branch $branch)}"
  done
}
if [ "${1:-}" = --sweep ]; then
  [ $# -eq 1 ] || die "--sweep takes no arguments"
  [ -d "$RUNS" ] || exit 0
  # One sweep at a time; a lock left by one that died goes after 5 minutes.
  if ! mkdir "$RUNS/.sweep" 2>/dev/null; then
    [ $(( $(date +%s) - $(mtime "$RUNS/.sweep") )) -gt 300 ] && rmdir "$RUNS/.sweep" 2>/dev/null
    exit 0
  fi
  trap 'rmdir "$RUNS/.sweep" 2>/dev/null || true' EXIT
  sweep
  exit 0
fi

# --- read the flags ----------------------------------------------------------
[ $# -ge 1 ] || { sed -n '4,8p' "$0" >&2; exit 1; }
prompt=$1; shift
[ -n "$prompt" ] || die "empty prompt"
allowlist="" deny="" skip=0 unattended=0 model="" effort="" sid="" account=""
while [ $# -gt 0 ]; do
  case "$1" in
    --non-interactive) unattended=1; shift; continue ;;
    --dangerously-skip-permissions) skip=1; shift; continue ;;
    --disallowedTools=*) deny=${1#*=}; shift; continue ;;
    --allowlist|--model|--effort|--session-id|--account) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value" ;;
    *) die "unknown flag '$1': no agent starts with a limit this script cannot pass on" ;;
  esac
  case "$1" in
    --allowlist) allowlist=$2 ;; --model) model=$2 ;; --effort) effort=$2 ;; --session-id) sid=$2 ;; --account) account=$2 ;;
  esac
  shift 2
done
[ "$unattended" = 1 ] || die "only --non-interactive agents run here"
[[ "$sid" =~ ^[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}$ ]] || die "needs --session-id <uuid>"
if [ -n "$allowlist" ]; then
  [ "$skip" = 0 ] && [ -z "$deny" ] || die "--allowlist sets the permissions itself: no other permission flag goes with it"
  jq -e '(.permissions.allow | type == "array") and (.permissions.deny | type == "array")' "$allowlist" >/dev/null 2>&1 \
    || die "$allowlist is not a settings file with permissions.allow and permissions.deny"
else
  [ "$skip" = 1 ] && [ -n "$deny" ] || die "no deny list and no allowlist, so no agent"
fi

# With accounts on this host each agent names one, and it is checked here, in
# the terminal before claude starts, and in the session before its first word.
if [ -n "$account" ]; then
  why=$("$here/lo-account.sh" check "$account" 2>&1) || die "${why#lo-account: }"
  code=$("$here/lo-account.sh" env "$account") && eval "$code" || die "no environment for account $account"
else
  on=0; "$here/lo-account.sh" on || on=$?
  [ "$on" != 0 ] || die "this host has accounts, and no --account was given"
  [ "$on" = 10 ] || die "nobody knows which accounts this host has (lo-account.sh: $on), so no agent"
fi

repo=$(git rev-parse --show-toplevel 2>/dev/null) || die "$PWD is not a git checkout"
repo=$(cd "$repo" && pwd -P)
type -P "$ORCA" >/dev/null || die "no Orca CLI '$ORCA' (LO_ORCA_BIN names another one)"
git -C "$repo" rev-parse -q --verify "refs/remotes/origin/$BASE" >/dev/null || die "$repo has no origin/$BASE"
# Claude Code asks once per repository whether to trust it, for all its
# worktrees, also when a folder above the repository is trusted. Nobody is
# there to answer, so an unasked question stops here.
config=${CLAUDE_CONFIG_DIR:-}
main=$(dirname "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)")
jq -e --arg r "$main" '.projects[$r].hasTrustDialogAccepted == true' \
  "${config:-$HOME}/.claude.json" >/dev/null 2>&1 \
  || die "Claude Code does not trust $main yet${account:+ on account $account}: run \`${account:+CLAUDE_CONFIG_DIR='${config:-$HOME/.claude}' }claude\` there once and accept"

# --- take a slot -------------------------------------------------------------
# The same mutex and locks as `cca`: see the comments there.
mkdir -p "$A" "$RUNS"; chmod 700 "$RUNS"
mutex="$A/.cca-claim" held=""
for _ in $(seq 1 200); do
  if err=$(mkdir "$mutex" 2>&1); then held=1; break; fi
  case "$err" in *"File exists"*) ;; *) die "cannot claim a slot: $err" ;; esac
  [ $(( $(date +%s) - $(mtime "$mutex") )) -gt 30 ] && rmdir "$mutex" 2>/dev/null || true
  sleep 0.05
done
[ -n "$held" ] || die "could not acquire $mutex"
# Only the holder gives it back: once released, it can be another spawn's.
release() { [ -z "$held" ] || rmdir "$mutex" 2>/dev/null || true; held=""; }
trap release EXIT
slots=${LO_MAX_AGENTS:-0}; [[ "$slots" =~ ^[1-9][0-9]*$ ]] || slots=${CCA_SLOTS:-16}
[[ "$slots" =~ ^[1-9][0-9]*$ ]] || slots=16
slot="" others=0
for n in $(seq 1 "$slots"); do
  lock="$A/agent-$n.lock"
  if [ -e "$A/agent-$n/.cca-lock" ]; then others=$((others + 1)); continue; fi
  if [ -e "$lock" ]; then
    pid=$(cat "$lock" 2>/dev/null || true)
    if live "$pid" || { [ -z "$pid" ] && [ $(( $(date +%s) - $(mtime "$lock") )) -lt 120 ]; }; then
      others=$((others + 1)); continue
    fi
  fi
  [ -n "$slot" ] || slot=$n
done
[ -n "$slot" ] || die "all $slots slots busy"
lock="$A/agent-$slot.lock"
: > "$lock"
label=$(printf '%s' "${LO_SPAWN_LABEL:-agent}" | tr 'A-Z' 'a-z' | tr -cs 'a-z0-9' '-' | cut -c1-30)
label=${label#-}; label=${label%-}
name="agent-$slot-${label:-agent}-$(date +%m%d%H%M%S)"
run="$RUNS/$name"

# undo: nothing started. Give everything back; the worktree is minutes old
# and holds no work, and goes the way of every other one, without --force.
id="" wt="" term=""
undo() {
  trap - EXIT HUP INT TERM
  release
  # Whoever makes `claimed` owns the start. When the terminal has it and still
  # runs, the agent is there, also when the caller's time ran out: say so, or
  # the caller sends a second one. When it ended, the sweep settles it.
  if [ -d "$run" ] && ! mkdir "$run/claimed" 2>/dev/null; then
    [ ! -s "$run/refused" ] && live "$(cat "$lock" 2>/dev/null || true)" || exit 1
    echo "agent-$slot -> $wt"; exit 0
  fi
  [ -z "$term" ] || orca_json terminal close --terminal "$term" || true
  if [ -n "$id" ] && [ -z "$(unsafe "$wt" "$run")" ] && remove "$run" "$wt" "$id"; then forget "$run"; fi
  [ -n "$id" ] || [ ! -d "$run" ] || forget "$run"
  [ -s "$lock" ] || unlink "$lock" 2>/dev/null || true
  exit 1
}
trap undo EXIT HUP INT TERM
release
mkdir -m 700 "$run"
# The order matters to the sweep: without `slot` it leaves the folder alone.
printf '%s' "$prompt" > "$run/prompt"
# The stash is shared with the main checkout, and a pop there takes a person's.
[ -z "$deny" ] || deny="$deny,Bash(git stash:*),Bash(git -C * stash*)"
printf '%s' "$deny" > "$run/deny"
[ -z "$allowlist" ] || jq -c . "$allowlist" > "$run/allowlist.json"
printf '%s\n' "$repo" > "$run/repo"
git -C "$repo" for-each-ref --format='%(refname:short)' refs/heads > "$run/branches"
git -C "$repo" for-each-ref --format='%(objectname) %(refname)' refs/heads > "$run/tips"
# No agent pushes to these: the base branch and the repository's default one.
# A checkout without origin/HEAD asks the remote; no answer: both usual names.
main_ref=$(git -C "$repo" symbolic-ref -q refs/remotes/origin/HEAD | sed 's|^refs/remotes/origin/|refs/heads/|') || main_ref=""
[ -n "$main_ref" ] || main_ref=$(limit 20 git -C "$repo" ls-remote --symref origin HEAD 2>/dev/null </dev/null | sed -n 's/^ref: \(refs\/heads\/[^[:space:]]*\)[[:space:]]*HEAD$/\1/p') || main_ref=""
printf '%s\n' "refs/heads/$BASE" ${main_ref:-refs/heads/main refs/heads/master} | sort -u > "$run/protected"

# Share the cores between the agents' test runners, as `cca` does.
cores=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
workers=$(( (cores - 2) / (others + 1) ))
[ "$workers" -ge 1 ] || workers=1; [ "$workers" -le 4 ] || workers=4
{
  for v in slot name lock model effort sid config repo account; do printf '%s=%q\n' "$v" "${!v}"; done
  printf 'mode=%q\n' "$([ -n "$allowlist" ] && echo allowlist || echo deny)"
  printf 'workers=%q\ngrace=%q\nmax_busy=%q\nstart_max=%q\nhung_min=%q\n' "${CCA_TEST_WORKERS:-$workers}" \
    "${CCA_GRACE:-120}" "${CCA_MAX_BUSY:-7200}" "${LO_ORCA_START_MAX:-180}" "${LO_HUNG_MIN:-45}"
} > "$run/env"

# --- the worktree, then the terminal ----------------------------------------
limit 20 git -C "$repo" fetch -q origin "$BASE" 2>/dev/null </dev/null || true
orca_json worktree create --repo "path:$repo" --name "$name" --no-parent --base-branch "origin/$BASE" \
  --setup skip --comment "watchloop agent-$slot: ${LO_SPAWN_LABEL:-agent}${account:+ on $account}" || die "no worktree: $why"
id=$(jq -r '.result.worktree.id // empty' <<<"$reply"); wt=$(jq -r '.result.worktree.path // empty' <<<"$reply")
[ -n "$id" ] && [ -d "$wt" ] || die "Orca named no worktree"
# On record before anything else can fail, so that the sweep finds it.
printf '%s\n' "$id" > "$run/id"; printf '%s\n' "$wt" > "$run/worktree"; printf '%s\n' "$slot" > "$run/slot"
[ "$(git -C "$wt" rev-parse --path-format=absolute --git-common-dir)" = "$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)" ] \
  || die "$wt is not a worktree of $repo"
# The agent makes its own branch. The one Orca made goes, or each run leaves one.
made=$(git -C "$wt" branch --show-current)
if [ -n "$made" ] && ! grep -qxF -- "$made" "$run/branches"; then
  git -C "$wt" checkout -q --detach && git -C "$wt" branch -q -d "$made" >/dev/null 2>&1 || true
fi
: > "$lock"   # a fresh date: an empty lock older than 2 minutes reads as debris

first=$(orca_cli terminal list --worktree "id:$id" --json 2>/dev/null | jq -r '.result.terminals[]?.handle' 2>/dev/null || true)
# --keep-open: a terminal opened from an Orca worker closes with that worker,
# and the agent outlives the tick that started it. `exec` leaves no shell
# between the terminal and the wrapper, so closing the terminal ends the agent.
orca_json terminal create --worktree "id:$id" --title "agent-$slot ${LO_SPAWN_LABEL:-}${account:+ [$account]}" --keep-open \
  --command "exec /bin/bash $(printf '%q %q' "$here/lo-orca-agent.sh" "$run")" || die "no terminal: $why"
term=$(jq -r '.result.terminal.handle // empty' <<<"$reply"); printf '%s\n' "$term" > "$run/terminal"
for _ in $(seq 1 "${LO_ORCA_START_WAIT:-30}"); do
  [ ! -s "$run/refused" ] || die "the agent did not start: $(cat "$run/refused")"
  [ ! -s "$run/claude.pid" ] || break
  sleep 1
done
if [ ! -s "$run/claude.pid" ]; then
  # Copying the ignored files can take longer; a held lock says it runs.
  live "$(cat "$lock" 2>/dev/null || true)" || die "the terminal never started the agent"
elif [ -n "$account" ]; then
  # The session's own check comes before the model sees the prompt. A slow start
  # is no refusal: the check still stops the agent later.
  for _ in $(seq 1 "${LO_ORCA_START_WAIT:-30}"); do
    [ ! -s "$run/refused" ] || die "the agent was stopped: $(cat "$run/refused")"
    [ ! -s "$run/account-ok" ] || break
    sleep 1
  done
fi
# The answer first: a caller whose time runs out below would else take a
# running agent for one that never started, and send a second.
echo "agent-$slot -> $wt"
trap - EXIT HUP INT TERM
# Orca opens a plain shell in every new worktree; nobody needs it here.
for t in $first; do orca_json terminal close --terminal "$t" || true; done
