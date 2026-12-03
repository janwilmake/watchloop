---
name: draft-gate
description: "Decide what a draft pull request needs next with a script, and mark it ready only at the head that was checked. Use in the gate and mark-ready stages."
---

# draft-gate

`scripts/draft-gate <owner>/<repo> <number>` prints one line of JSON:

| `state` | when |
| --- | --- |
| `skip` | the PR is closed or not a draft |
| `needs-review` | no comment starts with `<!-- draft-gate review sha=<head> blockers=<n> -->` for the current head |
| `waiting` | reviewed at the current head with 0 blockers, and a check is still running, or one failed |
| `ready` | reviewed at the current head with 0 blockers, and every check passed |
| `blocked` | a listed reviewer's review at the current head found blockers (`blockers=` more than 0): a new push needs a new review |
| `held` | the review just reported is not a listed reviewer's review at the current head (`--review`); a listed review at the current head does not say `blockers=<n>`; a marker at the current head comes from an owner, member or collaborator of the repository, or from an app, not in `reviewers`; 3 review comments since the head was pushed, none a listed review of it; or the listed reviewers already posted 10 reviews on the PR. `why` says which. A person looks |
| `unknown` | GitHub could not be read, or `reviewers` lists no login |

`--review <comment-url>`, right after a review, also checks the comment the
review reported: when it is not a review marker at the current head by a login
in `reviewers`, the state is `held`, whoever posted it. So a reviewer that
posts as an unlisted login, an app included, stops after one review.

Without `--review` the script still stops: a marker at the head by an app
not in `reviewers` holds, as a member's does, and so do 3 review comments
since the head was pushed (by listed reviewers, members or apps) when none is
a listed review of the head. The date of the head commit stands for the push;
one that is missing or later than now counts every review comment on the PR.
The script reads comments through the REST API, which says whether the
author is an app (`user.type` Bot); `gh pr view` does not.

`--ready <head>` checks again and runs `gh pr ready` only when the verdict is
still `ready` and the head is still `<head>`. A review that found blockers,
or does not say how many, is never `ready`, so it never marks the PR ready.

Anyone can write the marker in a comment, so the script counts it only when
the comment's author is listed in [`reviewers`](reviewers), one login per line.
Logins match as GitHub compares them: case is ignored, and nothing else.
`x` and `x[bot]` are different accounts, a person and an app: list an app
with its `[bot]` suffix, and a login ending in `[bot]` matches only an app
(`user.type` Bot), the same name without it only a person. A marker by anyone outside the
repository (not an owner, member or collaborator, and not an app) is ignored
altogether, so a stranger can neither pass the gate nor hold it. An app
counts against the PR because only an admin installs one.

The script and `reviewers` run from this skill's directory, which comes from the factory
definition, not from the pull request's checkout: a pull request cannot
change the rules that judge it. Find the directory from `WARP_SKILL_DIRS`.
