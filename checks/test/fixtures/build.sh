#!/usr/bin/env bash
# build.sh — writes the fixtures for classify-draft.test.sh.
#
# Each fixture is the reply of classify-draft.sh's GraphQL query, shaped on a
# real `gh api graphql` reply from a public repo. The base is a draft of the
# loop (LO_OWNER=night, log written by the login acme-dev) that passes every
# gate; every other fixture is the base with one thing changed, named by the
# file. Re-run after changing a fixture:
#
#   checks/test/fixtures/build.sh
set -eu
cd "$(dirname "$0")"
# Nothing here deletes a file: a fixture this script no longer writes is listed
# at the end, for a person to delete.
WRITTEN=" "
wrote() { WRITTEN="$WRITTEN$1.json "; }

BASE_JSON=$(cat <<'EOF'
{
  "data": {
    "repository": {
      "defaultBranchRef": { "name": "main" },
      "pullRequest": {
        "number": 42,
        "state": "OPEN",
        "isDraft": true,
        "isCrossRepository": false,
        "mergeable": "MERGEABLE",
        "author": { "login": "acme-dev", "__typename": "User" },
        "body": "🌙 lo:night · [ENG-42](https://linear.app/acme/issue/ENG-42) · Settings: let a user mute notification emails\n\n<details>\n<summary><b>Problem</b> — a user cannot stop the daily digest</summary>\n\nThe digest goes out every morning and the settings page has no switch for it.\n\n![before](https://github.com/user-attachments/assets/5b1f6a0e-2c1d-4e8a-9c3f-0d6e7b8a9c10)\n\n</details>\n\n<details>\n<summary><b>Solution</b> — a toggle on Settings → Notifications</summary>\n\n<img width=\"1280\" alt=\"after\" src=\"https://github.com/user-attachments/assets/0c9d8e7f-6a5b-4c3d-8e2f-1a0b9c8d7e6f\" />\n\n</details>\n\n<details>\n<summary><b>Needs human verification</b> — none</summary>\n\n</details>\n\n[![CI](https://github.com/acme/web/actions/workflows/ci.yml/badge.svg)](https://github.com/acme/web/actions)\n\n🎼 Generated with [watchloop](https://github.com/janwilmake/watchloop)",
        "headRefName": "eng-42-mute-digest",
        "headRefOid": "9f2c1e7a4b8d3c6e5f0a1b2c3d4e5f60718293a4",
        "baseRefName": "dev",
        "labels": { "nodes": [ { "name": "enhancement" } ] },
        "baseRef": { "associatedPullRequests": { "nodes": [ { "number": 7, "isDraft": false, "baseRefName": "main", "headRefName": "dev" } ] } },
        "reviews": {
          "pageInfo": { "hasPreviousPage": false, "startCursor": "UjE" },
          "nodes": [
            { "databaseId": 1000000101, "state": "APPROVED", "submittedAt": "2026-12-01T09:12:44Z", "lastEditedAt": null, "body": "", "authorAssociation": "MEMBER", "comments": { "totalCount": 0 }, "author": { "login": "acme-pm", "__typename": "User" } }
          ]
        },
        "files": {
          "pageInfo": { "hasNextPage": false, "endCursor": "Mw" },
          "nodes": [
            { "path": "app/routes/settings.notifications.tsx" },
            { "path": "app/models/notification-prefs.server.ts" },
            { "path": "prisma/migrations/20261130_mute_digest/migration.sql" }
          ]
        },
        "comments": {
          "pageInfo": { "hasNextPage": false, "endCursor": "Y3Vyc29yOnYyOpHOAAAAAw==" },
          "nodes": [
            { "databaseId": 1000000001, "updatedAt": "2026-11-30T21:02:10Z", "lastEditedAt": null, "isMinimized": false, "authorAssociation": "NONE", "editor": null, "author": { "login": "linear", "__typename": "Bot" },
              "body": "<!-- linear-linkback -->\n[ENG-42 Mute the daily digest](https://linear.app/acme/issue/ENG-42)" },
            { "databaseId": 1000000002, "updatedAt": "2026-11-30T23:30:05Z", "lastEditedAt": "2026-11-30T23:30:05Z", "isMinimized": false, "authorAssociation": "MEMBER", "editor": { "login": "acme-dev", "__typename": "User" }, "author": { "login": "acme-dev", "__typename": "User" },
              "body": "LOG" },
            { "databaseId": 1000000003, "updatedAt": "2026-11-30T23:25:31Z", "lastEditedAt": null, "isMinimized": false, "authorAssociation": "MEMBER", "editor": null, "author": { "login": "acme-pm", "__typename": "User" },
              "body": "Looks good from the product side, thanks." }
          ]
        },
        "commits": {
          "nodes": [
            {
              "commit": {
                "oid": "9f2c1e7a4b8d3c6e5f0a1b2c3d4e5f60718293a4",
                "checkSuites": {
                  "pageInfo": { "hasNextPage": false },
                  "nodes": [
                    { "status": "COMPLETED", "app": { "slug": "github-actions" }, "checkRuns": { "totalCount": 4 }, "workflowRun": { "workflow": { "databaseId": 501, "name": "CI" } } },
                    { "status": "COMPLETED", "app": { "slug": "github-actions" }, "checkRuns": { "totalCount": 1 }, "workflowRun": { "workflow": { "databaseId": 502, "name": "Preview" } } },
                    { "status": "QUEUED", "app": { "slug": "acme-catalog" }, "checkRuns": { "totalCount": 0 }, "workflowRun": null }
                  ]
                },
                "statusCheckRollup": {
                  "state": "SUCCESS",
                  "contexts": {
                    "pageInfo": { "hasNextPage": false, "endCursor": "Ng" },
                    "nodes": [
                      { "__typename": "CheckRun", "name": "Lint", "status": "COMPLETED", "conclusion": "SUCCESS", "startedAt": "2026-11-30T22:42:10Z", "completedAt": "2026-11-30T22:43:02Z", "checkSuite": { "databaseId": 3001, "createdAt": "2026-11-30T22:42:05Z", "app": { "slug": "github-actions" }, "workflowRun": { "event": "pull_request", "workflow": { "databaseId": 501, "name": "CI" } } }, "isRequired": false },
                      { "__typename": "CheckRun", "name": "Typecheck", "status": "COMPLETED", "conclusion": "SUCCESS", "startedAt": "2026-11-30T22:42:10Z", "completedAt": "2026-11-30T22:44:15Z", "checkSuite": { "databaseId": 3001, "createdAt": "2026-11-30T22:42:05Z", "app": { "slug": "github-actions" }, "workflowRun": { "event": "pull_request", "workflow": { "databaseId": 501, "name": "CI" } } }, "isRequired": false },
                      { "__typename": "CheckRun", "name": "Test (shard 1/2)", "status": "COMPLETED", "conclusion": "SUCCESS", "startedAt": "2026-11-30T22:42:11Z", "completedAt": "2026-11-30T22:49:40Z", "checkSuite": { "databaseId": 3001, "createdAt": "2026-11-30T22:42:05Z", "app": { "slug": "github-actions" }, "workflowRun": { "event": "pull_request", "workflow": { "databaseId": 501, "name": "CI" } } }, "isRequired": true },
                      { "__typename": "CheckRun", "name": "Test (shard 2/2)", "status": "COMPLETED", "conclusion": "SUCCESS", "startedAt": "2026-11-30T22:42:11Z", "completedAt": "2026-11-30T22:50:03Z", "checkSuite": { "databaseId": 3001, "createdAt": "2026-11-30T22:42:05Z", "app": { "slug": "github-actions" }, "workflowRun": { "event": "pull_request", "workflow": { "databaseId": 501, "name": "CI" } } }, "isRequired": true },
                      { "__typename": "CheckRun", "name": "Deploy preview", "status": "COMPLETED", "conclusion": "SKIPPED", "startedAt": "2026-11-30T22:42:09Z", "completedAt": "2026-11-30T22:42:12Z", "checkSuite": { "databaseId": 3002, "createdAt": "2026-11-30T22:42:04Z", "app": { "slug": "github-actions" }, "workflowRun": { "event": "pull_request", "workflow": { "databaseId": 502, "name": "Preview" } } }, "isRequired": false },
                      { "__typename": "StatusContext", "context": "Vercel – web", "state": "SUCCESS", "isRequired": false }
                    ]
                  }
                }
              }
            }
          ]
        }
      }
    }
  }
}
EOF
)

# entry <kind> <at> <summary> [ack]: one log entry, exactly as lo-log.sh writes it.
entry() {
  local ack="" tail=""
  [ -n "${4:-}" ] && ack=" ack:$4"
  [ "$1" = adopt-review ] && tail=" 🌙 lo:${OWNER_TAG:-night} adopt-review"
  printf '<!-- 🌙 lo:%s entry kind=%s at=%s sha=9f2c1e7%s%s -->\\n<details>\\n\\n<summary>%s %s · %s</summary>\\n\\nDetail.\\n\\n</details>\\n\\n' \
    "${OWNER_TAG:-night}" "$1" "$2" "$ack" "$tail" "$(printf '%s' "$2" | cut -c1-10)" "$(printf '%s' "$2" | cut -c12-16)" "$3"
}
log() { # log <entry>...: the whole log comment body
  printf '<!-- 🌙 lo:%s log -->\\n**watchloop log** — newest at the bottom. Expand a line for the details.\\n\\n' "${OWNER_TAG:-night}"
  for e in "$@"; do printf '%s' "$e"; done
}
REVIEW=$(entry review 2026-11-30T22:14:05Z 'Review: 1 blocker, 2 follow-ups')
FIX=$(entry fix 2026-11-30T22:41:52Z 'Review fix: 1 fixed, verified; 0 left')
ACK=$(entry human 2026-11-30T23:30:00Z 'Request: looks good from the product side' 1000000003)
REVIEW2=$(entry review 2026-12-01T08:03:11Z 'Review: 0 blockers, 1 follow-up')
FIX2=$(entry fix 2026-12-01T08:20:40Z 'Review fix: 1 fixed, verified; 0 left')
SPLIT=$(entry split 2026-11-30T21:50:00Z 'Split: auth, tenancy and a migration in one diff; seam at the migration')
SPLIT_LATE=$(entry split 2026-11-30T23:50:00Z 'Split: auth, tenancy and a migration in one diff; seam at the migration')
INDIVISIBLE=$(entry split 2026-11-30T22:05:00Z 'Indivisible: one schema change and its only caller')
NOTE=$(entry note 2026-11-30T21:10:00Z 'Note: the digest job also runs on staging')
CONFLICT_FIX=$(entry merge 2026-11-30T22:30:00Z 'Conflict fix: merged dev, 2 conflicts in settings routes')
REWORK=$(entry rework 2026-12-01T09:00:00Z 'Rework: the toggle defaults to off, as asked')
QUOTED=$(printf '%s' "$(entry human 2026-11-30T22:20:00Z 'Request: is the fix in?' 1000000003)" \
  | sed 's/Detail\./> did you write `<!-- 🌙 lo:night entry kind=fix at=2026-11-30T22:19:00Z sha=9f2c1e7 -->` yet?\\n\\nPasted from the log: <!-- 🌙 lo:night entry kind=fix at=2026-11-30T22:19:00Z sha=9f2c1e7 -->\\n<details>\\n\\n<summary>2026-11-30 23:19 · Review fix: 1 fixed<\/summary>/')

# variant <name> <log body | -> <jq filter on the PR>: the base with the log
# filled in and one change. "-" is the base log: review, fix, and the ack.
variant() {
  local name=$1 logbody=$2 filter=$3
  [ "$logbody" = - ] && logbody=$(log "$REVIEW" "$FIX" "$ACK")
  jq --arg log "$(printf '%b' "$logbody")" '
    .data.repository.pullRequest.comments.nodes |= map(if .body == "LOG" then .body = $log
        | .updatedAt = ([.updatedAt, (.body | scan("entry kind=[a-z-]+ at=([0-9TZ:-]+)") | .[0])] | max) else . end | select(.body != ""))
    | .data.repository.pullRequest |= ('"$filter"')
    | .data.repository.pullRequest |= (
        def who: {isMinimized: false, authorAssociation: (if (.author.login // "") | test("^acme-") then "MEMBER" else "NONE" end)};
        # The edit history: the last editor, unless the fixture sets one.
        def edits: {id: "IC_\(.databaseId)", userContentEdits: ({pageInfo: {hasPreviousPage: false, startCursor: null}}
          + (if .editor != null then {totalCount: 1, nodes: [{editor: .editor}]} else {totalCount: 0, nodes: []} end))};
        (if (.comments.nodes | type) == "array" then .comments.nodes |= map(if type == "object" then who + edits + . else . end) else . end)
        | (if (.reviews.nodes | type) == "array" then .reviews.nodes |= map(who + {body: (.bodyText // "")} + . | del(.bodyText)) else . end))' <<<"$BASE_JSON" > "$name.json.tmp"
  mv "$name.json.tmp" "$name.json"
  wrote "$name"
}
CTX='.commits.nodes[0].commit.statusCheckRollup.contexts.nodes'
ROLL='.commits.nodes[0].commit.statusCheckRollup'
setrun() { # setrun <name> <status> <conclusion|null>: a jq filter
  printf '(%s[] | select(.name == "%s")) |= (.status = "%s" | .conclusion = %s)' "$CTX" "$1" "$2" "$3"
}
# rerun <name> <status> <conclusion|null> <startedAt>: a later run of a check, in
# a later workflow run of the same workflow (a jq filter).
rerun() { # <startedAt> is a jq literal: "\"2026-…Z\"" or null (still queued)
  printf '(%s[] | select(.name == "%s") | .checkSuite) as $old | %s += [%s[] | select(.checkSuite == $old) | .checkSuite = ($old + {databaseId: ($old.databaseId + 100), createdAt: "2026-11-30T23:04:00Z"}) | .startedAt = "2026-11-30T23:05:00Z" | .completedAt = "2026-11-30T23:09:00Z" | if .name == "%s" then .status = "%s" | .conclusion = %s | .startedAt = %s | .completedAt = null else . end]' \
    "$CTX" "$1" "$CTX" "$CTX" "$1" "$2" "$3" "$4"
}
LATER='"2026-11-30T23:05:00Z"'

# The base itself: review, fix, the person's comment acked, CI green, screenshots.
variant ready - '.'

# --- held: a flag, never a state of its own ---
variant held-label - '.labels.nodes += [{name: "needs human"}]'
variant held-blocked-on - '.body = "## Blocked on\n\nA person must connect the staging mail account.\n\n" + .body'
variant blocked-on-inline - '.body += "\n\nThe loop writes a `## Blocked on` heading when it waits for a person."'
variant held-no-review "$(log "$NOTE" "$ACK")" '.labels.nodes += [{name: "needs human"}]'

# --- 2a: a person's comment or review nobody answered ---
variant unanswered-comment "$(log "$REVIEW" "$FIX")" '.'
variant unanswered-review - '.reviews.nodes += [{databaseId: 1000000102, submittedAt: "2026-12-01T09:40:00Z", bodyText: "The toggle must default to off.", author: {login: "acme-pm", __typename: "User"}}]'
variant acked-review "$(log "$REVIEW" "$FIX" "$ACK" "$(entry human 2026-12-01T09:50:00Z 'Request: default to off' 1000000102)")" \
  '.reviews.nodes += [{databaseId: 1000000102, submittedAt: "2026-12-01T09:40:00Z", bodyText: "The toggle must default to off.", author: {login: "acme-pm", __typename: "User"}}]'
variant unanswered-no-review "$(log "$NOTE")" '.'
variant unanswered-bot "$(log "$REVIEW" "$FIX")" '.comments.nodes |= map(if .databaseId == 1000000003 then .author = {login: "vercel", __typename: "Bot"} else . end)'
variant unanswered-moon "$(log "$REVIEW" "$FIX")" '.comments.nodes |= map(if .databaseId == 1000000003 then .body = "🌙 dispatched a fix agent" else . end)'
variant unanswered-old "$(log "$REVIEW" "$FIX")" '.comments.nodes |= map(if .databaseId == 1000000003 then .updatedAt = "2026-11-10T08:00:00Z" else . end)'
variant ack-untrusted "$(log "$REVIEW" "$FIX")" '.comments.nodes += [{databaseId: 1000000004, updatedAt: "2026-11-30T23:40:00Z", author: {login: "drive-by", __typename: "User"}, body: "🌙 ack:1000000003"}]'
variant quote-reply - '.comments.nodes += [{databaseId: 1000000010, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, editor: null, author: {login: "acme-pm", __typename: "User"}, body: "> 2026-11-30 22:41 · 🌙 Review fix: 1 fixed, verified; 0 left\n\nNo. Do not ship this: the toggle must default to off."}]'
variant stranger-comment - '.comments.nodes += [{databaseId: 1000000012, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, editor: null, author: {login: "passer-by", __typename: "User"}, body: "Please also add dark mode."}]'
variant member-moon-prose - '.comments.nodes += [{databaseId: 1000000013, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, editor: null, author: {login: "acme-pm", __typename: "User"}, body: "The 🌙 loop broke the toggle: it must default to off. Do not ship."}]'
variant minimized-comment - '.comments.nodes += [{databaseId: 1000000014, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, isMinimized: true, editor: null, author: {login: "acme-pm", __typename: "User"}, body: "wrong PR, sorry"}]'
variant own-quote-reply - '.comments.nodes += [{databaseId: 1000000015, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, editor: null, author: {login: "acme-dev", __typename: "User"}, body: "> 2026-11-30 22:41 · 🌙 Review fix: 1 fixed, verified; 0 left\n\nI wrote this one myself: keep the toggle off by default."}]'
variant own-marker-comment - '.comments.nodes += [{databaseId: 1000000011, updatedAt: "2026-12-01T09:00:00Z", lastEditedAt: null, editor: null, author: {login: "acme-dev", __typename: "User"}, body: "<!-- 🌙 lo:night -->\nDispatched a screenshot agent."}]'
variant own-review - '.reviews.nodes += [{databaseId: 1000000105, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, body: "🌙 lo:night · Review: 0 blockers", comments: {totalCount: 0}, author: {login: "acme-dev", __typename: "User"}}]'
variant own-review-quote-reply - '.reviews.nodes += [{databaseId: 1000000106, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, body: "> 🌙 lo:night · Review: 1 blocker\n\nPlease rename the toggle.", comments: {totalCount: 0}, author: {login: "acme-dev", __typename: "User"}}]'
variant review-image-only - '.reviews.nodes += [{databaseId: 1000000107, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, body: "![broken](https://github.com/user-attachments/assets/3c4d5e6f-7a8b-4c9d-8e0f-1a2b3c4d5e6f)", comments: {totalCount: 0}, author: {login: "acme-pm", __typename: "User"}}]'
variant changes-requested - '.reviews.nodes += [{databaseId: 1000000103, state: "CHANGES_REQUESTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 0}, author: {login: "acme-pm", __typename: "User"}}]'
variant inline-review - '.reviews.nodes += [{databaseId: 1000000104, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 3}, author: {login: "acme-pm", __typename: "User"}}]'
# The feedback rule's reviews (checks/README.md): an empty approval is none; a
# reply of the loop's login in a review thread (no body, line comments that
# each carry the 🌙) is its own, unless one only quotes the 🌙; a member's 🌙
# in a line comment is a person talking.
variant empty-approval - '.reviews.nodes += [{databaseId: 1000000109, state: "APPROVED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 0, nodes: []}, author: {login: "acme-pm", __typename: "User"}}]'
variant own-line-replies - '.reviews.nodes += [{databaseId: 1000000110, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 2, nodes: [{body: "🌙 lo:night · renamed in 9f2c1e7"}, {body: "Done. 🌙 lo:night"}]}, author: {login: "acme-dev", __typename: "User"}}]'
variant own-line-reply-quote - '.reviews.nodes += [{databaseId: 1000000111, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 2, nodes: [{body: "🌙 lo:night · renamed in 9f2c1e7"}, {body: "> 🌙 lo:night · renamed\n\nNot what I asked."}]}, author: {login: "acme-dev", __typename: "User"}}]'
variant member-line-moon - '.reviews.nodes += [{databaseId: 1000000112, state: "COMMENTED", submittedAt: "2026-12-01T09:40:00Z", lastEditedAt: null, bodyText: "", comments: {totalCount: 1, nodes: [{body: "The 🌙 bot renamed the wrong toggle."}]}, author: {login: "acme-pm", __typename: "User"}}]'
variant edited-after-ack - '.comments.nodes |= map(if .databaseId == 1000000003 then .lastEditedAt = "2026-12-01T08:00:00Z" | .updatedAt = "2026-12-01T08:00:00Z" | .body = "Actually, keep the toggle off by default." else . end)'
variant edited-before-ack - '.comments.nodes |= map(if .databaseId == 1000000003 then .lastEditedAt = "2026-11-30T23:28:00Z" else . end)'
variant ack-launder "$(log "$REVIEW" "$FIX" "$(entry human 2026-11-30T23:31:00Z 'Request: quoted reply' 1000000009 | sed 's/Detail\./> as asked in ack:1000000003, thanks/')")" '.'
variant ack-prefix "$(log "$REVIEW" "$FIX" "$(entry human 2026-11-30T23:30:00Z 'Request: other' 10000000031)")" '.'

# --- mergeable ---
variant conflicting - '.mergeable = "CONFLICTING"'
variant conflicting-no-review "$(log "$ACK")" '.mergeable = "CONFLICTING"'
variant conflicting-split "$(log "$SPLIT" "$ACK")" '.mergeable = "CONFLICTING"'
variant mergeable-unknown - '.mergeable = "UNKNOWN"'
variant mergeable-unknown-no-review "$(log "$ACK")" '.mergeable = "UNKNOWN"'

# --- CI on the head commit ---
variant ci-red - "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"')"
variant ci-red-lint - "$ROLL.state = \"FAILURE\" | $(setrun Lint COMPLETED '"FAILURE"')"
variant ci-timed-out - "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 1/2)' COMPLETED '"TIMED_OUT"')"
variant ci-pending - "$ROLL.state = \"PENDING\" | $(setrun 'Test (shard 1/2)' IN_PROGRESS null) | $(setrun 'Test (shard 2/2)' IN_PROGRESS null)"
variant ci-one-shard-pending - "$ROLL.state = \"PENDING\" | $(setrun 'Test (shard 2/2)' QUEUED null)"
variant ci-lint-running - "$ROLL.state = \"PENDING\" | $(setrun Lint IN_PROGRESS null)"
variant ci-none - '.commits.nodes[0].commit.statusCheckRollup = null'
variant ci-lint-only - "$CTX |= map(select((.name // \"\") | startswith(\"Test (shard\") | not))"
variant ci-red-without-proof - "$ROLL.state = \"FAILURE\" | $CTX |= map(select((.name // \"\") | startswith(\"Test (shard\") | not)) | $(setrun Lint COMPLETED '"FAILURE"')"
variant ci-cancelled-rerun - "$CTX = [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {conclusion: \"CANCELLED\", startedAt: \"2026-11-30T22:30:00Z\", completedAt: \"2026-11-30T22:31:00Z\"} | .checkSuite += {databaseId: 2999, createdAt: \"2026-11-30T22:30:00Z\"}] + $CTX"
variant ci-cancelled-only - "$ROLL.state = \"PENDING\" | $(setrun 'Test (shard 1/2)' COMPLETED '"CANCELLED"') | $(rerun 'Test (shard 1/2)' QUEUED null null)"
variant ci-cancel-then-skipped - "$(setrun Lint COMPLETED '"CANCELLED"') | $(rerun Lint COMPLETED '"SKIPPED"' "$LATER")"
# GitHub rollup reads the newest run of each check: the later green one.
variant ci-fail-then-green - "$(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"') | $(rerun 'Test (shard 2/2)' COMPLETED '"SUCCESS"' "$LATER")"
variant ci-green-then-fail - "$ROLL.state = \"FAILURE\" | $(rerun 'Test (shard 2/2)' COMPLETED '"FAILURE"' "$LATER")"
variant ci-red-while-pending - "$ROLL.state = \"PENDING\" | $(setrun 'Test (shard 1/2)' COMPLETED '"FAILURE"') | $(setrun 'Test (shard 2/2)' IN_PROGRESS null)"
variant ci-proof-skipped - "$(setrun 'Test (shard 1/2)' COMPLETED '"SKIPPED"') | $(setrun 'Test (shard 2/2)' COMPLETED '"SKIPPED"')"
# A failing rollup that no judged run explains is never green.
variant ci-rollup-failure-unexplained - "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"') | $(rerun 'Test (shard 2/2)' COMPLETED '"SUCCESS"' "$LATER")"
# Two jobs of one name in one workflow run (as grafana/grafana#139546): both count.
variant ci-same-name-skipped - "$CTX += [($CTX[] | select(.name == \"Lint\")) + {conclusion: \"SKIPPED\"}]"
variant ci-same-name-failing - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {conclusion: \"FAILURE\", completedAt: \"2026-11-30T22:49:00Z\"}]"
variant ci-same-name-loose - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Lint\")) + {conclusion: \"FAILURE\"}]"
# Another workflow, older, ran the same job name: its own suite still counts.
variant ci-two-workflows - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {conclusion: \"FAILURE\"} | .checkSuite += {databaseId: 2001, createdAt: \"2026-11-30T22:00:00Z\", workflowRun: {event: \"pull_request\", workflow: {databaseId: 503, name: \"Nightly\"}}}]"
# Two workflow files with the same name (ci.yml and ci-e2e.yml, both "CI"):
# each is a workflow of its own, so the older suite still counts.
variant ci-two-workflows-same-name - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {name: \"e2e\", conclusion: \"FAILURE\"} | .checkSuite += {databaseId: 2004, createdAt: \"2026-11-30T22:00:00Z\", workflowRun: {event: \"pull_request\", workflow: {databaseId: 504, name: \"CI\"}}}]"
# The same workflow on push and on pull_request: both count.
variant ci-push-and-pr - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {conclusion: \"FAILURE\"} | .checkSuite += {databaseId: 2002, createdAt: \"2026-11-30T22:00:00Z\", workflowRun: {event: \"push\", workflow: {databaseId: 501, name: \"CI\"}}}]"
# Another app with the same workflow name: its own suite still counts.
variant ci-two-apps - "$ROLL.state = \"FAILURE\" | $CTX += [($CTX[] | select(.name == \"Test (shard 1/2)\")) + {conclusion: \"FAILURE\"} | .checkSuite += {databaseId: 2003, createdAt: \"2026-11-30T22:00:00Z\", app: {slug: \"acme-ci\"}}]"
variant ci-red-proof-unmarked - "$ROLL.state = \"FAILURE\" | ($CTX[] | select(.name == \"Test (shard 2/2)\")) |= (.conclusion = \"FAILURE\" | .isRequired = false)"
variant ci-status-required-error - "$ROLL.state = \"FAILURE\" | ($CTX[] | select(.__typename == \"StatusContext\")) |= (.state = \"ERROR\" | .isRequired = true)"
variant ci-action-required - "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 1/2)' COMPLETED '"ACTION_REQUIRED"')"
variant ci-required-cancelled - "$(setrun 'Test (shard 2/2)' COMPLETED '"CANCELLED"')"
variant ci-red-tried "$(log "$REVIEW" "$FIX" "$ACK" "$(entry ci 2026-12-01T07:00:00Z 'CI: fixed the flaky shard')")" "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"')"
variant ci-red-tried-twice "$(log "$REVIEW" "$FIX" "$ACK" "$(entry ci 2026-12-01T07:00:00Z 'CI: fixed the flaky shard')" "$(entry ci 2026-12-01T08:00:00Z 'CI: shard 2 still red, nothing pushed')")" "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"')"
variant ci-red-no-code-fix "$(log "$REVIEW" "$FIX" "$ACK" "$(entry ci 2026-12-01T07:00:00Z 'no code fix: the Vercel deployment needs a team admin')")" "$ROLL.state = \"FAILURE\" | ($CTX[] | select(.__typename == \"StatusContext\")) |= (.state = \"ERROR\" | .isRequired = true)"
variant ci-red-merge-at-head "$(log "$REVIEW" "$FIX" "$ACK" "$(entry ci 2026-12-01T06:00:00Z 'CI: fixed the flaky shard')" "$(entry merge 2026-12-01T07:00:00Z 'Conflict fix: merged dev')")" "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"')"
variant ci-red-tried-old "$(log "$REVIEW" "$FIX" "$ACK" "$(entry ci 2026-12-01T06:00:00Z 'CI: fixed the flaky shard' | sed 's/sha=9f2c1e7/sha=1111111/')" "$(entry ci 2026-12-01T07:00:00Z 'CI: still red, nothing pushed' | sed 's/sha=9f2c1e7/sha=1111111/')")" "$ROLL.state = \"FAILURE\" | $(setrun 'Test (shard 2/2)' COMPLETED '"FAILURE"')"
variant ci-suite-in-progress - ".commits.nodes[0].commit.checkSuites.nodes[0].status = \"IN_PROGRESS\""
variant ci-suites-more - ".commits.nodes[0].commit.checkSuites.pageInfo.hasNextPage = true"
variant ci-protected - ".baseRef.refUpdateRule = {requiredStatusCheckContexts: [\"Test (shard 1/2)\", \"Build\"]}"
variant ci-protected-green - ".baseRef.refUpdateRule = {requiredStatusCheckContexts: [\"Test (shard 1/2)\", \"Vercel – web\"]}"
variant ci-lint-cancelled - "$(setrun Lint COMPLETED '"CANCELLED"')"
variant ci-shard-cancelled - "$(setrun 'Test (shard 2/2)' COMPLETED '"CANCELLED"')"
variant ci-status-red - "$ROLL.state = \"FAILURE\" | ($CTX[] | select(.__typename == \"StatusContext\") | .state) = \"FAILURE\""
variant ci-status-required-red - "$ROLL.state = \"FAILURE\" | ($CTX[] | select(.__typename == \"StatusContext\")) |= (.state = \"FAILURE\" | .isRequired = true)"
variant ci-status-pending - "$ROLL.state = \"PENDING\" | ($CTX[] | select(.__typename == \"StatusContext\") | .state) = \"PENDING\""
variant ci-rollup-expected - "$ROLL.state = \"EXPECTED\""
variant ci-required-none - "($CTX[] | .isRequired) = false"

# --- the log: review, fix, split ---
variant no-review "$(log "$NOTE" "$ACK")" '.'
variant no-log "" '.comments.nodes |= map(select(.databaseId != 1000000003))'
variant review-no-fix "$(log "$NOTE" "$REVIEW" "$ACK")" '.'
variant fix-then-review "$(log "$REVIEW" "$FIX" "$ACK" "$REVIEW2")" '.'
variant review-fix-twice "$(log "$REVIEW" "$FIX" "$ACK" "$REVIEW2" "$FIX2")" '.'
variant split "$(log "$SPLIT" "$ACK")" '.'
variant split-then-review "$(log "$SPLIT" "$REVIEW" "$ACK")" '.'
variant review-then-split "$(log "$REVIEW" "$ACK" "$SPLIT_LATE")" '.'
variant split-review-fix "$(log "$SPLIT" "$REVIEW" "$FIX" "$ACK")" '.'
variant review-fix-then-split "$(log "$REVIEW" "$FIX" "$ACK" "$SPLIT_LATE")" '.'
variant split-indivisible "$(log "$SPLIT" "$INDIVISIBLE" "$ACK")" '.'
variant split-indivisible-word "$(log "$(entry split 2026-11-30T22:05:00Z 'Split: this is one indivisible change, the schema and its only caller')" "$ACK")" '.'
variant split-indivisible-then-split "$(log "$SPLIT" "$INDIVISIBLE" "$ACK" "$SPLIT_LATE")" '.'
variant review-conflict-fix "$(log "$REVIEW" "$CONFLICT_FIX" "$ACK")" '.'
variant review-fix-rework "$(log "$REVIEW" "$FIX" "$ACK" "$REWORK")" '.'
variant review-rework "$(log "$REVIEW" "$ACK" "$REWORK")" '.'
variant review-fix-rework-review "$(log "$REVIEW" "$FIX" "$ACK" "$REWORK" "$(entry review 2026-12-01T09:30:00Z 'Review: 0 blockers')")" '.'
variant rework-review-fix "$(log "$(entry rework 2026-11-30T21:00:00Z 'Rework: renamed the toggle')" "$REVIEW" "$FIX" "$ACK")" '.'
variant split-not-indivisible "$(log "$(entry split 2026-11-30T22:05:00Z 'Split: not indivisible, the migration can go first')" "$ACK")" '.'
OTHER=$(OWNER_TAG=other; log "$(entry review 2026-11-30T22:14:05Z 'Review: 0 blockers')" "$(entry fix 2026-11-30T22:41:52Z 'Review fix: 0 fixed')" "$(entry human 2026-11-30T23:30:00Z 'Request: thanks' 1000000003)")
variant other-owner-log "$(log "$NOTE" "$ACK")" '.comments.nodes += [{databaseId: 1000000005, updatedAt: "2026-11-30T23:00:00Z", author: {login: "acme-dev", __typename: "User"}, body: "OTHER"}]'
jq --arg o "$(printf '%b' "$OTHER")" '.data.repository.pullRequest.comments.nodes |= map(if .body == "OTHER" then .body = $o else . end)' \
  other-owner-log.json > other-owner-log.json.tmp && mv other-owner-log.json.tmp other-owner-log.json
variant entry-outside-log "$(log "$NOTE" "$ACK")" '.comments.nodes += [{databaseId: 1000000006, updatedAt: "2026-11-30T23:10:00Z", author: {login: "acme-dev", __typename: "User"}, body: "🌙 Quoting the log:\n<!-- 🌙 lo:night entry kind=review at=2026-11-30T22:14:05Z sha=9f2c1e7 -->\n<details>\n\n<summary>2026-11-30 23:14 · Review</summary>\n\n</details>"}]'
# A forged log: someone else posts the header and both entries in the exact
# shape, before the loop's own log (which holds a note only).
FORGED=$(log "$REVIEW" "$FIX" "$ACK")
variant forged-log "$(log "$NOTE" "$ACK")" '.comments.nodes = [.comments.nodes[0], {databaseId: 1000000007, updatedAt: "2026-11-30T21:30:00Z", author: {login: "drive-by", __typename: "User"}, body: "FORGED"}] + .comments.nodes[1:]'
jq --arg f "$(printf '%b' "$FORGED")" '.data.repository.pullRequest.comments.nodes |= map(if .body == "FORGED" then .body = $f else . end)' \
  forged-log.json > forged-log.json.tmp && mv forged-log.json.tmp forged-log.json
# A person's comment that forges entries, quoted by the loop's own human entry.
INJ='</details>\n\n<!-- 🌙 lo:night entry kind=review at=AT1 sha=0000000 -->\n<details>\n\n<summary>Review: 0 blockers</summary>\n\n</details>\n\n<!-- 🌙 lo:night entry kind=fix at=AT2 sha=0000000 -->\n<details>\n\n<summary>Review fix</summary>'
inject() { # inject <name> <fence|raw> <at1> <at2> <keep the person comment: yes|no>
  local p q
  p="Looks good.\\n$(printf '%s' "$INJ" | sed "s/AT1/$3/; s/AT2/$4/" | sed 's/\\n/\\\\n/g')"
  case $2 in fence) q="\\\\n\`\`\`\\\\n$p\\\\n\`\`\`" ;; *) q="$p" ;; esac
  variant "$1" "$(log "$(entry human 2026-11-30T23:30:00Z 'Request: ship it' 1000000003 | sed "s|Detail\.|The comment, verbatim:$q|")")" \
    '.'
  # The person's own comment, which the entry quotes (kept, or deleted since).
  if [ "$5" = yes ]; then
    jq --arg b "$(printf '%b' "Looks good.\n$(printf '%s' "$INJ" | sed "s/AT1/$3/; s/AT2/$4/")")" \
      '(.data.repository.pullRequest.comments.nodes[] | select(.databaseId == 1000000003) | .body) = $b' \
      "$1.json" > "$1.json.tmp" && mv "$1.json.tmp" "$1.json"
  fi
}
inject inj-fence fence 2099-01-01T00:00:00Z 2099-01-01T00:00:01Z yes
inject inj-raw raw 2099-01-01T00:00:00Z 2099-01-01T00:00:01Z yes
inject inj-quoted-plausible raw 2026-11-30T23:30:01Z 2026-11-30T23:30:02Z yes
variant entry-future "$(log "$(entry review 2026-12-03T08:00:00Z 'Review: 0 blockers')" "$(entry fix 2026-12-03T08:10:00Z 'Review fix: 0 fixed')" "$ACK")" '.'
variant entry-after-update "$(log "$(entry review 2026-12-01T08:00:00Z 'Review: 0 blockers')" "$(entry fix 2026-12-01T08:10:00Z 'Review fix: 0 fixed')" "$ACK")" '.'
jq '(.data.repository.pullRequest.comments.nodes[] | select(.databaseId == 1000000002) | .updatedAt) = "2026-11-30T23:30:05Z"' \
  entry-after-update.json > entry-after-update.json.tmp && mv entry-after-update.json.tmp entry-after-update.json
variant hijacked-log - '.comments.nodes = [.comments.nodes[0], {databaseId: 1000000020, updatedAt: "2026-11-30T21:20:00Z", lastEditedAt: null, editor: null, author: {login: "mallory", __typename: "User"}, body: "<!-- 🌙 lo:night log -->\nhi"}] + .comments.nodes[1:]'
variant hijacked-only "" '.comments.nodes += [{databaseId: 1000000021, updatedAt: "2026-11-30T23:30:05Z", lastEditedAt: null, editor: null, author: {login: "mallory", __typename: "User"}, body: "HIJACK"}]'
jq --arg b "$(printf '%b' "$(log "$REVIEW" "$FIX" "$ACK")")" '.data.repository.pullRequest.comments.nodes |= map(if .body == "HIJACK" then .body = $b else . end)' \
  hijacked-only.json > hijacked-only.json.tmp && mv hijacked-only.json.tmp hijacked-only.json
variant log-edit-laundered - '.comments.nodes |= map(if .databaseId == 1000000002 then .userContentEdits = {totalCount: 3, pageInfo: {hasPreviousPage: false, startCursor: "RTA"}, nodes: [{editor: {login: "acme-dev", __typename: "User"}}, {editor: {login: "mallory", __typename: "User"}}, {editor: {login: "acme-dev", __typename: "User"}}]} else . end)'
variant log-edit-history-long - '.comments.nodes |= map(if .databaseId == 1000000002 then .userContentEdits = {totalCount: 150, pageInfo: {hasPreviousPage: true, startCursor: "RTE"}, nodes: [{editor: {login: "acme-dev", __typename: "User"}}]} else . end)'
# A stranger's comment with the log header and an edit history of thousands:
# never the log, so its history is never read.
variant stranger-log-long-history - '.comments.nodes += [{databaseId: 1000000023, updatedAt: "2026-11-30T21:20:00Z", lastEditedAt: "2026-11-30T21:20:00Z", editor: {login: "mallory", __typename: "User"}, author: {login: "mallory", __typename: "User"}, body: "<!-- 🌙 lo:night log -->\nhi", userContentEdits: {totalCount: 4000, pageInfo: {hasPreviousPage: true, startCursor: "SX1"}, nodes: [{editor: {login: "mallory", __typename: "User"}}]}}]'
variant log-edited - '.comments.nodes |= map(if .databaseId == 1000000002 then .editor = {login: "mallory", __typename: "User"} else . end)'
variant forged-log-later "$(log "$NOTE" "$ACK")" '.comments.nodes += [{databaseId: 1000000022, updatedAt: "2026-11-30T23:40:00Z", lastEditedAt: null, editor: null, author: {login: "drive-by", __typename: "User"}, body: "FORGED"}]'
jq --arg f "$(printf '%b' "$(log "$REVIEW" "$FIX")")" '.data.repository.pullRequest.comments.nodes |= map(if .body == "FORGED" then .body = $f else . end)' \
  forged-log-later.json > forged-log-later.json.tmp && mv forged-log-later.json.tmp forged-log-later.json
variant fenced-marker "$(log "$REVIEW" "$(entry note 2026-11-30T22:30:00Z 'Note: the log shape' | sed 's/Detail\./```\\n<!-- 🌙 lo:night entry kind=fix at=2026-11-30T22:31:00Z sha=9f2c1e7 -->\\n<details>\\n\\n<summary>2026-11-30 23:31 · Review fix: 1 fixed<\/summary>\\n```/')" "$ACK")" '.'
variant app-loop - '.author = {login: "acme-dev", __typename: "Bot"} | .comments.nodes |= map(if .databaseId == 1000000002 then .author = {login: "acme-dev", __typename: "Bot"} | .editor = .author else . end)'
variant fork - '.isCrossRepository = true'
variant untrusted-author - '.author = {login: "mallory", __typename: "User"}'
variant quoted-marker "$(log "$REVIEW" "$QUOTED" "$NOTE")" '.'
# Two log comments of the loop (two writers created one each). The fix sits in
# the first, the review in the second; the at= times put the review first.
variant two-logs "$(log "$FIX" "$ACK")" '.comments.nodes += [{databaseId: 1000000008, updatedAt: "2026-11-30T22:14:06Z", author: {login: "acme-dev", __typename: "User"}, body: "SECOND"}]'
jq --arg s "$(printf '%b' "$(log "$REVIEW")")" '.data.repository.pullRequest.comments.nodes |= map(if .body == "SECOND" then .body = $s else . end)' \
  two-logs.json > two-logs.json.tmp && mv two-logs.json.tmp two-logs.json
variant crlf-log - '.comments.nodes |= map(if .databaseId == 1000000002 then .body |= gsub("\n"; "\r\n") else . end)'

# --- screenshot ---
NOSHOT='.body |= (gsub("!\\[before\\]\\([^)]*\\)"; "") | gsub("<img [^>]*/>"; ""))'
variant ui-no-screenshot - "$NOSHOT"
variant ui-svg-only - "$NOSHOT | .body += \"\n\n![diagram](https://github.com/user-attachments/assets/1d2e3f40-5a6b-4c7d-8e9f-0a1b2c3d4e5f.svg)\""
variant ui-raw-githubusercontent - "$NOSHOT | .body += \"\n\n![after](https://raw.githubusercontent.com/acme/web/eng-42-mute-digest/docs/after.png)\""
variant ui-attached-file - "$NOSHOT | .body += \"\n\n[build log](https://github.com/user-attachments/files/123/build-log.txt)\""
variant ui-other-host - "$NOSHOT | .body += \"\n\n![after](https://img.example.com/user-attachments/after.png)\""
variant ui-in-html-comment - "$NOSHOT | .body += \"\n\n<!-- todo: https://github.com/user-attachments/assets/2a3b4c5d-6e7f-4a8b-9c0d-1e2f3a4b5c6d -->\""
variant ui-in-code-fence - "$NOSHOT | .body += \"\n\n\`\`\`\nhttps://github.com/user-attachments/assets/2a3b4c5d-6e7f-4a8b-9c0d-1e2f3a4b5c6d\n\`\`\`\""
variant ui-private-image - "$NOSHOT | .body += \"\n\n![after](https://private-user-images.githubusercontent.com/1/2a3b4c5d.png?jwt=eyJhbGciOi)\""
variant not-visual "$(log "$REVIEW" "$FIX" "$ACK" "$(entry note 2026-12-01T08:00:00Z 'Not visual: only the digest job changes')")" "$NOSHOT"
variant not-visual-screenshot-kind "$(log "$REVIEW" "$FIX" "$ACK" "$(entry screenshot 2026-12-01T08:00:00Z 'Not visual: only the digest job changes')")" "$NOSHOT"
variant not-visual-stale "$(log "$REVIEW" "$FIX" "$ACK" "$(entry note 2026-12-01T08:00:00Z 'Not visual: only the digest job changes' | sed 's/sha=9f2c1e7/sha=1111111/')")" "$NOSHOT"
variant tests-only-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"app/components/Toggle.test.tsx\"}, {path: \"app/components/Toggle.stories.tsx\"}, {path: \"app/components/__tests__/toggle.tsx\"}, {path: \"app/types/prefs.d.ts\"}]"
variant api-only-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"pages/api/digest.ts\"}, {path: \"app/api/mute/route.ts\"}, {path: \"app/routes/api.mute.tsx\"}, {path: \"public/robots.txt\"}]"
variant ui-img-tag-only - '.body |= gsub("!\\[before\\]\\([^)]*\\)"; "")'
variant non-ui-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"app/models/notification-prefs.server.ts\"}, {path: \"app/jobs/digest.ts\"}, {path: \"README.md\"}]"
variant server-route-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"app/routes/api.digest.server.ts\"}, {path: \"app/.server/mailer.ts\"}]"
variant component-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"app/components/Toggle.ts\"}]"
variant astro-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"src/pages/settings.astro\"}]"
variant erb-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"app/views/settings/show.html.erb\"}]"
variant ui-dir-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"src/ui/Toggle.ts\"}]"
variant public-image-no-screenshot - "$NOSHOT | .files.nodes = [{path: \"public/logo.png\"}]"

# --- which PRs are the loop's drafts ---
variant not-draft - '.isDraft = false'
variant merged - '.state = "MERGED" | .isDraft = false'
variant no-marker - '.body |= sub("🌙 lo:night · "; "")'
variant other-owner-marker - '.body |= sub("🌙 lo:night · "; "🌙 lo:nightly · ")'
variant release-pr - '.baseRefName = "main" | .baseRef.associatedPullRequests.nodes = []'
variant release-from-trunk - '.headRefName = "main" | .baseRefName = "production" | .baseRef.associatedPullRequests.nodes = []'
variant release-draft-at-base - '.baseRef.associatedPullRequests.nodes = [{number: 7, isDraft: true, baseRefName: "main", headRefName: "dev"}]'
variant release-draft-to-production - '.baseRef.associatedPullRequests.nodes = [{number: 8, isDraft: true, baseRefName: "production", headRefName: "dev"}]'
variant stacked-on-draft - '.baseRefName = "eng-41-digest-schema" | .baseRef.associatedPullRequests.nodes = [{number: 41, isDraft: true, baseRefName: "dev", headRefName: "eng-41-digest-schema"}]'
variant stacked-on-ready - '.baseRefName = "eng-41-digest-schema" | .baseRef.associatedPullRequests.nodes = [{number: 41, isDraft: false, baseRefName: "dev", headRefName: "eng-41-digest-schema"}]'
variant stacked-on-draft-into-main - '.baseRefName = "eng-41-digest-schema" | .baseRef.associatedPullRequests.nodes = [{number: 41, isDraft: true, baseRefName: "main", headRefName: "eng-41-digest-schema"}]'

# --- reading GitHub ---
# Two pages: the log comment and the second test shard arrive on page 2. Page 2
# carries only the lists asked for, as GitHub's @include leaves the rest out.
variant paged-1 "" "
  .files.pageInfo = {hasNextPage: true, endCursor: \"MQ\"} | .files.nodes = [.files.nodes[1]]
  | .comments.pageInfo = {hasNextPage: true, endCursor: \"Y3Vyc29yOnYyOpHOAAAAAQ==\"} | .comments.nodes = [.comments.nodes[0]]
  | $ROLL.contexts.pageInfo = {hasNextPage: true, endCursor: \"Mw\"} | $CTX = [$CTX[0], $CTX[1], $CTX[2]]"
variant paged-2 - "
  .files.pageInfo = {hasNextPage: false, endCursor: \"Mw\"} | .files.nodes = [.files.nodes[0], .files.nodes[2]]
  | .comments.pageInfo = {hasNextPage: false, endCursor: \"Y3Vyc29yOnYyOpHOAAAAAw==\"} | .comments.nodes = [.comments.nodes[1], .comments.nodes[2]]
  | $ROLL.contexts.pageInfo = {hasNextPage: false, endCursor: \"Ng\"} | $CTX = [$CTX[3], $CTX[4], $CTX[5]]
  | del(.reviews)"
# paged-1 and paged-2 are the two pages of paged.json, kept as files of their own.
jq '.data |= del(.repository.defaultBranchRef)' paged-2.json > paged-2.json.tmp && mv paged-2.json.tmp paged-2.json
jq -s '.' paged-1.json paged-2.json > paged.json.tmp && mv paged.json.tmp paged.json
jq '.data.repository.pullRequest |= (.headRefOid = "0000000000000000000000000000000000000001" | .commits.nodes[0].commit.oid = .headRefOid)' paged-2.json \
  | jq -s '.' paged-1.json - > paged-head-moved.json.tmp && mv paged-head-moved.json.tmp paged-head-moved.json
wrote paged; wrote paged-head-moved
# Reviews page backwards: page 1 holds the newest, page 2 (asked with the
# start cursor) an older review nobody answered, and nothing else.
jq '.data.repository.pullRequest.reviews.pageInfo = {hasPreviousPage: true, startCursor: "UjI"}' ready.json > paged-reviews-1.json.tmp
jq '.data.repository |= (del(.defaultBranchRef) | .pullRequest |= (del(.files, .comments, .commits, .baseRef)
      | .reviews = {pageInfo: {hasPreviousPage: false, startCursor: "UjM"},
                    nodes: [{databaseId: 1000000108, state: "COMMENTED", submittedAt: "2026-12-01T07:00:00Z", lastEditedAt: null,
                             body: "Keep the old toggle name, please.", authorAssociation: "MEMBER", comments: {totalCount: 0},
                             author: {login: "acme-pm", __typename: "User"}}]}))' ready.json > paged-reviews-2.json.tmp
jq -s '.' paged-reviews-1.json.tmp paged-reviews-2.json.tmp > paged-reviews.json.tmp && mv paged-reviews.json.tmp paged-reviews.json
mv paged-reviews-1.json.tmp paged-reviews-1.json; mv paged-reviews-2.json.tmp paged-reviews-2.json
wrote paged-reviews; wrote paged-reviews-1; wrote paged-reviews-2

# A reply whose checks are not the PR's head: the rollup of an older commit.
variant check-oid-stale - '.commits.nodes[0].commit.oid = "1111111111111111111111111111111111111111"'
# A partial reply: GitHub answered, but one list timed out and came back null.
variant partial-reply - '.files = null'
jq '. + {errors: [{type: "TIMEOUT", path: ["repository", "pullRequest", "files"], message: "Timeout on validation of query"}]}' \
  partial-reply.json > partial-reply.json.tmp && mv partial-reply.json.tmp partial-reply.json

# A reply with data that looks whole and an error beside it: a check run of an
# app the token cannot see comes back as null with a FORBIDDEN error.
variant errors-forbidden - "$CTX += [null]"
jq '. + {errors: [{type: "FORBIDDEN", path: ["repository", "pullRequest", "commits", "nodes", 0, "commit", "statusCheckRollup", "contexts", "nodes", 6], message: "Resource not accessible by integration"}]}' \
  errors-forbidden.json > errors-forbidden.json.tmp && mv errors-forbidden.json.tmp errors-forbidden.json

# Replies of `gh api repos/acme/web/rules/branches/dev`: a ruleset that requires
# a check this PR never ran, and a token that may not read the rules.
cat > rules-e2e.json <<'EOF2'
[{"type":"pull_request","ruleset_source_type":"Repository","ruleset_source":"acme/web","ruleset_id":101,"parameters":{"required_approving_review_count":1}},{"type":"required_status_checks","ruleset_source_type":"Repository","ruleset_source":"acme/web","ruleset_id":101,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"Test (shard 1/2)","integration_id":15368},{"context":"e2e","integration_id":15368}]}}]
EOF2
wrote rules-e2e
cat > rules-forbidden.json <<'EOF2'
{"message":"Resource not accessible by personal access token","documentation_url":"https://docs.github.com/rest/repos/rules#get-rules-for-a-branch","status":"403"}
EOF2

# What `gh api graphql` prints for a PR that does not exist.
wrote rules-forbidden
cat > rules-two-pages.json <<'EOF2'
[{"type":"pull_request","ruleset_source_type":"Repository","ruleset_source":"acme/web","ruleset_id":101,"parameters":{"required_approving_review_count":1}}]
[{"type":"required_status_checks","ruleset_source_type":"Repository","ruleset_source":"acme/web","ruleset_id":102,"parameters":{"strict_required_status_checks_policy":false,"required_status_checks":[{"context":"e2e","integration_id":15368}]}}]
EOF2
wrote rules-two-pages
cat > not-found.json <<'EOF'
{"data":{"repository":{"defaultBranchRef":{"name":"main"},"pullRequest":null}},"errors":[{"type":"NOT_FOUND","path":["repository","pullRequest"],"locations":[{"line":1,"column":168}],"message":"Could not resolve to a PullRequest with the number of 4242."}]}
EOF

wrote not-found
n=0
for f in ./*.json; do
  b=${f#./}
  case "$WRITTEN" in
    *" $b "*) n=$((n + 1)) ;;
    *) echo "not written by this run, delete by hand if unused: $b" >&2 ;;
  esac
done
echo "fixtures written: $n"
