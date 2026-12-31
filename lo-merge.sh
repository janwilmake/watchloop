#!/usr/bin/env bash
# lo-merge.sh — merge one PR on a recorded order, and nothing else.
#
#   lo-merge.sh order <PR#> --from <email> --link <Slack permalink> [--production] [--knows-block]
#                                  record a person's order; the caller read it in Slack
#   lo-merge.sh order <PR#> --standing      the standing order: a small fix of a broken base build
#   lo-merge.sh check <PR#>        every line of the rules that fails; exit 0 when all hold
#   lo-merge.sh run <PR#>          check, set the merge-order status, merge with a merge commit
#
# The rules are those of references/merge-and-production.md, "A merge order".
# The tick records the order; the merge-order agent may only call `run` for its
# own PR (lo-spawn.sh writes that allow rule), so the text of a PR cannot make
# it merge another one, or merge without an order.
#
# Who may order: with a permissions file, a person whose mode has `gate: full`
# (the tick still reads the mode's rules); else LO_SLACK_MERGE_EMAILS. A PR
# against the default branch needs --production, and a person in
# LO_SLACK_PROD_EMAILS when there is no permissions file. The email is checked
# and not stored. An order serves one merge, for LO_MERGE_ORDER_HOURS (72).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
BASE=${LO_BASE:-dev}
ORDERS="$HOME/.claude/watchloop/orders"
die() { echo "lo-merge: $*" >&2; exit 1; }
usage() { sed -n '4,9p' "$0" >&2; exit 2; }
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

if [ "$mode" = order ]; then
  from="" link="" production=false block=false standing=false
  while [ $# -gt 0 ]; do
    case "$1" in
      --from|--link) [ $# -ge 2 ] || usage ;;
      --production) production=true; shift; continue ;;
      --knows-block) block=true; shift; continue ;;
      --standing) standing=true; shift; continue ;;
      *) usage ;;
    esac
    case "$1" in --from) from=$(tr 'A-Z' 'a-z' <<<"$2") ;; --link) link=$2 ;; esac
    shift 2
  done
  if [ "$standing" = true ]; then
    [ -z "$from$link" ] && [ "$production" = false ] || die "--standing goes alone"
  else
    [[ "$link" =~ ^https://[a-z0-9-]+\.slack\.com/archives/[A-Z0-9]+/p[0-9]+ ]] || die "an order needs --link, the permalink of the Slack message that gives it"
    [ -n "$from" ] || die "an order needs --from, the email in the header of that message"
    if perms=$("$here/gate.sh" --permissions 2>/dev/null) && [ -n "$perms" ]; then
      [ "$(gate_of "$from" <<<"$perms")" = full ] || die "this person's mode does not allow an order"
    elif [ "$production" = true ]; then in_mails "$from" "${LO_SLACK_PROD_EMAILS:-}" || die "this person may not give a production order"
    else in_mails "$from" "${LO_SLACK_MERGE_EMAILS:-}" || die "this person may not order a merge"; fi
  fi
  mkdir -p "$ORDERS"; chmod 700 "$ORDERS"
  jq -nc --argjson n "$pr" --arg l "$link" --argjson p "$production" --argjson b "$block" --argjson s "$standing" \
    '{pr: $n, at: (now | floor), link: $l, production: $p, knowsBlock: $b, standing: $s}' > "$order.$$"
  mv "$order.$$" "$order"
  echo "order for #$pr recorded"; exit 0
fi
[ $# -eq 0 ] || usage
case "$mode" in check|run) ;; *) usage ;; esac

[ -s "$order" ] || die "no order on record for #$pr"
[ $(( $(date +%s) - $(jq -r .at "$order") )) -lt $(( ${LO_MERGE_ORDER_HOURS:-72} * 3600 )) ] || die "the order for #$pr is too old; ask again"
o() { jq -e ".$1 == true" "$order" >/dev/null; }

view=$(gh pr view "$pr" --json state,isDraft,baseRefName,mergeable,body,headRefOid,files,changedFiles) || die "cannot read #$pr"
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
