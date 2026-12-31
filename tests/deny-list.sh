#!/usr/bin/env bash
# lo-research.sh deny: the tools a coding agent loses, built from this host's
# real MCP server names. Runs a copy of the script with a fake `claude` that
# prints a `claude mcp list` from a fixture, and checks which real tool names
# the deny list covers. Claude Code matches a deny rule as a glob over the
# whole tool name, case for case; bash's [[ == ]] matches the same way.
set -u
root=$(cd "$(dirname "$0")/.." && pwd -P)
# One fixed sandbox per checkout, reused by every run, as in lib.sh.
key=$(printf '%s' "$root" | cksum | awk '{ printf "%08x", $1 }')
base=${TMPDIR:-/tmp}; base=${base%/}/watchloop-tests/$key/deny-list
mkdir -p "$base" && T=$(cd "$base" && pwd -P) || exit 1
find "$T" -type f -exec sh -c 'for f do : > "$f"; done' sh {} +
export HOME=$T/home
mkdir -p "$HOME" "$T/skill" "$T/repo" "$T/bin"
cp "$root/lo-research.sh" "$T/skill/"
# The fake `claude mcp list`: prints $T/mcp-list, or fails while $T/fail holds anything.
cat > "$T/bin/claude" <<EOF
#!/bin/sh
echo "\$*" >> "$T/claude-calls"
[ -s "$T/fail" ] && exit 1
echo "Checking MCP server health…"; echo
cat "$T/mcp-list"
EOF
chmod +x "$T/bin/claude"
export PATH="$T/bin:$PATH"
fails=0
not() { ! "$@"; }
check() { local what=$1; shift; if "$@"; then echo "ok   $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }

# The servers of the loop's own host on 9 Dec 2026, as `claude mcp list` names them.
cat > "$T/mcp-list" <<'EOF'
claude.ai Claude Docs: https://docs.example/mcp - ✔ Connected
claude.ai Open Polsia: https://polsia.example/mcp - ✔ Connected
claude.ai Attio: https://attio.example/mcp - ✔ Connected
claude.ai Postiz: https://postiz.example/mcp - ✔ Connected
claude.ai PostHog: https://posthog.example/mcp - ✔ Connected
claude.ai Hyre Staging: https://staging.example/mcp - ✔ Connected
claude.ai fastmail: https://fastmail.example/mcp - ✔ Connected
claude.ai Google Calendar: https://calendar.example/mcp/v1 - ✔ Connected
claude.ai Gmail: https://gmail.example/mcp/v1 - ✔ Connected
plugin:slack:slack: https://slack.example/mcp (HTTP) - ✔ Connected
plugin:1password:1password: 1password-mcp - ✔ Connected
linear: https://linear.example/mcp (HTTP) - ✔ Connected
slack: node /srv/slack.js - ✔ Connected
hyre: https://hyre.example/mcp (HTTP) - ✔ Connected
hyre-direct: https://hyre.example/mcp (HTTP) - ✔ Connected
intercom: https://intercom.example/mcp (HTTP) - ! Needs authentication
EOF
# A connector `claude mcp list` left out, which a session may still get.
echo '{"claudeAiMcpEverConnected": ["claude.ai Slack", "claude.ai Task MCP"]}' > "$HOME/.claude.json"

cache=$HOME/.claude/watchloop/mcp-servers
mkdir -p "$(dirname "$cache")"
# deny [VAR=value ...]: one run with a fresh list (an empty list reads as none),
# or with the list as it is under KEEP=1.
deny() {
  [ -n "${KEEP:-}" ] || { [ ! -e "$cache" ] || : > "$cache"; }
  (cd "$T/repo" && env LO_REPO="$T/repo" "$@" bash "$T/skill/lo-research.sh" deny) 2>"$T/err"
}
D=$(deny)
denied() {
  local tool=$1 p
  local IFS=,
  set -f
  for p in $D; do
    # shellcheck disable=SC2053
    [[ "$tool" == $p ]] && { set +f; return 0; }
  done
  set +f
  return 1
}

for t in mcp__claude_ai_fastmail__send_email mcp__claude_ai_Open_Polsia__sendMail \
  mcp__claude_ai_Open_Polsia__sendToList mcp__claude_ai_Open_Polsia__createCompany \
  mcp__claude_ai_Postiz__integrationSchedulePostTool mcp__claude_ai_Attio__create-note \
  mcp__claude_ai_Gmail__send_message mcp__claude_ai_Gmail__search_threads \
  mcp__claude_ai_Google_Calendar__create_event mcp__claude_ai_PostHog__exec \
  mcp__claude_ai_Claude_Docs__create mcp__claude_ai_Task_MCP__run \
  mcp__plugin_1password_1password__list_secrets \
  mcp__slack__slack_send_message mcp__slack__slack_schedule_message \
  mcp__plugin_slack_slack__slack_send_message mcp__claude_ai_Slack__slack_send_message_draft \
  mcp__hyre__linkedin_send mcp__hyre-direct__linkedin_send mcp__claude_ai_Hyre_Staging__outreach_write \
  mcp__claude_ai_Hyre_Staging__web mcp__intercom__send_operator_message mcp__intercom__apply_proposals \
  mcp__hyre__linkedin_posts mcp__hyre__draft_queue mcp__slack__slack_complete_file_upload \
  mcp__slack__slack_add_reaction mcp__slack__slack_update_canvas mcp__slack__slack_create_conversation \
  mcp__intercom__submit_mcp_feedback mcp__axiom__createNotifier \
  WebFetch WebSearch; do
  check "denied: $t" denied "$t"
done
for t in mcp__linear__get_issue mcp__linear__save_issue mcp__slack__slack_read_thread \
  mcp__plugin_slack_slack__slack_search_public mcp__claude_ai_Slack__slack_read_channel \
  mcp__claude_ai_Hyre_Staging__matching mcp__hyre__emails mcp__intercom__get_conversation \
  mcp__slack__slack_read_canvas mcp__slack__slack_get_reactions mcp__slack__slack_list_user_channels \
  mcp__axiom__queryDataset mcp__axiom__listNotifiers mcp__intercom__add_internal_note \
  mcp__claude-in-chrome__navigate Bash Read; do
  check "kept: $t" not denied "$t"
done
# Production Hyre (hyre, hyre-direct) is read, never written; staging keeps every tool.
for t in ats_write crm_write search_write tasks_write documents_write exclusions_write \
  tone_of_voice_write drafts draft_queue create_document set_custom_rules create_agent update_agent \
  merge_contacts log_activity find_email find_phone sourcing_review ats_crm_sync feedback \
  campaign_agent_5 cv_agent vacancy_generator_agent_2_2; do
  check "denied on production: $t" denied "mcp__hyre__$t"
  check "denied on production: hyre-direct $t" denied "mcp__hyre-direct__$t"
done
for t in ats_read crm_read emails find_contact get_agents hyre_recruitment_dashboard documents read_document; do
  check "kept on production: $t" not denied "mcp__hyre-direct__$t"
done
for t in ats_write crm_write search_write tasks_write drafts create_agent update_agent merge_contacts \
  log_activity feedback campaign_agent_5 cv_agent get_agents; do
  check "kept on staging: $t" not denied "mcp__claude_ai_Hyre_Staging__$t"
done
check "servers says production is read only" grep -qx 'read  hyre-direct' \
  <<<"$(cd "$T/repo" && env LO_REPO="$T/repo" bash "$T/skill/lo-research.sh" servers)"
cmd_denied() { local r; while IFS= read -r r; do case "$r" in Bash\(*) r=${r#Bash(}; r=${r%)}; [[ "$1" == $r ]] && return 0 ;; esac; done < <(tr ',' '\n' <<<"$D"); return 1; }
for c in 'gh pr merge 7 --merge' 'gh pr merge' 'gh pr -R o/r merge 7' 'gh -R o/r pr merge 7' 'gh stack merge 7 --yes' 'gh api -X PUT repos/o/r/pulls/7/merge' 'gh api graphql -f query=mutation{mergePullRequest(x)}' 'scripts/set-merge-order.sh 7 me' "$T/skill/lo-merge.sh run 7"; do
  check "a coding agent cannot run: $c" cmd_denied "$c"; done
for c in 'gh pr view 7 --json mergeable,mergeStateStatus' 'grep -rn "gh pr merge" .' 'cat scripts/set-merge-order.sh' 'gh pr -R o/r view 7 --json mergeable' 'git merge origin/dev' 'gh pr list --state merged' 'gh api repos/o/r/pulls/7/comments'; do
  check "but it can run: $c" not cmd_denied "$c"; done
check "agent-codemode, which calls every server from a shell, is denied" grep -qF 'Bash(*agent-codemode*)' <<<"$D"
check "a whole server is denied under its own spelling" grep -q 'mcp__claude_ai_Open_Polsia__\*' <<<"$D"
check "no server is denied under a spelling the host does not have" not grep -qi 'mcp__claude_ai_Fastmail__\*' <<<"$(tr , '\n' <<<"$D" | grep -v 'mcp__claude_ai_fastmail__')"

check "servers says staging keeps every tool" grep -qx 'allow claude.ai Hyre Staging' \
  <<<"$(cd "$T/repo" && env LO_REPO="$T/repo" bash "$T/skill/lo-research.sh" servers)"
# A production Hyre server under a name of its own is read only too: only a
# staging server keeps its writes, so a new name fails closed.
cp "$T/mcp-list" "$T/mcp-list.keep"
echo 'hyre-prod: https://hyre.example/mcp (HTTP) - ✔ Connected' >> "$T/mcp-list"
D=$(deny)
check "a Hyre server under another name loses its writes" denied mcp__hyre-prod__crm_write
check "a Hyre server under another name keeps its reads" not denied mcp__hyre-prod__ats_read
check "staging still keeps its writes" not denied mcp__claude_ai_Hyre_Staging__crm_write
cp "$T/mcp-list.keep" "$T/mcp-list"

D=$(deny LO_MCP_ALLOW="linear ATTIO")
check "LO_MCP_ALLOW replaces the list: slack is denied" denied mcp__slack__slack_read_thread
check "LO_MCP_ALLOW matches without case and without claude_ai_" not denied mcp__claude_ai_Attio__list-records
check "LO_MCP_ALLOW still loses the sends" denied mcp__claude_ai_Gmail__send_message

D=$(deny LO_MCP_READ_ONLY="hyre_staging")
check "LO_MCP_READ_ONLY replaces the list: staging loses its writes" denied mcp__claude_ai_Hyre_Staging__crm_write
check "LO_MCP_READ_ONLY replaces the list: hyre keeps its writes" not denied mcp__hyre__crm_write

mkdir -p "$T/repo/globs" && : > "$T/repo/globs/mcp__x__send"
: > "$cache"
D=$( (cd "$T/repo/globs" && env LO_REPO="$T/repo" bash "$T/skill/lo-research.sh" deny) )
check "a glob never expands against the files of the current directory" grep -q 'mcp__\*__\*send\*' <<<"$D"

# Linear's names since its rename in 2026. An agent reads, writes its ticket and
# uploads a file; everything else that writes is denied.
: > "$cache"; D=$(deny)
for t in MergePullRequest EnablePullRequestAutoMerge SubmitPullRequestReview UpdatePullRequest PostComment \
  DeleteIssue BulkUpdateIssue RunAutomation CreateAutomation PromptCodingSession CreateProjectUpdate \
  UpdateTeam ShareDocument RemoveTeamMember save_comment delete_comment; do
  check "Linear: $t is denied" denied "mcp__linear__$t"
done
for t in RetrieveEntities ListIssues SearchEntities CreateIssue UpdateIssue PrepareFileUpload \
  CreateAttachmentFromUpload GetPullRequestDiff get_issue list_issues save_issue; do
  check "Linear: $t stays" not denied "mcp__linear__$t"
done
for t in deleteMonitor updateMonitor createDashboard manageLabels; do
  check "Axiom: $t is denied" denied "mcp__axiom__$t"
done
check "Axiom: queryDataset stays" not denied mcp__axiom__queryDataset
check "Slack: pinning is denied" denied mcp__plugin_slack_slack__slack_pin_message
R=$(bash "$T/skill/lo-research.sh" rules)
check "a research agent may read a ticket under the new name" grep -qx 'allow mcp__linear__RetrieveEntities' <<<"$R"

# The list is kept for LO_MCP_TTL minutes; when `claude` fails, the last list serves.
: > "$T/claude-calls"
(cd "$T/repo" && env LO_REPO="$T/repo" bash "$T/skill/lo-research.sh" deny >/dev/null)
check "a fresh list is read again, not asked for" not [ -s "$T/claude-calls" ]
echo 1 > "$T/fail"
touch -t 202001010000 "$cache"
D=$(KEEP=1 deny)
check "claude fails: the older list still denies its servers" denied mcp__claude_ai_Open_Polsia__sendMail
check "claude fails: it says so" grep -q "older list" "$T/err"
check "claude fails and no list: no deny list" not deny
: > "$T/fail"
# A list that names no server (an output format this script does not know) is
# no list: it must not leave every server allowed.
cp "$T/mcp-list" "$T/mcp-list.keep"; echo "Some other format" > "$T/mcp-list"
check "claude names no server and no list: no deny list" not deny
cp "$T/mcp-list.keep" "$T/mcp-list"; deny >/dev/null
echo "Some other format" > "$T/mcp-list"; touch -t 202001010000 "$cache"
D=$(KEEP=1 deny)
check "claude names no server: the older list still denies its servers" denied mcp__claude_ai_Open_Polsia__sendMail
cp "$T/mcp-list.keep" "$T/mcp-list"

# The research agent's rules keep their own allowlist, and lose the sends.
R=$(cd "$T/repo" && env LO_REPO="$T/repo" bash "$T/skill/lo-research.sh" rules --data --intercom)
check "research: Linear and Slack reads are allowed" grep -qx 'allow mcp__slack__slack_read_thread' <<<"$R"
check "research: sends are denied by name under any server" grep -qx 'deny mcp__\*__\*send\*' <<<"$R"
check "research: the .env beside the script, wherever it is installed" grep -qxF "deny Read(/$T/skill/.env)" <<<"$R"

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
