#!/usr/bin/env bash
# classify-draft.sh — the draft gates of references/drafts.md 2c as one deterministic check.
#
#   checks/classify-draft.sh <owner/repo> <pr>
#
# Set first: LO_BASE (the loop's trunk), LO_REQUIRED_CHECK and LO_LOG_AUTHORS.
# The default proof check, "Test (shard", is the reference repo's CI naming: on
# any other repo every PR waits until LO_REQUIRED_CHECK names a check of its own
# that always runs, or ":required". Run a pinned copy of this script, never the
# one in the PR under test (checks/README.md says why, and how to wire it up).
#
# It follows the reference on main, where the fix stack (#35 to #42) landed:
# the log, acks and the PRs of the loop count only from the loop's own login,
# a `rework` entry sends the PR back to review, a red check gets at most two
# CI-fix tries per head, and red counts only for what the base branch
# requires. Where it still differs, the difference is marked DEVIATION
# below.
#
# Prints one line of flat JSON on stdout, whatever the exit code:
#   {"state":"…","held":true|false,"head":"<sha>","asks":"…","ids":"…","reasons":"…"}
# asks lists what needs an answer, "comment <id> by <login>, …", oldest
# first, and ids the same ids joined by "-": the feedback rule's (below),
# whatever the state, and empty exactly when no feedback is unanswered. The
# unknown verdict (exit 2 or 3) has no asks or ids.
#
# `ready` means "the local loop would promote this": it follows references/drafts.md 2c
# strictly. state, the first that applies, in this order:
#   skip              not a draft of this loop: closed or merged, promoted, no
#                     marker in the body, from a fork, opened by a login that
#                     is not in LO_LOG_AUTHORS, or a release PR
#   needs-human       held, and no agent can help:
#                     - someone outside LO_LOG_AUTHORS edited the loop's log
#                       comment, now or earlier in its edit history (read in
#                       full, 100 edits a page, up to 30 pages, for the
#                       comments of LO_LOG_AUTHORS only; a history that could
#                       not be read whole holds the PR too). A person
#                       deletes that comment: the loop starts a new log, and
#                       the PR is reviewed again;
#                     - a required check is red and has had its CI-fix tries
#                       at this head (references/drafts.md 2b): two `ci` entries whose sha=
#                       is the head, or one whose summary starts "no code
#                       fix:". A person looks; a push makes a new head, which
#                       gets its two tries again.
#                     - the PR was split into a stack: a `split` entry that
#                       starts "Layers: #<n>" (see "Added for portability"
#                       below). A person closes it.
#   needs-answer      a person's comment or review on the PR has no ack:<id> in
#                     an entry of the log (gate.sh's FEEDBACK, references/pr-comments.md 2a, which
#                     the tick handles before 2c)
#   waiting           the base is an unpromoted draft (a stack is promoted
#                     bottom-up)
#   needs-mergeable   `mergeable` is CONFLICTING, or CI on the head is red
#   needs-fix         the latest `review` entry is newer than every `rework`
#                     entry, and no `fix` entry came after it
#   needs-split       a `split` entry in the log, and no `review` entry after it
#   needs-review      no `review` entry in the log, or a `rework` entry after
#                     the latest one: reworked code is unreviewed
#   needs-screenshot  a user-visible file changed and the body has no screenshot
#   waiting           every gate above passed, but `mergeable` is UNKNOWN or CI
#                     is not green yet
#   ready             every gate passed: promote, if the head is still `head`
#   unknown           GitHub could not be read (exit 3): never act on it
# held is a flag: `## Blocked on` as a heading line in the body, the `needs
# human` label, or needs-human. A held draft gets every gate and is promoted
# like any other; the notice says what the person owes.
#
# CI. The check runs judged are every run of the newest check suite of each
# (app, workflow, event), a workflow being its id (two workflow files may share
# a name): a new workflow run replaces the older one whole, and a re-run inside
# one workflow run already shows only its latest attempt. Every run inside the
# newest suite counts, two jobs of the same name too.
#   required  a check run GitHub marks isRequired, a run whose name starts with
#             LO_REQUIRED_CHECK (the proof), or with ":required" a context the
#             base branch's rules name; a commit status marked isRequired or
#             named by those rules.
#   red       (needs-mergeable) a required run COMPLETED as FAILURE, TIMED_OUT
#             or STARTUP_FAILURE, or a required status FAILURE or ERROR, at
#             once, while other runs still go (as the reference gate.sh).
#   green     (promote) references/drafts.md 2c: every judged run COMPLETED with SUCCESS,
#             NEUTRAL or SKIPPED, every commit status SUCCESS, the rollup not
#             PENDING or EXPECTED, nor FAILURE or ERROR unless a judged run or
#             a status explains it, every check suite on the head COMPLETED (a
#             GitHub Actions suite, or any suite with runs: a `needs:` job does
#             not exist until its suite gets to it), and the proof: a
#             successful run whose name starts with LO_REQUIRED_CHECK, or with
#             ":required" each context the base branch's rules require
#             (rulesets, then branch protection) present and passed. When the
#             token may not read the rulesets (HTTP 403 or 404, but not a
#             rate limit), the reason says so and every check GitHub marks
#             isRequired must be present and passed instead. Any other failure
#             to read them, a rate limit included, is unknown.
#   Anything else is `waiting`, with the reason, and never sends an agent: a
#   failure nothing requires, ACTION_REQUIRED (a person approves the run),
#   CANCELLED or STALE (a person re-runs it), and a proof check that only
#   SKIPPED (a path filter: name a check that always runs).
#   DEVIATION: the reference gate.sh also reads a failure nothing requires as
#   failing once a proof check finished. Here it waits for a person, so no
#   agent is sent after a red that the base branch does not ask to fix.
#   DEVIATION: the reference gate.sh keeps the latest run per (name, workflow
#   name, event); this keeps the newest suite per (app, workflow id, event), so
#   a job that the newest workflow run did not run is not judged by an older
#   run. A failing rollup that the judged runs do not explain waits.
#
# The log: the comments of a LO_LOG_AUTHORS login that contain lo-log.sh's
# header `<!-- 🌙 lo:<owner> log -->` (the reference lo-log.sh writes only into its
# own login's comment), entries ordered by their at= time. An entry counts
# only in the exact shape lo-log.sh writes: right after the header paragraph
# or after the previous entry's `</details>` and a blank line,
# `<!-- 🌙 lo:<owner> entry kind=<k> at=<t> sha=<s>… -->`, `<details>`, and the
# `<summary>` line. Acks are read from those markers only. A log entry is
# dropped when:
#   * its at= is after the comment's updatedAt or after now (by over 5
#     minutes): a marker the loop wrote is never newer than its comment;
#   * its marker line appears in a comment or review that an entry answers
#     (ack): it was quoted from there. (The reference lo-log.sh escapes `<!--` in
#     what it quotes, and inside fenced code `<!-- 🌙`, so its own logs never
#     hold a quoted marker; this guards logs that an older writer made.)
#
# Added for portability; the reference SKILL.md does not teach these yet:
#   * A `split` entry whose summary contains the word "indivisible", not
#     negated ("not indivisible", "isn't indivisible", "never indivisible"), is
#     the split agent's answer "this is one indivisible change". It ends
#     needs-split, and no later `split` entry starts it again.
#   * A `split` entry whose summary starts "Layers: " and a list of PR numbers,
#     "#<n>, #<n>" (none of them this PR's own), records a finished split: the
#     split stage writes it once the layers are open (gh-aw: the job after the
#     agent, from the PRs its create-pull-request job opened). A target's
#     agents close no PR, so the original stays open. From then on it is
#     needs-human, before every other gate and whatever entries follow (a
#     rework, a new review asking for a split), for a person to close; it is
#     never split again. (The reference's split agent closes it.)
#   * A `screenshot` or `note` entry whose summary starts with "Not visual",
#     written at the current head (its sha= starts the head sha), is the
#     screenshot agent's answer "nothing a user sees changed". It ends
#     needs-screenshot, and the reasons say "screenshot waived" with who and
#     at which sha, so a person sees it. (lo-log.sh has no `screenshot` kind.)
#   * A log comment that someone outside LO_LOG_AUTHORS edited is needs-human
#     (above); the reference does not look at who edited its log.
#
# Feedback (needs-answer), as the reference gate.sh counts it, through the
# feedback rule that checks/pr-gate.sh shares byte for byte (JQ_FEEDBACK
# below): a review that
# requests changes, has only line comments or only an image counts, an empty
# approval does not; a comment or review of the loop's login whose 🌙 is only
# in quoted lines counts, and a 🌙 from anyone else never makes a comment the
# loop's own; a minimized comment counts; a comment is in the 14-day window by
# its updatedAt, a review by its submittedAt.
# DEVIATION: an acked comment edited after its ack counts again, and a 🌙 only
# in fenced code or another HTML comment does not make a comment the loop's
# own. The reference gate.sh does neither.
#
# Out of scope: re-drafting promoted PRs (2b REGATE), adopted PRs (2e), the
# `invalid` label (2a reclaim), a stack layer behind its base (RESTACK), and a
# PR from before the log existed (its review-shaped 🌙 comment is not counted,
# so it reads needs-review). The caller owns the "in hand" lock: this check
# cannot see a running agent, so between a reviewer's `review` entry and its
# `fix` entry the verdict is needs-fix, and dispatching a second agent then is
# the caller's bug.
#
# Exit 0 on a verdict, 2 on bad usage, 3 when GitHub could not be read. Exit 2
# and 3 print state "unknown" too.
#
# Environment. An empty value means the default, never "off".
#   LO_BASE            the loop's trunk. Default: the repo's default branch.
#                      A PR from the trunk is a release PR, and so is a PR into
#                      the default branch while the trunk is another branch
#                      (gate.sh): both are skipped.
#   LO_OWNER           the loop's tag, as in lo-log.sh: marker "🌙 lo:<owner>".
#                      Default: none, the bare "🌙" marker.
#   LO_REQUIRED_CHECK  the proof that CI ran (above). Default: LO_CI_PROOF (the
#                      reference gate.sh's name for it), else "Test (shard".
#   LO_LOG_AUTHORS     comma-separated logins that write the log and open the
#                      loop's PRs; "name[bot]" or "app/name" means the GitHub
#                      App bot, a plain name a user. Default: LO_GH_LOGIN (the
#                      fixed reference's name for the loop's login), else the
#                      token's login (`gh api user`); unknown (exit 3) when
#                      that cannot be read, as with an Actions GITHUB_TOKEN:
#                      set it there.
#   LO_FEEDBACK_LOGINS comma-separated logins whose comments need an answer.
#                      Default: the repo's owner, members and collaborators
#                      (author association, as the reference gate.sh).
#   LO_FEEDBACK_SINCE  comments and reviews before this time need no answer.
#                      Default 2026-08-18T17:00:00Z (gate.sh). Older than 14
#                      days needs none either (gate.sh).
#   LO_UI_PATHS        jq regex: a changed path that matches is user-visible.
#                      Default: routes, components, pages, views, templates,
#                      layouts, ui and styles folders, markup and style files,
#                      and images, styles and pages under public/ or static/.
#                      Set it for your stack.
#   LO_UI_EXCLUDE      jq regex: a matching path is never user-visible.
#                      Default: .server files and folders, tests, specs,
#                      stories, __tests__ and __mocks__, .d.ts, and API routes
#                      (pages/api, app/api, routes/api…). "^$" excludes none.
#   CLASSIFY_RETRY_DELAYS  seconds before each attempt. Default "0 5 20".
#   CLASSIFY_TIMEOUT   seconds one gh call may take (a whole number), where
#                      `timeout` (GNU, or BusyBox `-t`) or `gtimeout` exists.
#                      Default 60.
#   For tests only:
#   CLASSIFY_FIXTURE   a recorded GraphQL reply, or a JSON array of pages, in
#                      place of the GitHub read. Checked like a live reply.
#   CLASSIFY_RULES_FIXTURE  a recorded `rules/branches/<base>` reply (with
#                      ":required"). Default: no rulesets.
#   CLASSIFY_NOW       the clock, as 2026-12-02T10:00:00Z. Default: now.
#
# Needs bash, gh and jq. Reads GitHub only through `gh api`: `gh api user` once
# when no login is set, then one GraphQL call (more only when a PR has over 100
# reviews, files, comments or check runs, or its log over 100 edits), and with
# ":required" one read of the base branch's rulesets. It writes no file: two runs on one PR at once share
# nothing.
set -u

REQ="${LO_REQUIRED_CHECK:-${LO_CI_PROOF:-Test (shard}}"
UI_PATHS="${LO_UI_PATHS:-(^|/)(routes|components|pages|views|templates|layouts|ui|styles)/|\\.(tsx|jsx|vue|svelte|astro|mdx|html|htm|erb|hbs|handlebars|ejs|pug|twig|liquid|css|scss|sass|less|styl)$|(^|/)(public|static)/.*\\.(png|jpe?g|gif|webp|avif|svg|ico|css|html?)$}"
UI_EXCLUDE="${LO_UI_EXCLUDE:-(^|/)\\.server/|\\.server\\.|\\.(test|spec|stories)\\.|(^|/)(__tests__|__mocks__)/|\\.d\\.ts$|(^|/)(pages|app)/api/|(^|/)routes/api[./]}"
OWNER="${LO_OWNER:-}"
BASE="${LO_BASE:-}"
AUTHORS="${LO_LOG_AUTHORS:-${LO_GH_LOGIN:-}}"
FEEDBACK_LOGINS="${LO_FEEDBACK_LOGINS:-}"
FEEDBACK_SINCE="${LO_FEEDBACK_SINCE:-2026-08-18T17:00:00Z}"
DELAYS="${CLASSIFY_RETRY_DELAYS:-0 5 20}"
TIMEOUT_S="${CLASSIFY_TIMEOUT:-60}"
NOW="${CLASSIFY_NOW:-}"
MAX_PAGES=30

# verdict_unknown <exit> <why>: the same four fields, so a parser never breaks.
verdict_unknown() {
  if command -v jq >/dev/null 2>&1; then
    jq -nc --arg r "$2" '{state: "unknown", held: false, head: "", reasons: ($r | gsub("\\s+"; " ") | .[0:300])}'
  else
    printf '{"state":"unknown","held":false,"head":"","reasons":"jq not found"}\n'
  fi
  exit "$1"
}
unknown() { verdict_unknown 3 "$1"; }

# A PR number of up to nine digits; 042 is PR 42.
if [ $# -ne 2 ] || ! printf '%s' "$1" | grep -Eq '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$' \
   || ! printf '%s' "$2" | grep -Eq '^[0-9]{1,9}$'; then
  echo "usage: $0 <owner/repo> <pr>" >&2
  verdict_unknown 2 "usage: classify-draft.sh <owner/repo> <pr>"
fi
case $TIMEOUT_S in
  ''|*[!0-9]*|0) echo "CLASSIFY_TIMEOUT must be a whole number of seconds" >&2
                 verdict_unknown 2 "usage: CLASSIFY_TIMEOUT must be a whole number of seconds, not: $TIMEOUT_S" ;;
esac
command -v jq >/dev/null 2>&1 || unknown "jq not found"
repo_owner=${1%%/*}
repo_name=${1##*/}
num=$((10#$2))
if [ "$REQ" = ":required" ]; then req_flag=true; else req_flag=false; fi

# The check writes no file: every reply stays in a shell variable and reaches
# jq on stdin. So two runs on one PR share nothing and need no lock.
# cap <cmd…>: run it; OUT gets its stdout, ERRT its stderr, RC its exit code.
# Its stderr goes through the outer capture first, then a separator, then its
# stdout and the code.
cap() {
  local all
  all=$( { o=$("$@" 2>&4); rc=$?; printf '\036%s\036%s' "$o" "$rc"; } 4>&1 )
  ERRT=${all%%$'\036'*}
  all=${all#*$'\036'}
  RC=${all##*$'\036'}
  OUT=${all%$'\036'*}
}

# ghx: gh under a time limit where the system has one, so a hung call cannot
# block a caller that has no step timeout of its own. Old BusyBox spells it -t.
TMO=""
if command -v timeout >/dev/null 2>&1; then
  if timeout 5 true 2>/dev/null; then TMO="timeout $TIMEOUT_S"
  elif timeout -t 5 true 2>/dev/null; then TMO="timeout -t $TIMEOUT_S"; fi
fi
if [ -z "$TMO" ] && command -v gtimeout >/dev/null 2>&1; then TMO="gtimeout $TIMEOUT_S"; fi
ghx() { $TMO gh "$@"; }

# Whose log comments, acks and PRs count. A comment is easy to post and its
# HTML markers do not render, so a marker from anyone else is not evidence.
if [ -z "$AUTHORS" ]; then
  command -v gh >/dev/null 2>&1 || unknown "gh not found"
  cap ghx api user --jq .login
  AUTHORS=$OUT
  [ "$RC" = 0 ] && [ -n "$AUTHORS" ] \
    || unknown "LO_LOG_AUTHORS unset and the token's login cannot be read: $OUT $ERRT"
fi

# One query for everything a verdict reads. The four lists page with @include,
# so a later page asks only for the lists that have more; the rest come once.
# Reviews page backwards (last:100), the others forwards.
Q='query($owner:String!,$name:String!,$num:Int!,$p1:Boolean!,$req:Boolean!,$rv:Boolean!,$rb:String,$files:Boolean!,$fa:String,$comments:Boolean!,$cn:Int!,$ca:String,$checks:Boolean!,$xa:String){repository(owner:$owner,name:$name){defaultBranchRef @include(if:$p1){name} pullRequest(number:$num){number state isDraft isCrossRepository mergeable body headRefName headRefOid baseRefName author{login __typename} labels(first:100){nodes{name}} baseRef @include(if:$p1){associatedPullRequests(states:OPEN,first:20){nodes{number isDraft baseRefName headRefName}} refUpdateRule @include(if:$req){requiredStatusCheckContexts}} reviews(last:100,before:$rb) @include(if:$rv){pageInfo{hasPreviousPage startCursor} nodes{databaseId state submittedAt lastEditedAt body authorAssociation comments(first:100){totalCount nodes{body}} author{login __typename}}} files(first:100,after:$fa) @include(if:$files){pageInfo{hasNextPage endCursor} nodes{path}} comments(first:$cn,after:$ca) @include(if:$comments){pageInfo{hasNextPage endCursor} nodes{databaseId updatedAt lastEditedAt isMinimized authorAssociation body author{login __typename} editor{login __typename} id userContentEdits(last:100){totalCount pageInfo{hasPreviousPage startCursor} nodes{editor{login __typename}}}}} commits(last:1) @include(if:$checks){nodes{commit{oid checkSuites(first:100) @include(if:$p1){pageInfo{hasNextPage} nodes{status app{slug} checkRuns{totalCount} workflowRun{workflow{databaseId name}}}} statusCheckRollup{state contexts(first:100,after:$xa){pageInfo{hasNextPage endCursor} nodes{__typename ... on CheckRun{name status conclusion startedAt completedAt isRequired(pullRequestNumber:$num) checkSuite{databaseId createdAt app{slug} workflowRun{event workflow{databaseId name}}}} ... on StatusContext{context state isRequired(pullRequestNumber:$num)}}}}}}}}}}'

# page_ok: the page on stdin is a whole reply for this PR, no errors, every
# list that was asked for present, the checks of its own head. Reads the
# flags p1, files, comments, checks and rv.
page_ok() {
  jq -e --argjson n "$num" --argjson p1 "$p1" --argjson f "$files" --argjson c "$comments" --argjson x "$checks" --argjson r "$rv" '
    ((.errors // []) | length == 0)
    and (.data.repository.pullRequest | type == "object")
    and (.data.repository.pullRequest as $p
         | ($p.number == $n) and ($p.headRefOid | type == "string")
           and ($p.labels | type == "object")
           and (if $p1 then (.data.repository.defaultBranchRef.name | type == "string") else true end)
           and (if $r then $p.reviews | type == "object" else true end)
           and (if $f then $p.files | type == "object" else true end)
           and (if $c then $p.comments | type == "object" else true end)
           and (if $x then $p.commits.nodes[0].commit.oid == $p.headRefOid
                           and (if $p1 then $p.commits.nodes[0].commit.checkSuites | type == "object" else true end)
                else true end))' >/dev/null 2>&1
}

# cur <var> <cursor>: the gh flag for one cursor. Cursors are base64, no spaces.
cur() { if [ "$2" = null ]; then printf '%s' "-F $1=null"; else printf '%s' "-f $1=$2"; fi; }

# fetch_page <i>: page <i> into PAGE, for the lists the flags ask for; ERR
# says why on failure. CN comments go on a page.
CN=100
fetch_page() {
  local d
  ERR="" PAGE=""
  if [ -n "${CLASSIFY_FIXTURE:-}" ]; then
    [ -r "$CLASSIFY_FIXTURE" ] || { ERR="fixture not readable: $CLASSIFY_FIXTURE"; return 1; }
    cap jq -c --argjson i "$1" 'if type == "array" then .[$i] else (if $i == 0 then . else null end) end' "$CLASSIFY_FIXTURE"
    [ "$RC" = 0 ] || { ERR="fixture: $ERRT"; return 1; }
    PAGE=$OUT
    printf '%s' "$PAGE" | page_ok || { ERR="fixture page $1 is not a whole reply for PR $num: ${PAGE:0:400}"; return 1; }
    return 0
  fi
  command -v gh >/dev/null 2>&1 || { ERR="gh not found"; return 1; }
  # Three attempts, as gate.sh's gh_retry: GitHub's failures come in clusters.
  for d in $DELAYS; do
    [ "$d" -gt 0 ] 2>/dev/null && sleep "$d"
    # A cursor goes as a string (-f); only the first page sends null (-F).
    # shellcheck disable=SC2046
    cap ghx api graphql -f owner="$repo_owner" -f name="$repo_name" -F num="$num" \
         -F p1="$p1" -F req="$req_flag" -F rv="$rv" $(cur rb "$rb") -F files="$files" $(cur fa "$fa") \
         -F comments="$comments" -F cn="$CN" $(cur ca "$ca") -F checks="$checks" $(cur xa "$xa") -f query="$Q"
    PAGE=$OUT
    if [ "$RC" = 0 ] && printf '%s' "$PAGE" | page_ok; then return 0; fi
    ERR="${PAGE:0:400} ${ERRT:0:400}"
    # No such PR or repo: asking again will not change that.
    case $PAGE in *'"type":"NOT_FOUND"'*) return 1 ;; esac
  done
  return 1
}

# Read the PR, page by page. A page holds up to 100 comment bodies, which can
# pass GitHub's time limit: on a timeout the comments are read 25 to a page.
p1=true rv=true rb=null files=true fa=null comments=true ca=null checks=true xa=null
i=0
PAGES=""
while :; do
  [ "$i" -lt "$MAX_PAGES" ] \
    || unknown "PR too big to classify: more than $MAX_PAGES pages of reviews, files, comments or checks"
  if ! fetch_page "$i"; then
    case $ERR in *imeout*|*"HTTP 502"*|*"HTTP 504"*) [ "$comments" = true ] && [ "$CN" = 100 ] ;; *) false ;; esac \
      && CN=25 && fetch_page "$i" \
      || unknown "github unreadable (a PR too big for one query times out the same way): $ERR"
  fi
  # Each list that has another page asks for it; a list without one is left out.
  next=$(printf '%s' "$PAGE" | jq -r '.data.repository.pullRequest as $p
    | def nx($x): if ($x.hasNextPage == true) and ($x.endCursor != null) then "true \($x.endCursor)" else "false null" end;
    def pv($x): if ($x.hasPreviousPage == true) and ($x.startCursor != null) then "true \($x.startCursor)" else "false null" end;
    "\(pv($p.reviews.pageInfo // {})) \(nx($p.files.pageInfo // {})) \(nx($p.comments.pageInfo // {})) \(nx($p.commits.nodes[0].commit.statusCheckRollup.contexts.pageInfo // {}))"') \
    || unknown "github reply did not parse"
  PAGES="$PAGES$PAGE
"
  # shellcheck disable=SC2086
  set -- $next
  p1=false rv=$1 rb=$2 files=$3 fa=$4 comments=$5 ca=$6 checks=$7 xa=$8
  [ "$rv" = true ] || [ "$files" = true ] || [ "$comments" = true ] || [ "$checks" = true ] || break
  i=$((i + 1))
done

# A push between two pages tears the snapshot: say unknown, ask again later.
heads=$(printf '%s' "$PAGES" | jq -s '[.[].data.repository.pullRequest.headRefOid] | unique | length') \
  || unknown "page merge failed"
[ "$heads" = 1 ] || unknown "head moved while reading pages; ask again"
cap jq -s -c '(.[0].data.repository) as $r | $r.pullRequest as $p
  | [ .[].data.repository.pullRequest ] as $all
  | {number: $p.number, state: $p.state, isDraft: $p.isDraft, isCrossRepository: $p.isCrossRepository,
     mergeable: $p.mergeable, body: ($p.body // ""), author: $p.author,
     headRefName: $p.headRefName, headRefOid: $p.headRefOid,
     baseRefName: $p.baseRefName, defaultBranch: $r.defaultBranchRef.name,
     labels: [$p.labels.nodes[]?.name],
     baseHeads: [$p.baseRef.associatedPullRequests.nodes[]?],
     protected: ($p.baseRef.refUpdateRule.requiredStatusCheckContexts // []),
     reviews: [$all[].reviews.nodes[]?],
     rollup: ($p.commits.nodes[0].commit.statusCheckRollup.state // null),
     suites: [$p.commits.nodes[0].commit.checkSuites.nodes[]?],
     suitesMore: ($p.commits.nodes[0].commit.checkSuites.pageInfo.hasNextPage // false),
     files: [$all[].files.nodes[]?.path],
     comments: [$all[].comments.nodes[]?],
     contexts: [$all[].commits.nodes[0]?.commit.statusCheckRollup.contexts.nodes[]? | select(. != null)]}' < <(printf '%s' "$PAGES")
[ "$RC" = 0 ] || unknown "page merge failed: $ERRT"
PR=$OUT

# Who the loop is, for the pager below and the verdict alike: the logins of
# LO_LOG_AUTHORS, and the key of a comment's author to look up in them.
JQ_WHO='
  # "app/name" is the App bot "name[bot]", as the reference gate.sh spells it.
  def logins: ascii_downcase | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))
    | map(if startswith("app/") then .[4:] + "[bot]" else . end);
  # "name" is a user, "name[bot]" the App bot: GraphQL gives both the bare name.
  def who_key: if . == null then "" else
    ((.login // "") | ascii_downcase | sub("\\[bot\\]$"; "")) + (if .__typename == "Bot" then "[bot]" else "" end) end;

'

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

# The edit history of a log comment past its last 100 edits: every lo-log.sh
# write is one edit, so an older edit by someone else would fall out of view.
# Read it backwards, page by page, as the reviews. Only the comments of a
# LO_LOG_AUTHORS login, the same test as the log itself: the history of anyone
# else's header comment is never read, so a stranger cannot stall the check.
EQ='query($id:ID!,$eb:String){node(id:$id){... on IssueComment{userContentEdits(last:100,before:$eb){pageInfo{hasPreviousPage startCursor} nodes{editor{login __typename}}}}}}'
HDR="<!-- 🌙${OWNER:+ lo:$OWNER} log -->"
if [ -z "${CLASSIFY_FIXTURE:-}" ]; then
  more=$(printf '%s' "$PR" | jq -r --arg authors "$AUTHORS" --arg h "$HDR" "$JQ_WHO"'
    ($authors | logins) as $trusted
    | .comments[] | select(.author | who_key as $k | $trusted | index($k) != null)
    | select((.body // "") | contains($h))
    | select(.userContentEdits.pageInfo.hasPreviousPage == true and .userContentEdits.pageInfo.startCursor != null and .id != null)
    | "\(.id) \(.userContentEdits.pageInfo.startCursor)"') \
    || unknown "the log comments did not parse"
  while read -r cid eb; do
    [ -n "$cid" ] || continue
    older='[]' k=0
    while :; do
      [ "$k" -lt "$MAX_PAGES" ] || unknown "the edit history of the log is too long to read: over $MAX_PAGES pages"
      ok=""
      for d in $DELAYS; do
        [ "$d" -gt 0 ] 2>/dev/null && sleep "$d"
        cap ghx api graphql -f id="$cid" -f eb="$eb" -f query="$EQ"
        if [ "$RC" = 0 ] && printf '%s' "$OUT" | jq -e '((.errors // []) | length == 0) and (.data.node.userContentEdits.nodes | type == "array")' >/dev/null 2>&1; then
          ok=1; break
        fi
      done
      [ -n "$ok" ] || unknown "the edit history of the log is unreadable: ${OUT:0:300} ${ERRT:0:300}"
      older=$(printf '%s\n%s' "$older" "$OUT" | jq -c -n 'input as $o | input | .data.node.userContentEdits.nodes + $o') \
        || unknown "the edit history of the log did not parse"
      # shellcheck disable=SC2046
      set -- $(printf '%s' "$OUT" | jq -r '.data.node.userContentEdits.pageInfo | if .hasPreviousPage == true and .startCursor != null then "true \(.startCursor)" else "false null" end')
      [ "$1" = true ] || break
      eb=$2 k=$((k + 1))
    done
    cap jq -c -n --arg id "$cid" 'input as $o | input
      | .comments |= map(if .id == $id then .userContentEdits.nodes = $o + (.userContentEdits.nodes // [])
                           | .userContentEdits.pageInfo.hasPreviousPage = false else . end)' < <(printf '%s\n%s' "$older" "$PR")
    [ "$RC" = 0 ] || unknown "edit history merge failed: $ERRT"
    PR=$OUT
  done < <(printf '%s\n' "$more")
fi

# With ":required", the contexts the base branch's rulesets require. Branch
# protection's come with the query (refUpdateRule). The endpoint pages at 30;
# --paginate prints one array per page. A token that may not read the rules
# (HTTP 403 or 404) leaves a note, and the checks GitHub marks isRequired
# decide. Any other failure, a rate limit too (GitHub sends both kinds as HTTP
# 403), is tried again, then unknown: a required context that has not started
# yet is visible only in the rules.
RULES='{"rules":[],"note":""}'
rules_from() { jq -sc 'if length > 0 and all(.[]; type == "array")
  then {rules: [ add[] | select(.type == "required_status_checks") | .parameters.required_status_checks[]?.context ], note: ""}
  else error("not a list of rules") end' 2>/dev/null; }
denied() { # the last read was refused, not failed. A rate limit (primary or
  # secondary, both HTTP 403) is a failure: retried, then unknown.
  if printf '%s %s' "$OUT" "$ERRT" | grep -qi 'rate limit'; then return 1; fi
  case $ERRT in *"HTTP 403"*|*"HTTP 404"*) return 0 ;; esac
  printf '%s' "$OUT" | jq -se 'length == 1 and (.[0] | type == "object" and ((.status // "") | tostring | test("^40[34]$")))' >/dev/null 2>&1
}
if [ "$req_flag" = true ]; then
  base_ref=$(printf '%s' "$PR" | jq -r '.baseRefName')
  rules_err=""
  if [ -n "${CLASSIFY_FIXTURE:-}" ]; then
    if [ -n "${CLASSIFY_RULES_FIXTURE:-}" ]; then cap cat "$CLASSIFY_RULES_FIXTURE"; else OUT='[]' ERRT="" RC=0; fi
    tries=0
  else
    enc=$(jq -rn --arg b "$base_ref" '$b | @uri')
    tries=$DELAYS
  fi
  got=""
  for d in ${tries}; do
    [ "$d" -gt 0 ] 2>/dev/null && sleep "$d"
    if [ -z "${CLASSIFY_FIXTURE:-}" ]; then
      cap ghx api --paginate "repos/$repo_owner/$repo_name/rules/branches/$enc?per_page=100"
    fi
    if [ "$RC" = 0 ] && got=$(printf '%s' "$OUT" | rules_from); then break; fi
    got=""
    denied && break
  done
  if [ -n "$got" ]; then RULES=$got
  elif denied; then
    RULES=$(jq -nc --arg e "${OUT:0:300} ${ERRT:0:300}" \
      '{rules: [], note: ("rulesets of the base branch not readable (\($e | gsub("\\s+"; " ")))")}')
  else
    unknown "rulesets of the base branch unreadable: ${OUT:0:300} ${ERRT:0:300}"
  fi
fi

# The verdict: one jq program over the PR object.
cap jq -c --argjson rules "$RULES" \
  --arg owner "$OWNER" --arg base "$BASE" --arg req "$REQ" --arg ui "$UI_PATHS" --arg uiex "$UI_EXCLUDE" \
  --arg authors "$AUTHORS" --arg allow "$FEEDBACK_LOGINS" --arg fsince "$FEEDBACK_SINCE" --arg now "$NOW" "$JQ_WHO$JQ_FEEDBACK"'
  def esc: gsub("(?<c>[.*+?^${}()|\\[\\]\\\\/-])"; "\\\(.c)");
  def secs: try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null;
  ("🌙" + (if $owner != "" then " lo:" + $owner else "" end)) as $m
  | ($m | esc) as $me
  | ($authors | logins) as $trusted
  | ($allow | logins | map(sub("\\[bot\\]$"; ""))) as $who
  | (if $now == "" then now else ($now | fromdateiso8601) end) as $nows
  | def trusted_who: who_key as $k | $trusted | index($k) != null;
  def trusted: .author | trusted_who;

  # CI: every run of the newest check suite of each (app, workflow, event). A
  # workflow is its id: two workflow files may carry the same name.
  def wf: if . == null then "" elif .databaseId != null then "id \(.databaseId)" else "name \(.name // "")" end;
  def judged:
    [ .contexts[] | select(.__typename == "CheckRun" and .name != null)
      | . + {g: "\(.checkSuite.app.slug // "")/\(.checkSuite.workflowRun.workflow | wf)/\(.checkSuite.workflowRun.event // "")",
             sk: [(.checkSuite.createdAt // ""), (.checkSuite.databaseId // 0)]} ]
    | [ group_by(.g)[] | (map(.sk) | max) as $top | .[] | select(.sk == $top) ];
  def ci_verdict($sts; $suites; $more; $rollup; $protected):
    judged as $runs
    | ($rules.rules + $protected | unique) as $rq
    | def required: .isRequired == true
        or (if $req == ":required" then ((.name // .context) as $n | $rq | index($n) != null)
            elif .name != null then (.name | startswith($req)) else false end);
    ["FAILURE", "TIMED_OUT", "STARTUP_FAILURE"] as $failc
    | [ $runs[] | select(.status != "COMPLETED") | "\(.name) \(.status // "PENDING")" ] as $pending
    | [ $runs[] | select(.status == "COMPLETED") | select(.conclusion as $c | $failc | index($c)) ] as $failed
    | [ $failed[] | select(required) | "\(.name) \(.conclusion)" ] as $redrun
    | [ $sts[] | select(.state == "FAILURE" or .state == "ERROR") | select(required) | "status \(.context) \(.state)" ] as $redst
    | ([ $failed[] | select(required | not) | "\(.name) \(.conclusion) (not required: a person decides)" ]
       + [ $sts[] | select(.state == "FAILURE" or .state == "ERROR") | select(required | not) | "status \(.context) \(.state) (not required: a person decides)" ]) as $loose
    | [ $runs[] | select(.status == "COMPLETED")
        | if .conclusion == "ACTION_REQUIRED" then "\(.name) ACTION_REQUIRED: a person approves the run"
          elif .conclusion == "CANCELLED" or .conclusion == "STALE" then "\(.name) \(.conclusion): re-run it"
          elif (.conclusion as $c | ["SUCCESS", "NEUTRAL", "SKIPPED"] + $failc | index($c)) then empty
          else "\(.name) \(.conclusion // "no conclusion")" end ] as $person
    | [ $sts[] | select(.state != "SUCCESS" and .state != "FAILURE" and .state != "ERROR") | "status \(.context) \(.state)" ] as $waitst
    # A failing rollup that no judged run or status explains is never green:
    # the rollup sees runs that the suite rule above set aside.
    | ([ $runs[] | select(.status == "COMPLETED") | select(.conclusion as $c | ["SUCCESS", "NEUTRAL", "SKIPPED"] | index($c) | not) ]
       + [ $sts[] | select(.state == "FAILURE" or .state == "ERROR") ] | length > 0) as $explained
    | ([ $suites[] | select(.status != "COMPLETED")
         | select(.app.slug == "github-actions" or (.checkRuns.totalCount // 0) > 0)
         | "suite \(.workflowRun.workflow.name // .app.slug // "?") \(.status)" ]
       + (if $more then ["over 100 check suites"] else [] end)) as $waitsuite
    | (if $req == ":required" then
         if ($rq | length) > 0 then
           [ $rq[] as $c
             | ([ $runs[] | select(.name == $c) ] + [ $sts[] | select(.context == $c) ]) as $hit
             | if ($hit | length) == 0 then "required \($c) missing" else empty end ]
         else
           [ ($runs[], $sts[]) | select(.isRequired == true) ] as $r
           | if ($r | length) == 0 then ["no required check on the head"] else [] end
         end
       else
         [ $runs[] | select(.name | startswith($req)) ] as $pr
         | if ([ $pr[] | select(.conclusion == "SUCCESS") ] | length) > 0 then []
           elif ($pr | length) == 0 then ["no \($req)… check on the head (did CI run?)"]
           elif ([ $pr[] | select(.conclusion != "SKIPPED") ] | length) == 0
             then ["proof check \($req)… SKIPPED: name a check that always runs"]
           else ["no successful \($req)… check"] end
       end) as $proofmiss
    | (if $req == ":required" and ($rq | length) == 0 then
         [ (if $rules.note != "" then $rules.note else "no required contexts in the base branch rules" end)
           + "; judged by the checks GitHub marks isRequired" ]
       else [] end) as $note
    | if ($redrun + $redst | length) > 0 then
        {v: "red", why: ($redrun + $redst | unique | join(", ")), note: $note}
      else
        ($pending + $loose + $person + $waitst + $waitsuite
         + (if $rollup == "PENDING" or $rollup == "EXPECTED" then ["rollup \($rollup)"] else [] end)
         + (if ($rollup == "FAILURE" or $rollup == "ERROR") and ($explained | not)
            then ["rollup \($rollup) that no judged run explains"] else [] end)
         + $proofmiss) as $ng
        | if ($ng | length) == 0 then {v: "green", note: $note}
          else {v: "not-green", why: ($ng | unique | join(", ")), note: $note} end
      end;

  # The log: every comment of a trusted author that contains the header, as
  # the reference lo-log.sh picks the comment it writes into.
  def logcomments: [ .comments[] | select(trusted) | select(.body | contains("<!-- \($m) log -->")) ];
  # What the log quotes: the comments and reviews its entries answer (ack),
  # where a quoted marker would come from. Only those: a stranger who copies a
  # real marker into a comment of their own must not void it.
  def foreign($ids): [ (.comments[], .reviews[]) | select(.databaseId as $d | $ids | index($d) != null) | .body // "" ];
  def raw_entries:
    [ logcomments[] | . as $c
      | .body
      | capture("(?:</details>|<!-- " + $me + " log -->\\r?\\n[^\\r\\n]*)\\r?\\n\\r?\\n(?<mk><!-- " + $me
                + " entry kind=(?<k>[a-z-]+) at=(?<at>\\S+) sha=(?<sha>\\S*)(?: ack:(?<ack>[0-9]+))?(?: " + $me
                + " adopt-review)? -->)\\r?\\n<details>\\r?\\n\\r?\\n<summary>(?<sum>[^\\r\\n]*?)</summary>"; "g")
      | .sum |= sub("^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2} · "; "")
      | . + {who: ($c.author.login // ""), upd: ($c.updatedAt | secs), ats: (.at | secs)} ];
  def entry_ok($fx): .ats != null and .ats <= $nows + 300 and (.upd == null or .ats <= .upd + 300)
    and (.mk as $k | $fx | any(.[]; contains($k)) | not);
  def last_at($es; f): ([ $es | to_entries[] | select(.value | f) | .key ] | max // -1);

  # gate.sh FEEDBACK, through the shared feedback rule (JQ_FEEDBACK above):
  # the comments and reviews read here, as its items.
  def fb_items:
    [ (.comments[] | {kind: "comment", id: .databaseId, login: (.author.login // "ghost"),
                      key: (.author | who_key), bot: (.author == null or .author.__typename == "Bot"),
                      assoc: (.authorAssociation // ""), body: (.body // ""), at: (.updatedAt // ""),
                      edited: .lastEditedAt, state: null, lines: 0, line_bodies: []}),
      (.reviews[] | {kind: "review", id: .databaseId, login: (.author.login // "ghost"),
                     key: (.author | who_key), bot: (.author == null or .author.__typename == "Bot"),
                     assoc: (.authorAssociation // ""), body: (.body // ""), at: (.submittedAt // ""),
                     edited: null, state: .state, lines: (.comments.totalCount // 0),
                     line_bodies: ([ .comments.nodes[]? | .body // "" ] | .[0:100])}) ];
  def unanswered($es):
    fb_items | feedback([ $es[] | select(.ack != null) | {id: (.ack | tonumber), at} ];
                        fb_since($fsince; $nows); $who; $trusted; false);

  # A screenshot: a raster image on GitHub attachment host, anywhere in the
  # body outside HTML comments and fenced code.
  def has_screenshot:
    .body | gsub("(?s)<!--.*?-->"; "") | gsub("(?s)```.*?```"; "") | gsub("(?s)~~~.*?~~~"; "")
    | [ scan("https://(?:github\\.com/user-attachments/assets/|private-user-images\\.githubusercontent\\.com/)[^\\s)\"\\x27<>\\]]+")
        | sub("[?#].*$"; "") | ascii_downcase | select(endswith(".svg") | not) ] | length > 0;

  (if $base != "" then $base else .defaultBranch end) as $trunk
  | .defaultBranch as $default
  | ([ .comments[] | select(.body | contains("<!-- \($m) log -->")) | select(trusted | not) | .author.login // "ghost" ] | unique) as $strangers
  # Every editor in the edit history of the log comments, not only the last:
  # the next write of the loop would otherwise hide an edit by someone else.
  | ([ logcomments[] | (.editor, .userContentEdits.nodes[]?.editor) | select(. != null) | select(trusted_who | not) | .login ] | unique) as $editors
  | ([ logcomments[] | select(.userContentEdits.pageInfo.hasPreviousPage == true) ] | length) as $unread
  | ([ if (.body | test("(?m)^## Blocked on")) then "held: ## Blocked on" else empty end,
       if (.labels | index("needs human") != null) then "held: needs human label" else empty end ]) as $heldwhy
  | (if .state != "OPEN" then "PR is \(.state | ascii_downcase)"
     elif (.isDraft | not) then "not a draft"
     elif (.body | test($me + "(?![A-Za-z0-9_-])") | not) then "no \($m) marker in the body: not a PR of this loop"
     elif .isCrossRepository != false then "from a fork"
     elif (.author | trusted_who | not) then "opened by \(.author.login // "ghost"), not a LO_LOG_AUTHORS login"
     elif .headRefName == $trunk then "release PR from the trunk \($trunk)"
     elif ($trunk != $default and .baseRefName == $default) then "release PR into \($default)"
     else null end) as $skip
  | raw_entries as $raw
  | foreign([ $raw[] | .ack | select(. != null) | tonumber ]) as $fx
  | ([ $raw[] | select(entry_ok($fx)) ] | sort_by(.at)) as $es
  | (($raw | length) - ($es | length)) as $dropped
  | unanswered($es) as $asks
  | ci_verdict([ .contexts[] | select(.__typename == "StatusContext") ]; .suites; .suitesMore; .rollup; .protected) as $ci
  | .headRefOid as $h
  # references/drafts.md 2b: at most two CI-fix agents per head. The `ci` entries at the
  # head: two, or one that starts "no code fix:", and a red is for a person.
  | [ $es[] | select(.k == "ci" and .sha != "" and (.sha as $s | $h | startswith($s))) ] as $citries
  | ([ $citries[] | select(.sum | test("^no code fix:"; "i")) ] | length > 0) as $nocodefix
  | last_at($es; .k == "review") as $rv
  | last_at($es; .k == "fix") as $fxe
  | last_at($es; .k == "rework") as $rw
  | ([ $es[] | select(.k == "split" and (.sum | test("(?<!not )(?<!n\\x27t )(?<!never )\\bindivisible\\b"; "i"))) ] | length > 0) as $indivisible
  | last_at($es; .k == "split") as $sp
  | .number as $self
  | ([ $es[] | select(.k == "split") | .sum
       | capture("^Layers: (?<l>#[0-9]+(?:, #[0-9]+)*)(?![0-9])")
       | [ .l | scan("[0-9]+") | tonumber ]
       | select(any(.[]; . == $self) | not) ] | first) as $layers
  | ([ $es[] | select((.k == "screenshot" or .k == "note") and (.sum | test("^not visual"; "i"))
                     and .sha != "" and (.sha as $s | $h | startswith($s))) ] | last) as $notvisual
  | [ .files[] | select(test($ui)) | select(test($uiex) | not) ] as $uifiles
  | (($uifiles | length) > 0 and (has_screenshot | not)) as $wantshot
  | (if .baseRefName == $trunk then [] else
       [ .baseHeads[] | select(.isDraft)
         | select(($trunk != $default and .baseRefName == $default) | not) | .number ] end) as $under
  # Every unmet gate, in the order of the states; the state is the first.
  | [ (if ($editors | length) == 0 and $unread > 0 then {s: "needs-human", r: "the edit history of the log was not read whole, so who edited it is unknown: a person checks it"} else empty end),
      (if $layers != null then {s: "needs-human", r: "split into #\($layers | map(tostring) | join(", #")): a person closes this PR, which is not split again"} else empty end),
      (if ($editors | length) > 0 then {s: "needs-human", r: "log comment edited by \($editors | join(", ")): delete this log comment; the loop starts a new one and the PR is reviewed again"} else empty end),
      (if ($asks | length) > 0 then {s: "needs-answer", r: "unanswered: \($asks | map(fb_line) | join(", "))"} else empty end),
      (if ($under | length) > 0 then {s: "waiting", r: "base is unpromoted draft #\($under | map(tostring) | join(", #"))"} else empty end),
      (if .mergeable == "CONFLICTING" then {s: "needs-mergeable", r: "mergeable CONFLICTING"} else empty end),
      (if $ci.v == "red" and $nocodefix then {s: "needs-human", r: "CI red, and a ci entry at \($h[0:7]) says no code fix clears it: \($ci.why)"}
       elif $ci.v == "red" and ($citries | length) >= 2 then {s: "needs-human", r: "CI still red after two CI-fix tries at \($h[0:7]): \($ci.why)"}
       elif $ci.v == "red" then {s: "needs-mergeable", r: "ci red: \($ci.why)\(if ($citries | length) == 1 then " (one CI-fix try at this head so far)" else "" end)"} else empty end),
      (if $rv >= 0 and $rv > $rw and $fxe < $rv then {s: "needs-fix", r: "review entry without a fix entry after it"} else empty end),
      (if ($indivisible | not) and $sp >= 0 and $rv < $sp then {s: "needs-split", r: "split entry without a review after it"} else empty end),
      (if $rv < 0 then {s: "needs-review", r: ("no review entry in the log" + (if $indivisible then " (an indivisible split is in the log: review it, do not split again)" else "" end))}
       elif $rw > $rv then {s: "needs-review", r: "a rework entry after the latest review: the reworked code is unreviewed"} else empty end),
      (if $wantshot and $notvisual == null
       then {s: "needs-screenshot", r: "user-visible change without a screenshot: \($uifiles[0:3] | join(", "))\(if ($uifiles | length) > 3 then " …" else "" end)"}
       else empty end),
      (if .mergeable != "MERGEABLE" and .mergeable != "CONFLICTING" then {s: "waiting", r: "mergeable \(.mergeable // "null"): ask again"} else empty end),
      (if $ci.v == "not-green" then {s: "waiting", r: "ci not green: \($ci.why)"} else empty end) ] as $gates
  | ($gates | map(select(.s == "needs-human")) | length > 0) as $human
  | {state: (if $skip then "skip" else ($gates[0].s // "ready") end),
     held: ((.body | test("(?m)^## Blocked on")) or (.labels | index("needs human") != null)
            or ($human and $skip == null)),
     head: (.headRefOid // ""),
     asks: ($asks | map(fb_line) | join(", ")),
     ids: ($asks | map(.id | tostring) | join("-")),
     reasons: ((if $skip then [$skip] else [$gates[].r] end) + $heldwhy
               | if length == 0 then ["every gate passed"] else . end
               | . + (if $skip == null and $wantshot and $notvisual != null
                      then ["screenshot waived: Not visual (by \($notvisual.who) at \($notvisual.sha))"] else [] end)
               | . + (if $skip then [] else
                        ($ci.note | map("note: " + .))
                        + (if $dropped > 0 then ["note: \($dropped) log entries ignored (quoted from a comment, or dated after the log was written)"] else [] end)
                        + (if ($strangers | length) > 0 then ["note: a log header in a comment by \($strangers | join(", ")), not the log"] else [] end)
                      end)
               | join("; ") | .[0:1000])}
' < <(printf '%s' "$PR")
[ "$RC" = 0 ] && [ -n "$OUT" ] || unknown "verdict failed to compute: $ERRT"
printf '%s\n' "$OUT"
