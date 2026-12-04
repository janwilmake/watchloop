---
description: 'watchloop''s author: writes the code and opens the draft; never reviews it (stage rework). Dispatched by watchloop-router; never by a person''s event.'
on:
  workflow_dispatch:
    inputs:
      pr:
        description: 'the pull request'
        required: true
        type: 'string'
      head:
        description: 'the head sha the router classified'
        required: true
        type: 'string'
      key:
        description: 'the key of the router''s dispatch record'
        required: true
        type: 'string'
      slot:
        description: 'the number of the router''s dispatch record'
        required: true
        type: 'string'
      nonce:
        description: 'the nonce of the router''s dispatch record: the run''s name is unique to it'
        required: true
        type: 'string'
      request:
        description: 'the person''s words, verbatim, from the steward'
        required: true
        type: 'string'
      acks:
        description: 'the ids of the comments the request answers, space-separated, when the steward named them'
        required: false
        type: 'string'
      understood:
        description: 'the steward''s one line of what it understood of them'
        required: false
        type: 'string'
run-name: 'watchloop rework #${{ inputs.pr }} ${{ inputs.key }} [${{ inputs.slot }}] ${{ inputs.nonce }}'
permissions:
  contents: 'read'
  pull-requests: 'read'
  issues: 'read'
  checks: 'read'
  statuses: 'read'
  actions: 'read'
engine:
  id: 'claude'
  model: 'opus'
timeout-minutes: 45
concurrency:
  group: 'watchloop-pr-${{ inputs.pr }}'
  cancel-in-progress: false
  queue: 'max'
  job-discriminator: '${{ github.run_id }}'
network:
  allowed: ['defaults']
tools:
  edit: true
  bash: true
  github:
    toolsets: ['pull_requests', 'issues', 'repos']
    min-integrity: 'approved'
checkout:
  ref: '${{ needs.gate.outputs.branch }}'
  fetch-depth: 0
  pull-request: false
jobs:
  gate:
    runs-on: 'ubuntu-latest'
    timeout-minutes: 10
    permissions:
      contents: 'read'
    steps:
      - name: 'watchloop''s pinned scripts (this workflow''s own commit, not the PR)'
        uses: 'actions/checkout@v7'
        with:
          sparse-checkout: '.github/watchloop'
          persist-credentials: false
      - id: 'wltoken'
        name: 'the loop''s GitHub App token'
        uses: 'actions/create-github-app-token@v3'
        with:
          client-id: '${{ vars.WATCHLOOP_APP_CLIENT_ID }}'
          private-key: '${{ secrets.WATCHLOOP_APP_PRIVATE_KEY }}'
          owner: '${{ github.repository_owner }}'
          repositories: '${{ github.event.repository.name }}'
          permission-contents: 'read'
          permission-pull-requests: 'write'
          permission-issues: 'write'
          permission-checks: 'read'
          permission-statuses: 'read'
          permission-actions: 'read'
      - id: 'gate'
        name: 'the deterministic gate before the agent'
        env:
          GH_TOKEN: '${{ steps.wltoken.outputs.token }}'
          WL_REF: '${{ github.event.repository.default_branch }}'
          WL_RUN: '${{ github.run_id }}'
          PR: '${{ inputs.pr }}'
          HEAD_SHA: '${{ inputs.head }}'
          KEY: '${{ inputs.key }}'
          SLOT: '${{ inputs.slot }}'
          REQUEST: '${{ inputs.request }}'
          ACKS: '${{ inputs.acks }}'
          UNDERSTOOD: '${{ inputs.understood }}'
          LINEAR_API_KEY: '${{ secrets.LINEAR_API_KEY }}'
        run: 'bash .github/watchloop/wl gate rework "$PR" "$HEAD_SHA" >> "$GITHUB_OUTPUT"'
    outputs:
      go: '${{ steps.gate.outputs.go }}'
      redo: '${{ steps.gate.outputs.redo }}'
      why: '${{ steps.gate.outputs.why }}'
      evidence: '${{ steps.gate.outputs.evidence }}'
      branch: '${{ steps.gate.outputs.branch }}'
      ticket: '${{ steps.gate.outputs.ticket }}'
      request: '${{ steps.gate.outputs.request }}'
      asks: '${{ steps.gate.outputs.asks }}'
  agent:
    needs: ['gate']
    if: 'needs.gate.outputs.go == ''true'''
  safe_outputs:
    needs: ['gate']
  after:
    needs: ['gate', 'agent', 'safe_outputs', 'log_entry']
    detection-gate: 'status-only'
    if: 'always()'
    runs-on: 'ubuntu-latest'
    timeout-minutes: 10
    permissions:
      contents: 'read'
    steps:
      - name: 'watchloop''s pinned scripts (this workflow''s own commit, not the PR)'
        uses: 'actions/checkout@v7'
        with:
          sparse-checkout: '.github/watchloop'
          persist-credentials: false
      - id: 'wltoken'
        name: 'the loop''s GitHub App token'
        uses: 'actions/create-github-app-token@v3'
        with:
          client-id: '${{ vars.WATCHLOOP_APP_CLIENT_ID }}'
          private-key: '${{ secrets.WATCHLOOP_APP_PRIVATE_KEY }}'
          owner: '${{ github.repository_owner }}'
          repositories: '${{ github.event.repository.name }}'
          permission-contents: 'read'
          permission-pull-requests: 'write'
          permission-issues: 'write'
          permission-checks: 'read'
          permission-statuses: 'read'
          permission-actions: 'write'
      - name: 'back to the router: a stage that left no evidence holds the PR'
        env:
          GH_TOKEN: '${{ steps.wltoken.outputs.token }}'
          WL_REF: '${{ github.event.repository.default_branch }}'
          WL_RUN: '${{ github.run_id }}'
          PR: '${{ inputs.pr }}'
          TICKET: ''
          GO: '${{ needs.gate.outputs.go }}'
          GATE: '${{ needs.gate.result }}'
          REDO: '${{ needs.gate.outputs.redo }}'
          WHY: '${{ needs.gate.outputs.why }}'
          EVIDENCE: '${{ needs.gate.outputs.evidence }}'
          AGENT: '${{ needs.agent.result }}'
          WRITES: '${{ needs.safe_outputs.result }}'
          DETECTION: '${{ needs.detection.result }}'
        run: 'bash .github/watchloop/wl after rework "$PR" "$EVIDENCE" "$GO" "$REDO" "$AGENT" "$GATE" "$TICKET"'
safe-outputs:
  report-failure-as-issue: false
  report-incomplete:
    create-issue: false
  report-missing-tool:
    create-issue: false
  report-missing-data:
    create-issue: false
  threat-detection:
    continue-on-error: false
    report-as-issue: false
  push-to-pull-request-branch:
    target: '${{ inputs.pr }}'
    if-no-changes: 'ignore'
    protected-files:
      policy: 'blocked'
      exclude:
        - 'package.json'
        - 'package-lock.json'
        - 'npm-shrinkwrap.json'
        - 'yarn.lock'
        - 'pnpm-lock.yaml'
        - 'bun.lockb'
        - 'bunfig.toml'
        - 'deno.json'
        - 'deno.jsonc'
        - 'deno.lock'
        - 'go.mod'
        - 'go.sum'
        - 'requirements.txt'
        - 'Pipfile'
        - 'Pipfile.lock'
        - 'pyproject.toml'
        - 'setup.py'
        - 'setup.cfg'
        - 'uv.lock'
        - 'Gemfile'
        - 'Gemfile.lock'
        - 'pom.xml'
        - 'build.gradle'
        - 'build.gradle.kts'
        - 'settings.gradle'
        - 'settings.gradle.kts'
        - 'gradle.properties'
        - 'global.json'
        - 'NuGet.Config'
        - 'Directory.Packages.props'
        - 'mix.exs'
        - 'mix.lock'
        - 'stack.yaml'
        - 'stack.yaml.lock'
        - 'README.md'
        - 'CONTRIBUTING.md'
        - 'CODE_OF_CONDUCT.md'
  update-pull-request:
    target: '${{ inputs.pr }}'
    title: false
    body: true
    footer: false
  github-app:
    client-id: '${{ vars.WATCHLOOP_APP_CLIENT_ID }}'
    private-key: '${{ secrets.WATCHLOOP_APP_PRIVATE_KEY }}'
  jobs:
    log-entry:
      description: 'Append one entry to the PR''s log comment, the only way to write to the PR. Entries are written in the order of the calls, after the push.'
      runs-on: 'ubuntu-latest'
      needs: ['safe_outputs']
      if: 'needs.detection.outputs.detection_success == ''true'' && needs.safe_outputs.result == ''success'''
      permissions:
        contents: 'read'
      inputs:
        kind:
          description: 'the entry''s kind'
          required: true
          type: 'choice'
          options: ['rework', 'note']
        summary:
          description: 'one line, with the counts'
          required: true
          type: 'string'
        detail:
          description: 'markdown shown when the entry is expanded'
          required: true
          type: 'string'
          max-length: 40000
      steps:
        - name: 'watchloop''s pinned scripts (this workflow''s own commit, not the PR)'
          uses: 'actions/checkout@v7'
          with:
            sparse-checkout: '.github/watchloop'
            persist-credentials: false
        - id: 'wltoken'
          name: 'the loop''s GitHub App token'
          uses: 'actions/create-github-app-token@v3'
          with:
            client-id: '${{ vars.WATCHLOOP_APP_CLIENT_ID }}'
            private-key: '${{ secrets.WATCHLOOP_APP_PRIVATE_KEY }}'
            owner: '${{ github.repository_owner }}'
            repositories: '${{ github.event.repository.name }}'
            permission-contents: 'read'
            permission-pull-requests: 'write'
            permission-issues: 'write'
            permission-checks: 'read'
            permission-statuses: 'read'
        - name: 'through watchloop''s pinned scripts'
          env:
            GH_TOKEN: '${{ steps.wltoken.outputs.token }}'
            WL_REF: '${{ github.event.repository.default_branch }}'
            WL_RUN: '${{ github.run_id }}'
            PR: '${{ inputs.pr }}'
          run: 'bash .github/watchloop/wl from-output log-entry rework "$PR" "$GH_AW_AGENT_OUTPUT"'
---
<!-- generated by tools/build-target gh-aw from flows/build — edit those, not this file -->

# Rework: writes the code and opens the draft; never reviews it

Rework PR #${{ inputs.pr }} in `${{ github.repository }}`. A person asked for this; their words are below,
verbatim. That is the task: do what it asks, and nothing else.

The implement prompt below is yours too, with these changes, which win over it:

1. **Open with the task, not the ticket line**: "Rework PR #${{ inputs.pr }}
   (ticket `the ticket named on the PR body's first line`). A person asked for this:", then
   the person's words as a quote, then "That is the task: do what it
   asks, and nothing else."
2. **Check out the PR; cut no branch.** `gh pr checkout ${{ inputs.pr }}` replaces
   the `git checkout -f -B …` line. Never open a second PR.
3. **Drop "Open the draft PR before you write any code".** The PR
   exists: keep its marker and its body, and fix the body where the
   change moves past it.
4. **End with one log entry**,
   `log_entry ${{ inputs.pr }} rework "<one line>" <file>`: what changed, in
   which commit, and how it answers the person's words.
5. **It stays a draft**, and the agent does not review its own work,
   as in the implement prompt.

## In this runtime

- **You run in GitHub Actions, in gh-aw's sandbox, unattended.** Read GitHub
  through your `github` tools (read-only). `gh` has no token here, and `git`
  cannot fetch or push: every write happens after you end, through the
  safe-output tools named below, and only those. Where the text says to run
  `gh pr comment`, `gh pr edit`, `gh api` with a write, `git push`
  or the log writer, call the tool this section names for it instead; those
  commands fail here.
- **The PR's branch is checked out** in your workspace, with full history and
  `origin/main`: that is `gh pr checkout` done for you. Commit on it; your
  `push_to_pull_request_branch` tool pushes your commits to the PR after you end.
  Never rebase or rewrite a commit that is on the PR already.
- **The PR body**: `update_pull_request` with the whole new body replaces it;
  that is `gh pr edit --body-file` here. Keep the marker line as it is.
- **The log writer is your `log_entry` tool**, with `kind` (`rework`, `note`), a one-line
  `summary` and the markdown `detail`. Where the text above writes
  `log_entry ${{ inputs.pr }} <kind> "<summary>" <file>`, call the tool with that kind and
  summary and the file's text as `detail`. A job after you writes each entry
  into the PR's one log comment, in the order you called it, after your push.
  Write nothing to the PR any other way: no comment, no review, no reaction.
- **The ticket**, when the tracker could be read, is below the request.
- **No browser and no upload tool here.** You cannot capture or attach a
  screenshot; say so where the brief wants one.

## The person's words

```text
${{ needs.gate.outputs.request }}
```

## The ticket

```text
${{ needs.gate.outputs.ticket }}
```

## The implement prompt

Work ticket **`the ticket named on the PR body's first line`** end to end, unattended — read it in
Linear. Your checkout may be on another branch and carry uncommitted
files, so cut from a clean base:
`git fetch origin && git checkout -f -B <gitBranchName> origin/main`.
That `-f` is the one place you discard uncommitted changes despite the agent
guide — your copy is throwaway. Nobody is awake, so never stop to ask: where
the agent guide wants confirmation, **do not do it** — no merge, no push to
the base or the default branch, no write to production. Production steps go
in the Post-merge runbook.

Blockers do not stop you either. Decide what a careful colleague would defend
in the morning, prefer the cheapest option to reverse, and record the call in a
`## Decisions` section — the question, the choice, why, the alternative, the
cost to reverse.

**A Decision needs two or more real options.** Following an instruction is not
a decision, however deliberate it felt. An empty Decisions section is the
honest one on a ticket that specified everything. If a blocker is genuinely
undecidable — a missing credential, an unconnected account — ship what you have
with `## Blocked on` as the **first thing in the body**, never inside a
`<details>`; the PR stays a draft until a person answers it.

**A ticket that asks a question is answered in the PR body, not in code.** The
finding with its numbers, then a **numbered list of what to do next** — each
entry the work, its cost, what it would break — then `## Blocked on` asking the
reader to reply with a number. The diff stays empty; do not manufacture one.

**Open the draft PR before you write any code**, with one empty commit if you
need something to push. Its body: the marker line, whatever heading lines the
template puts first, then a collapsed `## Problem` — two or three sentences on
what is wrong, in the reader's terms, and the ticket link. Nothing else yet.
Then **keep the body current as you go** (`gh pr edit ${{ inputs.pr }} --body-file`); by
the time you stop it must satisfy the PR template and the repo's PR guidance.

**The body opens with the PR at a glance**, under the marker and above every
collapsed section — three things, nothing else:

1. **One line on merge order and related PRs**, linking them: `⚠️ Merge after
   #NNNN — it rewrites the file this deletes.` / `Related: #NNNN.` / `✅ Merges
   alone.` Nothing else surfaces this, so it is the one line that must be right.
2. **At most one screenshot**, the after shot from Solution, when a user can see
   the change. Nothing when they cannot.
3. **The collapsed sections, each with a summary in parentheses after its
   title** — the titles are the table now. Same headings, same order, on every
   PR:

| section | after the title |
| --- | --- |
| **Problem** | 1–5 words on what is wrong |
| **Solution** | 1–5 words on what changes |
| **Background** | nothing |
| **Tested by AI** | nothing |
| **Post-merge runbook** | 1–5 words, or `nothing` |
| **Decisions** | the count, `(N)` |
| **Out of scope & Suggestions** | the count, `(N)` |
| **Needs human verification** | `Nothing`, or 1–3 words naming it |
| **Risk / rollback** | `Low` / `Moderate` / `High`, plus at most 3 words |
| **Checklist** | nothing |

So: `<details><summary><b>Problem</b> (export drops the last row)</summary>`.
No table above the sections, no verdict paragraph, no row per risk — a reader
gets the PR from the merge line, the shot and the ten titles. Irreversible
parts, schema changes and what a user sees go in the Risk / rollback and
Solution bodies, and their titles say how bad.

Never use a file or line count as a risk proxy.

**It stays a draft** (`gh pr create --draft`) and you never take it out.

**The marker goes on the second line of the body, under the ticket link:**
`🌙 opened by the nightly orchestrator. Not seen by a human. Read the Decisions section before merging.`
Both want the first line and the ticket link wins, because the ticket is what a
reviewer judges the scope against. **`` is the literal value of
`OWNER`** — the dispatching tick substitutes it and passes the finished
string, because an agent cannot read that config and a placeholder left
unresolved is the same as no tag. Drop ` lo:` only when `OWNER` is
genuinely empty.

A PR without the tag is invisible to its own loop — not in its drafts, and not
in its feedback scan, so a reviewer's blocker goes unanswered. One with the
wrong tag gets reviewed by the wrong machine. The gate cannot tell a malformed
marker from another team's PR, so this failure is silent.

**The body ends with the loop's own footer, not the harness's.** Replace the
footer line the harness asks for with:
`🎼 Generated with [watchloop](https://github.com/janwilmake/watchloop) · [Session](<session URL>)`
— the session URL is the link the harness hands your session; when it gave
you none, drop the second half. Keep the harness's git trailers as they are.

**Never post a PR comment of your own.** Anything you have to say on the PR
is one entry in the loop's log comment, written with
`log_entry ${{ inputs.pr }} note "<one line>" <file>`.
The orchestrator answers an unmarked comment as if a person wrote it.

**Every section of the body is collapsed**, `## Decisions` included: a
`<details>` whose `<summary>` is the section name, with a blank line under it or
the markdown comes out raw. Only a `## Blocked on` notice stays open.

**Screenshots are not a section of their own** — the before shot goes in
**Problem**, the after shot in **Solution**, each beside the sentence it proves.
Drive the real screen in the browser. **Upload each shot as a
GitHub attachment**, one `user-attachments` link per file, and put the
links in the body: with the runtime's upload tool, or through the GitHub
web UI — open the PR, edit the body, drop the file in. Never
`git add` an image.

**Look at every image, video and voice recording** that the ticket, the PR or
the thread carries; never answer around one. Read an image directly. For a
video, a voice note or a Loom link, use the runtime's media tool to get its
frames and a transcript, and read them together. Say in one line when a file
could not be read (a private Loom, a file over 10 MB).

**Never leave a background process behind.** A load generator, a watcher or a
dev server you start must die before you stop. `jobs -p` is empty in a
non-interactive shell, so a cleanup built on it kills nothing: keep each pid as
you start it (`(while :; do :; done) & pids="$pids $!"`) and `kill $pids` in a
`trap ... EXIT`. Two runs have leaked ten busy loops each at 100% CPU, which
starves every other agent and stalls the loop for an hour.
Other agents are running dev servers, so take a free port.

**You do not review your own work and you do not fix a review.** Stop once the
draft PR is open and your commits are pushed. Do not run `REVIEW_COMMAND`, and do not
pre-empt it by re-reading your own diff for faults.

Leave the ticket In Progress and stop. **Never comment on the Linear ticket**:
Linear links your PR through the branch name, and anything the ticket got wrong
goes in the PR body's Decisions or Out of scope section.

**Then clean up, as the last thing you do:** close every browser window
and tab you opened, and stop the dev server.

---

Rules from the orchestrator (always apply, whatever the task above says):
- Never write to production: no production database writes, no production service variables, no production webhooks. Read production only read-only. Production steps go in the PR's post-merge runbook for a person.
- Never merge a PR, never push to main or the default branch, never force-push, never rebase a branch with an open PR. Leave every PR you open a draft, and never change the draft state of a PR you did not open: only the orchestrator promotes.
- Never touch .env files or print a secret.
- Never leave a background process behind.
- Nobody is awake: where the agent guide wants confirmation, do not do it; write it in the PR body instead.
