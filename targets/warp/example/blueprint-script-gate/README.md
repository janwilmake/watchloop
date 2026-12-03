# A script decides the transition

> Written for Warp's examples repository,
> [warp-factory-examples](https://github.com/warpdotdev/warp-factory-examples),
> as a contribution staged here: its relative links (such as
> `../../README.md#use-an-example`) point into that repository, not this one.

Route a draft pull request on facts a script reads from GitHub, not on the
foreman's judgement. When CI finishes on a labeled draft, the `gate` stage
runs [`draft-gate`](skills/draft-gate/scripts/draft-gate), which prints one
line of JSON. The transitions read its `state`: `needs-review` goes to
`review`, `ready` goes to `mark-ready`, and anything else ends the task.

The concept is where the decision lives. Transition conditions are prose
that the foreman evaluates. When they compare a field a script printed
(`gate reported state needs-review`) rather than describe the pull request
(`the PR looks reviewed`), the same pull request takes the same path every
time, and you can test the script without running an agent.

- [`factory.yaml`](factory.yaml) holds the three stages and their
  transitions. `review` returns to `gate` when it posted a comment, so a
  review is checked by the same script before anything else happens. A
  review that posted nothing ends the task.
- [`skills/draft-gate/`](skills/draft-gate/SKILL.md) holds the script. It
  runs from the factory definition, not from the pull request's checkout, so
  a pull request cannot edit the rules that judge it.
- `mark-ready` runs the script again with `--ready <head>`: the pull request
  leaves draft only if the verdict is still `ready` at the head `gate`
  checked. A push between the two stages leaves it a draft.
- The reviewer's comment starts with an HTML comment,
  `<!-- draft-gate review sha=<head> blockers=<n> -->`, which is how the
  script recognizes a review of the current head and what it found. A review
  with blockers ends the task at `blocked`, and one that does not say
  `blockers=` at `held`: neither is ever marked ready. A new push needs a new
  review. Anyone can write that line in a comment, so the script counts it
  only from a login in
  [`skills/draft-gate/reviewers`](skills/draft-gate/reviewers), with case
  ignored; `x` and `x[bot]` are different accounts. A marker at the head by an
  owner, member or collaborator, or by an app, not in the list makes the
  state `held`, not another review. So do 3 review comments since the head
  was pushed when none is a listed review of it, and 10 reviews by listed
  reviewers on one pull request: no loop runs without end, with or without
  `--review`. A stranger's marker is ignored: it can neither pass the gate
  nor hold it.

## Customize the example

- Confirm Blueprint availability and access for your team before attempting
  to run this example. Application and execution remain unverified.
- Copy this directory into a definition repository you control and follow the
  [repository setup instructions](../../README.md#use-an-example), including
  validation and application.
- Replace `acme/api-service` in `factory.yaml` (repository and both prompts)
  and in `automations/ci-finished/automation.md`.
- Replace `acme-reviewer` in `skills/draft-gate/reviewers` with the GitHub
  login the reviewer worker posts as (an app's login with its `[bot]`
  suffix: `x` and `x[bot]` are different accounts). Until it lists that login, the first review ends the task at
  `held`: `gate` checks the comment the review reported (`--review`), and
  `why` names the login it was posted as.
- Connect GitHub for that repository, and create the `factory-gated` label in
  it. Only drafts with that label start the automation.
- The automation sets `skip_bots: self` because GitHub Actions check suites
  have a bot sender; the default `all` would skip them.
- The `draft-gate` script needs `gh` and `jq`; the runner installs both.

## Try the paths

| Pull request | Expected path |
| --- | --- |
| A labeled draft, CI green, no review comment | `gate → review → gate`, then `waiting` or `mark-ready` |
| The same draft after a new push | `gate → review` again: the review is for an older head |
| A reviewed draft whose CI failed | `gate → end` (`waiting`) |
| A draft whose review at its head found blockers | `gate → end` (`blocked`), never `mark-ready` |
| A labeled draft with a marker comment at its head by a member not in `reviewers` | `gate → end` (`held`): that comment is not a review, and a new one would not be either |
| A labeled draft with a marker comment by someone outside the repository | as if it were not there |
| A labeled draft with a marker at its head by an app not in `reviewers` | `gate → end` (`held`), even when the review reported no comment URL |
| A labeled draft with 3 review comments since its last push, none a listed review of that head | `gate → end` (`held`) |
| A labeled draft that listed reviewers already reviewed 10 times | `gate → end` (`held`) |
| A labeled pull request that is not a draft | `gate → end` (`skip`) |

Inspect the stage history: the `gate` outputs must be the script's JSON
fields, unchanged. Parser acceptance does not prove any of these paths
executed.
