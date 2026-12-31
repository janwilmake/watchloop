#!/usr/bin/env bash
# lo-account.sh — which Claude account an agent runs on, and the checks on it.
#
#   lo-account.sh list                       each account: DPA or not, login, usage, Linear and Slack, its agents
#   lo-account.sh choose --kind K [--ticket ID] [--pr N] [--text FILE] [--dry-run]
#                        [--account <dpa|no-dpa|name> --reason "<why>"]
#                                            pick the account for one piece of work, and record it;
#                                            prints "<name> <dpa|no-dpa> <why>"
#   lo-account.sh check <name>               is the expected organization signed in, and does the login still run?
#   lo-account.sh env <name>                 shell code that puts a process on that account, for eval
#   lo-account.sh run <name> <command…>      run one command on that account
#   lo-account.sh inside <name> <run dir>    hook: the same check from inside the agent's session
#   lo-account.sh failed <name>              hook: a turn ended on an API error (StopFailure JSON on stdin)
#   lo-account.sh guard <dpa|session|only> [run folder]
#                                            hook: may this session go on under the account it runs on now?
#   lo-account.sh orchestrator               may the watchloop itself run in this session?
#   lo-account.sh on                         exit 0 when accounts are set up on this host
#
# The accounts are in accounts.json beside this script (LO_ACCOUNTS names
# another file; accounts.example.json shows the format): per name a config
# folder and the organization that must be signed in there. No secrets: Claude
# Code keeps each login itself, per config folder. No file: every agent runs on
# the account of the session that starts it, as before.
#
# An account is under a DPA when its organization is in
# `dpaClaudeOrganizationUuids` of ~/.hyre-dpa/config.json (LO_DPA_HOME names
# another folder): the list the DPA guard hook trusts. A name proves nothing.
#
# Fixed reasons for a DPA account, which no --reason lifts: this ticket or PR
# ran on one before; its text or the prompt names an organization that requires
# a DPA; or that cannot be checked. A default (the kind of work, a customer's
# ticket) can be lifted with a reason. No account that is allowed and works:
# nothing starts. The name of an organization is never printed or written here.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
FILE=${LO_ACCOUNTS:-$here/accounts.json}
DPA_HOME=${LO_DPA_HOME:-$HOME/.hyre-dpa}
STATE="$HOME/.claude/watchloop/accounts"
AC="${AGENT_CODEMODE:-$(command -v agent-codemode 2>/dev/null || echo "$HOME/.local/node/bin/agent-codemode")}"
MAX_PCT=${LO_ACCOUNT_MAX_PCT:-95}
die() { echo "lo-account: $*" >&2; exit 1; }
mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null || echo 0; }
age() { echo $(( $(date +%s) - $(mtime "$1") )); }
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }

on() { [ -e "$FILE" ]; }
need() {
  on || die "no accounts on this host: $FILE is missing"
  jq -e '(.accounts | type == "object" and length > 0) and
    all(.accounts | to_entries[]; (.key | test("^[a-z0-9][a-z0-9-]*$")) and (.key | IN("dpa", "no-dpa") | not)
      and (.value.configDir | type == "string" and test("^(~|/)")) and (.value.organizationUuid | type == "string" and test("^[0-9a-fA-F-]{36}$")))' \
    "$FILE" >/dev/null 2>&1 || die "$FILE is not valid: each account needs a name, configDir and organizationUuid (see accounts.example.json)"
}
names() { jq -r '.accounts | keys_unsorted[]' "$FILE"; }
known() { jq -e --arg n "$1" '.accounts | has($n)' "$FILE" >/dev/null; }
org() { jq -r --arg n "$1" '.accounts[$n].organizationUuid | ascii_downcase' "$FILE"; }
# The config folder, without a slash at the end: Claude Code keys the macOS
# login to the exact text of the path.
dir() { local d; d=$(jq -r --arg n "$1" '.accounts[$n].configDir' "$FILE"); d=${d/#\~/$HOME}; printf '%s' "${d%/}"; }
# ~/.claude is the folder Claude Code uses without CLAUDE_CONFIG_DIR. Naming it
# in the variable would look for another login and another .claude.json.
state_file() { local d; d=$(dir "$1"); if [ "$d" = "$HOME/.claude" ]; then echo "$HOME/.claude.json"; else echo "$d/.claude.json"; fi; }
is_dpa() {
  jq -e --arg o "$(org "$1")" '(.dpaClaudeOrganizationUuids // []) | map(ascii_downcase) | index($o) != null' \
    "$DPA_HOME/config.json" >/dev/null 2>&1
}

# Every variable that would replace the login, and what a parent session leaves.
OVERRIDES='^(ANTHROPIC_.*|CLAUDE_CODE_OAUTH_.*|CLAUDE_CODE_USE_.*|CLAUDE_SECURESTORAGE_CONFIG_DIR)$'
env_code() {
  local v d
  for v in $(compgen -e); do
    [[ "$v" =~ $OVERRIDES || "$v" = CLAUDECODE || "$v" == CLAUDE_CODE_* ]] && echo "unset $v"
  done
  d=$(dir "$1")
  if [ "$d" = "$HOME/.claude" ]; then echo "unset CLAUDE_CONFIG_DIR"; else printf 'export CLAUDE_CONFIG_DIR=%q\n' "$d"; fi
}
on_account() { local n=$1; shift; (eval "$(env_code "$n")"; exec perl -e 'alarm shift; exec @ARGV or exit 127' "${LO_ACCOUNT_TIMEOUT:-60}" "$@" </dev/null); }

# signed_in <name> <auth status JSON>: nothing, or why the login is not the expected one.
signed_in() {
  local want seen
  want=$(org "$1")
  jq -e '.loggedIn == true' <<<"$2" >/dev/null 2>&1 || { echo "nobody is signed in"; return; }
  jq -e '.authMethod == "claude.ai" and .apiProvider == "firstParty"' <<<"$2" >/dev/null \
    || { echo "it does not use a claude.ai login"; return; }
  # orgId is the profile's, the other one was stored with the login itself.
  jq -e --arg o "$want" '(.orgId | ascii_downcase) == $o and ((.storedLoginOrganizationUuid // .orgId) | ascii_downcase) == $o' <<<"$2" >/dev/null 2>&1 \
    || { echo "another organization is signed in"; return; }
  # What the DPA guard hook reads.
  seen=$(jq -r '.oauthAccount.organizationUuid // "" | ascii_downcase' "$(state_file "$1")" 2>/dev/null) || seen=""
  [ "$seen" = "$want" ] || { echo "its .claude.json names another organization"; return; }
  jq -e '.loginExpiresAt == null or ((.loginExpiresAt | sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) > now + 3600)' <<<"$2" >/dev/null 2>&1 \
    || { echo "the login expired or ends within the hour"; return; }
}
# check <name>: nothing, or why no agent may start on it.
check() {
  local d why status f
  known "$1" || { echo "no account has this name"; return; }
  d=$(dir "$1"); [ -d "$d" ] || { echo "its config folder is missing"; return; }
  status=$(on_account "$1" "${LO_CLAUDE_BIN:-claude}" auth status --json 2>/dev/null) || true
  why=$(signed_in "$1" "$status"); [ -z "$why" ] || { echo "$why"; return; }
  # A settings file can set a key or another endpoint, past the login.
  for f in "$d/settings.json" "${LO_REPO:-/nonexistent}"/.claude/settings.json "${LO_REPO:-/nonexistent}"/.claude/settings.local.json; do
    [ -f "$f" ] || continue
    jq -e --arg re "$OVERRIDES" '((.env // {}) | keys | any(test($re))) or (.apiKeyHelper != null)' "$f" >/dev/null 2>&1 \
      && { echo "a settings file sets a key or an endpoint that replaces the login"; return; }
  done
  # An account without a DPA must have the guard that keeps such data out.
  if ! is_dpa "$1" && [ -e "$DPA_HOME/config.json" ]; then
    jq -e '[.hooks.PreToolUse[]?.hooks[]?.command | strings | select(contains("guard-dpa-organizations"))] | length > 0' "$d/settings.json" >/dev/null 2>&1 \
      || { echo "it has no DPA and the DPA guard hook is not installed there"; return; }
  fi
}

# usage <name>: the highest of its week and its 5-hour session, in percent, as
# `/usage` prints them; no model call. Nothing when it cannot be read.
usage() {
  local f="$STATE/$1.usage" out pct
  mkdir -p "$STATE"
  if [ -s "$f" ] && [ "$(age "$f")" -lt 600 ]; then cat "$f"; return; fi
  out=$(on_account "$1" "${LO_CLAUDE_BIN:-claude}" -p --no-session-persistence --output-format json /usage 2>/dev/null) || return 0
  pct=$(jq -r '.result // ""' <<<"$out" 2>/dev/null | sed -nE 's/^Current (session|week \(all models\)): ([0-9]+)% used.*/\2/p' | sort -n | tail -1)
  [ -n "$pct" ] || return 0
  echo "$pct" > "$f"; echo "$pct"
}
# connected <name>: the MCP servers this account can use now, one per line.
connected() { (cd "${LO_REPO:-/}" && on_account "$1" env LO_BACKEND=orca "$here/lo-research.sh" connected) 2>/dev/null || true; }
has_mcp() {
  case "$2" in
    # The claude.ai Slack connector belongs to a person; the loop never uses it.
    slack) grep -v '^claude\.ai ' <<<"$1" | grep -qiE '(^|:)slack$' ;;
    *) grep -qiE "(^|:|^claude\\.ai )$2\$" <<<"$1" ;;
  esac
}
# usable <name> <needs>: nothing, or why it cannot take work now.
usable() {
  local why until pct servers need
  if [ -s "$STATE/$1.blocked" ]; then
    read -r until why < "$STATE/$1.blocked" || true
    [ "$(date +%s)" -ge "${until:-0}" ] 2>/dev/null || { echo "$why"; return; }
    : > "$STATE/$1.blocked"
  fi
  why=$(check "$1"); [ -z "$why" ] || { echo "$why"; return; }
  pct=$(usage "$1")
  [ -n "$pct" ] || { echo "its usage cannot be read, so the login may not work"; return; }
  [ "$pct" -lt "$MAX_PCT" ] || { echo "it used $pct% of its limit"; return; }
  [ -n "$2" ] || return 0
  servers=$(connected "$1")
  for need in $2; do has_mcp "$servers" "$need" || { echo "it has no working $need login"; return; }; done
}
# report <name> <why>: one problem report per change, not one per tick.
report() {
  local f="$STATE/$1.reported"
  mkdir -p "$STATE"
  [ "$(cat "$f" 2>/dev/null)" != "$2" ] || return 0
  printf '%s\n' "$2" > "$f"
  [ -z "$2" ] || (cd / && "$here/lo-problem.sh" credential "Claude account $1 takes no work: $2") >/dev/null 2>&1 || true
}

# names_org <file>: "clear", "named" or "unknown". The DPA guard answers, as for
# a production read in a session without a DPA. The text is never printed.
names_org() {
  local list="$DPA_HOME/organizations.json" out
  jq -e '.version == 1 and (.organizations | type == "array") and (now - .fetchedAt) < 86400 and (now - .fetchedAt) > -300' "$list" >/dev/null 2>&1 \
    && [ -x "$DPA_HOME/bin/guard-dpa-organizations.sh" ] || { echo unknown; return; }
  out=$(jq -n --rawfile t "$1" '{tool_name: "mcp__hyre__search", tool_input: {text: $t}}' \
    | HYRE_DPA_HOME="$DPA_HOME" CLAUDE_CONFIG_DIR=/nonexistent "$DPA_HOME/bin/guard-dpa-organizations.sh" 2>/dev/null) || { echo unknown; return; }
  case "$out" in "") echo clear ;; *"names an organization"*) echo named ;; *) echo unknown ;; esac
}

# The default per kind of work. dpa: it reads production, customer data or
# Slack. An unknown kind is dpa too. accounts.json "defaults" overrides one.
default_level() {
  local v
  v=$(jq -r --arg k "$1" '.defaults[$k] // empty' "$FILE")
  if [ -n "$v" ]; then
    [ "$v" = dpa ] || [ "$v" = no-dpa ] || known "$v" || die "$FILE: the default of $1 is '$v'; want dpa, no-dpa or an account"
    echo "$v"; return
  fi
  case "$1" in
    new|review|adopt-review|fix|rework|merge|restack|followups|merge-order) echo no-dpa ;;
    *) echo dpa ;;
  esac
}
# needs <kind> <ticket>: the MCP logins the work cannot do without, or what
# accounts.json "needs" lists for the kind.
needs() { local v; v=$(jq -r --arg k "$1" '.needs[$k] // empty | join(" ")' "$FILE"); [ -z "$v" ] || { echo "$v"; return; }; case "$1" in 2s|2t|2i) echo "linear slack" ;; 2r|merge-order) ;; *) [ -z "$2" ] || echo linear ;; esac; }

choose() {
  local kind="" ticket="" pr="" text="" want="" reason="" dry=0 fixed="" soft="" level why v n t keys=() tmp name="" best="" pct r refused="" fallback="" custom
  while [ $# -gt 0 ]; do
    case "$1" in
      --dry-run) dry=1; shift; continue ;;
      --kind|--ticket|--pr|--text|--account|--reason) [ $# -ge 2 ] || die "$1 needs a value" ;;
      *) die "unknown argument $1" ;;
    esac
    case "$1" in
      --kind) kind=$2 ;; --ticket) ticket=$(tr 'a-z' 'A-Z' <<<"$2") ;; --pr) pr=$2 ;; --text) text=$2 ;;
      --account) want=$2 ;; --reason) reason=$2 ;;
    esac
    shift 2
  done
  [ -n "$kind" ] || die "choose needs --kind"
  mkdir -p "$STATE"; chmod 700 "$STATE"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/lo-account.XXXXXX")
  # shellcheck disable=SC2064
  trap "find '$tmp' -type f -exec unlink {} \\; 2>/dev/null; rmdir '$tmp' 2>/dev/null || true" EXIT
  if [ -n "$want" ]; then
    [ "$want" = dpa ] || [ "$want" = no-dpa ] || known "$want" || die "no account '$want'; there are: $(names | paste -sd' ' -), and dpa or no-dpa"
    [ -n "$reason" ] || die "--account needs --reason: why not the default?"
    printf '%s' "$reason" > "$tmp/reason"
    [ "$(names_org "$tmp/reason")" != named ] || die "the reason names an organization that requires a DPA; write it without the name"
  fi
  [ -z "$ticket" ] || keys+=("$ticket"); [ -z "$pr" ] || keys+=("#$pr")

  # 1. Once on a DPA account, always.
  for n in ${keys[@]+"${keys[@]}"}; do
    if [ -s "$STATE/levels" ] && grep -qxF -- "$n dpa" "$STATE/levels"; then fixed="earlier work on it ran under the DPA"; fi
  done
  level=$(default_level "$kind"); custom=""
  case "$level" in dpa) soft="the default of $kind" ;; no-dpa) ;; *) custom=$level; if is_dpa "$level"; then soft="the default of $kind"; fi ;; esac
  # 2. What the work is about, unless a DPA account is certain already.
  v=${want:-$level}
  if [ -z "$fixed" ] && ! { [ "$v" = dpa ] || { known "$v" && is_dpa "$v"; }; }; then
    : > "$tmp/all"
    [ -z "$text" ] || cat "$text" >> "$tmp/all"
    if [ -n "$pr" ]; then
      (cd "${LO_REPO:-.}" && limit 40 gh pr view "$pr" --json title,body,headRefName,comments,reviews) > "$tmp/pr" 2>/dev/null </dev/null \
        && [ -s "$tmp/pr" ] && cat "$tmp/pr" >> "$tmp/all" || fixed="the PR could not be read, so nobody knows whose data it is about"
    fi
    if [ -n "$ticket" ]; then
      limit 40 "$AC" call linear RetrieveEntities --text --json "$(jq -nc --arg i "$ticket" '{entities: [{type: "Issue", id: $i}],
          selectByType: {Issue: ({} | .title = true | .description = true | .labels = true | .customerRequests = true | .comments = true
            | .attachments = true | .integrationSourceType = true)}}')" > "$tmp/ticket" 2>/dev/null </dev/null \
        && grep -q '^ *description:' "$tmp/ticket" && cat "$tmp/ticket" >> "$tmp/all" \
        || fixed="the ticket could not be read, so nobody knows whose data it is about"
      # A customer's own ticket: a customer request, the inbox it came from, or
      # a "Source:" line that does not say none.
      if [ -z "$soft" ] && jq -eR -s --arg re "${LO_CUSTOMER_TICKET_RE:-(^|\\n) *Source: *(?!none|internal)\\S|app\\.intercom\\.com|(^|\\n) *integrationSourceType: *(intercom|front|zendesk|salesforce)|(^|\\n) *customerRequests: *(\\n *-|\\[ *[^\\] ])}" 'test($re; "i")' "$tmp/ticket" >/dev/null 2>&1; then
        soft="a customer's ticket"
      fi
    fi
    if [ -z "$fixed" ]; then
      case "$(names_org "$tmp/all")" in
        named) fixed="it names an organization that requires a DPA" ;;
        unknown) fixed="the list of organizations that require a DPA is missing or older than a day" ;;
      esac
    fi
    [ -n "$fixed$soft${ticket}${pr}" ] || soft="no ticket or PR to check"
  fi
  # 3. The level, and what was asked.
  if [ -n "$fixed" ] || [ "$want" = dpa ] || { [ -z "$want" ] && [ -n "$soft" ]; }; then level=dpa; else level=no-dpa; fi
  why=${fixed:-${soft:-the default of $kind}}
  if [ -n "$want" ] && [ "$want" != dpa ]; then
    if [ "$want" = no-dpa ] || ! is_dpa "$want"; then
      [ -z "$fixed" ] || die "refused, this work stays on a DPA account: $fixed"
      level=no-dpa
    else level=dpa; fi
    why="asked for $want"
  elif [ -n "$want" ]; then why="asked for $want"; fi
  # 4. The account. A named one or nothing; else the allowed one with most left.
  if [ -n "$want" ] && [ "$want" != dpa ] && [ "$want" != no-dpa ]; then n=$want
  elif [ -z "$want" ] && [ -n "$custom" ] && { [ "$level" = no-dpa ] || is_dpa "$custom"; }; then n=$custom
  else n=""; fi
  if [ -n "$n" ]; then
    r=$(usable "$n" "$(needs "$kind" "$ticket")"); report "$n" "$r"
    [ -z "$r" ] || die "account $n takes no work: $r. Nothing was started on another account"
    name=$n
  else
    # Work without a need for a DPA goes to an account without one first, and
    # to a DPA account when none takes work. Never the other way round.
    for t in $([ "$level" = dpa ] && echo yes || echo no yes); do
      for n in $(names); do
        [ "$(is_dpa "$n" && echo yes || echo no)" = "$t" ] || continue
        r=$(usable "$n" "$(needs "$kind" "$ticket")"); report "$n" "$r"
        if [ -n "$r" ]; then refused+="; $n: $r"; continue; fi
        pct=$(usage "$n")
        if [ -z "$best" ] || [ "$pct" -lt "$best" ]; then best=$pct name=$n; fi
      done
      [ -z "$name" ] || break
      [ "$level" = dpa ] || fallback=" (no account without a DPA takes work now)"
    done
    [ -n "$name" ] || die "no $level account takes work now${refused}. Nothing was started"
  fi
  # A last line against a mistake above.
  [ "$level" != dpa ] || is_dpa "$name" || die "$name has no DPA; refused"
  if [ "$dry" = 0 ]; then
    if [ "$level" = dpa ]; then
      for n in ${keys[@]+"${keys[@]}"}; do grep -qxF -- "$n dpa" "$STATE/levels" 2>/dev/null || echo "$n dpa" >> "$STATE/levels"; done
    fi
    jq -nc --arg k "$kind" --arg t "$ticket" --arg p "$pr" --arg a "$name" --arg l "$level" --arg w "$why$fallback" --arg r "$reason" \
      '{at: (now | todate), kind: $k, ticket: $t, pr: $p, account: $a, level: $l, why: $w, reason: $r} | with_entries(select(.value != ""))' >> "$STATE/choices.jsonl"
  fi
  printf '%s %s %s\n' "$name" "$level" "$why$fallback"
}

# now_dpa: does THIS session run on an account under a DPA? A variable that
# replaces the login proves nothing about the organization, so it is a no.
now_org() { jq -r '.oauthAccount.organizationUuid // "" | ascii_downcase' "${CLAUDE_CONFIG_DIR:-$HOME}/.claude.json" 2>/dev/null || true; }
now_dpa() {
  local o; o=$(now_org)
  [ -n "$o" ] && ! compgen -e | grep -qE "$OVERRIDES" \
    && jq -e --arg o "$o" '(.dpaClaudeOrganizationUuids // []) | map(ascii_downcase) | index($o) != null' "$DPA_HOME/config.json" >/dev/null 2>&1
}
# keep <session id>: this session holds work under the DPA, whoever opens it next.
keep() {
  mkdir -p "$STATE"; chmod 700 "$STATE"
  grep -qxF -- "$1" "$STATE/dpa-sessions" 2>/dev/null || echo "$1" >> "$STATE/dpa-sessions"
}

mode=${1:-}; shift || true
case "$mode" in
  on) on ;;
  choose) need; choose "$@" ;;
  check)
    [ $# -eq 1 ] || die "usage: lo-account.sh check <name>"
    need; why=$(check "$1"); [ -z "$why" ] || die "account $1: $why"
    echo "ok" ;;
  env) [ $# -eq 1 ] || die "usage: lo-account.sh env <name>"; need; known "$1" || die "no account '$1'"; env_code "$1" ;;
  run) [ $# -ge 2 ] || die "usage: lo-account.sh run <name> <command…>"; need; known "$1" || die "no account '$1'"; on_account "$@" ;;
  dpa) need; known "$1" || die "no account '$1'"; is_dpa "$1" ;;
  pct) need; known "$1" || die "no account '$1'"; usage "$1" ;;
  inside)
    # UserPromptSubmit: exit 2 stops the prompt before the model sees it. The
    # session is ended too, or it would wait at an empty prompt.
    [ $# -eq 2 ] || die "usage: lo-account.sh inside <name> <run dir>"
    why=""
    (need) 2>/dev/null && known "$1" || why="the account is no longer in the settings"
    if [ -z "$why" ]; then
      d=$(dir "$1"); [ "$d" != "$HOME/.claude" ] || d=""
      if [ "${CLAUDE_CONFIG_DIR:-}" != "$d" ]; then why="the session runs on another config folder"
      elif compgen -e | grep -qE "$OVERRIDES"; then why="the session has a variable that replaces the login"
      else
        for _ in 1 2; do why=$(signed_in "$1" "$("${LO_CLAUDE_BIN:-claude}" auth status --json 2>/dev/null </dev/null)"); [ -n "$why" ] || break; sleep 1; done
      fi
    fi
    [ -n "$why" ] || { echo ok > "$2/account-ok"; exit 0; }
    echo "account $1: $why" > "$2/refused"
    report "$1" "$why"
    echo "Stopped before the first word: account $1: $why" >&2
    pid=$(cat "$2/claude.pid" 2>/dev/null || true)
    [ -z "$pid" ] || (sleep 1; kill "$pid") >/dev/null 2>&1 &
    exit 2 ;;
  keep) [ $# -eq 1 ] || die "usage: lo-account.sh keep <session id>"; keep "$(tr 'A-Z' 'a-z' <<<"$1")" ;;
  guard)
    # The history of every account is in one folder, and Orca or a person can
    # open a session again on whatever account is selected then. exit 2 stops
    # the prompt before the model sees the history.
    case "${1:-}" in
      dpa) now_dpa || { echo "Stopped: this session worked under the DPA, and the account it runs on now has none. Open it on a DPA account." >&2; exit 2; } ;;
      # An agent on an allowlist: without it, nothing limits the session.
      only) [ "${LO_ORCA_RUN:-}" = "${2:-}" ] && [ -n "${2:-}" ] \
        || { echo "Stopped: this agent ran on an allowlist, which a session opened again does not have. Start a new one." >&2; exit 2; } ;;
      session)
        sid=$(jq -r '.session_id // "" | ascii_downcase' 2>/dev/null) || sid=""
        [ -s "$STATE/dpa-sessions" ] || exit 0
        [ -n "$sid" ] && ! grep -qxF -- "$sid" "$STATE/dpa-sessions" || now_dpa \
          || { echo "Stopped: this session worked under the DPA, and the account it runs on now has none. Open it on a DPA account." >&2; exit 2; } ;;
      *) echo "usage: lo-account.sh guard <dpa|session|only> [run folder]" >&2; exit 2 ;;
    esac ;;
  orchestrator)
    # The tick reads tickets and Slack itself, so a DPA account by default.
    on || exit 0
    need; want=$(jq -r '.orchestrator // "dpa"' "$FILE")
    case "$want" in
      no-dpa) ;;
      dpa) now_dpa || die "this session runs on an account without a DPA, and the watchloop reads tickets and Slack. Start it on a DPA account" ;;
      *) known "$want" || die "$FILE: orchestrator is '$want'; want dpa, no-dpa or an account"
         [ "$(now_org)" = "$(org "$want")" ] || die "the watchloop runs on account $want, and this session is on another one" ;;
    esac
    if now_dpa && [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then keep "$(tr 'A-Z' 'a-z' <<<"$CLAUDE_CODE_SESSION_ID")"; fi ;;
  failed)
    [ $# -eq 1 ] || die "usage: lo-account.sh failed <name>"
    need; mkdir -p "$STATE"
    case "$(jq -r '.error // ""' 2>/dev/null)" in
      rate_limit|billing_error) why="it reached its usage limit" ;;
      authentication_failed|oauth_org_not_allowed) why="its login does not work any more" ;;
      *) exit 0 ;;
    esac
    # An hour, then its login and usage are read again.
    echo "$(( $(date +%s) + 3600 )) $why" > "$STATE/$1.blocked"
    : > "$STATE/$1.usage"
    report "$1" "$why" ;;
  list)
    need
    for n in $(names); do
      (
        r=$(usable "$n" ""); pct=$(usage "$n"); s=$(connected "$n"); m=""
        for t in linear slack axiom; do has_mcp "$s" "$t" && m+=" $t"; done
        a=$(grep -lx "account=$n" "$HOME"/.claude/launchers/orca/*/env 2>/dev/null | sed -E 's/.*\/(agent-[0-9]+)-[^/]*\/env$/\1/' | paste -sd' ' -) || true
        printf '%-14s %-7s %-7s %s · MCP logins:%s%s\n' "$n" "$(is_dpa "$n" && echo DPA || echo "no DPA")" "${pct:-?}%" "${r:-ready}" "${m:- none}" "${a:+ · $a}"
      ) &
    done
    wait ;;
  *) sed -n '2,17p' "$0" >&2; exit 2 ;;
esac
