#!/bin/bash
# lo-orca-git-hook.sh — the git hooks of an agent in an Orca worktree.
#
# A worktree shares its branches and stashes with LO_REPO, where people work.
# lo-orca-agent.sh links this file under every hook name in the run folder and
# points git there through the agent's own environment, so it holds for the
# agent's git commands and for nobody else's. It runs the repository's own hook
# of that name, and before that, for `reference-transaction`, it refuses
#
#   - to delete a branch this agent did not make while that branch has commits
#     on no remote, or to move it off them: `git checkout -B` would throw a
#     person's work away. A new commit on top of them is fine
#   - every change of the stash, which all worktrees share
#
# and, for `pre-push`, a push to the base branch or the default branch.
#
# Only in LO_REPO: a scratch repository of a test keeps its own branches. git
# runs this three times for each ref of a fetch, so that path starts no process.
#
# Own refs per agent would be simpler, but a folder with a .git of its own is a
# new repository to Claude Code, which asks whether to trust it, and nobody is
# there to answer.
set -u
run=${0%/*}/.. name=${0##*/}
# Is this the repository people work in? lo-orca-agent.sh wrote where its .git is.
common="" theirs=1
read -r common 2>/dev/null < "$run/common"
# git does not always set GIT_DIR here; it does start a hook at the top of the
# working tree, where .git is a folder, or a file that names one.
at=${GIT_DIR:-}
if [ -z "$at" ]; then
  if [ -f .git ]; then read -r _ at < .git; elif [ -d .git ]; then at=.git; fi
fi
if [ -n "$common" ] && [ -n "$at" ]; then
  up=""; [ ! -f "$at/commondir" ] || read -r up < "$at/commondir"
  case "$up" in "") up=$at ;; /*) ;; *) up=$at/$up ;; esac
  [ "$up" -ef "$common" ] || theirs=0
fi
input=""
if [ "$name" = reference-transaction ]; then
  while IFS= read -r line; do input+=$line$'\n'; done
  if [ "${1:-}" = prepared ] && [ "$theirs" = 1 ]; then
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
      # On top of what is there: nothing is lost. The branch stays the person's.
      [[ "$new" =~ $zero ]] || ! git merge-base --is-ancestor "$cur" "$new" 2>/dev/null || continue
      echo "watchloop: ${ref#refs/heads/} holds commits that are on no remote, and you did not make it. Leave it, and use another branch name, such as ${ref#refs/heads/}-2." >&2
      exit 1
    done <<<"$input"
  fi
fi
# A push straight to the base branch or the default one.
if [ "$name" = pre-push ]; then
  while IFS= read -r line; do input+=$line$'\n'; done
  if [ "$theirs" = 1 ]; then
    while read -r _ _ ref _; do
      [ -n "$ref" ] && grep -qxF -- "$ref" "$run/protected" 2>/dev/null || continue
      echo "watchloop: no agent pushes to ${ref#refs/heads/}. Push your own branch and open a pull request." >&2
      exit 1
    done <<<"$input"
  fi
fi
# The repository's own hook, as git would find it without this folder.
own=""
[ "$theirs" = 0 ] || [ -z "$common" ] || read -r own 2>/dev/null < "$run/own-hooks"
[ -n "$own" ] || own=$(env -u GIT_CONFIG_COUNT git rev-parse --git-path hooks 2>/dev/null)
own=$own/$name
[ -x "$own" ] || exit 0
if [ -n "$input" ]; then printf '%s' "$input" | "$own" "$@"; else exec "$own" "$@"; fi
