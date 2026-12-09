#!/usr/bin/env bash
# lo-metrics.sh: what it counts from the spawn tags, the transcripts and the
# loop's PRs, and that it writes nothing. The PRs come from the gh stub's
# search fixture; the transcripts and tags are files in the sandbox HOME.
. "$(dirname "$0")/lib.sh"
usage=$HOME/.claude/watchloop/usage
mkdir -p "$usage"
proj() { mkdir -p "$HOME/.claude/projects/$1"; printf '%s\n' "${@:3}" > "$HOME/.claude/projects/$1/$2.jsonl"; }
agent=$HOME/.claude/agents/agent-1
S1=11111111-1111-4111-8111-111111111111  # new ENG-1: opens PR 101
S2=22222222-2222-4222-8222-222222222222  # review of 101: writes its log entry
S3=33333333-3333-4333-8333-333333333333  # fix of 101: lo-log.sh fails, so no entry
S4=44444444-4444-4444-8444-444444444444  # new ENG-2: ends without a PR
S5=55555555-5555-4555-8555-555555555555  # no tag: a rework of PR 102, read from its prompt
S6=66666666-6666-4666-8666-666666666666  # the orchestrator's own session
cat > "$usage/tags.jsonl" <<EOF
{"at": "2026-12-01T00:00:00Z", "session": "$S1", "ticket": "ENG-1", "kind": "new", "pr": null}
{"at": "2026-12-01T01:00:00Z", "session": "$S2", "ticket": "ENG-1", "kind": "review", "pr": 101}
{"at": "2026-12-01T01:30:00Z", "session": "$S3", "ticket": "ENG-1", "kind": "fix", "pr": 101}
{"at": "2026-12-01T00:00:00Z", "session": "$S4", "ticket": "ENG-2", "kind": "new", "pr": null}
{"at": "2026-10-01T00:00:00Z", "session": "99999999-9999-4999-8999-999999999999", "ticket": "ENG-9", "kind": "new", "pr": null}
EOF
u() { printf '{"type":"user","cwd":"%s","gitBranch":"%s","timestamp":"%s","message":{"role":"user","content":"%s"}}' "$1" "$2" "$3" "$4"; }
a() {  # a <msg id> <time> <usage JSON> [<tool id> <command>]
  local tool=""
  [ -z "${4:-}" ] || tool=$(printf '{"type":"tool_use","id":"%s","name":"Bash","input":{"command":"%s"}}' "$4" "$5")
  printf '{"type":"assistant","timestamp":"%s","message":{"id":"%s","model":"claude-opus-5-5","usage":%s,"content":[%s]}}' "$2" "$1" "$3" "$tool"
}
r() { printf '{"type":"user","timestamp":"2026-12-01T03:00:00Z","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"%s"}]}}' "$1" "$2" "$3"; }
# Opus 5.5 at list price: $20 per million output tokens, $4 per million input, $0.20 per million cache reads.
proj -x-agent-1 $S1 "$(u "$agent" feature/eng-1-x 2026-12-01T00:00:01Z 'Work ticket **ENG-1** end to end.')" \
  "$(a m1 2026-12-01T00:00:30Z '{"output_tokens":1000000}' t1 'gh pr create --draft --title x')" \
  "$(r t1 false 'https://github.com/o/r/pull/101')"
proj -x-agent-1 $S2 "$(u "$agent" feature/eng-1-x 2026-12-01T01:00:01Z 'Review PR #101.')" \
  "$(a m2 2026-12-01T01:10:00Z '{"input_tokens":1000000}' t2 '~/.claude/skills/watchloop/lo-log.sh 101 review \"Review: 2 blockers, 3 follow-ups\" -')" \
  "$(r t2 false 'https://github.com/o/r/pull/101#issuecomment-5')"
proj -x-agent-1 $S3 "$(u "$agent" feature/eng-1-x 2026-12-01T01:30:01Z 'Fix PR #101.')" \
  "$(a m3 2026-12-01T01:40:00Z '{"cache_read_input_tokens":1000000}' t3 'lo-log.sh 101 fix \"Review fix: 5 fixed\" -')" \
  "$(r t3 true 'lo-log: cannot tell the login')"
proj -x-agent-1 $S4 "$(u "$agent" main 2026-12-01T00:00:01Z 'Work ticket **ENG-2** end to end.')" \
  "$(a m4 2026-12-01T00:20:00Z '{"output_tokens":500000}')"
proj -x-agent-1 $S5 "$(u "$agent" feature/eng-3-y 2026-12-02T00:00:01Z 'rework for PR #102 (ENG-3). A review asked for it.')" \
  "$(a m5 2026-12-02T00:10:00Z '{"output_tokens":100000}' t5 'lo-log.sh 102 rework \"Rework: done\" -')" \
  "$(r t5 false 'https://github.com/o/r/pull/102#issuecomment-6')"
proj -x-work $S6 "$(u "$T/work" main 2026-12-01T00:00:00Z '<command-name>/watchloop</command-name>')" \
  "$(a m6 2026-12-01T00:00:10Z '{"output_tokens":250000}')"

entry() { printf '<!-- 🌙 lo:t entry kind=%s at=%s sha=abc1234 -->\n<details>\n\n<summary>%s</summary>\n\nx\n\n</details>\n\n' "$1" "$2" "$3"; }
log101="<!-- 🌙 lo:t log -->
**watchloop log**

$(entry review 2026-12-01T01:10:00Z '2026-12-01 02:10 · Review: 2 blockers, 3 follow-ups')

$(entry fix 2026-12-01T01:40:00Z '2026-12-01 02:40 · Review fix: 5 fixed')"
log102="<!-- 🌙 lo:t log -->
$(entry rework 2026-12-02T00:10:00Z '2026-12-02 01:10 · Rework: done')"
pr() {  # pr <n> <author> <body> <created> <merged|null> <closed|null> <state> <branch> <events JSON> <log>
  jq -nc --argjson n "$1" --arg a "$2" --arg body "$3" --arg c "$4" --argjson m "$5" --argjson cl "$6" --arg s "$7" \
    --arg b "$8" --argjson ev "$9" --arg log "${10}" '{number: $n, author: {login: $a}, body: $body, createdAt: $c,
      mergedAt: $m, closedAt: $cl, state: $s, isDraft: false, headRefName: $b, timelineItems: {nodes: $ev},
      comments: {nodes: [{author: {login: "someone"}, body: "<!-- 🌙 lo:t log --> not the loop"},
                         {author: {login: $a}, body: $log}]}}'
}
mark="🌙 lo:t opened by the nightly orchestrator."
{
  pr 101 loopbot "$mark" 2026-12-01T00:00:40Z '"2026-12-02T00:00:40Z"' '"2026-12-02T00:00:40Z"' MERGED feature/eng-1-x \
    '[{"__typename":"ReadyForReviewEvent","createdAt":"2026-12-01T02:00:40Z"},{"__typename":"ConvertToDraftEvent","createdAt":"2026-12-01T05:00:00Z"},{"__typename":"ReadyForReviewEvent","createdAt":"2026-12-01T06:00:00Z"}]' "$log101"
  pr 102 loopbot "$mark" 2026-12-01T12:00:00Z null '"2026-12-03T00:00:00Z"' CLOSED feature/eng-3-y '[]' "$log102"
  pr 103 a-person "$mark" 2026-12-01T12:00:00Z null null OPEN feature/eng-4 '[]' ""
  pr 104 loopbot "no marker" 2026-12-01T12:00:00Z null null OPEN feature/eng-5 '[]' ""
} | jq -sc '{data: {search: {pageInfo: {hasNextPage: false, endCursor: null}, nodes: .}}}' > "$FIX/search.json"

before=$(find "$HOME" -type f -exec cksum {} + | sort)
metrics() { env LO_GH_LOGIN=loopbot LO_OWNER=t LO_PREFIX=ENG bash "$skill/lo-metrics.sh" --since 2026-11-01 --repo o/r "$@"; }
: > "$GH_CALLS"
J=$(metrics --json 2>"$T/err"); rc=$?
check "runs: exit 0, JSON out" eval '[ "$rc" = 0 ] && jq -e .total >/dev/null <<<"$J"'
is() { jq -e "($1) == $2" <<<"$J" >/dev/null || { echo "     $1 = $(jq -c "$1" <<<"$J"), want $2"; return 1; }; }
check "only the loop's PRs with the marker count" is '[.prs[].pr]' '[101,102]'
check "opened, merged, closed without a merge" is '[.total.prs_opened,.total.prs_merged,.total.prs_closed_unmerged]' '[2,1,1]'
check "open to first ready, open to merge, in hours" is '[.total.hours_open_to_ready.median,.total.hours_open_to_merge.median]' '[2,24]'
check "claim (the first new spawn) to open" is '.total.hours_claim_to_open.median' '0.01'
check "one re-draft over two PRs" is '.total.redrafts_per_pr' '0.5'
check "the review summary gives 5 findings, 2 blockers" is '[.total.findings_per_reviewed_pr.median,.total.blockers_per_reviewed_pr.median,.total.review_summaries_parsed]' '[5,2,"1/1"]'
check "log entries per PR by kind" is '[.total.review_entries_per_pr,.total.fix_entries_per_pr,.total.rework_entries_per_pr]' '[0.5,0.5,0.5]'
check "a PR's cost is its sessions at list price: 20 + 4 + 0.20" is '.prs[0].usd' '24.2'
check "tokens per merged PR" is '.total.tokens_per_merged_pr.median' '3000000'
check "the cost of the closed PR" is '.total.usd_on_prs_closed_unmerged' '2'
check "spend by group: coding, orchestrator" is '[.spend_usd.coding,.spend_usd.orchestrator]' '[36.2,5]'
check "all-in per merged PR" is '.usd_all_in_per_merged_pr' '41.2'
check "a new agent with no PR" is '[.total.new_agents_without_pr,.total.new_agents]' '[1,2]'
check "a PR agent whose lo-log.sh call failed has no log entry" is '[.total.pr_agents_without_log_entry,.total.pr_agents_without_log_entry_by_kind]' '[1,{"fix":1}]'
check "an untagged agent: kind and PR from its prompt" is '[.agents_by_kind.rework,.transcripts.untagged_kind_from_prompt,.transcripts.pr_matched_by.prompt]' '[1,1,1]'
check "a spawn before the window is left out" is '.transcripts.agent_sessions_in_window' '5'
check "the output names exact and estimated numbers" eval 'jq -e ".accuracy.exact and .accuracy.estimate" <<<"$J" >/dev/null'
check "GitHub is only read: graphql, no write" eval 'grep -q "^api graphql" "$GH_CALLS" && [ ! -s "$FIX/writes" ] && ! grep -qE "^(pr|issue|api repos)" "$GH_CALLS"'
check "no file in HOME is written" eval '[ "$before" = "$(find "$HOME" -type f -exec cksum {} + | sort)" ]'
txt=$(metrics 2>&1)
check "the table prints, with exact and estimate labels" eval 'grep -q "^| \*\*total\*\* | 2 | 1 | 1 |" <<<"$txt" && grep -q "(exact)" <<<"$txt" && grep -q "(estimate" <<<"$txt"'
finish
