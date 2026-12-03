# 🎼 watchloop

**Tickets in. Reviewed pull requests out. Nobody watching.**

A [Claude Code](https://claude.com/claude-code) skill that runs your Linear board
overnight and hands you a morning of pull requests to read.

![How it works: you write a ticket, the gate waits for free memory, agents write the code, a fresh agent reviews it, and you get a PR to read](./hero.svg)

![The nightly factory: a ticket flows in from Linear, through the gate, a coding agent that opens a full-bodied draft PR, and a fresh reviewing agent, and a reviewed ready PR flows out to GitHub — where the conversation lives, and your comment becomes tomorrow's ticket](./demo.gif)

## What makes it different

**The whole interface is two surfaces.** A ticket in Linear, and a comment on a
pull request. There is no chat window to steer, no label to remember, no plan to
approve inside the tracker. To change the direction of the work you comment on the
PR, and the loop reads it, answers it by name, and acts on it. That works on a
**merged** PR too, which is where it earns its keep: merge, note the follow-up work
the PR spotted but left out of scope, and the loop turns your note into the next
ticket by itself. Teammates can steer it the same way, on purpose.

**Draft means something.** A PR leaves draft only on evidence — a review, a fix
pass over that review, a screenshot when a user can see the change, no merge
conflict, and CI green on the head commit. It never leaves draft on an agent's
say-so. So what is not a draft in the morning is what is actually ready, and the
drafts are the pile you can ignore until you have time.

**Idle costs nothing.** Nothing runs until there is work. The gate probes
capacity, your open PRs and the Linear ready column every 60 seconds **in pure
shell** — no model call, no turn started. A night with an empty board costs
nothing at all, not "not much".

**It runs on your machine, on the Claude you already pay for.** No hosted sandbox,
no per-session credit, no repo access granted to a third party. That also means it
uses whatever the machine has: it measures free memory every probe and runs as many
agents as will really fit — one per `LO_RAM_PER_AGENT` gigabytes — so parallelism
is bounded by your laptop rather than by a plan.

**A person decides every merge.** Author and reviewer are the same model, so "no
blockers left" is evidence about care, not proof of correctness. The loop stops at
a reviewed, non-draft PR. It merges only when a person on the merge list
(`LO_SLACK_MERGE_EMAILS`) names that PR in Slack. The one standing order is the fix
of a small break of the base branch build: a type, lint or test failure with one
cause and no change a user sees. The loop never merges into the default branch.

## What it does, in order

1. **The gate blocks until there is work** — capacity, your PRs, the Linear ready
   column.
2. **An agent takes the ticket**, moves it to In Progress, branches, opens the
   draft PR before it writes any code, writes the code, tests it in a real browser,
   and stops.
3. **A second agent reviews that PR in a fresh context** — it has the diff, the
   ticket and your repo's agent guide, and none of the reasoning the author talked
   itself into. It logs the review as one entry in the PR's single log comment, makes exactly
   one fix pass over what it found, and corrects the PR body where the diff moved past it.
4. **The PR leaves draft on the five gates**, or stays a draft.
5. **Your comment re-opens any of it.** An unanswered comment on one of its PRs
   outranks every other kind of work on the next tick.
6. **Scheduled jobs run on time.** A job is a Markdown file in your repo,
   `.agents/schedules/<name>.md`: a cron line and an allowlist in its front
   matter, and the prompt below. The gate sees when one is due, and the loop
   starts one agent for it with those tools and no others. A weekly security
   check, a weekly cleanup: one file each, merged like any other change.

Every agent gets its own repo clone, Terminal window and **real Chrome**, which is
why front-end tickets work here: the screenshots on the PR come from driving the
actual screen, not from a headless guess.

The mechanics — the shell gate, and how the loop tells your comments from its own —
are in [`HOW-IT-WORKS.md`](./HOW-IT-WORKS.md). To drive the same flow from another
runtime (Archon, Warp Factories, GitHub Agentic Workflows), start at
[`checks/README.md`](./checks/README.md): the draft gates as one deterministic check.
[`TARGETS.md`](./TARGETS.md) compares the targets built from the flow,
capability by capability.

## Who this is for

People who already run coding agents locally and would rather spend a machine than
a per-seat credit. The install is honestly longer than "connect GitHub", and the
constraints are real:

- **macOS or Linux, and Claude only.** It drives Claude (Opus) agents through
  [`multiclaude`](https://github.com/janwilmake/multiclaude) and reads Linear
  through [`agent-codemode`](https://github.com/janwilmake/agent-codemode), which
  reads Claude Code's OAuth from the macOS Keychain, or from
  `~/.claude/.credentials.json` on Linux.
- **A Linux server has no real Chrome.** Its agents run in `screen` sessions
  without Claude in Chrome, so they test front-end work with headless Playwright.
- **One machine.** Parallelism caps at what one laptop's memory holds.
- **Coding agents run with `--dangerously-skip-permissions`.** They run
  unattended with permission prompts off, and without WebFetch, WebSearch or any
  send to a customer. That is the point, and it is also the risk — give the
  loop a repo where the worst an agent can do is open a bad PR. A research
  agent, which reads Slack, Intercom and mail, and a scheduled job run on an
  allowlist instead: `lo-research.sh` and `lo-schedule.sh` build it. Every
  coding agent starts through `lo-spawn.sh`, which adds the standing rules and
  refuses a malformed prompt. In Claude Code's auto mode, allow that one script
  in `~/.claude/settings.json`
  (`"permissions": {"allow": ["Bash(/home/<you>/.claude/skills/watchloop/lo-spawn.sh *)"]}`):
  the classifier refuses skipped-permissions spawns the user did not ask for in
  the chat. Put your project's own standing rules for agents in a git-ignored
  `spawn-guard.md` beside the script.
- **Your repo needs its own agent guide** (`CLAUDE.md`). The prompt handed to each
  agent is short *because* the guide supplies branching, local checks, the PR
  template, testing and security.

## Install and run

You also need `gh` (authenticated), `jq`, and the
[Linear MCP server](https://linear.app/docs/mcp) connected to the session that runs
the loop.

```bash
git clone https://github.com/janwilmake/watchloop.git \
  ~/.claude/skills/watchloop
cd ~/.claude/skills/watchloop
cp .env.example .env && $EDITOR .env
```

**Installed it before 15 Oct 2026, as `linear-orchestrator`?** Move both
folders, point the remote at the new name, and start it with `/watchloop`:

```bash
mv ~/.claude/skills/linear-orchestrator ~/.claude/skills/watchloop
mv ~/.claude/linear-orchestrator ~/.claude/watchloop
git -C ~/.claude/skills/watchloop remote set-url origin https://github.com/janwilmake/watchloop.git
```

Then start it from your repo:

```bash
cd /path/to/your/repo
claude --dangerously-skip-permissions
```

```
/watchloop
```

`status` reports what is running; `stop` ends the loop and lists the PRs it
produced.

## Run it on a Linux server

The loop also runs on a Linux server (tested on Ubuntu 24.04), which keeps it
running when the laptop sleeps. On the server:

- Install `git`, `gh`, `jq`, `screen`, Node and Claude Code, and log in to `gh`,
  Claude Code and the Linear MCP (`claude mcp login linear`) as the account the
  loop acts as. `agent-codemode` reads the Linear login from
  `~/.claude/.credentials.json`.
- Mark the agent slot folders `~/.claude/agents/agent-N` as trusted in
  `~/.claude.json`, and accept the Bypass Permissions warning once. Otherwise
  each new agent stops at a question nobody answers.
- Optional, for front-end work: Chrome on a virtual display (Xvfb), with the
  Claude extension signed in and x11vnc serving that display on localhost:5900.
  `cca` passes `--chrome` only when Chrome is installed; without it, agents test
  with headless Playwright.
- Start the loop in a `screen` session, so it outlives your ssh connection:
  `screen -dmS orchestrator bash -lc 'cd /path/to/repo && claude --dangerously-skip-permissions "/watchloop start"'`.

To watch it from a Mac or a Linux desktop, set `LO_REMOTE_HOST` (and, for the
browser view, `LO_REMOTE_VNC_PASSWORD_FILE`) in `.env` and run
`./watch-remote.sh`. It opens one terminal window per agent and the
orchestrator, adds windows for new agents, closes a window when its agent ends,
and opens a VNC view of the server's Chrome: Screen Sharing on a Mac; TigerVNC's
`vncviewer`, else Remmina, on Linux. On Linux, `LO_REMOTE_TERMINAL` picks the
terminal (for example `kitty` or `gnome-terminal --`); without it the script
takes the first one it finds. Ctrl-C, or `./watch-remote.sh stop`, closes every
view; the loop keeps running. Close a single window with the window manager,
never Ctrl-C: keys typed in a window reach that agent.

## Configure with `.env`, not the skill file

All the values that change per user live in **`.env`** beside `SKILL.md`. It is
gitignored, so your paths and names never reach the repo — which is what lets the
skill be a symlink to a checkout:

```bash
LO_REPO="/path/to/your/repo"   # local checkout the agents clone from
LO_BASE="dev"                  # base branch
LO_TEAM="Your Team"            # Linear team name
LO_PREFIX="ENG"                # ticket id prefix
LO_TIER1="Preferred Assignee"  # display name. ONLY these assignees are taken
LO_TIER2="Fallback Assignee"   # display name
LO_ALLOW_UNASSIGNED="0"        # 1 = also take unassigned tickets (default off)
LO_ALLOW_BACKLOG="0"           # 1 = fall to Backlog when Todo is empty (default off)
LO_OWNER=""                    # this instance's tag; required if two share a repo
LO_RAM_PER_AGENT="2.5"         # GB per agent (claude + vite + chrome)
LO_MAX_AGENTS="0"              # ceiling on concurrent agents; 0 = unlimited
LO_FEEDBACK_SINCE="2026-08-18T17:00:00Z"   # the day you installed this
```

`LO_RAM_PER_AGENT` is the one people get wrong: it is a divisor, not a threshold.
Every tick spawns `free memory / LO_RAM_PER_AGENT` agents — all of them, not one,
so the loop reaches full capacity on its first tick with work. `LO_MAX_AGENTS`
defaults to `0`, meaning memory is the only ceiling; set a positive number to
hold part of the machine back. The default divisor assumes one Claude session,
one dev server and one Chrome — a stack with Docker or a local database costs far
more, and the probe cannot detect that.

**What it takes is narrow on purpose.** Only tickets in `Todo` assigned to
`LO_TIER1` or `LO_TIER2`. Unassigned tickets and the `Backlog` column are each
one switch away (`LO_ALLOW_UNASSIGNED`, `LO_ALLOW_BACKLOG`) and both default to
off — a name on a ticket in a ready column is somebody deciding it is ready, and
that decision is the signal the loop runs on.

**Running two orchestrators against one repo** — say one per laptop — needs
`LO_OWNER` set to a different tag in each. Splitting by assignee separates them
on the tracker, but not on GitHub: every instance writes the same `🌙` marker,
and that marker is what decides which PRs a loop reviews, promotes and answers
comments on. With `LO_OWNER` the marker becomes `🌙 lo:<owner>` and the two stop
overlapping. Both instances must run this version for the split to hold — an
older one matches the bare marker and still adopts everything.

Both `gate.sh` and the tick read these, so there is nothing to edit inside
`SKILL.md`.

## The portable core (`flows/build/`)

`flows/build/` holds the part of `SKILL.md` that is true on any runtime: the
order of work, when a draft may leave draft, the one log comment, the claim,
and the briefs for the coding agents. `FLOW.md` is the overview. The three
skills in `flows/build/skills/` each install on their own.

Do not edit those files. `SKILL.md` stays the one source, and two tools keep
the copy honest. Both need Python 3 and git, nothing else.

- **`tools/extract-core`** reads `flows/build/extract.yaml` and writes the
  units. The spec picks the chunks of `SKILL.md` by anchor text, rewrites the
  runtime words, and adds the few texts a port needs that `SKILL.md` does not
  have, each marked as added. It stops when an anchor is gone, a rewrite no
  longer matches, a runtime word is left in a unit, a line of `SKILL.md` is
  neither core nor runtime, or a rule the units restate from `gate.sh` no
  longer matches the code there. `--check` writes nothing and exits 1 when a unit
  is out of date.
- **`tools/check-core`** runs the extraction, prints the coverage, validates
  each skill, and looks for private terms. Put those terms in
  `tools/private-terms.local`, which git ignores;
  `tools/private-terms.example` shows the format. On a branch that must not
  change the sources, `tools/check-core --against origin/main` also checks
  that `SKILL.md` and the other files the units come from are unchanged.

After a change to `SKILL.md`, run `tools/extract-core`, then
`tools/check-core`, and commit the units with it.
