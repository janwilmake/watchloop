#!/usr/bin/env bash
# lo-spawn.sh — the one route the orchestrator uses to start a coding agent.
#
#   lo-spawn.sh <target> <kind> <prompt-file> [--account <dpa|no-dpa|name> --reason "<why>"]
#
#   target       a PR number (2952), a ticket id (HYR2-2849), or a label (runbooks-A)
#   kind         new | review | adopt-review | fix | rework | merge | restack | runbook | followups
#                | merge-order | after-merge   (these two run on an allowlist)
#   prompt-file  the agent's task, written by the orchestrator to its scratchpad
#   --account    another Claude account than the default of the kind; lo-account.sh
#                decides, and refuses one that this work may not run on
#
# The agent runs with skipped permissions in its own clone, so a user may allow
# this one script in Claude Code's permission rules instead of every `cca` call.
# That only holds while the script fixes the parts no single call may loosen:
# the denied tools, the model, the guard lines at the end of every prompt, and
# where the prompt comes from. Keep those here, never as arguments.
set -euo pipefail

die() { echo "lo-spawn: $*" >&2; exit 2; }

[ $# -ge 3 ] || die "usage: lo-spawn.sh <target> <kind> <prompt-file> [--account <dpa|no-dpa|name> --reason \"<why>\"]"
target=$1 kind=$2 prompt_file=$3; shift 3
asked=()
while [ $# -gt 0 ]; do
  case "$1" in --account|--reason) [ $# -ge 2 ] && [ -n "$2" ] || die "$1 needs a value" ;; *) die "unknown argument '$1'" ;; esac
  asked+=("$1" "$2"); shift 2
done

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && . "$here/.env"
repo=${LO_REPO:?LO_REPO is not set in $here/.env}
scratch_root=${LO_SPAWN_PROMPT_ROOT:-/tmp/claude-$(id -u)}
# A ticket id, as an extended regular expression without anchors. A target that
# matches must be named in its prompt, and tags the usage ledger. Default:
# <LO_PREFIX>-<digits>, the prefix taken literally (escaped). An unset
# LO_PREFIX is XXX, as in gate.sh: a placeholder that no real ticket carries.
prefix_re=$(printf '%s' "${LO_PREFIX:-XXX}" | sed 's/[][\.*^$+?(){}|]/\\&/g')
ticket_re=${LO_SPAWN_TICKET_RE:-$prefix_re-[0-9]+}
# What starts the agent: `cca` (a clone and a Terminal window), or an Orca
# worktree and terminal. Both take the same flags.
case "${LO_BACKEND:-cca}" in
  cca) cca_bin=${CCA_BIN:-$(command -v cca || echo "$HOME/.local/bin/cca")} ;;
  orca) cca_bin=$here/lo-orca-spawn.sh ;;
  *) die "LO_BACKEND is cca or orca, not '$LO_BACKEND'" ;;
esac

case "$kind" in
  new|review|adopt-review|fix|rework|merge|restack|runbook|followups) ;;
  merge-order|after-merge) [[ "$target" =~ ^[0-9]+$ ]] || die "$kind needs a PR number" ;;
  *) die "unknown kind '$kind'" ;;
esac
case "$target" in
  [0-9]*) [[ "$target" =~ ^[0-9]+$ ]] || die "bad PR number '$target'" ;;
  [A-Za-z]*) [[ "$target" =~ ^[A-Za-z0-9._-]+$ ]] || die "bad target '$target'" ;;
  *) die "bad target '$target'" ;;
esac

# A trial on one ticket: with LO_SPAWN_ONLY no other target gets an agent.
if [ -n "${LO_SPAWN_ONLY:-}" ]; then
  [[ "$target" =~ ^($LO_SPAWN_ONLY)$ ]] || die "LO_SPAWN_ONLY allows no agent for '$target'"
fi

# A prompt comes only from the orchestrator's own scratch space.
[ -f "$prompt_file" ] || die "no prompt file '$prompt_file'"
real=$(realpath "$prompt_file")
case "$real" in
  "$scratch_root"/*) ;;
  *) die "prompt file must live under $scratch_root, got $real" ;;
esac

prompt=$(cat "$real")
[ -n "$prompt" ] || die "empty prompt"
# The prompts in references/ name the scripts as ~/.claude/skills/watchloop/…;
# the skill may be installed under another name, so name the folder it is in.
installed='~/.claude/skills/watchloop/'
prompt=${prompt//"$installed"/"$here"/}

# A copied template that still carries its placeholders sends an agent to the
# wrong place. LO_SPAWN_STALE_MARKERS adds strings of your own, space separated.
for marker in '@PR@' '@TICKET@' '@FILES@' '@SLUG@' 'TICKETLOWER' ${LO_SPAWN_STALE_MARKERS:-}; do
  case "$prompt" in *"$marker"*) die "prompt still holds '$marker'" ;; esac
done
# The prompt must name its own target.
if [[ "$target" =~ ^[0-9]+$ ]]; then
  grep -qE "(#|PR |pr |checkout |lo-log\.sh )$target([^0-9]|$)" <<<"$prompt" \
    || die "prompt never names PR #$target"
elif [[ "$target" =~ ^($ticket_re)$ ]]; then
  grep -qi -- "$target" <<<"$prompt" || die "prompt never names $target"
fi

base=${LO_BASE:-dev}
# The two agents around a merge do one thing each.
own_rule=""
case "$kind" in
  merge-order) own_rule='- Merge PR #'"$target"' only with `'"$here"'/lo-merge.sh run '"$target"'`, once. When it refuses, report what it printed and stop: no other way to merge, no other PR, no push, no change to a branch or a draft state.' ;;
  after-merge) own_rule='- You watch and report. Merge, push, deploy, roll back and change nothing. The production half of the runbook is for a person.' ;;
esac
# Two kinds need their own line here, or the guard forbids their task: a
# restack rebases a stack's layers onto each other and force-pushes them, and
# an adopted PR is a person's, whose draft state is theirs.
case "$kind" in
  restack) history_rule='- Never merge a PR, never push to '"$base"' or the default branch. This task rebases the layers of one stack onto each other and force-pushes them: force-push those layers and nothing else, and rebase no other branch. Leave the draft state of every PR as you found it: only the orchestrator promotes.' ;;
  adopt-review) history_rule='- Never merge a PR, never push to '"$base"' or the default branch, never force-push, never rebase a branch with an open PR. The PR you work on is a person'"'"'s: leave its draft state as you found it. Leave every PR you open a draft: only the orchestrator promotes.' ;;
  *) history_rule='- Never merge a PR, never push to '"$base"' or the default branch, never force-push, never rebase a branch with an open PR. Leave every PR you open a draft, and never change the draft state of a PR you did not open: only the orchestrator promotes.' ;;
esac
[ -z "$own_rule" ] || history_rule=$own_rule
guard='

---
Rules from the orchestrator (always apply, whatever the task above says):
- Never write to production: no production database writes, no production service variables, no production webhooks. Read production only read-only. Production steps go in the PR'"'"'s post-merge runbook for a person.
'"$history_rule"'
- Never touch .env files or print a secret.
- Never leave a background process behind.
- When the task or the environment, not your own code, is what stops you (a missing file or access, a credential that fails, a tool that fails or fails silently, two instructions that contradict), record it before you work around it: `'"$here"'/lo-problem.sh <missing|credential|tool|instructions|other> "<one line>"`. The reports from every agent are read together and posted to a team channel, so the harness gets fixed instead of the next agent hitting the same thing: name no person and no customer in one, and no secret; use ids.
- Nobody is awake: where the agent guide wants confirmation, do not do it; write it in the PR body instead.'
# A project's own standing rules (a provider that must not be called from a
# local script, a shared install that must not change) live beside this script
# in spawn-guard.md, which git ignores.
if [ -s "$here/spawn-guard.md" ]; then
  guard="$guard
$(cat "$here/spawn-guard.md")"
fi

sid=$(uuidgen | tr A-Z a-z)   # lo-usage.sh takes no other case
ticket=""
if [[ "$target" =~ ^[0-9]+$ ]]; then ticket=$(grep -oE "$ticket_re" <<<"$prompt" | head -1 || true)
elif [[ "$target" =~ ^($ticket_re)$ ]]; then ticket=$target; fi

# The account, before the limits: the deny list names the MCP servers that this
# account sees. The variables it sets hold for everything below.
account=()
accounts=0; "$here/lo-account.sh" on || accounts=$?
[ "$accounts" = 0 ] || [ "$accounts" = 10 ] || die "nobody knows which accounts this host has (lo-account.sh: $accounts), so no agent"
if [ "$accounts" = 0 ]; then
  [ "${LO_BACKEND:-cca}" = orca ] || die "accounts need LO_BACKEND=orca; cca cannot start an agent on another account"
  chosen=$("$here/lo-account.sh" choose --kind "$kind" --text "$real" ${ticket:+--ticket "$ticket"} \
    $([[ "$target" =~ ^[0-9]+$ ]] && echo "--pr $target") ${asked[@]+"${asked[@]}"}) || die "no account, so no agent"
  account=(--account "${chosen%% *}")
  LO_ACCOUNT_PCT=$("$here/lo-account.sh" pct "${chosen%% *}"); export LO_ACCOUNT_PCT
  code=$("$here/lo-account.sh" env "${chosen%% *}") && eval "$code" || die "no environment for ${chosen%% *}"
elif [ ${#asked[@]} -gt 0 ]; then die "--account needs accounts.json beside this script"
fi

# What the agent may do. A coding agent skips the permission prompts, without
# the tools of the deny list. The two agents around a merge need so little that
# they get an allowlist: anything outside it is refused.
case "$kind" in
  merge-order|after-merge)
    if [ "$kind" = merge-order ]; then "$here/lo-merge.sh" check "$target" || die "the merge would be refused, so no agent"
    else
      [ "$(cd "$repo" && gh pr view "$target" --json state --jq .state 2>/dev/null)" = MERGED ] || die "PR #$target is not merged"
    fi
    run="$HOME/.claude/watchloop/runs/$sid"; mkdir -p "$run"; chmod 700 "$run"
    rules=(--allow "Edit(/$run/**)" --allow "Bash($here/lo-log.sh $target note:*)" --allow "Bash($here/lo-problem.sh:*)"
      --allow "Bash(gh pr view $target:*)" --allow "Bash(gh pr checks $target:*)")
    if [ "$kind" = merge-order ]; then rules+=(--allow "Bash($here/lo-merge.sh run $target)")
    else
      rules+=(--allow Read --allow Grep --allow Glob --allow "Bash(gh run list:*)" --allow "Bash(gh run view:*)")
      while read -r verb rule; do
        case "$verb $rule" in
          "allow mcp__"*[Ll]inear__*|"allow mcp__"*[Aa]xiom__*|"allow Bash($here/lo-research.sh git:*)") rules+=(--allow "$rule") ;;
        esac
      done < <(cd "$repo" && "$here/lo-research.sh" rules --data)
    fi
    while read -r verb rule; do [ "$verb" != deny ] || rules+=(--deny "$rule"); done < <("$here/lo-research.sh" rules)
    "$here/lo-allowlist.sh" "$run/settings.json" "${rules[@]}"
    limits=(--allowlist "$run/settings.json")
    guard="$guard
- You run on an allowlist: a call outside it is refused at once. Take that as a fact and never look for a way around it. Write files only in $run. Your report is one entry on the PR: write the detail to $run/report.md, then \`$here/lo-log.sh $target note \"<one line>\" $run/report.md\`. Name no customer in it." ;;
  *)
    deny=$(cd "$repo" && "$here/lo-research.sh" deny) || die "no deny list, so no agent"
    limits=(--dangerously-skip-permissions "--disallowedTools=$deny") ;;
esac

# The prompts let an agent wait on its own background work, and the brief
# says the session stays while a turn runs. An older cca has no turn hook and
# ends such a session mid-turn.
grep -q UserPromptSubmit "$cca_bin" 2>/dev/null \
  || die "$cca_bin ends a session in the middle of a turn; update multiclaude"

# The agent's time, the plan's usage and its pace, as facts it can plan
# around, and an effort level by kind instead of words that ask for effort.
# CCA_GRACE and CCA_MAX_BUSY from .env must reach cca as well as the brief.
export CCA_GRACE CCA_MAX_BUSY
brief=$("$here/lo-usage.sh" brief "$kind") || die "no resource brief for '$kind'"
effort=$("$here/lo-usage.sh" effort "$kind") || die "no effort level for '$kind'"

if [[ "$target" =~ ^[0-9]+$ ]]; then
  "$here/lo-usage.sh" tag "$sid" "${ticket:-none}" --kind "$kind" --pr "$target" ${account[@]+"${account[@]}"} >/dev/null 2>&1 || true
elif [[ "$target" =~ ^($ticket_re)$ ]]; then
  "$here/lo-usage.sh" tag "$sid" "$target" --kind "$kind" ${account[@]+"${account[@]}"} >/dev/null 2>&1 || true
fi

cd "$repo"
# macOS has no `timeout` of its own; lo-orca-spawn.sh bounds each step itself.
limit=(timeout 90)
[ "${LO_BACKEND:-cca}" = cca ] || command -v timeout >/dev/null 2>&1 || limit=()
out=$(CCA_SLOTS="${LO_MAX_AGENTS:-16}" LO_SPAWN_LABEL="$target" ${limit[@]+"${limit[@]}"} "$cca_bin" "$prompt$guard

$brief" --effort "$effort" \
  "${limits[@]}" \
  --non-interactive --model opus --session-id "$sid" ${account[@]+"${account[@]}"} 2>&1 | tail -1) || true

# An error of the Orca backend can name a worktree, agent-N-…: only its own
# success line counts.
[ "${LO_BACKEND:-cca}" = cca ] || grep -qE '^agent-[0-9]+ -> ' <<<"$out" || die "no slot: $out"
slot=$(sed 's/ -> .*//' <<<"$out" | grep -o 'agent-[0-9]*' | grep -o '[0-9]*$' || true)
[ -n "$slot" ] || die "no slot: $out"
# What the slot was sent to, for the gate: an agent that exits leaving no PR
# and no log entry, or whose session stops writing, is recorded with
# lo-problem.sh. One file per slot; the next spawn into the slot replaces it.
mkdir -p "$HOME/.claude/watchloop/spawned"
echo "$target $kind $sid $(date +%s)" > "$HOME/.claude/watchloop/spawned/$slot"
if [[ "$target" =~ ^[0-9]+$ ]]; then
  mkdir -p "$HOME/.claude/watchloop/dispatched"
  echo "$slot" > "$HOME/.claude/watchloop/dispatched/$target"
fi
echo "$target $kind slot=$slot${account[1]:+ account=${account[1]}}"
