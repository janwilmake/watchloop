#!/usr/bin/env bash
# lo-orca-git-hook.sh — the git hooks of an agent in an Orca worktree.
#
# A worktree shares its branches and stashes with LO_REPO, where people work.
# lo-orca-agent.sh links this file under every hook name in the run folder and
# points git there through the agent's own environment, so it holds for the
# agent's git commands and for nobody else's. It runs the repository's own hook
# of that name, and before that, for `reference-transaction`, it refuses
#
#   - to move or delete a branch this agent did not make while that branch has
#     commits on no remote: `git checkout -B` would throw a person's work away
#   - every change of the stash, which all worktrees share
#
# Own refs per agent would be simpler, but a folder with a .git of its own is a
# new repository to Claude Code, which asks whether to trust it, and nobody is
# there to answer.
set -u
run=$(cd "$(dirname "$0")/.." && pwd) name=$(basename "$0")
input=""
if [ "$name" = reference-transaction ]; then
  input=$(cat)
  if [ "${1:-}" = prepared ]; then
    zero='^0+$'
    while read -r _ new ref; do
      case "$ref" in
        refs/stash)
          echo "watchloop: the stash is shared with the main checkout. Set work aside in a commit on your own branch." >&2
          exit 1 ;;
        refs/heads/*) ;;
        *) continue ;;
      esac
      cur=$(git rev-parse -q --verify "$ref^{commit}" 2>/dev/null) || cur=""
      if [ -z "$cur" ]; then
        [[ "$new" =~ $zero ]] || printf '%s\n' "$ref" >> "$run/made"
        continue
      fi
      ! grep -qxF -- "$ref" "$run/made" 2>/dev/null || continue
      [ "$new" != "$cur" ] || continue
      # A git that cannot answer counts as unpushed work.
      if ahead=$(git rev-list -n 1 "$cur" --not --remotes 2>/dev/null) && [ -z "$ahead" ]; then
        [[ "$new" =~ $zero ]] || printf '%s\n' "$ref" >> "$run/made"
        continue
      fi
      echo "watchloop: ${ref#refs/heads/} holds commits that are on no remote, and you did not make it. Leave it, and use another branch name, such as ${ref#refs/heads/}-2." >&2
      exit 1
    done <<<"$input"
  fi
fi
# The repository's own hook, as git would find it without this folder.
own=$(env -u GIT_CONFIG_COUNT git rev-parse --git-path hooks 2>/dev/null)/$name
[ -x "$own" ] || exit 0
if [ "$name" = reference-transaction ]; then "$own" "$@" <<<"$input"; else exec "$own" "$@"; fi
