#!/bin/bash
# Sourced by accounts.sh and account-checks.sh: three fake accounts, a fake
# organization list, and fakes for Linear and gh.
. "$(dirname "$0")/orca-lib.sh"
ONE=00000000-0000-0000-0000-000000000001 TWO=00000000-0000-0000-0000-000000000002 TRI=00000000-0000-0000-0000-000000000003
export LO_ACCOUNTS=$R/accounts.json LO_DPA_HOME=$R/dpa AGENT_CODEMODE=$T/bin/ac TICKET=$T/ticket PRV=$T/pr
mkdir -p "$LO_DPA_HOME/bin"
cat > "$T/bin/ac" <<'SH'
#!/bin/bash
# call <server> <tool> --json <args>: Slack's search and thread, else a ticket:
# $TICKET.<id>, or $TICKET for every other.
case "$3" in
  slack_search*) jq -Rsc '{results: .}' < "$TICKET.slack"; exit ;;
  slack_read_thread) jq -Rsc '{messages: .}' < "$TICKET.thread"; exit ;;
esac
id=$(printf '%s' "$*" | grep -oE 'ENG-[0-9]+' | head -1)
f=$TICKET; [ ! -s "$TICKET.$id" ] || f=$TICKET.$id
[ -s "$f" ] && cat "$f"
SH
unlink "$T/bin/gh"   # a link to the gh-stub of this checkout
cat > "$T/bin/gh" <<'SH'
#!/bin/bash
echo "$*" >> "$PRV.calls"
q=""; prev=""; for a in "$@"; do [ "$prev" = --jq ] && q=$a; prev=$a; done
out() { if [ -n "$q" ]; then jq -r "$q"; else cat; fi; }
case "$1 $2" in
  "pr view") f=$PRV; [ -s "$PRV.$3" ] && f=$PRV.$3; [ -s "$f" ] || exit 1; out < "$f" ;;
  "repo view") echo '{"defaultBranchRef":{"name":"main"},"nameWithOwner":"o/r"}' | out ;;
  "pr merge") echo merged ;;
  "api user") echo loop ;;
  "api repos"*) cat "$PRV.red" 2>/dev/null || echo 0 ;;
esac
SH
cat > "$LO_DPA_HOME/bin/guard-dpa-organizations.sh" <<'SH'
#!/bin/sh
grep -q 'Marked Org' && echo '{"why":"this tool call names an organization that requires a DPA"}'; exit 0
SH
# An agent without a DPA starts on macOS only; the tests run on Linux too.
cat > "$T/bin/uname" <<'SH'
#!/bin/sh
if [ "$*" = -s ]; then echo "${FAKE_OS:-Darwin}"; else exec /usr/bin/uname "$@"; fi
SH
cat > "$T/bin/getconf" <<'SH'
#!/bin/sh
if [ "$*" = DARWIN_USER_TEMP_DIR ]; then echo "$T/usertmp/"; else exec /usr/bin/getconf "$@"; fi
SH
cat > "$T/bin/sandbox-exec" <<'SH'
#!/bin/sh
exit "${FAKE_NO_SANDBOX:-0}"
SH
mkdir -p "$T/usertmp"; export T; chmod +x "$T/bin/uname" "$T/bin/getconf" "$T/bin/sandbox-exec"
chmod +x "$T/bin/ac" "$T/bin/gh" "$LO_DPA_HOME/bin/guard-dpa-organizations.sh"
jq -nc --arg a $ONE --arg b $TWO '{dpaClaudeOrganizationUuids: [$a, $b]}' > "$LO_DPA_HOME/config.json"
A() { echo "$R/acc $1"; }   # a space in the path, as in Orca's
account() {  # account <name> <org> <used %> <server…>
  local d; d=$(A "$1"); mkdir -p "$d"
  jq -nc --arg o "$2" '{loggedIn: true, authMethod: "claude.ai", apiProvider: "firstParty", orgId: $o, storedLoginOrganizationUuid: $o,
    loginExpiresAt: (now + 864000 | todate | sub("Z"; ".123Z"))}' > "$d/status.json"
  jq -nc --arg o "$2" --arg r "$REPO" '{oauthAccount: {organizationUuid: $o}, projects: {($r): {hasTrustDialogAccepted: true}}}' > "$d/.claude.json"
  echo '{"hooks":{"PreToolUse":[{"hooks":[{"command":"/x/guard-dpa-organizations.sh"}]}]}}' > "$d/settings.json"
  printf 'You use your subscription\n\nCurrent session: 1%% used\nCurrent week (all models): %s%% used · resets\nCurrent week (Fable): 99%% used\n' "$3" > "$d/usage.txt"
  printf '%s: https://x/mcp - ✔ Connected\n' "claude.ai Linear" > "$d/mcp.txt"
  : > "$d/swap.json"; : > "$d/no-start"
}
reset() {
  fresh "${1:-turn}"
  account one $ONE 40; account two $TWO 10; account tri $TRI 5
  jq -nc --arg a "$(A one)" --arg b "$(A two)" --arg c "$(A tri)" --arg x $ONE --arg y $TWO --arg z $TRI '{accounts: {one: {configDir: $a, organizationUuid: $x},
    two: {configDir: $b, organizationUuid: $y}, tri: {configDir: $c, organizationUuid: $z}}}' > "$LO_ACCOUNTS"
  jq -nc '{version: 1, organizations: [{id: "m", name: "Marked Org", domains: []}], fetchedAt: (now | floor)}' > "$LO_DPA_HOME/organizations.json"
  jq -nc --arg a $ONE --arg b $TWO '{dpaClaudeOrganizationUuids: [$a, $b]}' > "$LO_DPA_HOME/config.json"
  printf 'entities:\n  id: 1\n  description: |\n   A button is too small.\n   Source: none (internal)\n  customerRequests: null\n  attachments: []\n' > "$TICKET"
  local f; for f in "$TICKET".*; do [ ! -f "$f" ] || : > "$f"; done
  echo '{"title":"t","body":"for ENG-42","headRefName":"feature/x","state":"OPEN"}' > "$PRV"; : > "$PRV.calls"; : > "$PRV.7"
}
acct() { OUT=$(bash "$skill/lo-account.sh" "$@" 2>&1); }
choose() { acct choose "$@"; }
gives() { [ "${OUT%% *}" = "$1" ]; }
none() { gives "lo-account:"; }
