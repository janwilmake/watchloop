#!/usr/bin/env bash
# lo-merge.sh — merge one PR on a person's order, and nothing else.
#
#   lo-merge.sh order <PR#> --link <Slack permalink> [--production] [--knows-block]
#                                  record the order that this message gives
#   lo-merge.sh order <PR#> --standing      the standing order: a small fix of a broken base build
#   lo-merge.sh check <PR#>        every line of the rules that fails; exit 0 when all hold
#   lo-merge.sh run <PR#>          check, set the merge-order status, merge with a merge commit
#   lo-merge.sh guard              hook (PreToolUse): no other way to merge in the loop's own session
#
# The rules are those of references/merge-and-production.md, "A merge order".
# The tick reads the message and decides that it is an order: a script cannot.
# This script checks what can be checked, when the order is recorded and again
# right before the merge: the message is there and unchanged, it was not
# written before the end of the Slack catch-up or more than
# LO_MERGE_ORDER_HOURS (72) ago, it or its thread names this PR, and its author
# may give the order. Slack says who that is, never the caller.
#
# Who may order: with a permissions file, a person whose mode has `gate: full`
# (the tick still reads the mode's rules); else LO_SLACK_MERGE_EMAILS. A PR
# against the default branch needs --production, and a person in
# LO_SLACK_PROD_EMAILS when there is no permissions file. No email and no
# message text is stored. An order serves one merge.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
BASE=${LO_BASE:-dev}
ORDERS="$HOME/.claude/watchloop/orders"
die() { echo "lo-merge: $*" >&2; exit 1; }
usage() { sed -n '4,10p' "$0" >&2; exit 2; }
PREFIX=${LO_PREFIX:-XXX}
AC="${AGENT_CODEMODE:-$(command -v agent-codemode 2>/dev/null || echo "$HOME/.local/node/bin/agent-codemode")}"
SERVER=${LO_SLACK_SERVER:-slack}

if [ "${1:-}" = guard ]; then
  # A hook in the user's settings, for the sessions gate.sh ran in. exit 2
  # refuses the call. It stops a mistake; a script that merges is not seen.
  in=$(cat); sid=$(jq -r '.session_id // "" | ascii_downcase' <<<"$in" 2>/dev/null) || sid=""
  [ -n "$sid" ] && grep -qxF -- "$sid" "$HOME/.claude/watchloop/loop-sessions" 2>/dev/null || exit 0
  if jq -r '.tool_name // ""' <<<"$in" | grep -qiE '^mcp__.*__(merge_?pull_?request|enable_?pull_?request_?auto_?merge)$' \
    || jq -r '.tool_input.command // ""' <<<"$in" | tr '\n' ' ' \
      | grep -qE 'gh +pr +merge|/pulls/[^ ]+/merge|/merges( |$|["'"'"'])|mergePullRequest|enablePullRequestAutoMerge|set-merge-order\.sh'; then
    echo "The watchloop merges only with lo-merge.sh: record the order, then \`lo-merge.sh run <PR#>\`." >&2; exit 2
  fi
  exit 0
fi
[ $# -ge 2 ] || usage
mode=$1 pr=$2; shift 2
[[ "$pr" =~ ^[1-9][0-9]*$ ]] || die "bad PR number '$pr'"
cd "${LO_REPO:?LO_REPO is not set}"
order="$ORDERS/$pr.json"

in_mails() { local m; for m in $(tr ',' ' ' <<<"$2"); do [ "$(tr 'A-Z' 'a-z' <<<"$m")" != "$1" ] || return 0; done; return 1; }
# gate_of <email>: the gate of the person's mode, from the permissions file on stdin.
gate_of() {
  python3 -I -c '
import re, sys
who, head = sys.argv[1].lower(), sys.stdin.read().split("\n---", 1)[0]
modes = dict(re.findall(r"^  ([\w-]+):\s*\{\s*gate:\s*(\w+)", head, re.M))
part = re.search(r"^callers:.*?\n((?:[ \t]+.*\n?|\s*#.*\n?)*)", head, re.M)
rows = {k.strip(" \"\x27").lower(): v.strip(" \"\x27") for k, v in re.findall(r"^\s+([^#\n]+?):\s*([^#\n]+?)\s*(?:#.*)?$", part.group(1) if part else "", re.M)}
d = re.search(r"^default:\s*([\w-]+)", head, re.M)
mode = rows.get(who) or rows.get("*@" + who.split("@")[-1]) or (d.group(1) if d else "")
print(modes.get(mode, ""))' "$1"
}

# message <channel> <ts>: {email, uid, text} of that Slack message. The search
# quotes every line of a message with "> ", so its text cannot pass for the
# line that says who wrote it; a thread read does not quote.
message() {
  local s=${2%.*} out
  out=$(perl -e 'alarm 60; exec @ARGV' "$AC" call "$SERVER" slack_search_public_and_private --json "$(jq -nc --argjson s "$s" '
    {query: ("after:" + ($s - 172800 | todate[:10])), after: ($s - 1 | tostring), before: ($s + 1 | tostring),
     sort: "timestamp", sort_dir: "asc", limit: 20, include_context: false}')" --text 2>/dev/null </dev/null) || return 1
  jq -r '.results // empty' <<<"$out" 2>/dev/null | awk -v ch="$1" -v ts="$2" '
    function flush() { if (c == ch && t == ts && from != "") { print from; printf "%s", text; n++ } c = ""; t = ""; from = ""; text = ""; body = 0 }
    /^### Result / { flush(); next }
    body && /^>/ { sub(/^> ?/, ""); text = text $0 "\n"; next }
    /^Channel: / { c = $0; sub(/^.*\(ID: /, "", c); sub(/\).*$/, "", c); next }
    /^From: / { from = $0; next }
    /^Message_ts: / { t = $2; next }
    /^Text:/ { body = 1; next }
    END { flush(); exit n != 1 }' | jq -Rsce '
      split("\n") as $l | ($l[0] | capture("<(?<email>[^<>@ ]+@[^<>@ ]+)> \\(ID: (?<uid>[UW][A-Z0-9]+)\\) *$"))
      | .email |= ascii_downcase | select(.email | endswith("@slack-bots.com") | not) | . + {text: ($l[1:] | join("\n"))}' 2>/dev/null
}
# prs_in: the PR numbers a text names, one per line.
prs_in() { grep -oE '(#|/pull/|[Pp][Rr] ?#?)[0-9]+' | grep -oE '[0-9]+$' | sort -un; }
# allowed <channel> <ts> <thread ts or ""> <production>: prints the author's id
# and a sum of the text, or the reason why this message is no order for #$pr.
allowed() {
  local m email named perms
  if "$here/lo-slack-catchup.sh" old "$2"; then echo "that message is from before the Slack catch-up; the person must order it again"; return 1; fi
  [ $(( $(date +%s) - ${2%.*} )) -lt $(( ${LO_MERGE_ORDER_HOURS:-72} * 3600 )) ] || { echo "that order is too old; ask again"; return 1; }
  m=$(message "$1" "$2") && [ -n "$m" ] || { echo "Slack does not show that message, or a bot wrote it"; return 1; }
  named=$(jq -r .text <<<"$m" | prs_in)
  if [ -n "$named" ]; then grep -qx "$pr" <<<"$named" || { echo "that message names another PR"; return 1; }
  elif jq -r .text <<<"$m" | grep -qE "(^|[^0-9])$pr([^0-9]|$)"; then :
  elif [ -n "$3" ]; then
    # "Merge it", in a thread about exactly one PR.
    named=$(perl -e 'alarm 60; exec @ARGV' "$AC" call "$SERVER" slack_read_thread --json "$(jq -nc --arg c "$1" --arg t "$3" '{channel_id: $c, message_ts: $t}')" \
      --text 2>/dev/null </dev/null | jq -r '.messages // empty' 2>/dev/null | prs_in) || named=""
    [ "$named" = "$pr" ] || { echo "neither that message nor its thread names #$pr alone"; return 1; }
  else echo "that message does not name #$pr"; return 1; fi
  email=$(jq -r .email <<<"$m")
  if perms=$("$here/gate.sh" --permissions 2>/dev/null) && [ -n "$perms" ]; then
    [ "$(gate_of "$email" <<<"$perms")" = full ] || { echo "the mode of the person who wrote it does not allow an order"; return 1; }
  elif [ "$4" = true ]; then in_mails "$email" "${LO_SLACK_PROD_EMAILS:-}" || { echo "the person who wrote it may not give a production order"; return 1; }
  else in_mails "$email" "${LO_SLACK_MERGE_EMAILS:-}" || { echo "the person who wrote it may not order a merge"; return 1; }; fi
  echo "$(jq -r .uid <<<"$m") $(jq -r .text <<<"$m" | cksum | tr ' ' -)"
}

if [ "$mode" = order ]; then
  link="" production=false block=false standing=false ch="" ts="" thread="" who=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --link) [ $# -ge 2 ] || usage; link=$2; shift 2 ;;
      --production) production=true; shift ;;
      --knows-block) block=true; shift ;;
      --standing) standing=true; shift ;;
      *) usage ;;
    esac
  done
  if [ "$standing" = true ]; then
    [ -z "$link" ] && [ "$production$block" = falsefalse ] || die "--standing goes alone"
  else
    [[ "$link" =~ ^https://[a-z0-9-]+\.slack\.com/archives/([A-Z0-9]+)/p([0-9]{10})([0-9]{6})(\?.*)?$ ]] \
      || die "an order needs --link, the permalink of the Slack message that gives it"
    ch=${BASH_REMATCH[1]} ts=${BASH_REMATCH[2]}.${BASH_REMATCH[3]}
    [[ ! "$link" =~ thread_ts=([0-9]+\.[0-9]+) ]] || thread=${BASH_REMATCH[1]}
    who=$(allowed "$ch" "$ts" "$thread" "$production") || die "no order for #$pr: $who"
  fi
  mkdir -p "$ORDERS"; chmod 700 "$ORDERS"
  jq -nc --argjson n "$pr" --arg l "$link" --arg c "$ch" --arg t "$ts" --arg th "$thread" --arg w "$who" \
    --argjson p "$production" --argjson b "$block" --argjson s "$standing" \
    '{pr: $n, at: (now | floor), link: $l, channel: $c, ts: $t, thread: $th, who: $w, production: $p, knowsBlock: $b, standing: $s}' > "$order.$$"
  mv "$order.$$" "$order"
  echo "order for #$pr recorded"; exit 0
fi
[ $# -eq 0 ] || usage
case "$mode" in check|run) ;; *) usage ;; esac

[ -s "$order" ] || die "no order on record for #$pr"
o() { jq -e ".$1 == true" "$order" >/dev/null; }
f() { jq -r ".$1 // \"\"" "$order"; }
if o standing; then
  [ $(( $(date +%s) - $(f at) )) -lt $(( ${LO_MERGE_ORDER_HOURS:-72} * 3600 )) ] || die "the order for #$pr is too old; ask again"
else
  # The order as it is in Slack now: withdrawn, edited or not theirs, no merge.
  who=$(allowed "$(f channel)" "$(f ts)" "$(f thread)" "$(f production)") || die "no order for #$pr any more: $who"
  [ "$who" = "$(f who)" ] || die "the order for #$pr was changed in Slack after it was recorded; read it again"
fi

view=$(gh pr view "$pr" --json author,state,isDraft,baseRefName,mergeable,body,headRefOid,files,changedFiles) || die "cannot read #$pr"
default=$(gh repo view --json defaultBranchRef --jq .defaultBranchRef.name) && [ -n "$default" ] || die "cannot read the default branch"
get() { jq -r "$1" <<<"$view"; }
bad=()
[ "$(get .state)" = OPEN ] || bad+=("it is not open")
[ "$(get .isDraft)" = false ] || bad+=("it is a draft")
base=$(get .baseRefName)
if [ "$base" = "$default" ]; then o production || { o standing && [ "$base" = "$BASE" ]; } || bad+=("its base is the default branch, which needs a production order")
elif [ "$base" != "$BASE" ]; then o production || bad+=("its base is $base, not $BASE"); fi
[ "$(get .mergeable)" = MERGEABLE ] || bad+=("it is $(get .mergeable), not MERGEABLE")
body=$(get .body)
if grep -q '^## Blocked on' <<<"$body"; then o knowsBlock || bad+=("it carries \"Blocked on\", and the order does not show that the person knows"); fi
for n in $(grep -oiE 'merge after( #[0-9]+(,| and|, and)?)+' <<<"$body" | grep -oE '[0-9]+' | sort -un); do
  [ "$(gh pr view "$n" --json state --jq .state 2>/dev/null)" = MERGED ] || bad+=("it goes after #$n, which is not merged")
done
# GitHub lists 100 files here; with more, a protected one could be missing.
[ "$(get .changedFiles)" = "$(get '.files | length')" ] || bad+=("it changes more files than can be checked here; a person merges it")
files=$(get '.files[].path')
perm=${LO_PERMISSIONS:-.agents/permissions.md}; perm=${perm#"$PWD/"}
! grep -qxF -- "$perm" <<<"$files" || bad+=("it changes the permissions file, which only a person merges")
if o standing; then
  ! grep -qE '(^|/)(package\.json|package-lock\.json|npm-shrinkwrap\.json|yarn\.lock|pnpm-lock\.yaml|\.env[^/]*)$|(^|/)migrations/|\.prisma$|^\.github/' <<<"$files" \
    || bad+=("the standing order covers no migration, dependency, workflow or setting")
  self=${LO_GH_LOGIN:-$(gh api user --jq .login 2>/dev/null || true)}
  [ -n "$self" ] && [ "$(get .author.login)" = "$self" ] || bad+=("the standing order covers only the loop's own PRs")
  red=$(gh api "repos/{owner}/{repo}/commits/$BASE/check-runs?per_page=100" --jq '[.check_runs[] | select(.conclusion == "failure" or .conclusion == "timed_out")] | length' 2>/dev/null) || red=""
  [[ "$red" =~ ^[1-9][0-9]*$ ]] || bad+=("the build of $BASE does not fail now, or cannot be read")
fi
if [ ${#bad[@]} -gt 0 ]; then printf 'not merged, #%s: %s\n' "$pr" "$(printf '%s; ' "${bad[@]}" | sed 's/; $//')"; exit 1; fi
if [ "$mode" = check ]; then echo "#$pr: every line holds"; exit 0; fi

if [ -x scripts/set-merge-order.sh ]; then
  who="an order in Slack: $(jq -r .link "$order")"; ! o standing || who="the standing order for a broken base build"
  scripts/set-merge-order.sh "$pr" "$who" || die "set-merge-order.sh refused; #$pr is not merged"
fi
# The head that was checked, and no other.
gh pr merge "$pr" --merge --match-head-commit "$(get .headRefOid)" || die "GitHub did not merge #$pr"
mv "$order" "$order.done"
echo "merged #$pr: $(gh pr view "$pr" --json mergeCommit --jq '.mergeCommit.oid // "the merge commit is not there yet"')"
