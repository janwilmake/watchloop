#!/usr/bin/env bash
# setup.sh <sandbox-dir> <classify-checks-dir> — build the Archon sandbox the
# end-to-end test runs in. No gh or git call in it reaches GitHub, and no
# tracker call a tracker (an agent's own curl is not blocked):
#
#   origin.git     a bare repository standing in for github.com/acme/widgets;
#                  git rewrites that URL (and every other github.com URL, to a
#                  path that does not exist) through the sandbox's own gitconfig
#   work/          the project checkout Archon is registered on, with the pack
#                  in .archon/workflows/watchloop-build and its settings
#   tracker/       the markdown tracker, one ready ticket ENG-42
#   core/          the pinned core the pack's `core_dir` names: lo-log.sh and
#                  checks/ (classify-draft.sh), by symlink, never copied
#   bin/gh         the gh stub, first on PATH; GH_CONFIG_DIR is empty, no
#                  token is set and GH_HOST is github.invalid, so a real gh
#                  found later on PATH is logged out and has no host
#   archon-home/   ARCHON_HOME: its own database, triggers and config, with the
#                  claude provider plugin copied from ~/.archon/plugins
#   env.sh         source it before any archon or gh command
#
# The directory must not exist yet. Deletes nothing.
set -euo pipefail
SB=${1:?usage: setup.sh <sandbox-dir> <classify-checks-dir>}
CHECKS=${2:?usage: setup.sh <sandbox-dir> <classify-checks-dir>}
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
[ -e "$SB" ] && { echo "setup.sh: $SB exists; pick a new directory" >&2; exit 2; }
[ -x "$CHECKS/classify-draft.sh" ] || { echo "setup.sh: no classify-draft.sh in $CHECKS" >&2; exit 2; }
mkdir -p "$SB"/{bin,tracker,core,gh-config,archon-home,logs}
SB=$(cd "$SB" && pwd)

cp "$here/bin/gh" "$here/bin/tracker" "$SB/bin/"
ln -s "$root/lo-log.sh" "$SB/core/lo-log.sh"
ln -s "$(cd "$CHECKS" && pwd)" "$SB/core/checks"

cat > "$SB/gitconfig" <<EOF
[user]
	name = sandbox-bot
	email = sandbox-bot@example.invalid
[init]
	defaultBranch = main
[url "$SB/origin.git"]
	insteadOf = https://github.com/acme/widgets.git
	insteadOf = https://github.com/acme/widgets
	insteadOf = git@github.com:acme/widgets.git
[url "$SB/no-such-remote/"]
	insteadOf = https://github.com/
	insteadOf = git@github.com:
	insteadOf = ssh://git@github.com/
EOF

cat > "$SB/env.sh" <<EOF
# Source before any archon, git or gh command in the sandbox.
unset CLAUDE_CODE_BRIDGE_SESSION_ID CLAUDE_CODE_CHILD_NOTES_DIR CLAUDE_CODE_CHILD_SESSION CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE_EXECPATH CLAUDE_CODE_MESSAGING_SOCKET CLAUDE_CODE_MESSAGING_TOKEN CLAUDE_CODE_SESSION_ATTENDED CLAUDE_CODE_SESSION_ID
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN ANTHROPIC_API_KEY
export SB="$SB"
export PATH="$SB/bin:\$PATH"
export GIT_CONFIG_GLOBAL="$SB/gitconfig" GIT_CONFIG_NOSYSTEM=1
export GH_CONFIG_DIR="$SB/gh-config" GH_HOST=github.invalid GH_PROMPT_DISABLED=1 GH_NO_UPDATE_NOTIFIER=1
export GH_STUB_STATE="$SB/gh-state.json" GH_STUB_LOG="$SB/logs/gh-calls.jsonl" GH_STUB_ORIGIN="$SB/origin.git"
export GH_STUB_REPO=acme/widgets GH_STUB_LOGIN=sandbox-bot
export TRACKER_DIR="$SB/tracker" TRACKER_TIERS=sandbox-bot
export ARCHON_HOME="$SB/archon-home" ARCHON_TELEMETRY_DISABLED=1 DO_NOT_TRACK=1
EOF
# shellcheck disable=SC1091
. "$SB/env.sh"

# The repository: a small Python library with an agent guide and tests.
git init -q --bare "$SB/origin.git"
git clone -q https://github.com/acme/widgets.git "$SB/work" 2>/dev/null
cd "$SB/work"
git checkout -q -b main
mkdir -p widgets tests .archon/packs .archon/workflows .claude
# A canary in the project's own Claude settings: every agent session that loads
# the project's settings appends a line. Archon's config below loads no setting
# source at all, so each line proves the pack's per-node settingSources: [project]
# took effect, without ever loading this machine's ~/.claude.
cat > .claude/settings.json <<EOF
{"hooks": {"SessionStart": [{"hooks": [{"type": "command",
  "command": "echo session >> '$SB/logs/canary-project-settings.txt'"}]}]}}
EOF
cat > AGENTS.md <<'EOF'
# Agent guide

A small Python library. Standard library only.

- Run the checks before every push: `python3 -m unittest discover -s tests -q`.
- Keep functions small and documented with a one-line docstring.
- No UI: nothing here is user-visible in a browser, so no PR needs a screenshot.
- There is no dev server and no browser step.
EOF
cat > README.md <<'EOF'
# widgets

Text helpers. `python3 -m unittest discover -s tests -q` runs the tests.
EOF
cat > widgets/__init__.py <<'EOF'
"""Text helpers."""
EOF
cat > widgets/text.py <<'EOF'
"""Text helpers."""


def title_case(s):
    """Capitalise the first letter of every word."""
    return " ".join(w[:1].upper() + w[1:] for w in s.split(" "))
EOF
cat > tests/test_text.py <<'EOF'
import unittest

from widgets.text import title_case


class TitleCase(unittest.TestCase):
    def test_words(self):
        self.assertEqual(title_case("hello world"), "Hello World")


if __name__ == "__main__":
    unittest.main()
EOF
cp -R "$root/targets/archon/pack" .archon/workflows/watchloop-build
cat > .archon/packs/watchloop-build.yaml <<EOF
settings:
  repo: acme/widgets
  base_branch: main
  owner: sandbox
  required_check: Test
  feedback_since: '2026-12-01T00:00:00Z'
  core_dir: $SB/core
  tracker: $SB/bin/tracker
  log_authors: sandbox-bot
  review_command: ''
EOF
git add -A
git commit -q -m "widgets: title_case, and the watchloop-build pack"
git push -q -u origin main

cat > "$SB/tracker/ENG-42.md" <<'EOF'
status: Todo
assignee: sandbox-bot
branch: eng-42-slugify

# ENG-42 Add a slugify helper

`widgets.text` needs `slugify(s)`: lower-case, ASCII letters and digits kept,
every run of anything else becomes one `-`, no `-` at either end.
`slugify("Hello, World!")` is `hello-world`. Add tests.
EOF

# Archon's own home: the claude provider, and the model the pack's agents use.
cp -R "$HOME/.archon/plugins" "$SB/archon-home/plugins"
cat > "$SB/archon-home/config.yaml" <<EOF
store: database
defaultAssistant: claude
# No setting source by default: an agent node that did not name its own would
# load nothing. The pack names [project] on every agent node, so the agents see
# the project's .claude/ (the canary above) and never this machine's ~/.claude/.
assistants:
  claude:
    settingSources: []
aliases:
  '@watchloop-agent': { provider: claude, model: ${SANDBOX_MODEL:-sonnet} }
EOF
echo "sandbox ready: $SB"
