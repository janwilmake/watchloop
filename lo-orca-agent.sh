#!/usr/bin/env bash
# lo-orca-agent.sh <run folder> — run one agent, inside the Orca terminal that
# lo-orca-spawn.sh opened for it. Never call it by hand.
#
# It holds the slot's lock, copies the ignored files the worktree lacks, and
# runs `claude` with the limits in the run folder. It ends the session once the
# agent stopped talking, had no background work and stayed quiet for CCA_GRACE
# seconds, and never while a turn is in progress. The rules are those of `cca`,
# with one difference: past CCA_MAX_BUSY a turn that still writes goes on, and
# only a turn that wrote nothing for LO_HUNG_MIN minutes is ended.
set -u
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
run=${1:?usage: lo-orca-agent.sh <run folder>}
refuse() { echo "lo-orca-agent: $*" >&2; printf '%s\n' "$*" > "$run/refused"; exit 1; }
[ -s "$run/env" ] && [ -s "$run/prompt" ] || { echo "lo-orca-agent: no run in $run" >&2; exit 1; }
# shellcheck disable=SC1091
. "$run/env"
# The spawn may have given up already; then this terminal starts nothing.
mkdir "$run/claimed" 2>/dev/null || { echo "lo-orca-agent: this start was given up"; exit 1; }
echo $$ > "$lock"; echo $$ > "$run/pid"
MARK="/tmp/lo-orca-$(id -u)-$name.stop" TURN="/tmp/lo-orca-$(id -u)-$name.turn"
watchdog=""
release() {
  [ -z "$watchdog" ] || kill "$watchdog" 2>/dev/null
  for f in "$MARK" "$TURN"; do [ ! -f "$f" ] || unlink "$f"; done
  [ "$(cat "$lock" 2>/dev/null)" != "$$" ] || unlink "$lock"
}
trap release EXIT
trap 'exit 129' HUP; trap 'exit 130' INT; trap 'exit 143' TERM
wt=$(cat "$run/worktree" 2>/dev/null) && cd "$wt" || refuse "no worktree"

# --- the limits, checked again where they are used --------------------------
args=(--model "${model:-opus}" --session-id "$sid")
[ -z "$effort" ] || args+=(--effort "$effort")
hook() { jq -nc --arg c "$1" '[{hooks: [{type: "command", command: $c}]}]'; }
base='{}'
case "$mode" in
  deny)
    deny=$(cat "$run/deny" 2>/dev/null); [ -n "$deny" ] || refuse "the deny list is gone"
    # The `=` matters: without it the flag takes the prompt as well.
    args+=(--dangerously-skip-permissions "--disallowedTools=$deny") ;;
  allowlist)
    base=$(jq -c 'select((.permissions.allow | type == "array") and (.permissions.deny | type == "array"))' "$run/allowlist.json" 2>/dev/null)
    [ -n "$base" ] || refuse "the allowlist is gone"
    args+=(--permission-mode dontAsk) ;;
  *) refuse "unknown permission mode '$mode'" ;;
esac
# A turn starts with UserPromptSubmit, also when finished background work wakes
# the agent, and ends with Stop, or StopFailure on an API error. So $TURN is
# there exactly while the agent works. claude reads one --settings, so the
# hooks and the allowlist go into one file.
jq -n --argjson a "$base" --argjson s "$(hook "touch $TURN")" --argjson e "$(hook "touch $MARK; rm -f $TURN")" '
  {UserPromptSubmit: $s, Stop: $e, StopFailure: $e} as $h
  | $a | reduce ($h | keys[]) as $k (.; .hooks[$k] = ((.hooks[$k] // []) + $h[$k]))' > "$run/settings.json" \
  && [ -s "$run/settings.json" ] || refuse "no settings file"
args+=(--settings "$run/settings.json")
# --chrome needs a Chrome, which a headless server lacks.
if [ "$(uname -s)" = Darwin ]; then args+=(--chrome); copy=(cp -Rc)
else
  copy=(cp -a --reflink=auto)
  for c in google-chrome chromium chromium-browser; do type -P "$c" >/dev/null && { args+=(--chrome); break; }; done
fi
type -P claude >/dev/null || refuse "no claude on this terminal's PATH"

# --- the ignored files a worktree lacks --------------------------------------
# What a clone of the checkout would hold besides git's files: .env, generated
# code, local settings. Build output is left out, and node_modules is a link to
# the checkout's. A file that fails to copy is a warning, not a limit.
echo "$name: copying the ignored files of $repo"
: > "$run/links"
while IFS= read -r -d '' f; do
  f=${f%/}
  case "/$f/" in */build/*|*/.react-router/*|*/coverage/*|*/.DS_Store/*|*/.claude/worktrees/*) continue ;; esac
  { [ ! -e "$f" ] && [ ! -L "$f" ]; } || continue
  mkdir -p "$(dirname "$f")"
  if [ "$(basename "$f")" = node_modules ]; then
    ln -s "$repo/$f" "$f" && printf '%s\n' "$f" >> "$run/links"
  else
    "${copy[@]}" "$repo/$f" "$f" 2>/dev/null || cp -R "$repo/$f" "$f" || echo "$name: could not copy $f"
  fi
done < <(git -C "$repo" ls-files -z --others --ignored --exclude-standard --directory)

# The account and the MCP servers the deny list was made for are those of the
# session that spawned this agent, so the agent gets the same config folder.
if [ -n "$config" ]; then export CLAUDE_CONFIG_DIR="$config"; else unset CLAUDE_CONFIG_DIR; fi
export LO_SLOT="$slot" TEST_WORKERS="$workers"

# --- end the session after its last turn ------------------------------------
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }
low=$(printf '%s' "$sid" | tr 'A-Z' 'a-z')
sessions=("${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects)
# busy <claude pid>: why it is not done, or nothing. A command of the Bash tool
# or a Monitor runs in a shell in a process group of its own; an MCP server
# stays in claude's group. A background subagent leaves no process: claude
# writes how many still run into the transcript at the end of each turn.
busy() {
  [ -e "$TURN" ] && echo "a turn in progress"
  # Claude Code keeps one such shell of its own for the whole session, around a
  # git process that ends with claude's end of a pipe. Only that exact text is
  # left out: an unknown shell keeps the session, which costs a slot, not work.
  ps -A -ww -o pid= -o ppid= -o pgid= -o command= | awk -v c="$1" '
    $2 == c && $1 == $3 && $4 ~ /(^|\/)-?(ba|z|da|k)?sh$/ && !index($0, "watcher=$!; (read -r _ <&3; kill 0)") {
      print "shell job, process group " $3 }'
  local t
  for t in "$sessions"/*/{"$sid","$low"}.jsonl; do
    [ -f "$t" ] || continue
    grep '"subtype":"turn_duration"' "$t" | tail -1 | grep -o '"pendingBackgroundAgentCount":[1-9][0-9]*' | sed 's/.*:/background agents: /'
    break
  done
  return 0
}
# writes: a session file, or one of its subagents', changed in the last
# LO_HUNG_MIN minutes: the turn is alive, however long it takes.
writes() {
  local t m now; now=$(date +%s)
  for t in "$sessions"/*/{"$sid","$low"}.jsonl "$sessions"/*/{"$sid","$low"}/subagents/*.jsonl; do
    m=$(mtime "$t") && [ $(( now - m )) -lt $(( hung_min * 60 )) ] && return 0
  done
  return 1
}
watch() {
  local born now cpid why t0 quiet g groups
  born=$(date +%s); t0="" quiet=$born
  # finish <message>: end the session and the background work it left.
  finish() {
    echo "$1" > "$run/ended"
    groups=$(busy "$cpid" | sed -n 's/^shell job, process group //p')
    kill "$cpid" 2>/dev/null
    for g in $groups; do kill -- -"$g" 2>/dev/null; done
    sleep 15; kill -9 "$cpid" 2>/dev/null
    exit 0
  }
  while sleep "${LO_ORCA_POLL:-5}"; do
    cpid=$(cat "$run/claude.pid" 2>/dev/null); [ -n "$cpid" ] || continue
    kill -0 "$cpid" 2>/dev/null || exit 0
    now=$(date +%s)
    if [ ! -e "$MARK" ]; then
      # Neither hook ran: a prompt nobody answers, or hooks that never loaded.
      if [ ! -e "$TURN" ] && [ $(( now - born )) -ge "$start_max" ]; then
        printf 'no turn in %ss: Claude Code waits at a prompt, or its hooks did not load\n' "$start_max" > "$run/refused"
        (cd / && "$here/lo-problem.sh" tool "agent-$slot never started its turn in ${start_max}s and was ended" --slot "$slot") >/dev/null 2>&1
        finish "$name never started its turn. Session ended."
      fi
      if [ $(( now - born )) -ge "$max_busy" ] && ! writes; then
        finish "$name had not stopped talking ${max_busy}s after it started and writes nothing (CCA_MAX_BUSY). Session ended."
      fi
      continue
    fi
    # The mark moves each time the agent stops talking, also when it stops to
    # wait for its own work: every move starts the quiet time again.
    [ "$t0" = "$(mtime "$MARK")" ] || { t0=$(mtime "$MARK"); quiet=$now; }
    why=$(busy "$cpid")
    if [ -n "$why" ]; then
      quiet=$now
      [ $(( now - t0 )) -ge "$max_busy" ] || continue
      [ -e "$TURN" ] && writes && continue
      finish "$name still had work ${max_busy}s after it last stopped talking (CCA_MAX_BUSY). Session ended. Still running: $(echo $why)"
    fi
    [ $(( now - quiet )) -ge "$grace" ] || continue
    finish "$name finished, and nobody replied for ${grace}s. Session ended."
  done
}
for f in "$MARK" "$TURN"; do [ ! -e "$f" ] || unlink "$f"; done
watch &
watchdog=$!

# claude stays in the foreground, for the terminal; its pid is known because
# this shell becomes it.
# shellcheck disable=SC2016
bash -c 'echo $$ > "$1"; shift; exec claude "$@"' _ "$run/claude.pid" "${args[@]}" "$(cat "$run/prompt")"
code=$?
cat "$run/ended" 2>/dev/null || echo "$name: claude ended with code $code"
exit 0
