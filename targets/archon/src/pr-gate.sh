#!/usr/bin/env bash
# pr-gate.sh — what the Archon pack decides about a PR without a model.
# tools/build-target copies it into the pack as .shared/bin/pr-gate.sh; every
# node that reads a PR calls it, so the sweep, the steward's start and the
# router apply one definition.
#
#   pr-gate.sh pr <owner/repo> <n>         the PR as the pack sees it (below)
#   pr-gate.sh classify <owner/repo> <n>   classify-draft.sh's verdict, plus
#                                          evidence, asks, ids and stuck
#   pr-gate.sh mark-stuck <owner/repo> <n> <label> <evidence>
#                                          record that the stage at <label>
#                                          left no new evidence
#
# `pr` prints one line of JSON:
#   ours       the PR is this loop's, by classify-draft.sh's own tests: the
#              marker in the body (anchored, so lo:night is not lo:nightly),
#              not from a fork, opened by a log author. When it is false the
#              pack acts on nothing of the PR, whatever its comments say.
#   why        why not, when ours is false
#   state, draft, branch, head
#   asks       the comments and reviews 2a acts on, as "comment <id> by
#              <login>, …", oldest first: one-log-comment's definition, from
#              trusted people only. Trusted is FEEDBACK_LOGINS when set,
#              otherwise an OWNER, MEMBER or COLLABORATOR of the repository
#              (GitHub's author_association), so a stranger's comment on a
#              public repo steers nothing. Empty when ours is false.
#   ids        the same ids joined by "-", for a delivery id
#   feedback   what classify-draft.sh gets as LO_FEEDBACK_LOGINS: the setting
#              when set, otherwise the trusted people of this PR, or "-" (no
#              one) when there is none
#   evidence   what any stage changes when it does anything at all: the head,
#              the number of log entries, the newest comment or review by a
#              trusted person (as for asks) or a log author, and a checksum of
#              the body. A stranger's comment changes none of it.
#   stuck_at   the label of the stuck record when the evidence is unchanged
#              since it was written, else ""
#
# `classify` runs the pinned classify-draft.sh with LO_FEEDBACK_LOGINS set as
# above and adds evidence, asks, ids and stuck (the record's label is this
# verdict's state). When the PR cannot be read it prints classify-draft.sh's
# unknown verdict and exits 3.
#
# Environment: LO_OWNER, LO_LOG_AUTHORS (empty: the token's login),
# LO_FEEDBACK_LOGINS and LO_FEEDBACK_SINCE as for classify-draft.sh, and every
# other LO_* it reads, passed through; CLASSIFY_NOW pins the clock (tests);
# PG_CLASSIFY, the pinned classify-draft.sh (for classify); PG_STATE, a
# directory for the stuck records (classify and mark-stuck).
# Needs bash, gh and jq; reads GitHub through `gh api` only.
# Exit 0 with JSON, 2 on bad usage, 3 when GitHub could not be read.
set -uo pipefail

die() { echo "pr-gate.sh: $2" >&2; exit "$1"; }
usage() { die 2 "usage: pr-gate.sh pr|classify <owner/repo> <n> | mark-stuck <owner/repo> <n> <label> <evidence>"; }
cmd=${1:-}; repo=${2:-}; num=${3:-}
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || usage
printf '%s' "$num" | grep -Eq '^[0-9]+$' || usage
command -v jq >/dev/null || die 3 "jq not found"

authors() {
  if [ -n "${LO_LOG_AUTHORS:-}" ]; then printf '%s' "$LO_LOG_AUTHORS"
  else gh api user --jq .login 2>/dev/null; fi
}

stuck_file() {
  [ -n "${PG_STATE:-}" ] || die 2 "set PG_STATE"
  printf '%s/stuck/pr-%s' "$PG_STATE" "$num"
}

# view: the PR, its comments and its reviews, read into one line of JSON.
view() {
  local pr cs rs who now raw sum
  who=$(authors) && [ -n "$who" ] || { echo "the token's login cannot be read: set LO_LOG_AUTHORS"; return 3; }
  pr=$(gh api "repos/$repo/pulls/$num" 2>&1) || { echo "cannot read PR $num: $pr"; return 3; }
  cs=$(gh api "repos/$repo/issues/$num/comments?per_page=100" --paginate 2>&1 | jq -sc 'add // []' 2>/dev/null) \
    || { echo "cannot read the comments of PR $num"; return 3; }
  rs=$(gh api "repos/$repo/pulls/$num/reviews?per_page=100" --paginate 2>&1 | jq -sc 'add // []' 2>/dev/null) \
    || { echo "cannot read the reviews of PR $num"; return 3; }
  now=${CLASSIFY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  raw=$(jq -nc --argjson p "$pr" --argjson c "$cs" --argjson r "$rs" '{pr: $p, comments: $c, reviews: $r}' 2>/dev/null) \
    || { echo "PR $num: an unexpected reply"; return 3; }
  sum=$(jq -j '.pr.body // ""' <<<"$raw" | cksum | cut -d' ' -f1)
  jq -c --arg owner "${LO_OWNER:-}" --arg authors "$who" --arg allow "${LO_FEEDBACK_LOGINS:-}" \
        --arg fsince "${LO_FEEDBACK_SINCE:-}" --arg now "$now" --arg sum "$sum" '
    def esc: gsub("(?<c>[.*+?^${}()|\\[\\]\\\\/-])"; "\\\(.c)");
    def logins: ascii_downcase | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0));
    # "name" is a user, "name[bot]" an App: the key classify-draft.sh uses.
    def who_key: if . == null then "" else
      ((.login // "") | ascii_downcase | sub("\\[bot\\]$"; "")) + (if .type == "Bot" then "[bot]" else "" end) end;
    # What a person wrote, without what they quoted (classify-draft.sh).
    def visible: gsub("(?s)```.*?```"; "") | gsub("(?s)~~~.*?~~~"; "")
      | gsub("(?s)<!--(?! 🌙).*?-->"; "") | gsub("(?m)^[ \\t]*>.*$"; "");
    ("🌙" + (if $owner != "" then " lo:" + $owner else "" end)) as $m
    | ($m | esc) as $me
    | ($authors | logins) as $trusted
    | ($allow | logins | map(sub("\\[bot\\]$"; ""))) as $who
    | def trusted_who: who_key as $k | $trusted | index($k) != null;
    def person: .user != null and (.user.type // "") != "Bot";
    .pr as $p
    | .comments as $cs | .reviews as $rs
    # The log: entries in lo-log.sh shape, in log comments of a log author.
    | [ $cs[] | select(.user | trusted_who) | select(.body // "" | test("(?m)^<!-- " + $me + " log -->")) | .body
        | capture("(?:</details>|<!-- " + $me + " log -->\\r?\\n[^\\r\\n]*)\\r?\\n\\r?\\n<!-- " + $me
                  + " entry kind=(?<k>[a-z-]+) at=(?<at>\\S+) sha=(?<sha>\\S*)(?: ack:(?<ack>[0-9]+))?(?: " + $me
                  + " adopt-review)? -->\\r?\\n<details>"; "g") ] as $es
    | [ $es[] | select(.ack != null) | {id: (.ack | tonumber), at} ] as $acks
    | ([ ($fsince | select(. != "")), ($now | fromdateiso8601 - 14 * 86400 | todate) ] | max) as $since
    | def trusted_person: if ($who | length) > 0 then ((.user.login | ascii_downcase) as $l | $who | index($l) != null)
                          else (.author_association // "") as $a | [ "OWNER", "MEMBER", "COLLABORATOR" ] | index($a) != null end;
    def acked($edited): .id as $id | [ $acks[] | select(.id == $id) | select(.at >= $edited) ] | length > 0;
    ($p.head.repo == null or $p.head.repo.full_name != $p.base.repo.full_name) as $fork
    | (if ($p.body // "" | test($me + "(?![A-Za-z0-9_-])") | not) then "no \($m) marker in the body"
       elif $fork then "from a fork"
       elif ($p.user | trusted_who | not) then "opened by \($p.user.login // "ghost"), not a log author"
       else null end) as $not
    | ([ ($cs[] | select(person) | select(.body // "" | visible | contains("🌙") | not)
          | select(.created_at >= $since) | select(trusted_person) | select(acked(.updated_at) | not)
          | {kind: "comment", id, login: .user.login, at: .created_at}),
         ($rs[] | select(person) | select((.body // "") != "" or .state == "CHANGES_REQUESTED")
          | select((.submitted_at // "") >= $since) | select(.body // "" | visible | contains("🌙") | not)
          | select(trusted_person) | select(acked(.submitted_at) | not)
          | {kind: "review", id, login: .user.login, at: .submitted_at}) ]
       | sort_by(.at)
       | if $not == null then . else [] end) as $asks
    | {number: $p.number, ours: ($not == null), why: ($not // "ours"),
       state: (if $p.merged_at != null then "MERGED" else ($p.state | ascii_upcase) end),
       draft: ($p.draft == true), branch: ($p.head.ref // ""), head: ($p.head.sha // ""),
       asks: ($asks | map("\(.kind) \(.id) by \(.login)") | join(", ")),
       ids: ($asks | map(.id | tostring) | join("-")),
       feedback: (if ($who | length) > 0 then ($who | join(","))
                  else ([ ($cs[], $rs[]) | select(person) | select(trusted_person) | .user.login ] | unique
                        | if length == 0 then "-" else join(",") end) end),
       evidence: ([ ($p.head.sha // ""), ($es | length | tostring),
                    # Only what the people the loop listens to wrote: a stranger
                    # can neither clear a stuck record nor hide that a stage made no progress.
                    ([ ($cs[] | select((person and trusted_person) or (.user | trusted_who)) | .updated_at),
                       ($rs[] | select(person and trusted_person) | .submitted_at // empty) ] | max // ""),
                    $sum ] | join("|"))}
  ' <<<"$raw" 2>/dev/null || { echo "PR $num: an unexpected reply"; return 3; }
}

# with_stuck: add stuck_at, from the record, to a view.
with_stuck() {
  local rec="" f
  if [ -n "${PG_STATE:-}" ]; then f=$(stuck_file); rec=$(cat "$f" 2>/dev/null || true); fi
  jq -c --arg rec "$rec" '. + {stuck_at: (($rec | split("|")) as $r
      | if ($r | length) > 1 and ($r[1:] | join("|")) == .evidence then $r[0] else "" end)}'
}

case "$cmd" in
  pr)
    [ $# -eq 3 ] || usage
    v=$(view) || die 3 "$v"
    with_stuck <<<"$v" ;;
  classify)
    [ $# -eq 3 ] || usage
    [ -x "${PG_CLASSIFY:-}" ] || die 2 "PG_CLASSIFY does not name the pinned classify-draft.sh"
    if ! v=$(view); then
      jq -nc --arg r "$v" '{state: "unknown", held: false, head: "", reasons: $r, evidence: "", asks: "", ids: "", stuck: false}'
      exit 3
    fi
    v=$(with_stuck <<<"$v")
    out=$(LO_FEEDBACK_LOGINS=$(jq -r .feedback <<<"$v") LO_LOG_AUTHORS=$(authors) "$PG_CLASSIFY" "$repo" "$num"); rc=$?
    case "$rc" in 0|2|3) ;; *) out='{"state":"unknown","held":false,"head":"","reasons":"classify-draft.sh exited '$rc'"}'; rc=3 ;; esac
    jq -c --argjson v "$v" '. + {evidence: $v.evidence, asks: $v.asks, ids: $v.ids,
      stuck: (.state != "unknown" and $v.stuck_at == .state)}' <<<"$out"
    exit "$rc" ;;
  mark-stuck)
    [ $# -eq 5 ] || usage
    f=$(stuck_file); mkdir -p "$(dirname "$f")" || die 3 "cannot write $f"
    printf '%s|%s' "$4" "$5" > "$f" || die 3 "cannot write $f"
    echo "stuck at $4 on PR $num; the record clears when the PR changes" >&2 ;;
  *) usage ;;
esac
