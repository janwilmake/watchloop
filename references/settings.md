# Settings, permissions and first-run setup

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

## Project settings

Per-user values live in `.env` beside this skill — copy `.env.example`. `gate.sh`
and every tick read it:

| `.env`                | called              | is                                         |
| --------------------- | ------------------- | ------------------------------------------ |
| `LO_REPO`             | `REPO`              | local checkout the agents clone from       |
| `LO_BASE`             | `BASE_BRANCH`       | branch to cut from and target (`dev`)      |
| `LO_TEAM`             | `TRACKER_TEAM`      | Linear team name                           |
| `LO_PREFIX`           | `TICKET_PREFIX`     | ticket id prefix, e.g. `PROJ`. Empty = `XXX`, a placeholder no real ticket carries: the gate names its state files with it, and `lo-spawn.sh` then knows no ticket |
| `LO_SPAWN_TICKET_RE`  | —                   | the ticket ids `lo-spawn.sh` knows, as an extended regex; empty = `<LO_PREFIX>-[0-9]+`, the prefix taken literally |
| `LO_TIER1` `LO_TIER2` | `ASSIGNEE_TIER_1/2` | preferred / fallback assignee. Only these are taken |
| `LO_TIER1_ID` `LO_TIER2_ID` | — | the same assignees by Linear user id. When set, the gate and the queue rebuild match the id, not the display name |
| `LO_ALLOW_UNASSIGNED` | `ALLOW_UNASSIGNED`  | `1` to also take unassigned tickets (default `0`) |
| `LO_ALLOW_BACKLOG`    | `ALLOW_BACKLOG`     | `1` to fall to `Backlog` when `Todo` is empty (default `0`) |
| `LO_OWNER`            | `OWNER`             | tag identifying this instance on the forge; required when two orchestrators share one repo |
| `LO_RAM_PER_AGENT`    | `RAM_PER_AGENT_GB`  | GB per agent (default `2.5`; raise it for a stack running Docker or a local DB) |
| `LO_BACKEND`          | —                   | what starts an agent: `cca` (default), or `orca` for an Orca worktree and terminal. Any other value starts nothing. See "Agents in Orca" in `references/spawning.md` |
| `LO_ORCA_BIN`         | —                   | the Orca CLI (default: `orca`, on Linux `orca-ide`) |
| `LO_ACCOUNTS`         | —                   | the file with the Claude accounts agents may run on (default `accounts.json` beside the scripts; no file = the account of the session). See "Claude accounts" in `references/spawning.md` |
| `LO_ACCOUNT_MAX_PCT`  | —                   | an account that used this percentage of its limit takes no work (default `95`) |
| `LO_SANDBOX_READ`     | —                   | more paths an agent on an account without a DPA may read, with a `:` between them (macOS). See "Claude accounts" in `references/spawning.md` |
| `LO_DPA_HOME`         | —                   | the folder of the DPA guard, with the organizations under a DPA (default `~/.hyre-dpa`) |
| `LO_CUSTOMER_TICKET_RE` | —                 | what marks a customer's own ticket, as a regular expression on the ticket's text; empty = a customer request, a source outside our own tools (Slack, email, Intercom and the like), or a `Source:` line that is not none or internal. An expression that is not valid stops every start |
| `LO_MERGE_ORDER_HOURS` | —                  | how long a recorded merge order holds (default `72`) |
| `LO_MAX_AGENTS`       | `MAX_AGENTS_CAP`    | ceiling on concurrent agents; `0` = unlimited (default `0`) |
| `LO_SPAWN_ONLY`       | none                | for a trial: an extended regular expression; an agent starts only for a target that matches it as a whole: a ticket id, a PR number, the name of a scheduled job, or `slack-2s`, `slack-2t`, `slack-2i` for research. Empty = every target |
| `LO_SLOT_SCAN`        | `SLOT_SCAN`         | agent slots to probe for liveness (default: what RAM allows, floor 8) |
| `LO_PR_LIMIT`         | `PR_LIMIT`          | most open PRs the gate reads (default `400`); `GATE-WARN` when it binds |
| `LO_PR_PAGE`          | `PR_PAGE`           | open PRs per board query (default `50`). GitHub ends a GraphQL query at ~10s; lower it when `GATE-ERROR` shows a 502/504 |
| `LO_PR_CACHE_MAX`     | `PR_CACHE_MAX`      | seconds the last good board stays usable while the forge cannot be read (default `7200`) |
| `LO_GATE_ERR_WAKE`    | `GATE_ERR_WAKE`     | failed board reads in a row before `FORGE-DOWN` (default `3`) |
| `LO_WAIT_INTERVAL`    | `WAIT_INTERVAL`     | seconds between probes while `gate.sh --wait` sleeps (default `60`) |
| `LO_WAIT_MAX`         | `WAIT_MAX`          | seconds `--wait` sleeps before it hands back to re-arm (default `2400`) |
| `LO_LOAD_FACTOR`      | `LOAD_FACTOR`       | no new agent while the 1-minute load is above cores × this (default `0.7`) |
| `LO_CI_PROOF`         | `CI_PROOF`          | name prefix of the check runs that prove the test workflow ran (default `Test (shard`; commit statuses never count). CI reads green only once every one of them has a result. A failed check or status that the base branch requires reads failing even before any proof check has finished |
| `LO_FEEDBACK_SINCE`   | `FEEDBACK_SINCE`    | nothing older is read as feedback          |
| `LO_FEEDBACK_LOGINS`  | `FEEDBACK_LOGINS`   | GitHub logins whose comments steer the loop; empty means the repo's owner, members and collaborators |
| `LO_FEEDBACK_READS`   | `FEEDBACK_READS`    | most changed loop PRs whose comments one probe reads (default `20`; 0 or a non-number means 20, with a note on stderr); PRs still holding an unanswered comment are read besides |
| `LO_GH_LOGIN`         | `SELF_LOGIN`        | the loop's own GitHub login (`name[bot]` for an app); empty = ask `gh api user`. Set it for a GitHub App token |
| `LO_ADOPT_AUTHORS`    | `ADOPT_AUTHORS`     | GitHub logins whose PRs the loop looks after without owning them (2e); empty = off |
| `LO_ADOPT_SINCE`      | `ADOPT_SINCE`       | ISO time; only PRs created after it are adopted (default empty: all) |
| `LO_SLACK`            | `SLACK_ON`          | `1` to watch Slack (default `0`). Needs a Claude Code MCP server named `slack` |
| `LO_SLACK_TICKET_EMAILS` | `SLACK_TICKET_EMAILS` | Slack account emails that may order a ticket. Empty means nobody |
| `LO_SLACK_DATA_EMAILS` | `SLACK_DATA_EMAILS` | Slack account emails that may ask for customer data, production included. Empty means nobody |
| `LO_SLACK_MERGE_EMAILS` | `SLACK_MERGE_EMAILS` | Slack account emails that may order a merge into the base branch. Empty means nobody |
| `LO_SLACK_POST` | — | `1` lets the loop post in Slack. Anything else (the default): with `LO_SLACK=1` it reads and posts nothing, and it reads only while the `lo-merge.sh guard` hook is in the settings of the session |
| `LO_SLACK_CATCHUP_SINCE` | — | UTC time, e.g. `2026-01-31T09:00:00Z`: go once through the Slack messages people wrote since then, before the watch was on (2s, "Catch up once"). Empty = off (default) |
| `LO_SLACK_AUTOWATCH_DAYS` | — | days a person's top-level channel message stays watched as a thread (default `3`; `0` = off) |
| `LO_SLACK_FULL_EVERY` | — | seconds between full Slack reads, one call per channel and open thread (default `1800`); between them one search per probe |
| `LO_SLACK_PEEK_EVERY` | — | seconds between Slack searches while the waiter sleeps (default `5`) |
| `LO_SLACK_SERVER`     | `SLACK_SERVER`      | name of the Claude Code MCP server the Slack watch reads (default `slack`) |
| `LO_SLACK_INTERVAL`   | `SLACK_INTERVAL`    | seconds between real Slack reads (default `300`) |
| `LO_SLACK_ADMIN_EMAILS` | `SLACK_ADMIN_EMAILS` | Slack account emails that may change the loop itself from a DM. Empty means nobody |
| `LO_SLACK_PROD_EMAILS` | `SLACK_PROD_EMAILS` | Slack account emails whose explicit order may cover a merge into the default branch or a production write. Empty means nobody. A production merge needs a person in this list beside a permissions file too. Set only from the Claude Code session |
| `LO_INBOX_EMAIL`      | `INBOX_EMAIL`       | the Hyre mailbox to watch (default empty: the inbox watch is off). Needs a Claude Code MCP server named `hyre` and the Slack watch |
| `LO_INBOX_USER_ID`    | `INBOX_USER_ID`     | that person's Hyre user id; adds their meetings and calls to the watch |
| `LO_INBOX_SLACK_USER` | `INBOX_SLACK_USER`  | the Slack user id that gets the DM |
| `LO_INBOX_SERVER`     | `INBOX_SERVER`      | name of the Claude Code MCP server the inbox watch reads (default: the one `LO_INBOX_EMAIL` needs) |
| `LO_INBOX_INTERVAL`   | `INBOX_INTERVAL`    | seconds between real inbox reads (default `120`) |
| `LO_SWEEP`            | `SWEEP_ON`          | `1` to sweep mail, messages and the calendar once an hour (default `0`) |
| `LO_SWEEP_EVERY`      | `SWEEP_EVERY`       | seconds between sweeps (default `3600`) |
| `LO_SCHEDULES` | `SCHEDULES_DIR` | the folder of scheduled jobs in the repo (default `.agents/schedules`), read from `origin/<LO_BASE>`; see 2r |
| `LO_SCHEDULES_FETCH` | — | seconds between two fetches of `origin/<LO_BASE>` for the jobs (default `900`) |
| `LO_BUDGET_WEEK` | — | USD at list price that `lo-usage.sh` counts as 100% of the week (default `7000`) |
| `LO_USAGE_WEEK_RESET` | — | when the plan's week resets, read off `/usage`, e.g. `mon 09:00`; empty = the last 7 days |
| `LO_KIND_BUDGET` | — | per agent kind, `<minutes>/<effort>/<verify\|quick>` overrides of the soft deadline, the `--effort` level and the pace, space separated, a field may be empty: `new=120/max merge=//quick` (defaults: Step 4) |
| `LO_USAGE_TIGHT_PCT` | — | at this week's usage percentage or above, every agent's brief says to finish quickly (default `85`) |
| `LO_WEEKLY_CHANNEL` | — | Slack channel id for the weekly report; empty = no report. Needs `LO_USAGE_WEEK_RESET` and `LO_SLACK=1` |
| `LO_SPAWN_PROMPT_ROOT` | — | `lo-spawn.sh` takes prompt files only from under this folder (default `/tmp/claude-<uid>`) |
| `LO_MCP_ALLOW` | — | the MCP servers a coding agent keeps, space separated, matched without case and without the `claude_ai_` or `plugin_<plugin>_` in front of the name; every other server of the host is denied whole (default `linear slack axiom hyre* intercom`). `lo-research.sh servers` shows what it allows |
| `LO_MCP_READ_ONLY` | — | the kept MCP servers that reach production, matched like `LO_MCP_ALLOW`: a coding agent reads them but loses their write tools; a pattern with `!` in front exempts a server (default `hyre* !*staging*`: every Hyre server except staging, which keeps every tool) |
| `LO_MCP_TTL` | — | minutes `lo-research.sh deny` keeps its list of the host's MCP servers before it asks `claude mcp list` again (default `10`) |
| `LO_SPAWN_STALE_MARKERS` | — | strings, space separated, that `lo-spawn.sh` refuses in a prompt besides its own (`@PR@`, `@TICKET@`, …) |
| `LO_INTERCOM_CHANNEL` `LO_INTERCOM_DISCUSSION` | — | the Slack channel where a bot posts each new Intercom conversation, and the channel where the loop opens one research thread per conversation (2t); empty = off |
| `LO_PERMISSIONS` | `PERMISSIONS_FILE` | the shared permissions file (default `<LO_REPO>/.agents/permissions.md`), read as merged on `origin/BASE_BRANCH` through `gate.sh --permissions`. When it exists, it replaces the five `LO_SLACK_*_EMAILS` lists; see "Permissions" below |

### Permissions

The format of `PERMISSIONS_FILE`. How to read it, and what each mode allows,
is in the Hard rules of `SKILL.md`.

```markdown
---
default: team                 # the mode of a person no key matches
modes:
  team: { gate: read }        # listen | read | full
  lead: { gate: full }
callers:                      # email, phone, or *@domain → mode
  tamas@example.com: lead
  "*@example.com": team
---
## team
Research answers. No customer data.
## lead
May order tickets and merges into the base branch. Production only on an explicit order.
## Never
A secret goes to nobody.
```

Fixed: `TRACKER` Linear MCP · `FORGE` GitHub (`gh`) · `AGENT_GUIDE` your repo's
`CLAUDE.md` · `READY_STATUS` `Todo`, then `Backlog` only when `ALLOW_BACKLOG=1` ·
`CLAIMED_STATUS` `In Progress` · `INVALID_LABEL` `invalid` · `REVIEW_COMMAND`
`/review <PR#>` · `DEV_SERVER` Vite on a free port 5200–5299 · `PROD_SURFACES`
never write · `QUEUE_CACHE` / `WORK_CACHE`
`~/.claude/watchloop/<PREFIX>-{queue,work}.json` · `MAX_AGENTS` =
`floor(ram / RAM_PER_AGENT_GB)`, or `min(MAX_AGENTS_CAP, that)` when the cap > 0.

- **Two orchestrators on one repo each need their own `LO_OWNER`** — the marker
  they write and match is `🌙 lo:<LO_OWNER>`, and it is the only thing that keeps
  each from adopting the other's PRs.
- **Precondition: the repo has its own `AGENT_GUIDE`.** The agent prompt below
  assumes it. Without one you get an unattended Opus agent on
  `--dangerously-skip-permissions` with almost no instructions. (A research
  agent runs on an allowlist; see `references/spawning.md`.)

- `agent-codemode` must be on `PATH` or at `~/.local/node/bin/agent-codemode`, or
  the gate skips Linear and says so in `notes`.
