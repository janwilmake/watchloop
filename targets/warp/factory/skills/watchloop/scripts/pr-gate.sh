#!/usr/bin/env bash
# pr-gate.sh — what a runtime decides about a PR without a model.
# Shared by the targets: tools/build-target copies it into each one (the Archon
# pack's .shared/bin/, the Warp factory's skills/watchloop/scripts/). Every
# step that reads a PR calls it, so the polls, the steward's start and the
# router apply one definition.
#
#   pr-gate.sh pr <owner/repo> <n>         the PR as the runtime sees it (below)
#   pr-gate.sh classify <owner/repo> <n>   classify-draft.sh's verdict, plus
#                                          evidence, asks, ids and stuck
#   pr-gate.sh mark-stuck <owner/repo> <n> <label> <evidence>
#                                          record that the stage at <label>
#                                          left no new evidence
#   pr-gate.sh lease <owner/repo> <n> <run> <ttl-seconds> [<state> <budget> [<per-day>]]
#                                          (PG_RECORD=log) take or renew the PR
#                                          for one run, and with <state> record
#                                          a dispatch at it, within <budget> per
#                                          head and asks and <per-day> per 24
#                                          hours at any head
#   pr-gate.sh release <owner/repo> <n> <run>
#                                          (PG_RECORD=log) end the run's lease
#
# `pr` prints one line of JSON:
#   ours       the PR is this loop's, by classify-draft.sh's own tests: the
#              marker in the body (anchored, so lo:night is not lo:nightly),
#              not from a fork, opened by a log author. When it is false the
#              runtime acts on nothing of the PR, whatever its comments say.
#   why        why not, when ours is false
#   state, draft, branch, head
#   updated    the PR's updated_at, for a poll that leaves a busy PR alone
#   asks       the comments and reviews 2a acts on, as "comment <id> by
#              <login>, …", oldest first: the feedback rule (JQ_FEEDBACK
#              below), which classify-draft.sh carries byte for byte, over
#              the PR's comments, reviews and review line comments. Only
#              trusted people ask: FEEDBACK_LOGINS when set, otherwise an
#              OWNER, MEMBER or COLLABORATOR of the repository (GitHub's
#              author_association), so a stranger's comment on a public repo
#              steers nothing. With PG_RECORD=log a log author is never a
#              trusted person: the loop's own login is not a person, so its
#              comments ask nothing and are no evidence. Empty when ours is
#              false.
#   ids        the same ids joined by "-", for a delivery id
#   bodies     each of those ids to its words (a review with its line comments),
#              at most 4000 characters: what a step with no model quotes when it
#              writes the `human` entry of a comment sent to rework
#   left_out   without LO_FEEDBACK_LOGINS: how many comments the rule would
#              ask about if every author counted, but the author association
#              left out (not the owner, a member or a collaborator); 0 when
#              LO_FEEDBACK_LOGINS is set or the PR is not ours. `pr` and
#              `classify` also say it on stderr, for the run's log
#   feedback   what classify-draft.sh gets as LO_FEEDBACK_LOGINS: the setting
#              when set, otherwise the trusted people of this PR, or "-" (no
#              one) when there is none
#   evidence   what any stage changes when it does anything at all: the head,
#              the number of log entries other than notes, the newest comment
#              or review by a trusted person (as for asks), and a checksum of
#              the body. A stranger's comment changes none of it, nor does a
#              bot's comment (a platform's progress note), nor a `note` entry:
#              a note moves no gate except the screenshot gate's "Not visual",
#              which changes the verdict instead, so a stage that only writes
#              notes is a stage that did nothing. Nor does a comment of the
#              loop's own (its log, its lease).
#   evkey      the evidence's checksum, as stuck notes and dispatch records
#              name it
#   stuck_at   the label of the stuck record when the evidence is unchanged
#              since it was written, else "" (the newest, in log mode)
#   stuck_in   every label a stuck record holds at this evidence: [stuck_at]
#              in file mode; in log mode each record whose key is this
#              evidence's, so a later record adds a label and never takes
#              one away. A verdict is stuck when its state is in stuck_in.
#   lease      (PG_RECORD=log; empty otherwise) {holder, until, dispatches}:
#              the run that holds the PR, or "" (below), and every dispatch
#              record of every run, oldest first, as {run, state, head, ids,
#              ev, at}
#
# `classify` runs the pinned classify-draft.sh with LO_FEEDBACK_LOGINS set as
# above and adds evidence and stuck (the record's label is this verdict's
# state). Its asks and ids are the verdict's own, so needs-answer and asks
# come from one read; empty when ours is false. A needs-answer with no asks
# is never passed on: it reads as unknown (exit 3). When the PR cannot be
# read it prints classify-draft.sh's unknown verdict and exits 3.
#
# The stuck record lives where PG_RECORD says:
#   file (default)  $PG_STATE/stuck/pr-<n>, for a runtime with a disk that
#                   outlives its runs (Archon)
#   log             the PR's own log comment, for a runtime whose runs keep no
#                   disk (Warp): mark-stuck writes a `note` entry through the
#                   log writer, "Stuck at <label> [<key>]: …", where <key> is
#                   the checksum of the evidence. A note counts only in exactly
#                   that form (the whole summary line, kind note, in a log
#                   comment of a log author), and only while its key is the
#                   current evidence's: the newest such note is the record. A
#                   note with another key, an agent's included, neither holds
#                   nor releases. The note is visible to a person on the PR.
#
# The lease (PG_RECORD=log only): a runtime that can start two runs on one PR
# (a comment and a finished check suite, say) and keeps no disk between them
# holds the PR for one run at a time in a comment of the log author's own, one
# per run, created by `lease`:
#   <!-- 🌙 lo:<owner> lease run=<run> -->
#   🌙 <one line for a person>
#   <!-- 🌙 lo:<owner> dispatch run=<run> state=<s> head=<sha> ids=<ids> ev=<key> at=<t> until=<t> -->
#   <!-- 🌙 lo:<owner> renew run=<run> at=<t> until=<t> -->
#   <!-- 🌙 lo:<owner> release run=<run> at=<t> -->
# A lease is live from its first line until its latest `until`, or a
# `release`. The holder is the live lease with the lowest comment id: GitHub
# numbers comments in the order it creates them, so two runs that both found
# the PR free and both wrote see the same winner when they read again, and the
# loser deletes its comment. That holds only while a comment id is the time
# its lease began, so a lease comment that ended or was released is never
# edited again: a run whose lease ended writes a new comment. Only one run
# edits each lease comment, so an edit loses nothing. `lease` refuses when another run holds the PR, and, given a
# state, when the PR was already dispatched <budget> times at that state, head
# and asks: across runs, a stage that keeps failing at one head ends there; and
# with <per-day>, when it was dispatched that many times at that state in the
# last 24 hours, at any head. A renewal (no state) keeps the run's live lease,
# or takes a PR the run never held; it never takes back a lease that ended or
# was released. An `until` more than PG_LEASE_MAX seconds (default 7200) after
# now is ignored, and a time to live above it is refused.
# The dispatch records are also what a runtime with no disk compares the next
# verdict with: the same state at the same evidence means the stage did nothing.
#
# Environment: LO_OWNER, LO_LOG_AUTHORS (empty: the token's login),
# LO_FEEDBACK_LOGINS and LO_FEEDBACK_SINCE as for classify-draft.sh, and every
# other LO_* it reads, passed through; CLASSIFY_NOW pins the clock (tests);
# PG_CLASSIFY, the pinned classify-draft.sh (for classify); PG_RECORD, file or
# log; PG_STATE, a directory for the stuck records (file); PG_LOG_WRITER, the
# log writer as a command that takes lo-log.sh's arguments (log).
# A lease, a renewal and a release are written with `gh api` to the lease
# comment, not through the log writer.
# Needs bash, gh and jq; reads GitHub through `gh api` only: REST, plus one
# GraphQL read of when each comment was last edited (lastEditedAt, the time
# classify-draft.sh uses; REST's updated_at also moves without an edit).
# Exit 0 with JSON, 2 on bad usage, 3 when GitHub could not be read.
set -uo pipefail

die() { echo "pr-gate.sh: $2" >&2; exit "$1"; }
usage() { die 2 "usage: pr-gate.sh pr|classify <owner/repo> <n> | mark-stuck <owner/repo> <n> <label> <evidence> | lease <owner/repo> <n> <run> <ttl-seconds> [<state> <budget> [<per-day>]] | release <owner/repo> <n> <run>"; }
cmd=${1:-}; repo=${2:-}; num=${3:-}
printf '%s' "$repo" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' || usage
printf '%s' "$num" | grep -Eq '^[0-9]+$' || usage
command -v jq >/dev/null || die 3 "jq not found"

authors() {
  if [ -n "${LO_LOG_AUTHORS:-}" ]; then printf '%s' "$LO_LOG_AUTHORS"
  else gh api user --jq .login 2>/dev/null; fi
}

leasemax=${PG_LEASE_MAX:-7200}
printf '%s' "$leasemax" | grep -Eq '^[1-9][0-9]*$' || die 2 "PG_LEASE_MAX is seconds, not $leasemax"
record=${PG_RECORD:-file}
case "$record" in file|log) ;; *) die 2 "PG_RECORD is file or log, not $record" ;; esac

stuck_file() {
  [ -n "${PG_STATE:-}" ] || die 2 "set PG_STATE"
  printf '%s/stuck/pr-%s' "$PG_STATE" "$num"
}

# key: the checksum of an evidence string, as a stuck note names it.
key() { printf '%s' "$1" | cksum | cut -d' ' -f1; }

# --- the feedback rule: byte for byte the same in checks/classify-draft.sh and checks/pr-gate.sh ---
# What needs an answer, as the reference gate.sh on main reads it (the fix
# stack, #35 to #42, landed there). Each script turns what it
# read (GraphQL in classify-draft.sh, REST in pr-gate.sh) into items
#   {kind: "comment"|"review", id, login, key, bot, assoc, body, at, edited,
#    state, lines, line_bodies}
# and both apply this one rule to them, so they cannot disagree. at is the
# date the 14-day window tests: a comment's updatedAt (gate.sh asks for the
# comments updated since), a review's submittedAt. edited is when a comment
# was last edited, null when never and for a review (REST shows no edit of a
# review). key is who_key. lines is how many line comments a review carries,
# line_bodies the text of up to 100 of them. A comment or review with no
# author is not a person's: bot is true.
# feedback($acks; $since; $who; $trusted; $selfnotperson) keeps an item when
#   - it is not a bot's;
#   - it is a comment, or a review that has a body, requests changes or
#     carries line comments: an empty approval is not feedback;
#   - its at is inside the window ($since);
#   - it is not the loop's own. Only a log author ($trusted) writes the loop's
#     own, and only with a 🌙 outside quoted lines and code: in its text, or,
#     for a review with no body, in every one of its line comments (a reply in
#     a review thread). A 🌙 from anyone else is a person talking, and so is
#     a log author's 🌙 inside a quote. With $selfnotperson (PG_RECORD=log,
#     where the log author is an account no person uses) nothing a log author
#     writes is feedback;
#   - its author is in $who (LO_FEEDBACK_LOGINS) when that is set, else the
#     repository's OWNER, a MEMBER or a COLLABORATOR;
#   - no ack answers it, or the comment was edited after that ack.
# A minimized comment counts, as in gate.sh: REST cannot see minimizing.
# Oldest first; fb_line spells one as "comment <id> by <login>".
JQ_FEEDBACK='
  def fb_visible: gsub("(?s)```.*?```"; "") | gsub("(?s)~~~.*?~~~"; "")
    | gsub("(?s)<!--(?! 🌙).*?-->"; "") | gsub("(?m)^[ \\t]*>.*$"; "");
  def fb_mine: fb_visible | contains("🌙");
  def fb_since($fsince; $nows): [ $fsince, ($nows - 14 * 86400 | todate) ] | max;
  def feedback($acks; $since; $who; $trusted; $selfnotperson):
    [ .[]
      | select(.bot | not)
      | select(.kind == "comment" or .body != "" or .state == "CHANGES_REQUESTED" or .lines > 0)
      | select(.at >= $since)
      | (.key as $k | $trusted | index($k) != null) as $self
      | select(($self and $selfnotperson) | not)
      | select(($self and ((.body | fb_mine)
                or (.body == "" and .lines > 0 and (.line_bodies | length) == .lines
                    and all(.line_bodies[]; fb_mine)))) | not)
      | select(if ($who | length) > 0 then ((.login | ascii_downcase) as $l | $who | index($l) != null)
               else (.assoc as $a | ["OWNER", "MEMBER", "COLLABORATOR"] | index($a) != null) end)
      | select(. as $c | [ $acks[] | select(.id == $c.id) | select($c.edited == null or .at >= $c.edited) ]
               | length == 0) ]
    | sort_by(.at, .id);
  def fb_line: "\(.kind) \(.id) by \(.login)";
'
# --- end of the feedback rule ---

# view: the PR, its comments and its reviews, read into one line of JSON.
view() {
  local pr cs rs lc ed who now raw sum out
  who=$(authors) && [ -n "$who" ] || { echo "the token's login cannot be read: set LO_LOG_AUTHORS"; return 3; }
  pr=$(gh api "repos/$repo/pulls/$num" 2>&1) || { echo "cannot read PR $num: $pr"; return 3; }
  cs=$(gh api "repos/$repo/issues/$num/comments?per_page=100" --paginate 2>&1 | jq -sc 'add // []' 2>/dev/null) \
    || { echo "cannot read the comments of PR $num"; return 3; }
  rs=$(gh api "repos/$repo/pulls/$num/reviews?per_page=100" --paginate 2>&1 | jq -sc 'add // []' 2>/dev/null) \
    || { echo "cannot read the reviews of PR $num"; return 3; }
  # The line comments of the reviews: a review with only line comments is
  # feedback (the feedback rule), and the loop's replies in a review thread
  # are told apart by them.
  lc=$(gh api "repos/$repo/pulls/$num/comments?per_page=100" --paginate 2>&1 | jq -sc 'add // []' 2>/dev/null) \
    || { echo "cannot read the line comments of PR $num"; return 3; }
  # When each comment was last edited, as classify-draft.sh reads it: GraphQL's
  # lastEditedAt. REST has no edit time, and its updated_at also moves without
  # an edit, so an acked comment would read as asking again. Owner and name go
  # as strings (-f): -F would turn a repo named 2048 or true into a number or
  # a boolean, which GraphQL refuses for a String!.
  ed=$(gh api graphql --paginate -f owner="${repo%%/*}" -f name="${repo#*/}" -F num="$num" -f query='
      query($owner: String!, $name: String!, $num: Int!, $endCursor: String) {
        repository(owner: $owner, name: $name) { pullRequest(number: $num) {
          comments(first: 100, after: $endCursor) { pageInfo { hasNextPage endCursor } nodes { databaseId lastEditedAt } } } } }' 2>&1 \
       | jq -sc '[ .[].data.repository.pullRequest.comments.nodes[] | {key: (.databaseId | tostring), value: .lastEditedAt} ]
                 | from_entries' 2>/dev/null) \
    || { echo "cannot read when the comments of PR $num were edited"; return 3; }
  now=${CLASSIFY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
  raw=$(jq -nc --argjson p "$pr" --argjson c "$cs" --argjson r "$rs" --argjson l "$lc" --argjson e "$ed" \
        '{pr: $p, comments: $c, reviews: $r, lines: $l, edited: $e}' 2>/dev/null) \
    || { echo "PR $num: an unexpected reply"; return 3; }
  sum=$(jq -j '.pr.body // ""' <<<"$raw" | cksum | cut -d' ' -f1)
  out=$(jq -c --arg owner "${LO_OWNER:-}" --arg authors "$who" --arg allow "${LO_FEEDBACK_LOGINS:-}" \
        --arg fsince "${LO_FEEDBACK_SINCE:-2026-08-18T17:00:00Z}" --arg now "$now" --arg sum "$sum" --arg record "$record" \
        --argjson leasemax "$leasemax" "$JQ_FEEDBACK"'
    def esc: gsub("(?<c>[.*+?^${}()|\\[\\]\\\\/-])"; "\\\(.c)");
    def logins: ascii_downcase | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0));
    # "name" is a user, "name[bot]" an App: the key classify-draft.sh uses.
    def who_key: if . == null then "" else
      ((.login // "") | ascii_downcase | sub("\\[bot\\]$"; "")) + (if .type == "Bot" then "[bot]" else "" end) end;
    ("🌙" + (if $owner != "" then " lo:" + $owner else "" end)) as $m
    | ($m | esc) as $me
    | ($authors | logins) as $trusted
    | ($allow | logins | map(sub("\\[bot\\]$"; ""))) as $who
    | def trusted_who: who_key as $k | $trusted | index($k) != null;
    def person: .user != null and (.user.type // "") != "Bot";
    .pr as $p
    | .comments as $cs | .reviews as $rs | (.edited // {}) as $edits
    # The log: entries in lo-log.sh shape, in log comments of a log author.
    | [ $cs[] | select(.user | trusted_who) | select(.body // "" | test("(?m)^<!-- " + $me + " log -->")) | .body
        | capture("(?:</details>|<!-- " + $me + " log -->\\r?\\n[^\\r\\n]*)\\r?\\n\\r?\\n<!-- " + $me
                  + " entry kind=(?<k>[a-z-]+) at=(?<at>\\S+) sha=(?<sha>\\S*)(?: ack:(?<ack>[0-9]+))?(?: " + $me
                  + " adopt-review)? -->\\r?\\n<details>(?:\\r?\\n\\r?\\n<summary>(?<line>[^\\r\\n]*)</summary>)?"; "g") ] as $all
    # A stuck note (PG_RECORD=log) is the record, not evidence; no note is.
    # Exactly the line mark-stuck writes, as lo-log.sh renders a note: the
    # time, then the record and nothing else.
    | def stuck_note: .k == "note" and ((.line // "")
        | test("^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} · Stuck at [a-z-]+ \\[[0-9]+\\]: no new evidence; a person looks$"));
    [ $all[] | select(stuck_note | not) ] as $es
    | [ $es[] | select(.k != "note") ] as $progress
    # The lease comments of a log author, one per run (see the header).
    | [ $cs[] | select(.user | trusted_who)
        | (.body // "" | [ capture("(?m)^<!-- " + $me + " lease run=(?<run>[0-9a-f]{8,40}) -->\r?$") ] | first // null) as $l
        | select($l != null)
        | {id, run: $l.run,
           lines: [ .body | capture("(?m)^<!-- " + $me + " (?<k>dispatch|renew|release) run=" + $l.run
                     + "(?: state=(?<state>[a-z-]+) head=(?<head>[0-9a-f]*) ids=(?<ids>[0-9-]*) ev=(?<ev>[0-9]*))?"
                     + " at=(?<at>[0-9TZ:-]+)(?: until=(?<until>[0-9TZ:-]+))? -->\r?$"; "g") ]} ] as $leases
    # An end time further ahead than PG_LEASE_MAX is not one this loop wrote:
    # it is ignored, so no comment can hold the PR for longer than that.
    | (($now | fromdateiso8601) + $leasemax | todate) as $ceiling
    | [ $leases[] | . + {until: ([ .lines[] | .until // empty | select(. <= $ceiling) ] | max // ""),
                         ended: ((.lines | last | .k // "release") == "release")}
        | . + {live: ((.ended | not) and .until > $now)} ] as $leases
    | ([ $leases[] | select(.live) ] | sort_by(.id) | first // null) as $holder
    # Every stuck record. Which one holds is decided against the evidence
    # (with_stuck): one with another key holds nothing, so a later note cannot
    # release what an earlier one holds.
    | [ $all[] | select(stuck_note) | .line | capture(" · Stuck at (?<at>[a-z-]+) \\[(?<key>[0-9]+)\\]:") ] as $notes
    | [ $es[] | select(.ack != null) | {id: (.ack | tonumber), at} ] as $acks
    | fb_since($fsince; $now | fromdateiso8601) as $since
    # With the record in the PR log (PG_RECORD=log), the loop writes as its own
    # login, an account no person uses: what that login writes is the loop
    # itself, never a request of a person and never progress, or an agent that
    # breaks the no-comment rule would make a new ask (and a new budget) and
    # new evidence each pass. In Archon (file) the log author is the person
    # whose login the loop borrows, and their comments count.
    | def trusted_person: if $record == "log" and (.user | trusted_who) then false
                          elif ($who | length) > 0 then ((.user.login | ascii_downcase) as $l | $who | index($l) != null)
                          else (.author_association // "") as $a | [ "OWNER", "MEMBER", "COLLABORATOR" ] | index($a) != null end;
    # The comments, reviews and line comments read here, as items of the
    # feedback rule (JQ_FEEDBACK above).
    ([ .lines[] | select(.pull_request_review_id != null) ] | group_by(.pull_request_review_id)
     | map({key: (.[0].pull_request_review_id | tostring), value: (sort_by(.id) | map(.body // ""))})
     | from_entries) as $lines
    | [ ($cs[]
        | {kind: "comment", id, login: (.user.login // "ghost"), key: (.user | who_key),
           bot: (.user == null or .user.type == "Bot"), assoc: (.author_association // ""), body: (.body // ""),
           at: (.updated_at // .created_at // ""),
           edited: ($edits[.id | tostring] // null),
           state: null, lines: 0, line_bodies: []}),
      ($rs[] | ($lines[.id | tostring] // []) as $l
        | {kind: "review", id, login: (.user.login // "ghost"), key: (.user | who_key),
           bot: (.user == null or .user.type == "Bot"), assoc: (.author_association // ""), body: (.body // ""),
           at: (.submitted_at // ""), edited: null, state, lines: ($l | length), line_bodies: $l[0:100]}) ] as $items
    | ($p.head.repo == null or $p.head.repo.full_name != $p.base.repo.full_name) as $fork
    | (if ($p.body // "" | test($me + "(?![A-Za-z0-9_-])") | not) then "no \($m) marker in the body"
       elif $fork then "from a fork"
       elif ($p.user | trusted_who | not) then "opened by \($p.user.login // "ghost"), not a log author"
       else null end) as $not
    | ($items | feedback($acks; $since; $who; $trusted; $record == "log")
       | if $not == null then . else [] end) as $asks
    # The comments the author association left out: what the same rule would
    # ask with every author trusted, less what it asks. Only without
    # FEEDBACK_LOGINS, whose list is the choice of the user.
    | (if $not != null or ($who | length) > 0 then 0
       else ($items | map(.assoc = "MEMBER") | feedback($acks; $since; $who; $trusted; $record == "log") | length)
            - ($asks | length) end) as $left
    | {number: $p.number, ours: ($not == null), why: ($not // "ours"),
       state: (if $p.merged_at != null then "MERGED" else ($p.state | ascii_upcase) end),
       draft: ($p.draft == true), branch: ($p.head.ref // ""), head: ($p.head.sha // ""),
       updated: ($p.updated_at // ""), stuck_notes: $notes,
       lease: {holder: ($holder.run // ""), until: ($holder.until // ""),
               comments: [ $leases[] | {id, run, lines, until, live} ],
               dispatches: ([ $leases[] | .run as $r | .lines[] | select(.k == "dispatch")
                              | {run: $r, state, head, ids, ev, at} ] | sort_by(.at))},
       asks: ($asks | map(fb_line) | join(", ")),
       ids: ($asks | map(.id | tostring) | join("-")),
       bodies: ($asks | map({key: (.id | tostring),
                             value: ([.body] + .line_bodies | map(select(. != "")) | join("\n\n") | .[0:4000])})
                | from_entries),
       left_out: $left,
       feedback: (if ($who | length) > 0 then
                    ([ $who[] | select(. as $l | $record != "log" or ($trusted | index($l) == null and index($l + "[bot]") == null)) ]
                     | if length == 0 then "-" else join(",") end)
                  else ([ ($cs[], $rs[]) | select(person) | select(trusted_person) | .user.login ] | unique
                        | if length == 0 then "-" else join(",") end) end),
       evidence: ([ ($p.head.sha // ""), ($progress | length | tostring),
                    # Only what the people the loop listens to wrote: a stranger
                    # or a bot can neither clear a stuck record nor hide that a
                    # stage made no progress.
                    # The log comment counts by its entries, above, so a note that
                    # edits it changes nothing; a lease comment is the loop itself.
                    ([ ($cs[] | select(person and trusted_person)
                        | select(.body // "" | test("(?m)^<!-- " + $me + " (log|lease run=[0-9a-f]+) -->") | not) | .updated_at),
                       ($rs[] | select(person and trusted_person) | .submitted_at // empty) ] | max // ""),
                    $sum ] | join("|"))}
  ' <<<"$raw" 2>/dev/null) && [ -n "$out" ] || { echo "PR $num: an unexpected reply"; return 3; }
  jq -c --arg k "$(key "$(jq -r .evidence <<<"$out")")" '. + {evkey: $k}' <<<"$out"
}

# lease_body <view> <run> <line>: the run's lease comment with <line> (JSON:
# {k, state, head, ids, ev, at, until}) added to the lines it has.
lease_body() {
  jq -r --arg run "$2" --argjson new "$3" --arg owner "${LO_OWNER:-}" '
    ("🌙" + (if $owner != "" then " lo:" + $owner else "" end)) as $m
    | (([ .lease.comments[] | select(.run == $run and .live) ] | first // {lines: []}).lines + [$new]) as $lines
    | ([ $lines[] | select(.k == "dispatch") ] | last // null) as $d
    | def line: if .k == "dispatch" then "<!-- \($m) dispatch run=\($run) state=\(.state) head=\(.head) ids=\(.ids) ev=\(.ev) at=\(.at) until=\(.until) -->"
                elif .k == "renew" then "<!-- \($m) renew run=\($run) at=\(.at) until=\(.until) -->"
                else "<!-- \($m) release run=\($run) at=\(.at) -->" end;
    ([ "<!-- \($m) lease run=\($run) -->",
       (if $new.k == "release" then "\($m) A run of this loop worked on this PR" + (if $d then " (`\($d.state)` at \($d.head[0:7]))" else "" end)
          + "; it ended at \($new.at[11:16]) UTC."
        else "\($m) A run of this loop is working on this PR" + (if $d then " (`\($d.state)` at \($d.head[0:7]))" else "" end)
          + ", until \($new.until[11:16]) UTC at the latest. Another run leaves it alone until then." end),
       "" ] + [ $lines[] | line ]) | join("\n")' <<<"$1"
}

# with_stuck: add stuck_at, from the record, to a view.
with_stuck() {
  local rec="" f v
  v=$(cat)
  if [ "$record" = log ]; then
    # Every stuck note whose key is this evidence's: the PR has not changed
    # since that note, and its state stays held. A note with another key,
    # newer or not, holds nothing and releases nothing. An agent that writes
    # a record in the exact form past wl (through lo-log.sh, as the loop's own
    # login) can only add a state to hold: no record releases another, and
    # only new evidence (a push, a person, a non-note entry) releases one.
    jq -c --arg k "$(key "$(jq -r .evidence <<<"$v")")" '. as $v | del(.stuck_notes)
      + ([ $v.stuck_notes[] | select(.key == $k) | .at ] as $in
         | {stuck_at: ($in | last // ""), stuck_in: ($in | unique)})' <<<"$v"
    return
  fi
  if [ -n "${PG_STATE:-}" ]; then f=$(stuck_file); rec=$(cat "$f" 2>/dev/null || true); fi
  jq -c --arg rec "$rec" 'del(.stuck_notes) + {stuck_at: (($rec | split("|")) as $r
      | if ($r | length) > 1 and ($r[1:] | join("|")) == .evidence then $r[0] else "" end)}
      | . + {stuck_in: (if .stuck_at == "" then [] else [.stuck_at] end)}' <<<"$v"
}

# with_verdict <view>: classify-draft.sh's verdict on stdin, with the view's
# evidence, stuck and lease added. asks and ids are the verdict's own (the
# feedback rule over the same read as its state), and empty when the PR is
# not of this loop. A needs-answer with nothing to answer would send a
# steward that has nothing to do, again and again: it is never passed on,
# but read as unknown, which no runtime acts on.
with_verdict() {
  jq -c --argjson v "$1" '(if $v.ours then {asks: (.asks // ""), ids: (.ids // "")} else {asks: "", ids: ""} end) as $a
    | . + {evidence: $v.evidence, evkey: $v.evkey, asks: $a.asks, ids: $a.ids, left_out: $v.left_out,
           stuck: (.state as $s | $s != "unknown" and ($v.stuck_in | index($s)) != null), lease: $v.lease}
    | if .state == "needs-answer" and .asks == "" then
        . + {state: "unknown", stuck: false,
             reasons: ("needs-answer with nothing to answer, not acted on: " + (.reasons // ""))}
      else . end'
}

# say_left_out <view>: on stderr, which the run's log keeps, how many comments
# the author association left out, so a person whose membership the token
# cannot see is noticed (one-log-comment, "An unanswered comment").
say_left_out() {
  local n
  n=$(jq -r '.left_out // 0' <<<"$1" 2>/dev/null) || return 0
  [ "${n:-0}" -gt 0 ] 2>/dev/null || return 0
  echo "pr-gate.sh: PR $num: $n comment(s) left out: their authors are not the repository's owner, members or collaborators; LO_FEEDBACK_LOGINS names whom to hear" >&2
}

case "$cmd" in
  pr)
    [ $# -eq 3 ] || usage
    v=$(view) || die 3 "$v"
    say_left_out "$v"
    with_stuck <<<"$v" ;;
  classify)
    [ $# -eq 3 ] || usage
    [ -f "${PG_CLASSIFY:-}" ] || die 2 "PG_CLASSIFY does not name the pinned classify-draft.sh"
    if ! v=$(view); then
      jq -nc --arg r "$v" '{state: "unknown", held: false, head: "", reasons: $r, evidence: "", evkey: "", asks: "", ids: "",
        stuck: false, lease: {holder: "", until: "", comments: [], dispatches: []}}'
      exit 3
    fi
    v=$(with_stuck <<<"$v")
    say_left_out "$v"
    out=$(LO_FEEDBACK_LOGINS=$(jq -r .feedback <<<"$v") LO_LOG_AUTHORS=$(authors) bash "$PG_CLASSIFY" "$repo" "$num"); rc=$?
    case "$rc" in 0|2|3) ;; *) out='{"state":"unknown","held":false,"head":"","reasons":"classify-draft.sh exited '$rc'"}'; rc=3 ;; esac
    out=$(with_verdict "$v" <<<"$out") || die 3 "classify-draft.sh printed no verdict"
    [ "$(jq -r .state <<<"$out")" != unknown ] || rc=3
    printf '%s\n' "$out"
    exit "$rc" ;;
  mark-stuck)
    [ $# -eq 5 ] || usage
    printf '%s' "$4" | grep -Eq '^[a-z][a-z-]*$' || die 2 "a stuck label is a state or a stage name, not $4"
    if [ "$record" = log ]; then
      [ -n "${PG_LOG_WRITER:-}" ] || die 2 "set PG_LOG_WRITER"
      printf '%s\n' "The stage this PR was sent to as \`$4\` changed nothing the check can read: no push," \
        "no log entry, no comment by a person the loop listens to, no edit of the body." \
        "No run sends it there again until one of those changes. A comment by a trusted person," \
        "a push, or an edit of the body releases it." \
        | sh -c "$PG_LOG_WRITER"' "$@"' pg-log "$num" note "Stuck at $4 [$(key "$5")]: no new evidence; a person looks" - >&2 \
        || die 3 "the log writer could not write the stuck note"
    else
      f=$(stuck_file); mkdir -p "$(dirname "$f")" || die 3 "cannot write $f"
      printf '%s|%s' "$4" "$5" > "$f" || die 3 "cannot write $f"
    fi
    echo "stuck at $4 on PR $num; the record clears when the PR changes" >&2 ;;
  lease)
    [ $# -eq 5 ] || [ $# -eq 7 ] || [ $# -eq 8 ] || usage
    [ "$record" = log ] || die 2 "a lease is for PG_RECORD=log: a runtime with a disk holds its own lock"
    run=$4 ttl=$5 st=${6:-} budget=${7:-} perday=${8:-}
    printf '%s' "$run" | grep -Eq '^[0-9a-f]{8,40}$' || die 2 "a run id is 8 to 40 hex digits, not $run"
    printf '%s' "$ttl" | grep -Eq '^[1-9][0-9]*$' || die 2 "a time to live in seconds, not $ttl"
    [ "$ttl" -le "$leasemax" ] || die 2 "a time to live of at most PG_LEASE_MAX ($leasemax) seconds, not $ttl"
    if [ -n "$st" ]; then
      printf '%s' "$st" | grep -Eq '^[a-z][a-z-]*$' || die 2 "a dispatch is recorded at a state, not $st"
      printf '%s' "$budget" | grep -Eq '^[1-9][0-9]*$' || die 2 "a budget is a count, not $budget"
      [ -z "$perday" ] || printf '%s' "$perday" | grep -Eq '^[1-9][0-9]*$' || die 2 "a daily budget is a count, not $perday"
    fi
    now0=${CLASSIFY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
    v=$(view) || die 3 "$v"
    holder=$(jq -r .lease.holder <<<"$v")
    if [ -n "$holder" ] && [ "$holder" != "$run" ]; then
      jq -c '{held: false, busy: true, budget: false, used: 0,
        why: "run \(.lease.holder) holds this PR until \(.lease.until)"}' <<<"$v"
      exit 0
    fi
    # A renewal keeps a lease this run holds, or takes a PR it never held (the
    # author, right after opening it). A lease that ended, or was released, is
    # not taken back by a renewal: only a router's dispatch, which reads the
    # PR afresh, takes a free PR again.
    if [ -z "$st" ] && [ "$holder" != "$run" ] \
       && [ -n "$(jq -r --arg run "$run" '[ .lease.comments[] | select(.run == $run) ] | first | .id // ""' <<<"$v")" ]; then
      jq -c --arg run "$run" '{held: false, busy: false, budget: false, used: 0,
        why: "the lease of run \($run) ended; it no longer holds this PR"}' <<<"$v"
      exit 0
    fi
    used=0
    if [ -n "$st" ]; then
      used=$(jq --arg s "$st" '. as $v | [ .lease.dispatches[] | select(.state == $s and .head == $v.head and .ids == $v.ids) ]
        | length' <<<"$v")
      if [ "$used" -ge "$budget" ]; then
        jq -c --argjson u "$used" --arg s "$st" --arg run "$run" '{held: (.lease.holder == $run), busy: false, budget: true,
          used: $u, why: "sent to \($s) \($u) times already at this head, with these asks: the budget is spent"}' <<<"$v"
        exit 0
      fi
      if [ -n "$perday" ]; then
        # Across heads too: a stage that pushes a new head each time (a merge
        # whose CI stays red) gets a new per-head budget each time, but not a
        # new day.
        day=$(jq --arg s "$st" --arg now "$now0" '(($now | fromdateiso8601) - 86400 | todate) as $since
          | [ .lease.dispatches[] | select(.state == $s and .at > $since) ] | length' <<<"$v")
        if [ "$day" -ge "$perday" ]; then
          jq -c --argjson u "$day" --arg s "$st" --arg run "$run" '{held: (.lease.holder == $run), busy: false, budget: true,
            used: $u, why: "sent to \($s) \($u) times in the last 24 hours: the day'"'"'s budget is spent"}' <<<"$v"
          exit 0
        fi
      fi
    fi
    now=${CLASSIFY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
    line=$(jq -c --arg st "$st" --arg now "$now" --argjson ttl "$ttl" '(($now | fromdateiso8601) + $ttl | todate) as $u
      | if $st != "" then {k: "dispatch", state: $st, head, ids, ev: .evkey, at: $now, until: $u}
        else {k: "renew", at: $now, until: $u} end' <<<"$v")
    body=$(lease_body "$v" "$run" "$line") || die 3 "cannot write the lease"
    # Only a live lease comment of this run is edited. One that ended or was
    # released is never revived: its id is older than a lease another run
    # wrote since, and the lower id wins below, so a revived comment would
    # take the PR from a run that holds it. A new comment goes after it.
    own=$(jq -r --arg run "$run" '[ .lease.comments[] | select(.run == $run and .live) | .id ] | first // ""' <<<"$v")
    new=""
    if [ -n "$own" ]; then
      printf '%s\n' "$body" | gh api -X PATCH "repos/$repo/issues/comments/$own" -F body=@- >/dev/null 2>&1 \
        || die 3 "cannot renew the lease comment $own"
    else
      new=$(printf '%s\n' "$body" | gh api -X POST "repos/$repo/issues/$num/comments" -F body=@- --jq .id 2>/dev/null) \
        && printf '%s' "$new" | grep -Eq '^[0-9]+$' || die 3 "cannot write a lease comment"
    fi
    # Read again: two runs that both found the PR free both wrote; the lower
    # comment id wins, and the other run takes its comment back.
    v=$(view) || die 3 "$v"
    if [ "$(jq -r .lease.holder <<<"$v")" != "$run" ]; then
      [ -z "$new" ] || gh api -X DELETE "repos/$repo/issues/comments/$new" >/dev/null 2>&1 \
        || echo "pr-gate.sh: the lease comment $new of run $run could not be deleted; it ends at its time" >&2
      jq -c '{held: false, busy: true, budget: false, used: 0,
        why: "run \(.lease.holder) took this PR first"}' <<<"$v"
      exit 0
    fi
    [ -z "$st" ] || used=$((used + 1))
    jq -c --argjson u "$used" '{held: true, busy: false, budget: false, used: $u, until: .lease.until, why: "held"}' <<<"$v" ;;
  release)
    [ $# -eq 4 ] || usage
    [ "$record" = log ] || die 2 "a lease is for PG_RECORD=log"
    run=$4
    printf '%s' "$run" | grep -Eq '^[0-9a-f]{8,40}$' || die 2 "a run id is 8 to 40 hex digits, not $run"
    v=$(view) || die 3 "$v"
    # Only the live one: an ended comment keeps its dispatch records as written.
    own=$(jq -r --arg run "$run" '[ .lease.comments[] | select(.run == $run and .live) | .id ] | first // ""' <<<"$v")
    if [ -z "$own" ]; then
      jq -nc '{released: false, why: "this run holds no lease on the PR"}'
      exit 0
    fi
    now=${CLASSIFY_NOW:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}
    body=$(lease_body "$v" "$run" "$(jq -nc --arg now "$now" '{k: "release", at: $now}')") || die 3 "cannot write the release"
    printf '%s\n' "$body" | gh api -X PATCH "repos/$repo/issues/comments/$own" -F body=@- >/dev/null 2>&1 \
      || die 3 "cannot release the lease comment $own"
    jq -nc '{released: true, why: "released"}' ;;
  *) usage ;;
esac
