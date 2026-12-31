# Spawning agents, allowlists and scheduled jobs (Step 4, 2r)

Part of the watchloop skill. `SKILL.md` beside this folder is the core, and its
Step 4 says how every coding agent starts.

**In auto mode, allow the script once.** Claude Code's auto-mode classifier
refuses a skipped-permissions spawn that the user did not ask for in the chat
("Create Unsafe Agents"), and the loop's spawns are exactly that. One allow rule
in `~/.claude/settings.json` lets the guarded script through without allowing
`cca` in general: `"permissions": {"allow": ["Bash(<home>/.claude/skills/watchloop/lo-spawn.sh *)"]}`.
A person adds it; the orchestrator never edits its own permissions. A session
started with `--dangerously-skip-permissions` needs no rule.

The flags `lo-spawn.sh` passes:

```bash
cca "<prompt + standing rules + resource brief>" --effort "$(lo-usage.sh effort <kind>)" \
  --dangerously-skip-permissions \
  --disallowedTools="$(~/.claude/skills/watchloop/lo-research.sh deny)" \
  --non-interactive --model opus --session-id "$sid"
```

Every flag is load-bearing: nobody is awake to answer a prompt;
`--disallowedTools=` takes WebFetch, WebSearch, every send that reaches a
customer or posts in public, and every MCP server outside `LO_MCP_ALLOW` away
from an agent that reads a ticket a customer's words may have written (the `=`
is not optional: without it the flag eats the prompt). The sends are denied by
tool name under any server (`mcp__*__*send*`), the other servers under the
names this host gives them, read from `claude mcp list`: Claude Code matches a
rule against the tool name case for case, and one host calls a server
"claude.ai fastmail" where another says "claude.ai Fastmail". With no list of
servers, `lo-spawn.sh` starts no agent;
`--non-interactive` is what returns the slot to the pool; Opus for judgment;
`--effort` sets how hard the agent thinks, per kind, so no prompt has to ask
for effort in words. The resource brief, from `lo-usage.sh brief <kind>`, tells
the agent when it started, its soft deadline, the plan's usage from the last
tick, whether to finish quickly or use the time to verify, and how long `cca`
keeps the session open (`CCA_GRACE` after a turn ends with nothing running,
up to `CCA_MAX_BUSY` while its own background work runs). Research agents get
the same brief and effort from `lo-research.sh`. Both start no agent with a
`cca` whose watchdog ends a session in the middle of a turn (multiclaude
before its turn hooks): no prompt asks an agent to stay in the foreground any
more. Defaults per kind:

| kind | soft deadline | effort | pace |
| --- | --- | --- | --- |
| `new` | 90 min | xhigh | verify |
| `review`, `adopt-review` | 60 min | xhigh | verify |
| `fix`, `rework`, `merge`, `restack`, `runbook` | 45 min | high | verify |
| `followups` | 30 min | medium | quick |
| `merge-order` | 20 min | medium | quick |
| `after-merge` | 45 min | high | verify |
| `2s`, `2t`, `2i` | 20 min | high | verify |

`--session-id` and the tag are what put the agent's cost on its ticket in the
usage ledger; `lo-usage.sh` looks up the ticket's Linear project itself. Work on
an existing PR passes the ticket from its branch. A research agent (2s, 2t, 2i) is
tagged by `lo-research.sh` itself, with `-` as the ticket, so its cost shows as
"watchloop (slack research)". A failed tag never blocks the spawn.

**Work aimed at an existing PR gets a dispatch marker**, which `lo-spawn.sh`
writes for a numeric target (2a, 2b, 2c — a fresh ticket has no PR yet, and a
marker named after a ticket id breaks the gate): `~/.claude/watchloop/dispatched/<PR#>`
holds the slot `cca` took. The gate holds the PR while that slot's lock lives,
then empties the marker itself (an empty marker holds nothing) — no cleanup. A marker outlives its agent's work
when the slot is reused, so before typing into a running agent's screen, check
its clone's branch (`git -C "$(gate.sh --slot-dir N)" branch --show-current`).

**An allowlist instead of skipped permissions.** `cca --allowlist <settings.json>`
runs an agent with only the tools the file allows, in `dontAsk` mode: a call
outside the list is refused at once, never asked, so the agent cannot stall.
Build the file with
`~/.claude/skills/watchloop/lo-allowlist.sh <out.json> --allow RULE… --deny RULE…`
and pass `--allowlist <out.json>` in place of `--dangerously-skip-permissions`.
Scheduled jobs (2r) always run this way, and so does every research agent.

**A research agent (2s, 2t, 2i) never gets skipped permissions.** Its prompt
carries text from outside the team, so the allowlist, not the prompt, is what
limits it. One command, unsandboxed, from any directory, with the prompt on
stdin:

```bash
~/.claude/skills/watchloop/lo-research.sh run --channel <C…|D…> --thread <ts> \
  --kind <2s|2t|2i> [--data] [--intercom] <<'PROMPT'
<the research prompt, below>
PROMPT
```

It builds the allowlist, tags the session, and starts the agent. It prints the
slot as `cca` does: record it in `SLACK_CACHE`. `lo-research.sh rules [--data]
[--intercom]` prints the rules. What each kind gets:

| | 2s, no `--data` | 2s or 2i with `--data` | 2t (`--intercom --data`) |
| --- | --- | --- | --- |
| the repo copy and `/tmp`: Read, Grep, Glob, read-only `git` and `gh`, and a plain read-only command such as `ls` or `cat`, which Claude Code allows inside the Read paths by itself | yes | yes | yes |
| Linear, Slack and Hyre staging: the read tools | yes | yes | yes |
| Hyre production and Axiom: the read tools | no | yes | yes |
| The production database: `lo-research.sh prod-read`, one guarded SELECT in a read-only transaction | no | yes | yes |
| Intercom: the read tools | no | no | yes |
| a post: `lo-research.sh reply` into the one thread it answers | yes | yes | yes |
| WebFetch, WebSearch, a browser, `curl`; any other send or write; `.env` and credential files | no | no | no |

`--data` goes with an asker whose mode allows customer data; the agent then
has the tools, where before it had only a line in its prompt. The thread is
fixed in the allow rule of `reply`, so the agent cannot post anywhere else, and
`reply` refuses `LO_INTERCOM_CHANNEL` whatever the rule says. A Slack file is
read with `media-digest slack:<id>` only: a URL would be a fetch.

**Agents in Orca.** With `LO_BACKEND=orca`, `lo-spawn.sh`, `lo-research.sh` and
`lo-schedule.sh` start the agent through `lo-orca-spawn.sh` instead of `cca`: an
Orca worktree on `origin/<LO_BASE>` and an Orca terminal in it, with the same
flags, the same `~/.claude/agents/agent-N.lock`, and the same end of a session
(`CCA_GRACE`, `CCA_MAX_BUSY`). Nothing else in a tick changes. What differs:

- **It starts nothing without its limits.** An unknown flag, no deny list or
  allowlist, a repo whose folder Claude Code does not trust yet, or Orca not
  running: the call fails, and no agent runs.
- **Setup, once per host:** Orca runs and knows `LO_REPO`, and a person started
  `claude` in `LO_REPO` once and accepted the trust question.
- **Orca does not know the session**, so it shows no working or idle mark for
  the agent. A session it knows it restarts by itself when a person selects
  another account or changes an MCP server, and then without the deny list.
- **The folder** has the time in its name, so look it up:
  `gate.sh --slot-dir N` prints the folder of slot N, for `cca` too.
- **Files git ignores** (`.env` and the like) are copied from `LO_REPO`;
  `node_modules` is a link to it.
- **Branches and stashes are shared with `LO_REPO`**, where people work, so the
  agent's git runs through `lo-orca-git-hook.sh`: it refuses to delete a branch
  the agent did not make while that holds commits on no remote, or to move it
  off them, any change of the stash, and a push to the base branch or the
  default branch. A tool that stashes by itself, such as
  lint-staged in a pre-commit hook, therefore fails there. The repository's own hooks still run. This stops an
  accident, not an agent that sets out to get around it.
- **Each probe of the gate removes the finished worktrees**, only when nothing is
  uncommitted, every commit is on the remote and no copied file such as `.env`
  was changed. Any other is kept: the `notes`
  line says `kept worktree …` once, and so do `lo-problem.sh new` and the
  worktree's comment in Orca. Put it in the report. Never remove one with
  `--force`.

**Claude accounts.** With `accounts.json` beside the scripts
(`accounts.example.json` shows it; git ignores it), each agent runs on a named
Claude account, and `lo-account.sh` picks it. A host that never had that file
notices nothing. Once accounts were used, or when `LO_ACCOUNTS` names a file, a
missing file stops every start and the loop itself.
An account is under a DPA when its organization is in the list the DPA guard
hook uses (`~/.hyre-dpa/config.json`); its name proves nothing.

| kind | default account |
| --- | --- |
| `new`, `review`, `adopt-review`, `fix`, `rework`, `merge`, `restack`, `followups` | no DPA needed |
| `merge-order`, `runbook`, `after-merge`, research (`2s`, `2t`, `2i`), scheduled jobs (`2r`), any other kind | DPA |

- **These go to a DPA account whatever the default says, and no reason lifts it:**
  the ticket or PR ran on one before; its text or the prompt names an
  organization that requires a DPA; it cannot be read, or has an attachment, an
  image or a linked file; the list of those organizations is missing, empty or
  older than a day. When no organization requires a DPA, the owner says so with
  `"organizationsConfirmedEmpty": true` in `~/.hyre-dpa/config.json`. The loop
  never sets that.
- **A PR has the level of every ticket in its title, body and branch.** Those
  tickets are checked as well.
- **These go to a DPA account too, unless you give a reason:** a customer's own
  ticket, a PR that names no ticket, and a ticket or prompt written from a Slack
  message. The script knows the last one by the permalink, so put it in every
  ticket and prompt that comes from Slack.
- **To choose another account**, add `--account <dpa|no-dpa|name> --reason "<why>"`
  to `lo-spawn.sh`, `lo-research.sh run` or `lo-schedule.sh run`. The choice and
  the reason are kept in `~/.claude/watchloop/accounts/choices.jsonl`. Never
  write an organization's name in a reason; one that cannot be checked is not
  kept. A job file can hold `account:`.
- **Among the accounts allowed, the one with the most usage left gets the work.**
  Work that needs no DPA moves to a DPA account when no other takes work. DPA
  work never moves the other way: nothing starts.
- **A named account is used or refused, never replaced.**
- **An account takes no work** while another organization is signed in there, its
  login expired, it used `LO_ACCOUNT_MAX_PCT` percent (of the session, the week,
  or the week of the model the agent runs on), or it lacks an MCP login the work
  needs (Linear for a ticket, Linear and Slack for research, or what
  `needs` in `accounts.json` lists). `lo-problem.sh new` says so once: put it in
  the report, and leave the login to the user.
- **The login is checked three times**: before the start, in the terminal, and in
  the session before its first word.
- **A session opened again is checked too.** All accounts share the session
  history, so a person or Orca can open an agent's session on any account. The
  agent's folder has local settings that stop a DPA session on an account
  without a DPA, and any session of an agent that ran on an allowlist. For a
  session whose folder is gone, the user adds
  `<skill>/lo-account.sh guard session || exit 2` as a `UserPromptSubmit` hook in
  the settings of each account without a DPA.
- **An agent on an account without a DPA cannot read the shared history**, or
  anything else outside its worktree and a list of tools, caches and logins:
  not another worktree, `~/.claude`, Orca's data, `/tmp`, or another terminal or
  chat through `orca`. `lo-sandbox.sh` sets this in the agent's settings: Claude
  Code's own block for the file tools and browser uploads, and its sandbox for
  every command, with no way out of it. When the sandbox does not start, the
  agent does not either. `LO_SANDBOX_READ` (paths with a `:` between them) opens
  more. What such an agent does differently: it writes temp files in `$TMPDIR`,
  not `/tmp`; `git push -u` pushes but cannot store the upstream; a remote over SSH does not work (`~/.ssh` is closed), HTTPS does; `ps` and
  `osascript` do not run, so it opens no Chrome window of its own and resizes
  none. It still reads the temp folder macOS gives each user
  (`/var/folders/…/T`), what local MCP servers read for it, and whatever its
  logins reach on the network.
  Only on macOS, and never for an agent on an allowlist: those are refused there.
- **The watchloop's own session** runs on a DPA account, because the tick reads
  tickets and Slack; `orchestrator` in `accounts.json` names another choice.
- Accounts need `LO_BACKEND=orca`. `cca` cannot set one, so it refuses.

`lo-account.sh list` shows each account: DPA or not, its usage, whether it takes
work, its MCP logins and its running agents. The account is also in the terminal
title, in the worktree's comment and in the line `lo-spawn.sh` prints.

**A coding agent keeps skipped permissions, without the deny list's tools.** It
needs `npm`, `git push`, `gh` and a browser for its screenshots, and no
allowlist names those safely yet. It still loses WebFetch, WebSearch and the
customer-facing sends and the MCP servers it has no use for
(`--disallowedTools=` above). `curl` and the browser stay,
so this narrows the agent; it does not close it.

#### 2r — Run the due scheduled jobs

A scheduled job is a file `SCHEDULES_DIR/<name>.md` in the repo: YAML front
matter with `schedule` (cron), `timezone`, `late`, `model`, `permissions`
(`allow` and `deny`, in Claude Code rule syntax) and `outputs`, and the prompt
as the body. `lo-schedule.sh` reads the files from `origin/<BASE_BRANCH>`, never
from the working tree, so a job changes only through a merged PR. The gate asks
it every probe and prints `SCHEDULES-DUE` with the jobs whose run time has come
and whose `late` window is still open.

For each entry, while slots last, run **one** command, unsandboxed, from any
directory:

```bash
~/.claude/skills/watchloop/lo-schedule.sh run <name>
```

It does the whole dispatch in shell: it checks again that the job is due, writes
the run as started (so no later check starts it again), builds an allowlist
settings file from the job's `permissions`, tags the session in the usage ledger
(`--kind 2r`), and starts one `cca` agent with `--non-interactive --allowlist`
in place of `--dangerously-skip-permissions`. The prompt is the job's body with
a fixed opening; never write one of your own. Its last command is
`lo-schedule.sh done <name> "<one line>"`, the one rule the loop adds to the
allowlist.

A run whose `late` window closed before a slot was free is not started: the job
waits for its next run time. A job file that does not parse never runs; its
error shows on the gate's `notes` line. `lo-schedule.sh list` shows each job,
its next run, and how its last run ended. `lo-schedule.sh run <name> --force`
starts a run now, outside the schedule. Use it only on a person's order.

**Never start a scheduled job with `--dangerously-skip-permissions`**, and
never widen its rules: the allowlist is what a person reviewed when the job was
merged. A job that needs a tool it lacks gets it through a PR to its file.
