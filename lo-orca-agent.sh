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
MARK="$run/stop" TURN="$run/turn"
watchdog=""
release() {
  [ -z "$watchdog" ] || kill "$watchdog" 2>/dev/null
  for f in "$MARK" "$TURN"; do [ ! -f "$f" ] || unlink "$f"; done
  # The temp folder of an agent in the sandbox.
  local t; t=$(cat "$run/tmp" 2>/dev/null)
  case "$t" in */tmp/lo.??????) rm -rf -- "$t" ;; esac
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
# there exactly while the agent works. A Stop hook of the user or the repo can
# send the agent on without a new prompt, so a tool call sets it again.
# claude reads one --settings, so the
# hooks and the allowlist go into one file.
# On a named account the session checks its own login before each prompt, and a
# turn that ends on a limit or a dead login is reported.
inside='[]' failed='[]' merge='[]'
# A coding agent does not merge. Its deny list stops the plain forms; this reads
# the command. One on an allowlist has nothing else to merge with.
[ "$mode" != deny ] || merge=$(hook "$(printf '%q guard agent || exit 2' "$here/lo-merge.sh")")
if [ -n "${account:-}" ]; then
  inside=$(hook "$(printf '%q inside %q %q || exit 2' "$here/lo-account.sh" "$account" "$run")")
  failed=$(hook "$(printf '%q failed %q' "$here/lo-account.sh" "$account")")
fi
jq -n --argjson a "$base" --argjson s "$(hook "$(printf 'touch %q' "$TURN")")" \
  --argjson e "$(hook "$(printf 'touch %q; rm -f %q' "$MARK" "$TURN")")" \
  --argjson i "$inside" --argjson f "$failed" --argjson m "$merge" '
  {UserPromptSubmit: ($i + $s), PreToolUse: ($s + $m), Stop: $e, StopFailure: ($f + $e)} as $h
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
    # The sweep keeps a worktree where one of these was changed. Folders and
    # caches hold generated files, which change all the time.
    case "$f" in .claude/settings.local.json|*.tsbuildinfo|*.log|*cache*) ;; *) [ ! -f "$f" ] || printf '%s\t%s\n' "$(cksum < "$f")" "$f" >> "$run/copied" ;; esac
  fi
done < <(git -C "$repo" ls-files -z --others --ignored --exclude-standard --directory)

# A session outlives its agent: a person, or Orca, can open it again in this
# folder, on any account and without the limits above. These local settings hold
# for every session here: the denied tools, and a check before each prompt and
# each tool call that stops a DPA session on an account without one, and any
# session of an agent that ran on an allowlist.
if [ -n "${account:-}" ]; then
  local_=.claude/settings.local.json
  git ls-files --error-unmatch "$local_" >/dev/null 2>&1 && refuse "$local_ is in git, so nothing can guard a session opened again"
  guard='[]' dpa=0
  "$here/lo-account.sh" dpa "$account" || dpa=$?
  [ "$dpa" = 0 ] || [ "$dpa" = 10 ] || refuse "nobody knows whether account $account has a DPA"
  if [ "$mode" = allowlist ]; then guard=$(hook "$(printf '%q guard only %q || exit 2' "$here/lo-account.sh" "$run")")
  elif [ "$dpa" = 0 ]; then guard=$(hook "$(printf '%q guard dpa || exit 2' "$here/lo-account.sh")"); fi
  [ "$dpa" = 10 ] || "$here/lo-account.sh" keep "$sid" || refuse "the session could not be recorded"
  # All accounts share the session history. Without a DPA it stays closed, also
  # for this session when it is opened again; that one has the usual temp folder.
  limits='{}'
  if [ "$dpa" = 10 ]; then
    closed=$("$here/lo-sandbox.sh" "$run" "$run/settings.json" 2>"$run/sandbox.err") && [ -n "$closed" ] || refuse "$(cat "$run/sandbox.err")"
    limits=$(jq -c --arg t "$(dirname "$(cat "$run/tmp")")" '.sandbox.filesystem.denyRead -= [$t]' "$run/limits.json") || refuse "no limits for the folder"
  fi
  mkdir -p .claude; [ -s "$local_" ] || echo '{}' > "$local_"
  jq --argjson g "$guard" --arg deny "$(cat "$run/deny" 2>/dev/null)" --argjson b "$base" --argjson l "$limits" '
    . * ($l | {sandbox, permissions: (.permissions // {} | del(.deny))} | del(.[] | select(. == null)))
    | .permissions.deny = ((.permissions.deny // []) + (if $deny == "" then ($b.permissions.deny // []) else ($deny | split(",")) end) + ($l.permissions.deny // []) | unique)
    | .hooks.UserPromptSubmit = ((.hooks.UserPromptSubmit // []) + $g) | .hooks.PreToolUse = ((.hooks.PreToolUse // []) + $g)' "$local_" > "$run/local.json" \
    && [ -s "$run/local.json" ] && cp "$run/local.json" "$local_" || refuse "no local settings for the folder"
  printf '%s\t%s\n' "$(cksum < "$local_")" "$local_" >> "$run/copied"
fi

# The account and the MCP servers the deny list was made for are those of the
# session that spawned this agent, so the agent gets the same config folder.
if [ -n "$config" ]; then export CLAUDE_CONFIG_DIR="$config"; else unset CLAUDE_CONFIG_DIR; fi
if [ -n "${account:-}" ]; then
  why=$("$here/lo-account.sh" check "$account" 2>&1) || refuse "${why#lo-account: }"
  code=$("$here/lo-account.sh" env "$account") && eval "$code" || refuse "no environment for account $account"
  # After that one, which takes every setting of a parent session away.
  [ "$dpa" != 10 ] || eval "$closed"
fi
# LO_ORCA_RUN marks every process this agent starts, for the sweep. It is the
# whole path: a name is unique only within one home folder.
export LO_SLOT="$slot" TEST_WORKERS="$workers" LO_ORCA_RUN="$run"
# Orca restarts a Claude terminal by itself, when a person selects another
# account or changes an MCP server: `claude --resume` on the selected account,
# without the deny list and the hooks. It can do so only for a session it knows,
# and its status hook names the session by these. So Orca shows no status here.
unset ORCA_PANE_KEY ORCA_AGENT_PANE

# Its git commands go through lo-orca-git-hook.sh: the branches and the stash
# are shared with the main checkout. No garbage collection of that repository.
# Where that repository is, and where its own hooks are. A relative path, such
# as husky's, is one in each worktree, and git runs a hook at the top of it.
mkdir -p "$run/hooks"
git rev-parse --path-format=absolute --git-common-dir > "$run/common" 2>/dev/null || refuse "git does not know this worktree"
git config --type=path core.hooksPath > "$run/own-hooks" 2>/dev/null || echo "$(cat "$run/common")/hooks" > "$run/own-hooks"
for h in applypatch-msg pre-applypatch post-applypatch pre-commit pre-merge-commit prepare-commit-msg commit-msg post-commit \
  pre-rebase post-checkout post-merge pre-push post-rewrite reference-transaction; do
  ln -sf "$here/lo-orca-git-hook.sh" "$run/hooks/$h" || refuse "no git hooks"
done
export GIT_CONFIG_COUNT=4 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$run/hooks" \
  GIT_CONFIG_KEY_1=core.logAllRefUpdates GIT_CONFIG_VALUE_1=true GIT_CONFIG_KEY_2=gc.auto GIT_CONFIG_VALUE_2=0 \
  GIT_CONFIG_KEY_3=maintenance.auto GIT_CONFIG_VALUE_3=false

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
    # A count nobody lowers, of a subagent that died, holds no slot for ever.
    writes && grep '"subtype":"turn_duration"' "$t" | tail -1 | grep -o '"pendingBackgroundAgentCount":[1-9][0-9]*' | sed 's/.*:/background agents: /'
    break
  done
  return 0
}
# writes [seconds]: a session file, or one of its subagents', changed in that
# time (LO_HUNG_MIN minutes): the turn is alive, however long it takes.
writes() {
  local t m now max=${1:-$(( hung_min * 60 ))}; now=$(date +%s)
  for t in "$sessions"/*/{"$sid","$low"}.jsonl "$sessions"/*/{"$sid","$low"}/subagents/*.jsonl; do
    m=$(mtime "$t") && [ $(( now - m )) -lt "$max" ] && return 0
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
    # Sent on by a Stop hook, and no tool call yet: it still writes.
    writes "$grace" && continue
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
