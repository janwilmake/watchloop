#!/usr/bin/env bash
# classify-draft.test.sh — offline tests for checks/classify-draft.sh.
#
#   checks/test/classify-draft.test.sh
#
# Most cases run the check on a recorded reply (CLASSIFY_FIXTURE) and compare
# the verdict. The last group puts a stub `gh` on PATH to test the live call
# path: arguments, cursors, retries and failures. Fixtures come from
# fixtures/build.sh. Needs bash and jq.
set -u
here=$(cd "$(dirname "$0")" && pwd)
check="$here/../classify-draft.sh"
fx="$here/fixtures"
# One fixed work directory per checkout, keyed by its path, reused by every
# run: each file in it is overwritten, nothing is deleted. Two checkouts run
# side by side; one checkout runs one suite at a time. It is this user's own
# (mode 700), under $RUNNER_TEMP in GitHub Actions, under
# ${XDG_CACHE_HOME:-~/.cache}/watchloop elsewhere, never a shared /tmp. Only
# that folder is made private: the folder it is in, $RUNNER_TEMP in Actions,
# is left as it is, for the steps after this one. CLASSIFY_TEST_DIR moves it.
if [ -n "${CLASSIFY_TEST_DIR:-}" ]; then
  work=$CLASSIFY_TEST_DIR
else
  base="${RUNNER_TEMP:-${XDG_CACHE_HOME:-$HOME/.cache}/watchloop}"
  mkdir -p "$base" || { echo "cannot create $base" >&2; exit 1; }
  work="$base/classify-draft-test-$(printf '%s' "$here" | cksum | cut -d' ' -f1)"
fi
mkdir -p "$work" || { echo "cannot create $work" >&2; exit 1; }
{ [ -d "$work" ] && [ ! -L "$work" ] && [ -O "$work" ]; } || { echo "$work is not a folder of this user's own" >&2; exit 1; }
chmod 700 "$work"
pass=0 fail=0

ok()  { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s: %s\n' "$1" "$2"; }

# The environment every case starts from: the loop "night" on trunk dev, its
# log written by acme-dev, the clock fixed. A case adds VAR=value to change one.
run() {
  env -u LO_REQUIRED_CHECK -u LO_UI_PATHS -u LO_UI_EXCLUDE -u LO_FEEDBACK_LOGINS -u LO_FEEDBACK_SINCE \
      LO_OWNER=night LO_BASE=dev LO_LOG_AUTHORS=acme-dev CLASSIFY_NOW=2026-12-02T10:00:00Z \
      CLASSIFY_RETRY_DELAYS="0 0 0" "$@"
}

# verdict <name> <want exit> <want state> <want held> <reason substring> <out> <code>
verdict() {
  local name=$1 want_exit=$2 want_state=$3 want_held=$4 want_reason=$5 out=$6 code=$7 got state held reasons why=""
  got=$(printf '%s' "$out" | jq -r '[.state, (.held | tostring), .reasons] | @tsv' 2>/dev/null)
  state=$(printf '%s' "$got" | cut -f1); held=$(printf '%s' "$got" | cut -f2); reasons=$(printf '%s' "$got" | cut -f3)
  [ "$code" = "$want_exit" ] || why="exit $code, want $want_exit"
  [ "$state" = "$want_state" ] || why="$why${why:+; }state $state, want $want_state"
  [ "$held" = "$want_held" ] || why="$why${why:+; }held $held, want $want_held"
  case $reasons in *"$want_reason"*) ;; *) why="$why${why:+; }reasons lack \"$want_reason\"" ;; esac
  # One line of flat JSON with exactly the six fields (four when unknown),
  # whatever the exit code.
  [ "$(printf '%s\n' "$out" | wc -l | tr -d ' ')" = 1 ] || why="$why${why:+; }not one line"
  printf '%s' "$out" | jq -e 'if .state == "unknown" then keys == ["head","held","reasons","state"] and ([.[] | scalars] | length) == 4
    else keys == ["asks","head","held","ids","reasons","state"] and ([.[] | scalars] | length) == 6 end' >/dev/null 2>&1 \
    || why="$why${why:+; }not flat {state,held,head,asks,ids,reasons}"
  # needs-answer exactly when something is unanswered (and no earlier state
  # applies): never with empty asks.
  printf '%s' "$out" | jq -e '.state == "unknown"
    or (if .state == "needs-answer" then .asks != "" and (.asks as $a | .reasons | contains("unanswered: " + $a))
        elif .state == "skip" or .state == "needs-human" then true
        else .asks == "" end)' >/dev/null 2>&1 \
    || why="$why${why:+; }needs-answer and asks disagree"
  if [ -z "$why" ]; then ok "$name"; else bad "$name" "$why
     $out"; fi
}

# t <name> <fixture> <exit> <state> <held> <reason substring> [VAR=value ...]
t() {
  local name=$1 fixture=$2 e=$3 s=$4 h=$5 r=$6 out code
  shift 6
  out=$(run CLASSIFY_FIXTURE="$fx/$fixture" "$@" "$check" acme/web 42 2>/dev/null); code=$?
  verdict "$name" "$e" "$s" "$h" "$r" "$out" "$code"
}

# --- every gate passed ---
t "ready: review, fix, ack, CI green, screenshot"   ready.json 0 ready false "every gate passed"
head=$(run CLASSIFY_FIXTURE="$fx/ready.json" "$check" acme/web 42 | jq -r .head)
[ "$head" = 9f2c1e7a4b8d3c6e5f0a1b2c3d4e5f60718293a4 ] && ok "head is the PR's head sha" || bad "head is the PR's head sha" "$head"

# --- held: a flag; the gates still apply and a held draft is promoted ---
t "held by the needs human label"                   held-label.json 0 ready true "held: needs human label"
t "held by a ## Blocked on heading"                 held-blocked-on.json 0 ready true "held: ## Blocked on"
t "## Blocked on mid-line is not held"              blocked-on-inline.json 0 ready false "every gate passed"
t "held still gets the review gate"                 held-no-review.json 0 needs-review true "no review entry"

# --- 2a: a person's comment or review nobody answered ---
t "a person's comment without an ack"               unanswered-comment.json 0 needs-answer false "comment 1000000003 by acme-pm"
t "a person's review without an ack"                unanswered-review.json 0 needs-answer false "review 1000000102 by acme-pm"
t "an acked review"                                 acked-review.json 0 ready false "every gate passed"
t "needs-answer comes before the 2c gates"          unanswered-no-review.json 0 needs-answer false "no review entry"
t "a bot's comment needs no answer"                 unanswered-bot.json 0 ready false "every gate passed"
t "a 🌙 from a person still needs an answer"       unanswered-moon.json 0 needs-answer false "comment"
t "a member's 🌙 in plain prose needs an answer"   member-moon-prose.json 0 needs-answer false "comment 1000000013 by acme-pm"
t "a stranger's comment needs no answer"            stranger-comment.json 0 ready false "every gate passed"
t "LO_FEEDBACK_LOGINS lets a stranger steer"        stranger-comment.json 0 needs-answer false "comment 1000000012 by passer-by" LO_FEEDBACK_LOGINS=passer-by
t "a minimized comment still needs an answer (gate.sh)" minimized-comment.json 0 needs-answer false "comment 1000000014 by acme-pm"
t "a comment older than 14 days needs no answer"    unanswered-old.json 0 ready false "every gate passed"
t "a comment before LO_FEEDBACK_SINCE needs none"   unanswered-comment.json 0 ready false "every gate passed" LO_FEEDBACK_SINCE=2026-12-01T00:00:00Z
t "LO_FEEDBACK_LOGINS leaves others out"            unanswered-comment.json 0 ready false "every gate passed" LO_FEEDBACK_LOGINS=acme-lead
t "LO_FEEDBACK_LOGINS keeps those named"            unanswered-comment.json 0 needs-answer false "acme-pm" "LO_FEEDBACK_LOGINS=acme-lead, Acme-PM"
t "a quote-reply to the loop needs an answer"       quote-reply.json 0 needs-answer false "comment 1000000010 by acme-pm"
t "the loop's login quoting a 🌙 line is a person" own-quote-reply.json 0 needs-answer false "comment 1000000015 by acme-dev"
t "a comment with a 🌙 marker is the loop's own"    own-marker-comment.json 0 ready false "every gate passed"
t "a review of the loop's login with its 🌙 is its own" own-review.json 0 ready false "every gate passed"
t "its review quoting a 🌙 line is a person's"     own-review-quote-reply.json 0 needs-answer false "review 1000000106 by acme-dev"
t "a review of only an image needs an answer"       review-image-only.json 0 needs-answer false "review 1000000107 by acme-pm"
t "an empty approval needs no answer"               empty-approval.json 0 ready false "every gate passed"
t "the loop's replies in a review thread are its own" own-line-replies.json 0 ready false "every gate passed"
t "its reply that only quotes the 🌙 is a person's" own-line-reply-quote.json 0 needs-answer false "review 1000000111 by acme-dev"
t "a member's 🌙 in a line comment needs an answer" member-line-moon.json 0 needs-answer false "review 1000000112 by acme-pm"
t "changes requested with no body needs an answer"  changes-requested.json 0 needs-answer false "review 1000000103"
t "a review of inline comments needs an answer"     inline-review.json 0 needs-answer false "review 1000000104"
t "a comment edited after its ack needs one again"  edited-after-ack.json 0 needs-answer false "comment 1000000003"
t "a comment edited before its ack stays answered"  edited-before-ack.json 0 ready false "every gate passed"
t "ack:<id> quoted in an entry body is no ack"      ack-launder.json 0 needs-answer false "comment 1000000003"
t "an ack from an untrusted login does not count"   ack-untrusted.json 0 needs-answer false "comment 1000000003"
t "ack:10000000031 does not cover 1000000003"       ack-prefix.json 0 needs-answer false "comment 1000000003"

# --- mergeable ---
t "conflicting"                                     conflicting.json 0 needs-mergeable false "mergeable CONFLICTING"
t "conflicting comes before needs-review"           conflicting-no-review.json 0 needs-mergeable false "no review entry"
t "conflicting comes before needs-split"            conflicting-split.json 0 needs-mergeable false "split entry"
t "UNKNOWN mergeability waits, never needs-mergeable" mergeable-unknown.json 0 waiting false "mergeable UNKNOWN"
t "UNKNOWN does not hold up a review"               mergeable-unknown-no-review.json 0 needs-review false "mergeable UNKNOWN"

# --- CI red: a required check or status failed (as the reference gate.sh): needs-mergeable ---
t "CI red on a test shard"                          ci-red.json 0 needs-mergeable false "Test (shard 2/2) FAILURE"
t "a failure nothing requires waits for a person"   ci-red-lint.json 0 waiting false "Lint FAILURE (not required: a person decides)"
t "TIMED_OUT is red"                                ci-timed-out.json 0 needs-mergeable false "TIMED_OUT"
t "a loose failure, no proof check: waits"         ci-red-without-proof.json 0 waiting false "Lint FAILURE (not required"
t "a red status nothing requires waits"             ci-status-red.json 0 waiting false "status Vercel – web FAILURE (not required"
t "a proof check counts as required"               ci-red-proof-unmarked.json 0 needs-mergeable false "Test (shard 2/2) FAILURE"
t "a required status ERROR is red"                  ci-status-required-error.json 0 needs-mergeable false "status Vercel – web ERROR"
t "CANCELLED with no later run waits: re-run it"    ci-lint-cancelled.json 0 waiting false "Lint CANCELLED: re-run it"
t "a required run CANCELLED waits, never an agent"  ci-required-cancelled.json 0 waiting false "Test (shard 2/2) CANCELLED: re-run it"
t "ACTION_REQUIRED waits for a person"              ci-action-required.json 0 waiting false "a person approves the run"
t "a skipped proof check waits, with the fix"       ci-proof-skipped.json 0 waiting false "name a check that always runs"
t "a required red counts while others still run"    ci-red-while-pending.json 0 needs-mergeable false "Test (shard 1/2) FAILURE"
t "one ci entry at this head: one more try"         ci-red-tried.json 0 needs-mergeable false "one CI-fix try at this head so far"
t "two ci entries at this head: held"               ci-red-tried-twice.json 0 needs-human true "CI still red after two CI-fix tries at 9f2c1e7"
t "a ci entry saying no code fix: held"             ci-red-no-code-fix.json 0 needs-human true "says no code fix clears it"
t "a ci and a merge entry at this head: one try"    ci-red-merge-at-head.json 0 needs-mergeable false "one CI-fix try at this head so far"
t "two ci entries at an older head: tries again"    ci-red-tried-old.json 0 needs-mergeable false "Test (shard 2/2) FAILURE"
t "two jobs of one name in one run both count"      ci-same-name-failing.json 0 needs-mergeable false "Test (shard 1/2) FAILURE"
t "a skipped twin of a passed job is fine"          ci-same-name-skipped.json 0 ready false "every gate passed"
t "a loose twin that failed waits"                  ci-same-name-loose.json 0 waiting false "Lint FAILURE (not required"
t "another workflow's suite still counts"           ci-two-workflows.json 0 needs-mergeable false "Test (shard 1/2) FAILURE"
t "a workflow with the same name still counts"      ci-two-workflows-same-name.json 0 needs-mergeable false "e2e FAILURE"
t "a failing rollup nothing explains is not green"  ci-rollup-failure-unexplained.json 0 waiting false "rollup FAILURE that no judged run explains"
t "the push run of a workflow still counts"         ci-push-and-pr.json 0 needs-mergeable false "Test (shard 1/2) FAILURE"
t "another app's suite still counts"                ci-two-apps.json 0 needs-mergeable false "Test (shard 1/2) FAILURE"
t "a later red run of a green check is red"         ci-green-then-fail.json 0 needs-mergeable false "Test (shard 2/2) FAILURE"

# --- CI green (references/drafts.md 2c's promote rule): anything short of it waits ---
t "CI pending waits"                                ci-pending.json 0 waiting false "Test (shard 1/2) IN_PROGRESS"
t "one shard still queued waits"                    ci-one-shard-pending.json 0 waiting false "Test (shard 2/2) QUEUED"
t "a running non-proof check waits"                 ci-lint-running.json 0 waiting false "Lint IN_PROGRESS"
t "no checks at all waits"                          ci-none.json 0 waiting false "no Test (shard… check on the head"
t "no proof check waits"                            ci-lint-only.json 0 waiting false "no Test (shard… check on the head"
t "a CANCELLED run with a green rerun is fine"      ci-cancelled-rerun.json 0 ready false "every gate passed"
t "CANCELLED and a queued rerun waits"              ci-cancelled-only.json 0 waiting false "Test (shard 1/2) QUEUED"
t "CANCELLED, then a SKIPPED rerun, is fine"        ci-cancel-then-skipped.json 0 ready false "every gate passed"
t "FAILURE, then a green rerun, is fine"            ci-fail-then-green.json 0 ready false "every gate passed"
t "a check suite still running waits"               ci-suite-in-progress.json 0 waiting false "suite CI IN_PROGRESS"
t "over 100 check suites waits"                     ci-suites-more.json 0 waiting false "over 100 check suites"
t "a pending commit status waits"                   ci-status-pending.json 0 waiting false "status Vercel – web PENDING"
t "a rollup still EXPECTED waits"                   ci-rollup-expected.json 0 waiting false "rollup EXPECTED"

# --- LO_REQUIRED_CHECK ---
t "LO_REQUIRED_CHECK=Lint"                          ci-none.json 0 waiting false "no Lint… check" LO_REQUIRED_CHECK=Lint
t "LO_REQUIRED_CHECK=Typecheck, all green"          ready.json 0 ready false "every gate passed" LO_REQUIRED_CHECK=Typecheck
t "LO_REQUIRED_CHECK naming no check waits"         ready.json 0 waiting false "no Build… check" LO_REQUIRED_CHECK=Build
t "a proof check that did not pass waits"           ci-pending.json 0 waiting false "no successful Test (shard"
t "empty LO_REQUIRED_CHECK is the default, not off" ci-lint-only.json 0 waiting false "no Test (shard… check" LO_REQUIRED_CHECK=
t ":required, all green"                            ready.json 0 ready false "every gate passed" LO_REQUIRED_CHECK=:required
t ":required waits for every required check"        ci-one-shard-pending.json 0 waiting false "Test (shard 2/2) QUEUED" LO_REQUIRED_CHECK=:required
t ":required with none required waits"              ci-required-none.json 0 waiting false "no required check on the head" LO_REQUIRED_CHECK=:required
t ":required, a cancelled required run waits"      ci-shard-cancelled.json 0 waiting false "Test (shard 2/2) CANCELLED: re-run it" LO_REQUIRED_CHECK=:required
t ":required, rulesets over two pages"              ready.json 0 waiting false "required e2e missing" LO_REQUIRED_CHECK=:required CLASSIFY_RULES_FIXTURE="$fx/rules-two-pages.json"
t "LO_CI_PROOF names the proof when LO_REQUIRED_CHECK is unset" ci-lint-only.json 0 ready false "every gate passed" LO_CI_PROOF=Lint
t ":required, no rules: the reason says so"         ready.json 0 ready false "note: no required contexts in the base branch rules" LO_REQUIRED_CHECK=:required
t ":required, a ruleset context missing waits"      ready.json 0 waiting false "required e2e missing" LO_REQUIRED_CHECK=:required CLASSIFY_RULES_FIXTURE="$fx/rules-e2e.json"
t ":required, rulesets forbidden: note, fallback"   ready.json 0 ready false "note: rulesets of the base branch not readable" LO_REQUIRED_CHECK=:required CLASSIFY_RULES_FIXTURE="$fx/rules-forbidden.json"
t ":required, a rules reply that is no list: unknown" ready.json 3 unknown false "rulesets of the base branch unreadable" LO_REQUIRED_CHECK=:required CLASSIFY_RULES_FIXTURE="$fx/not-found.json"
t ":required, a branch protection context missing"  ci-protected.json 0 waiting false "required Build missing" LO_REQUIRED_CHECK=:required
t ":required, branch protection contexts passed"    ci-protected-green.json 0 ready false "every gate passed" LO_REQUIRED_CHECK=:required
t ":required, red"                                  ci-red.json 0 needs-mergeable false "Test (shard 2/2) FAILURE" LO_REQUIRED_CHECK=:required
t ":required, a required status red is red"         ci-status-required-red.json 0 needs-mergeable false "status Vercel – web FAILURE" LO_REQUIRED_CHECK=:required

# --- the log: review, fix, split ---
t "no review entry"                                 no-review.json 0 needs-review false "no review entry"
t "no log comment at all"                           no-log.json 0 needs-review false "no review entry"
t "review without a fix"                            review-no-fix.json 0 needs-fix false "review entry without a fix"
t "fix, then a new review: one more fix pass"       fix-then-review.json 0 needs-fix false "review entry without a fix"
t "review, fix, review, fix"                        review-fix-twice.json 0 ready false "every gate passed"
t "split entry"                                     split.json 0 needs-split false "split entry without a review"
t "split, then review: needs-fix"                   split-then-review.json 0 needs-fix false "review entry without a fix"
t "review, then split: needs-fix comes first"       review-then-split.json 0 needs-fix false "split entry without a review"
t "split, review, fix"                              split-review-fix.json 0 ready false "every gate passed"
t "review, fix, then split"                         review-fix-then-split.json 0 needs-split false "split entry"
t "an Indivisible split ends needs-split"           split-indivisible.json 0 needs-review false "do not split again"
t "the word indivisible anywhere in a split"        split-indivisible-word.json 0 needs-review false "do not split again"
t "not indivisible keeps needs-split"               split-not-indivisible.json 0 needs-split false "split entry without a review"
t "a split after an Indivisible one is ignored"     split-indivisible-then-split.json 0 needs-review false "do not split again"
t "the split agent's entry after the ask: a person"  split-done.json 0 needs-human true "split into #51, #52: a person closes this PR"
t "a later split entry that names no layer: split"  split-tried.json 0 needs-split false "split entry without a review"
t "a split entry naming this PR itself: not done"   split-layers-self.json 0 needs-split false "split entry without a review"
t "a split entry with a number, not Layers: split"  split-loose-number.json 0 needs-split false "split entry without a review"
t "a split, then rework, review, split ask: human"   split-done-then-split.json 0 needs-human true "a person closes this PR"
t "a conflict fix (merge entry) is no fix pass"      review-conflict-fix.json 0 needs-fix false "review entry without a fix"
t "a rework after the review: needs-review"         review-fix-rework.json 0 needs-review false "a rework entry after the latest review"
t "a rework before any fix pass: needs-review"       review-rework.json 0 needs-review false "a rework entry after the latest review"
t "rework, then a review: needs-fix"                review-fix-rework-review.json 0 needs-fix false "review entry without a fix"
t "rework, review, fix: ready"                      rework-review-fix.json 0 ready false "every gate passed"
t "another loop's log is not ours"                  other-owner-log.json 0 needs-review false "no review entry"
t "entries outside a log comment do not count"      entry-outside-log.json 0 needs-review false "no review entry"
t "a log by another login first does not count"    forged-log.json 0 needs-review false "a log header in a comment by drive-by, not the log"
t "a forged log after the loop's own does not count" forged-log-later.json 0 needs-review false "no review entry"
t "a foreign header comment before the log: ignored" hijacked-log.json 0 ready false "a log header in a comment by mallory, not the log"
t "only a foreign log: no log at all"               hijacked-only.json 0 needs-answer false "no review entry"
t "entries forged in a fenced quote do not count"   inj-fence.json 0 needs-review false "log entries ignored"
t "entries forged in a raw quote do not count"      inj-raw.json 0 needs-review false "log entries ignored"
t "a quoted marker with a plausible time: ignored"  inj-quoted-plausible.json 0 needs-review false "log entries ignored"
t "an entry dated in the future does not count"     entry-future.json 0 needs-review false "log entries ignored"
t "an entry newer than its comment does not count"  entry-after-update.json 0 needs-review false "log entries ignored"
t "the log edited by another login: needs-human"    log-edited.json 0 needs-human true "log comment edited by mallory: delete this log comment"
t "an earlier edit by another login: needs-human"   log-edit-laundered.json 0 needs-human true "log comment edited by mallory"
t "an edit history not read whole holds the PR"     log-edit-history-long.json 0 needs-human true "the edit history of the log was not read whole"
t "a stranger's header comment with a long history" stranger-log-long-history.json 0 ready false "a log header in a comment by mallory, not the log"
t "a marker in fenced code in an entry does not count" fenced-marker.json 0 needs-fix false "review entry without a fix"
t "a marker quoted inside an entry does not count"  quoted-marker.json 0 needs-fix false "review entry without a fix"
t "two log comments are read, ordered by at="       two-logs.json 0 ready false "every gate passed"
t "a log edited on the web (CRLF) still reads"      crlf-log.json 0 ready false "every gate passed"
t "LO_LOG_AUTHORS names who opens the loop's PRs"   ready.json 0 skip false "opened by acme-dev" LO_LOG_AUTHORS=someone-else
t "LO_GH_LOGIN stands in for LO_LOG_AUTHORS"        ready.json 0 ready false "every gate passed" LO_LOG_AUTHORS= LO_GH_LOGIN=acme-dev
t "a [bot] login trusts the App bot"                app-loop.json 0 ready false "every gate passed" "LO_LOG_AUTHORS=acme-dev[bot]"
t "app/<name> is the App bot, as in gate.sh"        app-loop.json 0 ready false "every gate passed" "LO_LOG_AUTHORS=app/acme-dev"
t "LO_GH_LOGIN=app/<name> too"                      app-loop.json 0 ready false "every gate passed" LO_LOG_AUTHORS= LO_GH_LOGIN=App/acme-dev
t "a plain login does not trust the bot"            app-loop.json 0 skip false "opened by acme-dev" LO_LOG_AUTHORS=acme-dev
t "a [bot] login does not trust a user of that name" ready.json 0 skip false "opened by acme-dev" "LO_LOG_AUTHORS=acme-dev[bot]"
t "LO_LOG_AUTHORS ignores case and [bot]"           ready.json 0 ready false "every gate passed" "LO_LOG_AUTHORS=ci[bot], Acme-Dev"
t "LO_OWNER unset reads the bare log, not lo:night" ready.json 0 needs-answer false "no review entry" LO_OWNER=

# --- screenshot ---
t "user-visible change without a screenshot"        ui-no-screenshot.json 0 needs-screenshot false "app/routes/settings.notifications.tsx"
t "an SVG is no screenshot"                         ui-svg-only.json 0 needs-screenshot false "without a screenshot"
t "a committed image is no screenshot"              ui-raw-githubusercontent.json 0 needs-screenshot false "without a screenshot"
t "an attached file is no screenshot"               ui-attached-file.json 0 needs-screenshot false "without a screenshot"
t "user-attachments on another host is not"         ui-other-host.json 0 needs-screenshot false "without a screenshot"
t "an image inside an HTML comment does not count"  ui-in-html-comment.json 0 needs-screenshot false "without a screenshot"
t "an image inside fenced code does not count"      ui-in-code-fence.json 0 needs-screenshot false "without a screenshot"
t "tests, stories and types need no screenshot"     tests-only-no-screenshot.json 0 ready false "every gate passed"
t "API routes and robots.txt need no screenshot"    api-only-no-screenshot.json 0 ready false "every gate passed"
t "a Not visual note at the head ends it"           not-visual.json 0 ready false "screenshot waived: Not visual (by acme-dev at 9f2c1e7)"
t "a Not visual screenshot entry ends it"           not-visual-screenshot-kind.json 0 ready false "every gate passed"
t "a Not visual note at an older head does not"     not-visual-stale.json 0 needs-screenshot false "without a screenshot"
t "a private-user-images PNG is a screenshot"       ui-private-image.json 0 ready false "every gate passed"
t "an <img> on user-attachments is a screenshot"    ui-img-tag-only.json 0 ready false "every gate passed"
t "no user-visible file, no screenshot needed"      non-ui-no-screenshot.json 0 ready false "every gate passed"
t "a .server file or folder is not user-visible"    server-route-no-screenshot.json 0 ready false "every gate passed"
t "a components/ file is user-visible"              component-no-screenshot.json 0 needs-screenshot false "app/components/Toggle.ts"
t "an .astro page is user-visible"                  astro-no-screenshot.json 0 needs-screenshot false "src/pages/settings.astro"
t "an .erb view is user-visible"                    erb-no-screenshot.json 0 needs-screenshot false "show.html.erb"
t "a ui/ file is user-visible"                      ui-dir-no-screenshot.json 0 needs-screenshot false "src/ui/Toggle.ts"
t "a public/ image is user-visible"                 public-image-no-screenshot.json 0 needs-screenshot false "public/logo.png"
t "LO_UI_PATHS narrows what is user-visible"        ui-no-screenshot.json 0 ready false "every gate passed" 'LO_UI_PATHS=^web/'
t "empty LO_UI_EXCLUDE is the default, not off"     ui-no-screenshot.json 0 needs-screenshot false "without a screenshot" LO_UI_EXCLUDE=
t "LO_UI_EXCLUDE=^\$ excludes nothing"              server-route-no-screenshot.json 0 needs-screenshot false "api.digest.server.ts" 'LO_UI_EXCLUDE=^$'

# --- which PRs are the loop's drafts ---
t "not a draft"                                     not-draft.json 0 skip false "not a draft"
t "merged"                                          merged.json 0 skip false "PR is merged"
t "no marker: a person's PR"                        no-marker.json 0 skip false "no 🌙 lo:night marker"
t "a fork PR is skipped"                           fork.json 0 skip false "from a fork"
t "a PR opened by another login is skipped"         untrusted-author.json 0 skip false "opened by mallory"
t "lo:nightly is not lo:night"                      other-owner-marker.json 0 skip false "no 🌙 lo:night marker"
t "release PR into main (LO_BASE=dev)"              release-pr.json 0 skip false "release PR into main"
t "PR into main when the trunk is main"             release-pr.json 0 ready false "every gate passed" LO_BASE=main
t "LO_BASE unset: the default branch is the trunk"  release-pr.json 0 ready false "every gate passed" LO_BASE=
t "LO_BASE unset: a PR from the trunk is a release" release-from-trunk.json 0 skip false "release PR from the trunk main" LO_BASE=
t "a draft release PR at the trunk blocks nothing"  release-draft-at-base.json 0 ready false "every gate passed"
t "a draft release PR from the trunk blocks nothing" release-draft-to-production.json 0 ready false "every gate passed"
t "stacked on an unpromoted draft waits"            stacked-on-draft.json 0 waiting false "base is unpromoted draft #41"
t "stacked on a promoted layer is classified"       stacked-on-ready.json 0 ready false "every gate passed"
t "a draft into main under the base is ignored (gate.sh)" stacked-on-draft-into-main.json 0 ready false "every gate passed"

# --- reading GitHub, from fixtures ---
t "two pages are read and joined"                   paged.json 0 ready false "every gate passed"
t "older reviews on a page of their own are read"   paged-reviews.json 0 needs-answer false "review 1000000108 by acme-pm"
t "a push between pages: unknown"                   paged-head-moved.json 3 unknown false "head moved"
t "checks from another commit: unknown"             check-oid-stale.json 3 unknown false "not a whole reply"
t "a partial reply with errors: unknown"            partial-reply.json 3 unknown false "not a whole reply"
t "data beside an error: unknown"                  errors-forbidden.json 3 unknown false "not a whole reply"
t "GitHub error: unknown, exit 3"                   not-found.json 3 unknown false "NOT_FOUND"
t "unreadable fixture: unknown, exit 3"             does-not-exist.json 3 unknown false "not readable"
# A page far over one argument's size (Linux: 128 KB): pages reach jq on stdin.
jq '.[0].data.repository.pullRequest.comments.nodes[0].body += ("x" * 1500000)' "$fx/paged.json" > "$work/big.json"
out=$(run CLASSIFY_FIXTURE="$work/big.json" "$check" acme/web 42 2>/dev/null); code=$?
verdict "a 1.5 MB page is read" 0 ready false "every gate passed" "$out" "$code"
# More pages than the check reads: say so.
jq '.data.repository.pullRequest.files.pageInfo = {hasNextPage: true, endCursor: "MQ"}' "$fx/ready.json" > "$work/page.json"
jq -s '[range(31) as $i | .[0]]' "$work/page.json" > "$work/huge.json"
out=$(run CLASSIFY_FIXTURE="$work/huge.json" "$check" acme/web 42 2>/dev/null); code=$?
verdict "over 30 pages: too big to classify" 3 unknown false "too big to classify" "$out" "$code"
out=$(run "$check" acme/web 2>/dev/null); code=$?
verdict "bad usage: exit 2, still JSON" 2 unknown false "usage" "$out" "$code"
out=$(run CLASSIFY_FIXTURE="$fx/ready.json" "$check" acme/web 0042 2>/dev/null); code=$?
verdict "PR 0042 is PR 42" 0 ready false "every gate passed" "$out" "$code"
out=$(run CLASSIFY_FIXTURE="$fx/ready.json" "$check" acme/web 1234567890 2>/dev/null); code=$?
verdict "a PR number of ten digits is bad usage" 2 unknown false "usage" "$out" "$code"
# The check writes no file anywhere: not in HOME, TMPDIR or the cache.
mkdir -p "$work/nofiles"
out=$(run CLASSIFY_FIXTURE="$fx/ready.json" HOME="$work/nofiles" TMPDIR="$work/nofiles" XDG_CACHE_HOME="$work/nofiles" LO_REQUIRED_CHECK=:required "$check" acme/web 42 2>/dev/null); code=$?
verdict "a run with every place to write empty" 0 ready false "every gate passed" "$out" "$code"
[ -z "$(ls -A "$work/nofiles")" ] && ok "the check wrote no file" \
  || bad "the check wrote no file" "found in $work/nofiles (empty it by hand): $(ls -A "$work/nofiles" | head -5 | tr '\n' ' ')"

# --- the live call path, through a stub gh on PATH ---
stub="$work/bin"; mkdir -p "$stub" "$work/pages"
cat > "$stub/gh" <<'EOF'
#!/usr/bin/env bash
# A stand-in for gh: logs every call's argv, then answers as STUB_MODE says.
n=$(( $(cat "$STUB_DIR/calls" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_DIR/calls"
{ echo "CALL $n"; printf '%s\n' "$@"; } >> "$STUB_DIR/argv"
case " $* " in *" repos/"*"/rules/branches/"*)
  r=$(( $(cat "$STUB_DIR/rulecalls" 2>/dev/null || echo 0) + 1 )); echo "$r" > "$STUB_DIR/rulecalls"
  case ${STUB_RULES:-} in
    forbidden) echo '{"message":"Resource not accessible by integration","status":"403"}'; echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1 ;;
    missing) echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    down) echo "gh: HTTP 502: Bad Gateway (https://api.github.com/repos/acme/web/rules/branches/dev)" >&2; exit 1 ;;
    flaky) [ "$r" = 1 ] && { echo "gh: HTTP 502: Bad Gateway" >&2; exit 1; } ;;
    ratelimit) echo '{"message":"API rate limit exceeded for user ID 1.","documentation_url":"https://docs.github.com/rest/overview/rate-limits-for-the-rest-api","status":"403"}'
               echo "gh: API rate limit exceeded for user ID 1. (HTTP 403)" >&2; exit 1 ;;
    secondary) echo '{"message":"You have exceeded a secondary rate limit. Please wait a few minutes before you try again.","documentation_url":"https://docs.github.com/rest/overview/rate-limits-for-the-rest-api#about-secondary-rate-limits","status":"403"}'
               echo "gh: You have exceeded a secondary rate limit. Please wait a few minutes before you try again. (HTTP 403)" >&2; exit 1 ;;
  esac
  cat "$STUB_DIR/rules.json"; exit 0 ;;
esac
# The older edits of a log comment: one file per cursor, or a mode.
case " $* " in *" eb="*)
  e=$(( $(cat "$STUB_DIR/edcalls" 2>/dev/null || echo 0) + 1 )); echo "$e" > "$STUB_DIR/edcalls"
  eb=$(printf '%s\n' "$@" | sed -n 's/^eb=//p')
  page='{"data":{"node":{"userContentEdits":{"pageInfo":{"hasPreviousPage":%s,"startCursor":"%s"},"nodes":[{"editor":{"login":"acme-dev","__typename":"User"}}]}}}%s}\n'
  case ${STUB_EDITS:-foreign} in
    # 40 pages: past the 30-page cap, yet an uncapped reader ends (on ready).
    long) if [ "$e" -lt 40 ]; then printf "$page" true "N$e" ""; else printf "$page" false "N$e" ""; fi ;;
    ratelimited) echo '{"data":null,"errors":[{"type":"RATE_LIMITED","message":"API rate limit exceeded for user ID 1."}]}'
                 echo "gh: API rate limit exceeded for user ID 1." >&2; exit 1 ;;
    errors) printf "$page" false N0 ',"errors":[{"type":"FORBIDDEN","path":["node","userContentEdits","nodes",1],"message":"Resource not accessible by integration"}]' ;;
    *) cat "$STUB_DIR/edits/${STUB_EDITS:-foreign}-$eb.json" ;;
  esac
  exit 0 ;;
esac
# slow: 100 comments to a page pass the time limit; 25 do not.
if [ "${STUB_MODE:-}" = slow ]; then
  case " $* " in *" cn=100 "*)
    echo '{"data":null,"errors":[{"message":"Something went wrong while executing your query. This may be the result of a timeout, or it could be a GitHub bug."}]}'
    echo "gh: Something went wrong while executing your query. This may be the result of a timeout (HTTP 502)" >&2; exit 1 ;;
  esac
  STUB_MODE=pages
fi
if [ "$1 $2" = "api user" ]; then
  [ -n "${STUB_LOGIN:-}" ] && { echo "$STUB_LOGIN"; exit 0; }
  echo "gh: Resource not accessible by integration (HTTP 403)" >&2; exit 1
fi
case ${STUB_MODE:-pages} in
  pages) k=$(cat "$STUB_DIR/page" 2>/dev/null || echo 0); echo $((k + 1)) > "$STUB_DIR/page"
         cat "$STUB_DIR/${STUB_PAGES:-pages}/$k.json" ;;
  notfound) cat "$STUB_DIR/notfound.json"; echo "gh: Could not resolve to a PullRequest" >&2; exit 1 ;;
  down) echo "error connecting to api.github.com" >&2; exit 1 ;;
  exit1) cat "$STUB_DIR/pages/0.json"; exit 1 ;;
  # exec: the stand-in timeout ends this process; a child of it would live on.
  hang) exec sleep 10 ;;   # ten times CLASSIFY_TIMEOUT=1, short enough to fail fast without a limit
esac
EOF
chmod +x "$stub/gh"
# A stand-in for `timeout` where the system has none (macOS): the check uses
# whichever is on PATH, so the cut-off path is tested everywhere.
if ! command -v timeout >/dev/null 2>&1; then
  printf '%s\n' '#!/bin/sh' 's=$1; shift; exec perl -e '"'"'alarm shift; exec @ARGV or die'"'"' "$s" "$@"' > "$stub/timeout"
  chmod +x "$stub/timeout"
fi
jq '.[0]' "$fx/paged.json" > "$work/pages/0.json"
jq '.[1]' "$fx/paged.json" > "$work/pages/1.json"
mkdir -p "$work/rpages" "$work/lpages" "$work/spages" "$work/edits" "$work/jqwarn" "$work/jqfail"
cp "$fx/log-edit-history-long.json" "$work/lpages/0.json"
cp "$fx/stranger-log-long-history.json" "$work/spages/0.json"
E='{"data":{"node":{"userContentEdits":{"pageInfo":{"hasPreviousPage":%s,"startCursor":"%s"},"nodes":[{"editor":{"login":"%s","__typename":"User"}}]}}}}\n'
printf "$E" true RTD acme-dev > "$work/edits/foreign-RTE.json"
printf "$E" false RTC mallory > "$work/edits/foreign-RTD.json"
printf "$E" false RTD acme-dev > "$work/edits/clean-RTE.json"
# A jq that warns on stderr and still answers: the warning must stay out of the verdict.
printf '%s\n' '#!/bin/sh' 'echo "jq: warning: a test warning" >&2' "exec $(command -v jq) \"\$@\"" > "$work/jqwarn/jq"
chmod +x "$work/jqwarn/jq"
# A jq that fails on the page merge only: the run must say unknown.
printf '%s\n' '#!/bin/sh' 'case "$*" in *"suitesMore: ("*) echo "jq: error: a test failure" >&2; exit 5 ;; esac' "exec $(command -v jq) \"\$@\"" > "$work/jqfail/jq"
chmod +x "$work/jqfail/jq"
cp "$fx/paged-reviews-1.json" "$work/rpages/0.json"
cp "$fx/paged-reviews-2.json" "$work/rpages/1.json"
cp "$fx/not-found.json" "$work/notfound.json"
cp "$fx/rules-e2e.json" "$work/rules.json"
# live <mode> [VAR=value ...]: run against the stub; argv lands in $work/argv.
live() {
  local mode=$1; shift
  : > "$work/argv"; echo 0 > "$work/calls"; echo 0 > "$work/page"; echo 0 > "$work/rulecalls"; echo 0 > "$work/edcalls"
  out=$(run PATH="$stub:$PATH" STUB_DIR="$work" STUB_MODE="$mode" "$@" "$check" acme/web 42 2>/dev/null); code=$?
}
gq() { grep -c '^graphql$' "$work/argv"; }
# has <lines> <line>: one of the lines is exactly <line>.
has() { grep -qx -- "$2" <<<"$1"; }
# argv of the n-th graphql call, one argument per line.
gqargs() { awk -v n="$1" '/^CALL /{c=0} /^graphql$/{k++; c=(k==n)} c' "$work/argv"; }

live pages LO_LOG_AUTHORS= STUB_LOGIN=acme-dev
verdict "live: two pages, login from gh api user" 0 ready false "every gate passed" "$out" "$code"
[ "$(grep -c '^user$' "$work/argv")" = 1 ] && ok "live: gh api user asked once" || bad "live: gh api user asked once" "$(cat "$work/argv")"
[ "$(gq)" = 2 ] && ok "live: two GraphQL calls" || bad "live: two GraphQL calls" "$(gq)"
a1=$(gqargs 1); a2=$(gqargs 2)
has "$a1" 'fa=null' && has "$a1" 'p1=true' && has "$a1" 'req=false' \
  && ok "live: page 1 sends null cursors, p1, req=false" || bad "live: page 1 sends null cursors, p1, req=false" "$a1"
has "$a2" '-f' && has "$a2" 'fa=MQ' \
  && has "$a2" 'ca=Y3Vyc29yOnYyOpHOAAAAAQ==' && has "$a2" 'xa=Mw' \
  && has "$a2" 'p1=false' && has "$a2" 'rv=false' && has "$a2" 'rb=null' \
  && ok "live: page 2 sends the cursors as strings" || bad "live: page 2 sends the cursors as strings" "$a2"
has "$a1" 'owner=acme' && has "$a1" 'name=web' && has "$a1" 'num=42' \
  && ok "live: owner, name and number" || bad "live: owner, name and number" "$a1"

live pages LO_REQUIRED_CHECK=:required
has "$(gqargs 1)" 'req=true' && ok "live: :required asks for isRequired" || bad "live: :required asks for isRequired" "$(gqargs 1)"
[ "$(grep -c '^user$' "$work/argv")" = 0 ] && ok "live: LO_LOG_AUTHORS set, no gh api user" || bad "live: LO_LOG_AUTHORS set, no gh api user" "$(cat "$work/argv")"
verdict "live: :required reads the base branch's rulesets" 0 waiting false "required e2e missing" "$out" "$code"
grep -qx 'repos/acme/web/rules/branches/dev?per_page=100' "$work/argv" && grep -qx -- '--paginate' "$work/argv" && ok "live: rulesets read for the base branch" || bad "live: rulesets read for the base branch" "$(cat "$work/argv")"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=forbidden
verdict "live: rulesets forbidden: note and fallback" 0 ready false "rulesets of the base branch not readable" "$out" "$code"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=missing
verdict "live: rulesets not found: note and fallback" 0 ready false "rulesets of the base branch not readable" "$out" "$code"
[ "$(cat "$work/rulecalls")" = 1 ] && ok "live: a refused rules read is not retried" || bad "live: a refused rules read is not retried" "$(cat "$work/rulecalls") calls"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=down
verdict "live: rulesets unreadable (502): unknown" 3 unknown false "rulesets of the base branch unreadable" "$out" "$code"
[ "$(cat "$work/rulecalls")" = 3 ] && ok "live: the rules read is tried three times" || bad "live: the rules read is tried three times" "$(cat "$work/rulecalls") calls"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=ratelimit
verdict "live: a primary rate limit on the rules is unknown" 3 unknown false "rulesets of the base branch unreadable" "$out" "$code"
[ "$(cat "$work/rulecalls")" = 3 ] && ok "live: a rate-limited rules read is retried" || bad "live: a rate-limited rules read is retried" "$(cat "$work/rulecalls") calls"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=secondary
verdict "live: a secondary rate limit on the rules is unknown" 3 unknown false "secondary rate limit" "$out" "$code"
live pages LO_REQUIRED_CHECK=:required STUB_RULES=flaky
verdict "live: a 502 then the rules: read on the retry" 0 waiting false "required e2e missing" "$out" "$code"
live pages STUB_PAGES=rpages
verdict "live: older reviews are read backwards" 0 needs-answer false "review 1000000108 by acme-pm" "$out" "$code"
a2=$(gqargs 2)
has "$a2" 'rv=true' && has "$a2" 'rb=UjI' && has "$a2" 'files=false' && has "$a2" 'comments=false' && has "$a2" 'checks=false' \
  && ok "live: page 2 asks only for reviews, before the start cursor" || bad "live: page 2 asks only for reviews, before the start cursor" "$a2"
live pages STUB_PAGES=lpages
verdict "live: an older foreign edit past 100 is found" 0 needs-human true "log comment edited by mallory: delete this log comment" "$out" "$code"
grep -qx 'eb=RTE' "$work/argv" && grep -qx 'eb=RTD' "$work/argv" && grep -qx 'id=IC_1000000002' "$work/argv" \
  && ok "live: the edit history is read back two pages" || bad "live: the edit history is read back two pages" "$(grep -E '^(id|eb)=' "$work/argv")"
live pages STUB_PAGES=lpages STUB_EDITS=clean
verdict "live: older edits all by the loop: ready" 0 ready false "every gate passed" "$out" "$code"
live pages STUB_PAGES=lpages STUB_EDITS=ratelimited
verdict "live: a history page that fails is unknown" 3 unknown false "the edit history of the log is unreadable" "$out" "$code"
[ "$(cat "$work/edcalls")" = 3 ] && ok "live: a failed history page is tried three times" || bad "live: a failed history page is tried three times" "$(cat "$work/edcalls") calls"
live pages STUB_PAGES=lpages STUB_EDITS=errors
verdict "live: a history page with errors is unknown" 3 unknown false "the edit history of the log is unreadable" "$out" "$code"
live pages STUB_PAGES=lpages STUB_EDITS=long
verdict "live: a history over 30 pages is unknown" 3 unknown false "too long to read: over 30 pages" "$out" "$code"
[ "$(cat "$work/edcalls")" = 30 ] && ok "live: the history read stops at 30 pages" || bad "live: the history read stops at 30 pages" "$(cat "$work/edcalls") calls"
live pages STUB_PAGES=spages STUB_EDITS=long
verdict "live: a stranger's long header history: ready" 0 ready false "not the log" "$out" "$code"
[ "$(cat "$work/edcalls")" = 0 ] && ok "live: no history read for a stranger's comment" || bad "live: no history read for a stranger's comment" "$(cat "$work/edcalls") calls"
live pages PATH="$work/jqfail:$stub:$PATH"
verdict "live: a failed page merge is unknown" 3 unknown false "page merge failed" "$out" "$code"
live pages PATH="$work/jqwarn:$stub:$PATH"
verdict "live: a jq warning stays out of the verdict" 0 ready false "every gate passed" "$out" "$code"
live pages
grep -q 'rules/branches' "$work/argv" && bad "live: no rulesets read without :required" "$(cat "$work/argv")" || ok "live: no rulesets read without :required"

# A PR number with leading zeros asks GitHub for the number itself.
: > "$work/argv"; echo 0 > "$work/calls"; echo 0 > "$work/page"
out=$(run PATH="$stub:$PATH" STUB_DIR="$work" STUB_MODE=pages "$check" acme/web 0042 2>/dev/null); code=$?
verdict "live: PR 0042 is read as 42" 0 ready false "every gate passed" "$out" "$code"
has "$(gqargs 1)" 'num=42' && ok "live: num=42 is sent" || bad "live: num=42 is sent" "$(gqargs 1)"

live notfound
verdict "live: NOT_FOUND is unknown" 3 unknown false "NOT_FOUND" "$out" "$code"
[ "$(gq)" = 1 ] && ok "live: NOT_FOUND is not retried" || bad "live: NOT_FOUND is not retried" "$(gq) calls"

live down
verdict "live: GitHub down is unknown" 3 unknown false "error connecting" "$out" "$code"
[ "$(gq)" = 3 ] && ok "live: three attempts" || bad "live: three attempts" "$(gq) calls"

start=$(date +%s); live hang CLASSIFY_TIMEOUT=1
verdict "live: a hung gh is cut off" 3 unknown false "github unreadable" "$out" "$code"
[ $(( $(date +%s) - start )) -lt 15 ] && ok "live: three cut-off attempts take seconds" || bad "live: three cut-off attempts take seconds" "$(( $(date +%s) - start ))s"

# Old BusyBox: `timeout -t SECS CMD` only.
mkdir -p "$work/busybox"
printf '%s\n' '#!/bin/sh' '[ "$1" = -t ] || { echo "timeout: invalid option" >&2; exit 125; }' 'shift; s=$1; shift; exec perl -e '"'"'alarm shift; exec @ARGV or die'"'"' "$s" "$@"' > "$work/busybox/timeout"
chmod +x "$work/busybox/timeout"
start=$(date +%s); live hang CLASSIFY_TIMEOUT=1 PATH="$work/busybox:$stub:$PATH"
verdict "live: BusyBox timeout -t cuts a hung gh off" 3 unknown false "github unreadable" "$out" "$code"
[ $(( $(date +%s) - start )) -lt 15 ] && ok "live: BusyBox cut-offs take seconds" || bad "live: BusyBox cut-offs take seconds" "$(( $(date +%s) - start ))s"

live exit1
verdict "live: gh failing with a body is unknown" 3 unknown false "github unreadable" "$out" "$code"

live slow
verdict "live: a timeout on 100 comments reads 25 to a page" 0 ready false "every gate passed" "$out" "$code"
[ "$(grep -c '^cn=25$' "$work/argv")" = 2 ] && ok "live: both pages read 25 comments each" || bad "live: both pages read 25 comments each" "$(grep -c '^cn=' "$work/argv") cn args"

out=$(run CLASSIFY_FIXTURE="$fx/ready.json" "$check" acme/web 43 2>/dev/null); code=$?
verdict "a reply for another PR is unknown" 3 unknown false "not a whole reply for PR 43" "$out" "$code"
out=$(run CLASSIFY_FIXTURE="$fx/ready.json" CLASSIFY_TIMEOUT=soon "$check" acme/web 42 2>/dev/null); code=$?
verdict "CLASSIFY_TIMEOUT must be a number" 2 unknown false "CLASSIFY_TIMEOUT must be a whole number" "$out" "$code"

live pages LO_LOG_AUTHORS=
verdict "live: no login and no LO_LOG_AUTHORS is unknown" 3 unknown false "LO_LOG_AUTHORS unset" "$out" "$code"
[ "$(gq)" = 0 ] && ok "live: no GraphQL call without a login" || bad "live: no GraphQL call without a login" "$(gq) calls"

echo "work directory: $work"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
