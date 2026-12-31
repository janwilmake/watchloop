#!/usr/bin/env bash
# lo-research.sh — start a research agent on an allowlist, not on skipped permissions.
#
#   lo-research.sh run --channel C --thread TS --kind 2s|2t|2i [--data] [--intercom]
#                      [--prompt-file F] [--account <dpa|no-dpa|name> --reason R] [--dry-run]
#                                start one cca agent that answers in that one Slack thread
#   lo-research.sh reply <channel> <thread ts> <run dir> <file name>
#                                the agent's only post: one file of its run dir, into that thread
#   lo-research.sh git <log|show|diff|grep|blame|ls-files|status|rev-parse> [args…]
#                                read-only git, for the agent
#   lo-research.sh prod-read <run dir> <file name>
#                                one read-only SELECT on production, from a file of the
#                                run dir; only a --data run has the rule for it
#   lo-research.sh rules [--data] [--intercom]
#                                print the allow and deny rules a research agent gets
#   lo-research.sh deny          the tools no coding agent of the loop gets, as one
#                                value for `--disallowedTools=`
#   lo-research.sh connected     the MCP servers that are signed in here now, one per line
#   lo-research.sh servers       this host's MCP servers, each with "allow", "read"
#                                (no writes) or "deny": what `deny` does to them
#
# A research agent reads text that people outside the team wrote: a Slack
# message, an Intercom conversation, an email. That text can try to steer it.
# So the agent gets only the tools it needs to read, and one way to answer:
# `reply`, bound by its allow rule to the channel and thread the tick chose.
# It gets no WebFetch, no browser, no send to a customer, no write to any
# system, and no shell beyond the fixed commands below. A call outside the list
# is refused at once (`dontAsk`), so the agent never waits for an answer.
#
# --data     the asker may see customer data: add the production read tools
#            (Hyre, Axiom, and `prod-read` for the database). Without it the
#            agent has no tool that reads them.
# --intercom add the Intercom read tools (2t).
#
# The prompt comes on stdin, or from --prompt-file. This script puts a fixed
# opening above it that says how to answer.
#
# Needs a cca with --allowlist and the turn hooks (janwilmake/multiclaude); LO_CCA
# names another one.
set -euo pipefail
# The rules hold globs (`mcp__*__*send*`, `Read(//**/.env)`): none may expand
# against the files of the current directory.
set -f
here=$(cd "$(dirname "$0")" && pwd)
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
REPO="${LO_REPO:-$PWD}"
BASE="${LO_BASE:-dev}"
# LO_BACKEND=orca: an Orca worktree and terminal in place of cca, same flags.
case "${LO_BACKEND:-cca}" in
  cca) CCA="${LO_CCA:-cca}" ;;
  orca) CCA="$here/lo-orca-spawn.sh" ;;
  *) echo "lo-research: LO_BACKEND is cca or orca, not '$LO_BACKEND'" >&2; exit 1 ;;
esac
CLAUDE="${LO_CLAUDE:-claude}"
AC="${AGENT_CODEMODE:-$(command -v agent-codemode 2>/dev/null || echo "$HOME/.local/node/bin/agent-codemode")}"
# A fixed place, not $TMPDIR: the agent's shell can have a TMPDIR of its own,
# and `reply` must find the same dir that `run` made.
RUNS="/tmp/lo-research-$(id -u)"

# The Hyre tools that only read. `documents` (delete), `drafts` (a write),
# `linkedin_profiles` (the daily read cap) and `web` (a fetch) are not here.
HYRE_READ="hyre_recruitment_dashboard find_contact find_conversation crm_read ats_read emails
  meetings phone_calls linkedin_messages whatsapp_messages calendar tasks outreach sourcing
  matching availability exclusions tone_of_voice get_agents"
LINEAR_READ="get_issue list_issues list_comments list_projects get_project list_documents
  get_document list_issue_labels list_issue_statuses get_issue_status list_teams get_team
  list_users get_user list_cycles list_milestones get_milestone get_attachment extract_images
  search_documentation
  RetrieveEntities SearchEntities DescribeEntityTypes ListIssues QueryIssueActivity ListIssueLabels
  ListProjects ListProjectUpdates QueryProjectActivity ListDocuments ListTeams ListTeamMembers
  ListUsers GetCurrentUser ListCycles ExtractImages ViewImage ReadFile SearchDocumentation ReadSkillGuide"
SLACK_READ="slack_read_thread slack_read_channel slack_search_public slack_search_public_and_private
  slack_search_users slack_search_channels slack_read_user_profile slack_read_file
  slack_read_canvas slack_get_reactions"
AXIOM_READ="queryDataset listDatasets getDatasetFields getSavedQueries listDashboards getDashboard
  getMonitor getMonitorHistory checkMonitors"
INTERCOM_READ="search_conversations get_conversation get_contact get_company search fetch
  search_contacts list_companies search_articles get_article list_articles"

# No agent of the loop gets these, research or coding: a fetch of any URL, and
# every send that reaches a customer or an outside person. Each send is matched
# by its tool name under any server (`mcp__*__`), because a server's name is
# the host's: one host has "claude.ai Fastmail", another "claude.ai fastmail",
# and Claude Code matches the name case for case. A glob must match the whole
# tool name. Some tools send without the word: a LinkedIn post or comment, a
# Slack file shared into a channel, a Slack canvas, list or reaction that a
# shared channel shows, feedback to a vendor, an alert that mails any address.
# agent-codemode calls every MCP server from a shell, past every rule here.
DENY_ALL="WebFetch WebSearch
  mcp__*__*send* mcp__*__*Send* mcp__*__*reply* mcp__*__*Reply* mcp__*__*forward* mcp__*__*Forward*
  mcp__*__*schedule_message mcp__*__apply_proposals mcp__*__update_conversation
  mcp__*__create_article mcp__*__update_article mcp__*__outreach_write mcp__*__calendar_write
  mcp__*__web mcp__*__linkedin_posts mcp__*__draft_queue mcp__*__submit_mcp_feedback
  mcp__*__createNotifier mcp__*__updateNotifier
  mcp__*__slack_add_* mcp__*__slack_create_* mcp__*__slack_update_* mcp__*__slack_complete_file_upload
  mcp__*__slack_pin_message mcp__*__slack_unpin_message
  Bash(*agent-codemode*)"
# A coding agent does not merge: that goes through lo-merge.sh, which the tick or
# its merge agent runs. These are the plain forms; on the Orca backend the hook
# `lo-merge.sh guard agent` reads the whole command. A rule names the start of a
# command, so that a grep or a comment with these words is left alone.
DENY_MERGE=("Bash(gh pr merge*)" "Bash(gh stack merge*)" "Bash(gh * stack merge*)" "Bash(gh pr -R * merge *)" "Bash(gh pr --repo* merge *)" "Bash(gh -R * pr merge*)" "Bash(gh --repo* pr merge*)"
  "Bash(gh api *pulls/*/merge*)" "Bash(gh api */merges*)" "Bash(gh api *mergePullRequest*)" "Bash(gh api *enablePullRequestAutoMerge*)"
  "Bash(scripts/set-merge-order.sh*)" "Bash(./scripts/set-merge-order.sh*)" "Bash(bash *set-merge-order.sh*)" "Bash(sh *set-merge-order.sh*)"
  "Bash($here/lo-merge.sh*)" "Bash(bash *lo-merge.sh*)" "Bash(sh *lo-merge.sh*)")
# Linear renamed its tools in 2026 (list_issues is ListIssues now) and added
# ones that go far past a ticket: merge or approve a pull request, run an
# automation, delete an issue, prompt another coding agent. An agent keeps
# what a ticket needs: every read, CreateIssue, UpdateIssue and the uploads. A
# rule matches the names Claude Code lists, so the old names stay beside the new.
DENY_ALL+=" $(printf 'mcp__*__%s ' 'Add*' 'Bulk*' 'Delete*' 'Edit*' 'Enable*' 'Merge*' 'Pin*' 'Post*' \
  'Prompt*' 'Remove*' 'Rerun*' 'Resolve*' 'Restore*' 'Retire*' 'Retry*' 'Run*' 'Save*' 'Set*' 'Share*' \
  'Stop*' 'Submit*' 'Upsert*' CreateAutomation 'CreateDocument*' 'CreateInitiative*' CreateIssueLabel \
  CreateIssueTemplate CreateIssueView 'CreateProject*' 'CreateTeam*' CreateUserSkill 'CreateWorkspace*' \
  UpdateAutomation UpdateCycle 'UpdateDocument*' UpdateInboxNotification 'UpdateInitiative*' UpdateIssueLabel \
  UpdateIssueTemplate UpdateIssueView 'UpdateProject*' 'UpdatePullRequest*' UpdateRiskAssessment 'UpdateTeam*' \
  UpdateUserSkill 'UpdateWorkspace*' save_comment)"
# Axiom is production's monitoring: an agent queries it and changes nothing.
DENY_ALL+=" $(printf 'mcp__*__%s ' createDashboard createDataset createMonitor 'delete*' 'manage*' \
  replaceDashboard setLabels updateDashboardChart updateMonitor prepareApiToken)"
# The MCP servers a coding agent keeps. It loses every other server this host
# has, under that server's real name (`deny` reads them), so a server added
# later is denied until it is named here: a list of servers stays right where
# a list of sends falls behind. Matched without case, and without the
# `claude_ai_` or `plugin_<plugin>_` that Claude Code puts in front of a
# connector's or a plugin's server. Each name here is one that a ticket's work
# reads, and whose sends DENY_ALL covers. PostHog is not here: its one tool
# also sends broadcasts. The browser (claude-in-chrome) is built in, not
# listed by `claude mcp list`, so the agent keeps it.
MCP_ALLOW=${LO_MCP_ALLOW:-"linear slack axiom hyre* intercom"}
# The kept servers that reach production, matched the same way. A coding agent
# reads production but never writes there, so it loses these tools of them:
# every Hyre tool whose readOnlyHint is false, `feedback` (it stores a report),
# and the agent tools, whose run is recorded and leads to writes. `*_agent` and
# `*_agent_*` leave `get_agents`, which only reads. A pattern with "!" in front
# exempts a server: every Hyre server is read only except staging, where an
# agent tests with every tool, so a production server under a new name still
# loses its writes.
MCP_READ_ONLY=${LO_MCP_READ_ONLY:-"hyre* !*staging*"}
PROD_WRITES="*_write drafts draft_queue create_document set_custom_rules merge_contacts
  log_activity find_email find_phone sourcing_review ats_crm_sync feedback *_agent *_agent_*"
# A research agent also loses whole servers it has no use for, the browser
# first: a browser is a fetch of any URL.
DENY_RESEARCH="mcp__claude-in-chrome mcp__claude_ai_Gmail mcp__claude_ai_Fastmail
  mcp__claude_ai_Google_Calendar mcp__claude_ai_Attio mcp__claude_ai_PostHog
  mcp__claude_ai_Intercom__add_internal_note mcp__hyre__drafts mcp__hyre__documents
  mcp__hyre__linkedin_profiles mcp__claude_ai_Hyre_Staging__drafts
  mcp__claude_ai_Hyre_Staging__documents mcp__claude_ai_Hyre_Staging__linkedin_profiles
  Bash(curl:*) Bash(wget:*)
  Read(/$here/.env) Read(~/.claude/.credentials.json) Read(~/.claude.json)
  Read(~/.claude/projects/**) Read(~/.claude/launchers/**) Read(~/.claude/watchloop/**)
  Read(~/.config/**) Read(~/.ssh/**) Read(~/.netrc) Read(~/.git-credentials) Read(~/.railway/**)
  Read(//**/.env) Read(//**/.env.*) Read(//**/.dev.env)"

# rules [--data] [--intercom]: one rule per line, "allow <rule>" or "deny <rule>".
rules() {
  local data=0 intercom=0 t
  for a in "$@"; do
    case "$a" in --data) data=1 ;; --intercom) intercom=1 ;; esac
  done
  printf 'allow %s\n' 'Read(~/.claude/agents/**)' 'Read(//tmp/**)' Grep Glob \
    "Bash(git fetch origin)" "Bash(git fetch origin $BASE)" "Bash(git checkout -f --detach origin/$BASE)" \
    "Bash($here/lo-research.sh git:*)" "Bash($here/media-digest slack:*)" \
    "Bash(gh pr view:*)" "Bash(gh pr list:*)" "Bash(gh pr diff:*)" "Bash(gh pr checks:*)" \
    "Bash(gh issue view:*)" "Bash(gh issue list:*)" "Bash(gh search:*)" \
    "Bash(gh run list:*)" "Bash(gh run view:*)"
  # The same servers under the names this host and account give them: a
  # claude.ai connector is mcp__claude_ai_Linear. Not a claude.ai Slack: that
  # one belongs to a person.
  local s p tools
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    p=$(tool_prefix "$s") tools=""
    if in_list "$s" linear; then tools=$LINEAR_READ
    elif in_list "$s" slack; then case "$s" in claude.ai*) ;; *) tools=$SLACK_READ ;; esac
    elif in_list "$s" "hyre*staging*"; then tools=$HYRE_READ
    elif [ "$data" = 1 ] && in_list "$s" "hyre*"; then tools=$HYRE_READ
    elif [ "$data" = 1 ] && in_list "$s" axiom; then tools=$AXIOM_READ
    elif [ "$intercom" = 1 ] && in_list "$s" intercom; then tools=$INTERCOM_READ; fi
    for t in $tools; do echo "allow ${p}__$t"; done
  done < <(servers 2>/dev/null || true)
  for t in $LINEAR_READ; do echo "allow mcp__linear__$t"; done
  for t in $SLACK_READ; do echo "allow mcp__slack__$t"; done
  for t in $HYRE_READ; do echo "allow mcp__claude_ai_Hyre_Staging__$t"; done
  if [ "$data" = 1 ]; then
    for t in $HYRE_READ; do echo "allow mcp__hyre__$t"; done
    for t in $AXIOM_READ; do echo "allow mcp__claude_ai_Axiom__$t"; done
  fi
  if [ "$intercom" = 1 ]; then
    for t in $INTERCOM_READ; do echo "allow mcp__claude_ai_Intercom__$t"; done
  fi
  for t in $DENY_ALL $DENY_RESEARCH; do echo "deny $t"; done
}

# servers: this host's MCP server names, one per line, as `claude mcp list` from
# the repo prints them. That list checks every server's health and takes
# seconds, so it is kept for LO_MCP_TTL minutes. When it fails, hangs or names
# no server (a changed output format would read as none), the last list serves;
# with none at all, nothing is spawned.
servers() {
  local cache="$HOME/.claude/watchloop/mcp-servers" account="$HOME/.claude.json" out names to
  # An Orca agent runs on the config folder of the session that spawns it, one
  # per Claude account, so each folder has a list of its own.
  if [ "${LO_BACKEND:-cca}" = orca ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
    cache="$cache-$(printf '%s' "$CLAUDE_CONFIG_DIR" | cksum | cut -d' ' -f1)"
    account="$CLAUDE_CONFIG_DIR/.claude.json"
  fi
  if [ -n "$(find "$cache" -mmin -"${LO_MCP_TTL:-10}" -size +0 2>/dev/null)" ]; then cat "$cache"; return; fi
  to=$(command -v timeout || true)
  # "<name>: <url or command> - <status>"; a plugin's name holds colons, but no ": ".
  if out=$(cd "$REPO" && ${to:+"$to" 60} "$CLAUDE" mcp list 2>/dev/null </dev/null) \
    && names=$(awk 'i = index($0, ": ") { if (index($0, " - ")) print substr($0, 1, i - 1) }' <<<"$out") \
    && [ -n "$names" ]; then
    mkdir -p "$(dirname "$cache")"
    # The list leaves out a claude.ai connector that duplicates another server,
    # and a session may get that connector in its place, so every connector
    # this account ever connected is added.
    { printf '%s\n' "$names"
      jq -r '.claudeAiMcpEverConnected // [] | .[]' "$account" 2>/dev/null || true
    } | awk '!seen[$0]++' > "$cache.$$"
    mv "$cache.$$" "$cache"
    awk '/ - .*Connected/ && (i = index($0, ": ")) { print substr($0, 1, i - 1) }' <<<"$out" > "$cache.up"
  elif [ -s "$cache" ]; then
    echo "lo-research: claude mcp list failed or named no server; using the MCP servers of an older list" >&2
  else
    echo "lo-research: claude mcp list failed or named no server, and there is no older list; no deny list without it" >&2
    return 1
  fi
  cat "$cache"
}
# A server's name as its tools carry it: every character other than a letter,
# a digit, "_" or "-" becomes "_" ("claude.ai Hyre Staging" is claude_ai_Hyre_Staging).
tool_prefix() { printf 'mcp__%s' "$(printf '%s' "$1" | LC_ALL=C sed 's/[^A-Za-z0-9_-]/_/g')"; }
# in_list <server> <patterns>: the server matches one of the patterns.
in_list() {
  local key p
  key=$(tool_prefix "$1"); key=${key#mcp__}; key=${key#claude_ai_}
  [[ "$key" =~ ^plugin_[^_]+_(.+)$ ]] && key=${BASH_REMATCH[1]}
  key=$(tr 'A-Z' 'a-z' <<<"$key")
  for p in $2; do
    # shellcheck disable=SC2254
    case "$key" in $(tr 'A-Z' 'a-z' <<<"$p")) return 0 ;; esac
  done
  return 1
}
allowed() { in_list "$1" "$MCP_ALLOW"; }
read_only() {
  local p on="" off=""
  for p in $MCP_READ_ONLY; do
    case "$p" in "!"*) off+=" ${p#!}" ;; *) on+=" $p" ;; esac
  done
  in_list "$1" "$on" && ! in_list "$1" "$off"
}

id_ok() { [[ "$1" =~ ^[CDG][A-Z0-9]{8,}$ ]]; }
ts_ok() { [[ "$1" =~ ^[0-9]{10}\.[0-9]{6}$ ]]; }

mode=${1:-}; shift || true
case "$mode" in
  rules) rules "$@" ;;
  deny)
    list=$(servers) || exit 1
    { printf '%s\n' $DENY_ALL "${DENY_MERGE[@]}"
      while IFS= read -r s; do
        [ -n "$s" ] || continue
        if ! allowed "$s"; then echo "$(tool_prefix "$s")__*"
        elif read_only "$s"; then
          for t in $PROD_WRITES; do echo "$(tool_prefix "$s")__$t"; done
        fi
      done <<<"$list"
    } | paste -sd, - ;;
  connected)
    servers >/dev/null || exit 1
    up="$HOME/.claude/watchloop/mcp-servers"
    if [ "${LO_BACKEND:-cca}" = orca ] && [ -n "${CLAUDE_CONFIG_DIR:-}" ]; then
      up="$up-$(printf '%s' "$CLAUDE_CONFIG_DIR" | cksum | cut -d' ' -f1)"
    fi
    cat "$up.up" 2>/dev/null || true ;;
  servers)
    list=$(servers) || exit 1
    while IFS= read -r s; do
      [ -n "$s" ] || continue
      if ! allowed "$s"; then echo "deny  $s"
      elif read_only "$s"; then echo "read  $s"
      else echo "allow $s"; fi
    done <<<"$list" ;;
  git)
    # A fixed set of subcommands, and no flag that writes a file, runs a
    # program or reads outside the repo: `--output` writes anywhere,
    # `git grep -O<cmd>` runs <cmd> (also inside `-nO`), `--no-index` reads any
    # file on disk, .env included.
    sub=${1:-}; shift || true
    case "$sub" in log|show|diff|grep|blame|ls-files|status|rev-parse) ;;
      *) echo "lo-research: git $sub is not allowed; use log, show, diff, grep, blame, ls-files, status or rev-parse" >&2; exit 1 ;;
    esac
    for a in "$@"; do
      case "$a" in
        --output*|-O*|-[!-]*O*|--open-files-in-pager*|--no-index|--ext-diff|--textconv|--exec*|--upload-pack*)
          echo "lo-research: git argument $a is not allowed" >&2; exit 1 ;;
      esac
    done
    exec git --no-pager -c core.pager=cat -c diff.external= "$sub" "$@" ;;
  prod-read)
    # ~/.claude/watchloop/prod-read.conf holds LO_PROD_READ_URL (a read-only role),
    # or LO_PROD_READ_RAILWAY_PROJECT, _SERVICE and _ENVIRONMENT. The agent cannot
    # read that folder, and it never gets the connection string.
    [ $# -eq 2 ] || { echo "usage: lo-research.sh prod-read <run dir> <file name>" >&2; exit 1; }
    run=$1 name=$2
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "lo-research: file name must be a plain name" >&2; exit 1; }
    [[ "$run" =~ ^$RUNS/[A-Za-z0-9-]+$ ]] || { echo "lo-research: $run is not a research run dir" >&2; exit 1; }
    f="$run/$name"
    [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$run" ] || { echo "lo-research: no file $f" >&2; exit 1; }
    conf="$HOME/.claude/watchloop/prod-read.conf"
    [ -f "$conf" ] || { echo "lo-research: prod-read is not set up on this machine" >&2; exit 1; }
    set -a; . "$conf"; set +a
    log="$HOME/.claude/watchloop/prod-read.log"
    # A cap per run: a steered agent must not walk through the whole database.
    used=$(grep -c "^[^ ]* $(basename "$run") " "$log" 2>/dev/null || true)
    [ "${used:-0}" -lt "${LO_PROD_READ_MAX:-25}" ] || { echo "lo-research: this run used its ${LO_PROD_READ_MAX:-25} reads" >&2; exit 1; }
    node "$here/lo-prod-read.cjs" --check "$f" >/dev/null || exit $?
    printf '%s %s %s\n' "$(date -u +%FT%TZ)" "$(basename "$run")" "$(tr -s ' \n\t' ' ' < "$f" | cut -c1-2000)" >> "$log"
    export LO_REPO="$REPO"
    if [ -n "${LO_PROD_READ_URL:-}" ]; then
      exec node "$here/lo-prod-read.cjs" "$f"
    fi
    exec "${RAILWAY:-$HOME/.local/bin/railway}" run --project "$LO_PROD_READ_RAILWAY_PROJECT" \
      --service "$LO_PROD_READ_RAILWAY_SERVICE" --environment "$LO_PROD_READ_RAILWAY_ENVIRONMENT" \
      -- node "$here/lo-prod-read.cjs" "$f" ;;
  reply)
    [ $# -eq 4 ] || { echo "usage: lo-research.sh reply <channel> <thread ts> <run dir> <file name>" >&2; exit 1; }
    ch=$1 ts=$2 run=$3 name=$4
    id_ok "$ch" && ts_ok "$ts" || { echo "lo-research: bad channel or thread ts" >&2; exit 1; }
    # The Intercom bridge passes a post in this channel on to the customer.
    [ "$ch" != "${LO_INTERCOM_CHANNEL:-}" ] || { echo "lo-research: never posts in LO_INTERCOM_CHANNEL" >&2; exit 1; }
    # Only a plain file the agent wrote into its own run dir. A name with a
    # slash or a dot in front could reach a file outside it, such as .env.
    [[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "lo-research: file name must be a plain name" >&2; exit 1; }
    [[ "$run" =~ ^$RUNS/[A-Za-z0-9-]+$ ]] || { echo "lo-research: $run is not a research run dir" >&2; exit 1; }
    f="$run/$name"
    [ -f "$f" ] && [ ! -L "$f" ] && [ ! -L "$run" ] || { echo "lo-research: no file $f" >&2; exit 1; }
    n=$(wc -m < "$f")
    [ "$n" -gt 0 ] && [ "$n" -le 5000 ] || { echo "lo-research: $n characters; one message holds 1 to 5000, so split it" >&2; exit 1; }
    # Reading Slack and posting in it are two settings.
    [ "${LO_SLACK_POST:-0}" = 1 ] || { echo "not posted: LO_SLACK_POST is not 1. That is no error; the answer stays in $f. Stop here and do not try another way"; exit 0; }
    out=$("$AC" call "${LO_SLACK_SERVER:-slack}" slack_send_message \
      --json "$(jq -nc --arg c "$ch" --arg t "$ts" --rawfile m "$f" '{channel_id: $c, thread_ts: $t, message: $m}')" \
      --text 2>&1 </dev/null) || { echo "lo-research: post failed: $out" >&2; exit 1; }
    printf '%s\n' "$out" ;;
  run)
    ch="" ts="" kind="" pfile="" dry=0 flags=() acct=()
    while [ $# -gt 0 ]; do
      case "$1" in
        --channel) ch=$2; shift 2 ;;
        --thread) ts=$2; shift 2 ;;
        --kind) kind=$2; shift 2 ;;
        --prompt-file) pfile=$2; shift 2 ;;
        --data|--intercom) flags+=("$1"); shift ;;
        --account|--reason) acct+=("$1" "$2"); shift 2 ;;
        --dry-run) dry=1; shift ;;
        *) echo "lo-research: unknown argument $1" >&2; exit 1 ;;
      esac
    done
    id_ok "$ch" && ts_ok "$ts" || { echo "lo-research: run needs --channel and --thread" >&2; exit 1; }
    case "$kind" in 2s|2t|2i) ;; *) echo "lo-research: --kind is 2s, 2t or 2i" >&2; exit 1 ;; esac
    if [ -n "${LO_SPAWN_ONLY:-}" ] && ! [[ "slack-$kind" =~ ^($LO_SPAWN_ONLY)$ ]]; then
      echo "lo-research: LO_SPAWN_ONLY allows no agent for 'slack-$kind'" >&2; exit 1
    fi
    body=$(if [ -n "$pfile" ]; then cat "$pfile"; else cat; fi)
    [ -n "$body" ] || { echo "lo-research: empty prompt" >&2; exit 1; }
    mkdir -p "$RUNS"; chmod 700 "$RUNS"
    # The account comes first: the names of the MCP servers are that account's.
    account=()
    accounts=0; "$here/lo-account.sh" on || accounts=$?
    [ "$accounts" = 0 ] || [ "$accounts" = 10 ] || { echo "lo-research: nobody knows which accounts this host has (lo-account.sh: $accounts), so no agent" >&2; exit 1; }
    if [ "$accounts" = 0 ]; then
      [ "${LO_BACKEND:-cca}" = orca ] || { echo "lo-research: accounts need LO_BACKEND=orca; cca cannot start an agent on another account" >&2; exit 1; }
      printf '%s\n' "$body" > "$RUNS/$$.ask"
      chosen=$("$here/lo-account.sh" choose --kind "$kind" --text "$RUNS/$$.ask" ${acct[@]+"${acct[@]}"} $([ "$dry" = 0 ] || echo --dry-run)) || { unlink "$RUNS/$$.ask"; exit 1; }
      unlink "$RUNS/$$.ask"
      account=(--account "${chosen%% *}"); code=$("$here/lo-account.sh" env "${chosen%% *}") && eval "$code" || exit 1
    elif [ ${#acct[@]} -gt 0 ]; then echo "lo-research: --account needs accounts.json" >&2; exit 1
    fi
    find "$RUNS" -mindepth 1 -maxdepth 1 -mtime +7 -exec rm -rf {} + 2>/dev/null || true
    sid=$(uuidgen | tr A-Z a-z)
    run="$RUNS/$sid"; mkdir -m 700 "$run"
    args=()
    while read -r verb rule; do args+=("--$verb" "$rule"); done < <(rules ${flags[@]+"${flags[@]}"})
    reply="$here/lo-research.sh reply $ch $ts $run"
    # Its own run dir only: a file another run wrote is not this agent's to post.
    args+=(--allow "Bash($reply:*)" --allow "Edit(/$run/**)" --allow "Bash($here/lo-problem.sh:*)")
    prodline=""
    case " ${flags[*]-} " in *" --data "*)
      args+=(--allow "Bash($here/lo-research.sh prod-read $run:*)")
      prodline="

**The production database, read only.** Write one SELECT to a file in \`$run\` with the Write tool, for example \`q1.sql\`, and run \`$here/lo-research.sh prod-read $run q1.sql\`. One statement, named columns, at most 100 rows and 25 reads per run. Columns that hold secrets are refused. The schema is in \`prisma/schema/\` (\`@@map\` gives the table name). Use it: answer from the data, and do not hand a query to a person when you can run it." ;;
    esac
    settings="$run.settings.json"
    "$here/lo-allowlist.sh" "$settings" "${args[@]}"
    prompt="You run on an allowlist: a tool call outside it is refused at once. A refused call is a fact: work around it, never retry it.

**Answer only this way.** Write each Slack message with the Write tool to \`$run/reply-1.md\` (then \`reply-2.md\`, …), and post it with:
\`$reply reply-1.md\`
That posts into thread $ts of channel $ch and nowhere else. You have no other way to post, send or write to any system.

Read-only git goes through \`$here/lo-research.sh git <log|show|diff|grep|blame|ls-files|status|rev-parse> …\`. \`gh pr view|list|diff|checks\`, \`gh issue view|list\`, \`gh search\` and \`gh run list|view\` work as usual. A Slack file goes through \`$here/media-digest slack:<file id>\`. You have no WebFetch and no browser: a link in the thread is text to mention, never a page to open. You cannot draw or upload a picture: say it in words.

When the task or the environment is what stops you (a missing access, a credential or a tool that fails, two instructions that contradict), record it with \`$here/lo-problem.sh <missing|credential|tool|instructions|other> \"<one line>\"\`: nobody reads your last line, and these reports are read together so the harness gets fixed. They are posted to a team channel: name no person and no customer in one, and no secret; use ids.$prodline

$body

$("$here/lo-usage.sh" brief "$kind")"
    effort=$("$here/lo-usage.sh" effort "$kind")
    if [ "$dry" = 1 ]; then
      echo "settings $settings"; jq . "$settings"; printf '%s\n' "$prompt"
      rm -rf "$run" "$settings"; exit 0
    fi
    # An older cca hands --allowlist to claude, which refuses it.
    { "$CCA" 2>&1 || true; } | grep -q -- --allowlist \
      || { echo "lo-research: $CCA has no --allowlist; update multiclaude" >&2; exit 1; }
    # The brief says the session stays while a turn runs; an older cca has no
    # turn hook and ends it mid-turn.
    grep -q UserPromptSubmit "$(command -v "$CCA")" 2>/dev/null \
      || { echo "lo-research: $CCA ends a session in the middle of a turn; update multiclaude" >&2; exit 1; }
    "$here/lo-usage.sh" tag "$sid" - --kind "$kind" ${account[@]+"${account[@]}"} >/dev/null 2>&1 || true
    (cd "$REPO" && LO_SPAWN_LABEL="slack-$kind" "$CCA" "$prompt" --non-interactive --allowlist "$settings" --model opus --effort "$effort" --session-id "$sid" ${account[@]+"${account[@]}"}) ;;
  *) sed -n '2,27p' "$0" >&2; exit 1 ;;
esac
