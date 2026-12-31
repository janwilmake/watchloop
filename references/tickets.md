# Start a new ticket (2d)

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

**Linear's tools have new names.** This skill writes the old ones. When the
session lists `ListIssues` and not `list_issues`, use:

| here | now |
| --- | --- |
| `list_issues(team, state, …)` | `ListIssues` with `view: {type: "Team", teamId, facet: "active"}` (`"backlog"` for the backlog), `filter: {status: {$is: "Todo"}}` and `limit: 50`; a page with `hasMore` needs the next one |
| `get_issue(<id>)` | `RetrieveEntities` with `entities: [{type: "Issue", id}]` and `selectByType: {Issue: {description: true, status: true, assignee: true, project: true, gitBranchName: true, relations: true}}` |
| `save_issue` | `UpdateIssue`, or `CreateIssue` for a new one; both take ids, not names |

#### 2d — Start a new ticket

Only when every kind above it in the Step 2 order has nothing left to
dispatch: 2a (with 2s, 2t and 2i), 2b (with 2b2 and `RESTACK`), 2r, 2c and 2e.
An item that is listed but gets no agent does not hold 2d back: a PR whose
branch a live agent holds, a draft whose only gap is a red check past its two
tries (2b), an adopted PR held only by a check no code change clears (2e).
`QUEUE_CACHE`:

```json
{ "builtAt": "2026-08-13T02:14:07Z",
  "tickets": [ { "id": "XXX-431", "branch": "feature/xxx-431-fix-something" } ],
  "skipped": [ { "id": "XXX-432", "reason": "blocked by XXX-430, no PR yet" } ] }
```

`skipped` holds every ticket the rebuild dropped, under exactly that key. `gate.sh`
subtracts those ids from `TODO-CANDIDATES`. Under any other key, the waiter wakes
on every PR change around a ticket the loop will not take.

`Read` it and rebuild only when it is missing or `builtAt` is over 30 minutes
old. Otherwise take the first `slots` entries and read nothing from the tracker.
Fewer entries than slots is not a reason to rebuild. **An empty but fresh queue
means no eligible work — end the tick, do not double-check.** Remove entries as
you take them and write the file back **before** spawning.

**Rebuilding the queue**

```
list_issues(team: TRACKER_TEAM, state: READY_STATUS, includeArchived: false,
            fields: ["identifier","title","description","gitBranchName",
                     "priority","assignee","labels","updatedAt"])
```

`includeArchived` defaults to `true` — pass `false`, and drop any non-null
`archivedAt`. `state:` matches the status **type**, not the column name, so
filter to the exact column you meant.

Assignee tiers, strict, exhaust one before the next: `ASSIGNEE_TIER_1`, then
`ASSIGNEE_TIER_2`, then unassigned **only when `ALLOW_UNASSIGNED=1`**. Never take
a ticket assigned to anyone else. When `LO_TIER1_ID` or `LO_TIER2_ID` is set,
compare that tier by the ticket's `assigneeId` (add it to `fields`), never by
the name.

Then drop every ticket that:

- already appears in an open PR
  (`gh pr list --state open --base <BASE_BRANCH> --json headRefName,title`);
- is only a write to a `PROD_SURFACE`;
- needs an artifact no agent has — a design file, a customer decision, a
  credential, an unconnected account;
- is **blocked by** a ticket whose first PR does not exist yet. `list_issues`
  returns no relations, so read each survivor with
  `get_issue(<id>, includeRelations: true)`. A blocker counts as cleared when it
  is Done or Canceled, or as soon as its PR is open and its author agent has
  finished — the PR exists and no live agent slot holds its branch. **A draft is
  enough: do not wait for its review, its promotion or its merge.** A dropped
  ticket stays in Todo and is read again on the next rebuild.

**A ticket blocked by an open PR is a stack layer.** Cut it from that PR's head
branch instead of `BASE_BRANCH`, and tell the agent both in its prompt — the
checkout line and a line on merge order.

**Every layered PR is a GitHub stack, never a bare PR against another branch.**
The agent opens its draft against the lower layer's branch, then links the whole
chain with `gh stack link --remote origin --base <BASE_BRANCH> <bottom PR> …
<its own PR>` (the repo's `gh-stack` skill has the non-interactive commands).
**`--base <BASE_BRANCH>` is not optional:** without it `gh stack` roots the stack
on the repository's default branch and retargets the bottom PR to it — `main` on
a repo whose trunk is `dev` — and a PR inside a stack cannot be retargeted. The
only repair is `gh stack unstack <stack number>`, then `gh pr edit <bottom> --base
<BASE_BRANCH>`, then the link again with `--base`. After linking, confirm with
`gh pr view <bottom PR> --json baseRefName` that the bottom still targets
`BASE_BRANCH`. Layers of one parent can sit in Todo together and start one after the
other, each as soon as the layer below has its PR. When the lower layer's review
later adds fix commits, the layer above merges its base in again — a stack layer
behind its base is `RESTACK` / needs-mergeable work like any other.

A vague description is **fine to take**; deciding what it meant is the agent's
job. **A research ticket is work, not a skip** — the answer is the PR body, the
diff stays empty, and it stays a draft with `## Blocked on` naming the
decision owed and a numbered list of options to answer.

Order by priority (1 Urgent → 4 Low, 0 None last), then oldest `updatedAt`, and
write the whole list with a fresh `builtAt` — **even when nothing survives**.
Only when nothing survives and `ALLOW_BACKLOG=1`, run the same pass over
`Backlog` and append it after the `Todo` entries. Do not lower the bar to find work.
