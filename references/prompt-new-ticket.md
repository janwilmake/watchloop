# The prompt of a new agent

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

## The agent prompt

**Say only what the agent cannot get for itself.** It boots in a full copy of
`REPO`, so `AGENT_GUIDE` loads on its own and it has every MCP server this
session has. It fetches the ticket itself: pass the identifier and
`gitBranchName` verbatim, never the description, title or URL. Restating a rule
it already has overrides what it correctly knew.

> Work ticket **`<TICKET_PREFIX>-###`** end to end, unattended — read it in
> Linear. You boot in a folder of your own, which may be on
> another branch and carry uncommitted files, so cut from a clean base:
> `git fetch origin && git checkout -f -B <gitBranchName> origin/<BASE_BRANCH>`.
> That `-f` is the one place you discard uncommitted changes despite CLAUDE.md —
> the files are yours alone, but branches and stashes may be shared with a
> person's checkout. When git refuses that branch, because it holds commits that
> are on no remote or is checked out elsewhere, use `<gitBranchName>-2` and say so
> in the PR. Never use `git stash`. Nobody is awake, so never stop to ask: where CLAUDE.md
> wants confirmation, **do not do it** — no merge, no push to `dev`/`main`, no
> write to production. Production steps go in the Post-merge runbook.
>
> Blockers do not stop you either. Decide what a careful colleague would defend
> in the morning, prefer the cheapest option to reverse, and record the call in a
> `## Decisions` section — the question, the choice, why, the alternative, the
> cost to reverse.
>
> **A Decision needs two or more real options.** Following an instruction is not
> a decision, however deliberate it felt. An empty Decisions section is the
> honest one on a ticket that specified everything. If a blocker is genuinely
> undecidable — a missing credential, an unconnected account — ship what you have
> with `## Blocked on` as the **first thing in the body**, never inside a
> `<details>`; the PR stays a draft until a person answers it.
>
> **A ticket that asks a question is answered in the PR body, not in code.** The
> finding with its numbers, then a **numbered list of what to do next** — each
> entry the work, its cost, what it would break — then `## Blocked on` asking the
> reader to reply with a number. The diff stays empty; do not manufacture one.
>
> **Open the draft PR before you write any code**, with one empty commit if you
> need something to push. Its body: the marker line, whatever heading lines the
> template puts first, then a collapsed `## Problem` — two or three sentences on
> what is wrong, in the reader's terms, and the ticket link. Nothing else yet.
> Then **keep the body current as you go** (`gh pr edit <PR#> --body-file`); by
> the time you stop it must satisfy the PR template and the repo's PR skills.
>
> **The body opens with the PR at a glance**, under the marker and above every
> collapsed section — three things, nothing else:
>
> 1. **One line on merge order and related PRs**, linking them: `⚠️ Merge after
>    #NNNN — it rewrites the file this deletes.` / `Related: #NNNN.` / `✅ Merges
>    alone.` Nothing else surfaces this, so it is the one line that must be right.
> 2. **At most one screenshot**, the after shot from Solution, when a user can see
>    the change. Nothing when they cannot.
> 3. **The collapsed sections, each with a summary in parentheses after its
>    title** — the titles are the table now. Same headings, same order, on every
>    PR:
>
> | section | after the title |
> | --- | --- |
> | **Problem** | 1–5 words on what is wrong |
> | **Solution** | 1–5 words on what changes |
> | **Background** | nothing |
> | **Tested by AI** | nothing |
> | **Post-merge runbook** | 1–5 words, or `nothing` |
> | **Decisions** | the count, `(N)` |
> | **Out of scope & Suggestions** | the count, `(N)` |
> | **Needs human verification** | `Nothing`, or 1–3 words naming it |
> | **Risk / rollback** | `Low` / `Moderate` / `High`, plus at most 3 words |
> | **Checklist** | nothing |
>
> So: `<details><summary><b>Problem</b> (note-taker calls name the recruiter)</summary>`.
> No table above the sections, no verdict paragraph, no row per risk — a reader
> gets the PR from the merge line, the shot and the ten titles. Irreversible
> parts, schema changes and what a user sees go in the Risk / rollback and
> Solution bodies, and their titles say how bad.
>
> Never use a file or line count as a risk proxy.
>
> **It stays a draft** (`gh pr create --draft`) and you never take it out.
>
> **The marker goes on the second line of the body, under the ticket link:**
> `🌙 lo:<OWNER> opened by the nightly orchestrator. Not seen by a human. Read the Decisions section before merging.`
> Both want the first line and the ticket link wins, because the ticket is what a
> reviewer judges the scope against. **`<OWNER>` is the literal value of
> `LO_OWNER`** — the dispatching tick substitutes it and passes the finished
> string, because an agent cannot read that config and a placeholder left
> unresolved is the same as no tag. Drop ` lo:<OWNER>` only when `LO_OWNER` is
> genuinely empty.
>
> A PR without the tag is invisible to its own loop — not in its drafts, and not
> in its feedback scan, so a reviewer's blocker goes unanswered. One with the
> wrong tag gets reviewed by the wrong machine. The gate cannot tell a malformed
> marker from another team's PR, so this failure is silent.
>
> **The body ends with the loop's own footer, not the harness's.** Replace the
> `🤖 Generated with [Claude Code](…)` line the harness asks for with:
> `🎼 Generated with [watchloop](https://github.com/janwilmake/watchloop) · [Claude Session](<session URL>)`
> — the session URL is the `https://claude.ai/code/session_…` link the harness
> hands your session; when it gave you none, drop the second half. Keep the
> `Claude-Session:` git trailer as it is.
>
>
> **Never post a PR comment of your own.** Anything you have to say on the PR
> is one entry in the loop's log comment, written with
> `~/.claude/skills/watchloop/lo-log.sh <PR#> note "<one line>" <file>`.
> The orchestrator answers an unmarked comment as if a person wrote it.
>
> **Every section of the body is collapsed**, `## Decisions` included: a
> `<details>` whose `<summary>` is the section name, with a blank line under it or
> the markdown comes out raw. Only a `## Blocked on` notice stays open.
>
> **Screenshots are not a section of their own** — the before shot goes in
> **Problem**, the after shot in **Solution**, each beside the sentence it proves.
> Drive the real screen in the browser. **Upload with
> `~/.claude/skills/watchloop/gh-attach <owner/repo> <PR#> <file>...`**:
> it prints one `user-attachments` link per file and posts nothing; put the
> links in the body. It reuses the GitHub login of the desktop Chrome on the
> machine, so that Chrome must be signed in once. Without `gh-attach`, upload
> through the GitHub web UI: open the PR, edit the body, drop the file in. Never
> `git add` an image.
>
> Do not run `npm install` — `node_modules` is a symlink to the real checkout.
>
> **Look at every image, video and voice recording** that the ticket, the PR or
> the thread carries; never answer around one. Read an image directly. For a
> video, a voice note or a Loom link, run
> `~/.claude/skills/watchloop/media-digest <file | url | slack:FILEID>`:
> it writes one sheet of up to 20 frames with their times, the same frames at
> full size, and a transcript with timestamps in the language that is spoken.
> Read the sheet and the transcript together, and open a single frame when the
> text on the sheet is too small. Say in one line when a file could not be read
> (a private Loom, a file over 10 MB).
>
> **Never leave a background process behind.** A load generator, a watcher or a
> dev server you start must die before you stop. `jobs -p` is empty in a
> non-interactive shell, so a cleanup built on it kills nothing: keep each pid as
> you start it (`(while :; do :; done) & pids="$pids $!"`) and `kill $pids` in a
> `trap ... EXIT`. Two runs have leaked ten busy loops each at 100% CPU, which
> starves every other agent and stalls the loop for an hour.
> Other agents are running dev servers, so take a free port in 5200–5299 and
> point `VITE_BASE_URL` at it.
>
> **No Claude in Chrome tools?** You run on a Linux server. Test in the browser
> with headless Playwright instead, and skip the next paragraph.
>
> **Open your own Chrome window before your first browser call, or resize
> nothing.** `resize_window` acts on the whole window, so resizing from a tab in
> the user's window squashes every tab they have open. Open one and keep the id:
> `osascript -e 'tell application "Google Chrome" to activate' -e 'tell
> application "Google Chrome" to id of (make new window)'`, then `tabs_context_mcp`
> with `createIfEmpty: true` puts your group in it. That placement only works
> while no group exists, so it must be your first browser call; otherwise close
> every tab of the group with `tabs_close_mcp` and create it again. Confirm with
> `get id of every tab of window id <id>` before you resize. If you did not open a
> window, never call `resize_window`.
>
> **You do not review your own work and you do not fix a review.** Stop once the
> draft PR is open and your commits are pushed. Do not run `/review`, and do not
> pre-empt it by re-reading your own diff for faults.
>
> Leave the ticket In Progress and stop. **Never comment on the Linear ticket**:
> Linear links your PR through the branch name, and anything the ticket got wrong
> goes in the PR body's Decisions or Out of scope section.
>
> **Then clean up, as the last thing you do:** close the window you opened
> (`close window id <id>`), close every tab you opened outside it with
> `tabs_close_mcp` — nobody else can, tabs are scoped to your MCP session — read
> back the `bounds` of any window you did not open and restore anything that
> changed, and stop the dev server.
