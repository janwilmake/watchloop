#!/usr/bin/env bash
# lo-sandbox.sh <run folder> <settings.json> — the read limits of an agent on an
# account without a DPA. lo-orca-agent.sh calls it in the agent's worktree and
# gives the result to `claude`; every other agent runs without it.
#
# All Claude accounts of a host share one session history, so without this such
# an agent could open the sessions of DPA work. It adds to <settings.json>:
#
#   - Claude Code reads nothing outside the worktree, the folders listed here
#     and its own files. This holds with skipped permissions too, for the file
#     tools, for a file the browser uploads, and for shell commands
#   - every shell command runs in Claude Code's sandbox: the same limits then
#     hold for whatever the command starts. No command can leave it, and claude
#     does not start when the sandbox cannot
#   - the history folders by name as well, so that an opened folder above them
#     never opens them
#
# A call that would ask is refused: nobody is there to answer.
# It prints the environment for the agent, for eval. LO_SANDBOX_READ names more
# folders the agent may read, with a `:` between them.
#
# Only macOS. On Linux each sandboxed command has a localhost of its own, so a
# test cannot reach the dev server of the command before it, and that is normal
# ticket work.
set -euo pipefail
die() { echo "lo-sandbox: $*" >&2; exit 1; }
run=${1:?usage: lo-sandbox.sh <run folder> <settings.json>} settings=${2:?no settings file}
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck disable=SC1091
. "$run/env"
[ "$(uname -s)" = Darwin ] || die "the sandbox for an account without a DPA works on macOS only. Use a DPA account"
# Claude Code sees whether there is a sandbox, not whether one can start: inside
# another sandbox it starts, and then every command fails.
sandbox-exec -p '(version 1)(allow default)(deny file-read* (subpath "/nonexistent"))' /usr/bin/true 2>/dev/null || die "the macOS sandbox cannot start here"
[ "$mode" = deny ] || die "an agent on an allowlist (research, a scheduled job, a merge order) runs on a DPA account only: the sandbox was never tried with one"
wt=$(pwd -P) home=$(cd "$HOME" && pwd -P)
# With one of these characters in its path Claude Code does not limit commands.
case "$wt" in *[]*?[]*) die "the path of the worktree has a * ? or [" ;; esac
case "$home/" in "$wt"/*) die "the worktree holds the home folder" ;; esac

# Its own temp folder: /tmp holds the logs and task output of every other agent.
alltmp=$(cd /tmp && pwd -P)
[ -s "$run/tmp" ] || mktemp -d "$alltmp/lo.XXXXXX" > "$run/tmp" || die "no temp folder"
tmp=$(cat "$run/tmp")
systmp=$(cd "$(getconf DARWIN_USER_TEMP_DIR)" && pwd -P) || die "no temp folder of the user"

# Where Claude Code keeps the long output of this session's own commands.
session=() low=$(printf '%s' "$sid" | tr 'A-Z' 'a-z') slug=$(printf '%s' "$wt" | tr -c 'A-Za-z0-9' '-')
for d in "$home/.claude" "${config:-$home/.claude}"; do session+=("$d/projects/$slug/$low" "$d/projects/$slug/$sid"); done
# Every config folder that can hold history: the user's own, Orca's profiles and
# those of accounts.json. A folder that is a link is named by both its paths.
history=()
name_history() {
  local d f real
  for d in "$@"; do
    [ -d "$d" ] || continue
    for f in projects transcripts history.jsonl file-history paste-cache plans tasks todos; do
      history+=("$d/$f")
      if [ -L "$d/$f" ]; then
        real=$(readlink "$d/$f"); [[ "$real" = /* ]] || real=$d/$real
        history+=("$real")
      fi
    done
  done
}
name_history "$home/.claude" "${config:-$home/.claude}" "$home/Library/Application Support/orca/claude-profiles"/*/home
accounts=${LO_ACCOUNTS:-$here/accounts.json}
if [ -s "$accounts" ]; then
  dirs=$(jq -r '.accounts[].configDir // empty' "$accounts") || die "$accounts cannot be read"
  while IFS= read -r d; do case "$d" in "") ;; "~"*) name_history "$home${d#\~}" ;; *) name_history "$d" ;; esac; done <<<"$dirs"
fi

# What ticket work reads outside the worktree: the packages of the checkout, the
# scripts of this skill by both paths, tools and their caches, and the logins of
# gh, git and npm. gh keeps its login in the keychain.
links=(); while IFS= read -r l; do [ -z "$l" ] || links+=("$repo/$l"); done < "$run/links"
skills=("$here"); for d in "$home/.claude/skills"/*; do [ ! "$d" -ef "$here" ] || skills+=("$d"); done
caches=(); for d in node prisma uv huggingface torch fontconfig gh ms-playwright pnpm yarn; do caches+=("$home/.cache/$d"); done
tools=(); for d in .nvm .npmrc .volta .fnm .asdf .bun .deno .cargo .rustup .pyenv .rbenv .yarn .tool-versions .config/gh .config/git .gitconfig \
  .local/bin .local/lib .local/node .local/share/claude .local/share/mise .local/share/fnm .local/share/uv .local/share/pnpm \
  .local/share/media-digest Library/pnpm Library/Keychains Library/Caches/ms-playwright .claude/watchloop/gh-login; do tools+=("$home/$d"); done
chrome=${GH_ATTACH_PROFILE:-$home/.config/google-chrome}   # gh-attach copies these
for d in "Local State" Default/Cookies Default/Preferences; do tools+=("$chrome/$d"); done
more=(); IFS=: read -r -a more <<<"${LO_SANDBOX_READ:-}"
# The scripts here run outside the sandbox, in the loop. No agent changes them.
own=(); for d in "$here"/* "$here/.env"; do [ "${d##*/}" = node_modules ] || own+=("$d"); done
# Commands may name these, as in `curl -o /dev/null`. Nothing there is changed.
system=(/usr /bin /sbin /etc /private/etc /System /Library)
problems=$home/.claude/watchloop/problems.jsonl

list() { [ $# = 0 ] && echo '[]' || jq -nc '$ARGS.positional | map(select(. != ""))' --args -- "$@"; }
work=$(list "$tmp" "${session[@]}" ${links[@]+"${links[@]}"})
jq --argjson work "$work" --argjson skills "$(list "${skills[@]}")" --argjson system "$(list "${system[@]}")" \
  --argjson read "$(list "${tools[@]}" "${caches[@]}" "$home/.npm" "$run" ${more[@]+"${more[@]}"})" \
  --argjson write "$(list "${caches[@]}" "$home/.npm" "$systmp" "$run/made" "$problems")" \
  --argjson history "$(list "${history[@]}" "$alltmp")" --argjson own "$(list "${own[@]}")" '
  .permissions.blockReadsOutsideWorkingDirectories = true
  | .permissions.denyInsteadOfPrompting = true
  | .permissions.additionalDirectories = ((.permissions.additionalDirectories // []) + $work + $skills + $system + ["/dev"])
  | .permissions.deny = ((.permissions.deny // []) + ["Bash(orca:*)", "Bash(orca-dev:*)", "ListAgents"] + ($own | map("Edit(/" + . + ")", "Edit(/" + . + "/**)")))
  | .sandbox = {enabled: true, failIfUnavailable: true, allowUnsandboxedCommands: false,
      enableWeakerNetworkIsolation: true, network: {allowLocalBinding: true},
      filesystem: {denyRead: $history, allowRead: ($read + $work + $skills),
        allowWrite: ($write + $work), denyWrite: ($own + $system + ["/usr/local", "/opt"])}}' "$settings" > "$run/limits.json" \
  && [ -s "$run/limits.json" ] || die "no settings"
# claude does not start on a settings file it cannot read, and says so.
cp "$run/limits.json" "$settings"
# A file to append to has to be there, or its folder would have to be open.
mkdir -p "${problems%/*}"; touch "$problems" "$run/made"
mkdir -p "${session[@]}"
printf 'export CLAUDE_CODE_TMPDIR=%q\n' "$tmp"
# What reaches Orca without a file: the agent has no use for it.
echo 'unset ORCA_PAIRING_CODE ORCA_REMOTE_PAIRING ORCA_MCP_TOKEN ORCA_AGENT_SESSION_SPAWN_TOKEN ORCA_ENVIRONMENT'
