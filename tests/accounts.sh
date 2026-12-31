#!/bin/bash
# lo-account.sh and accounts.json: which Claude account an agent runs on, that
# it never moves to another one silently, and the merge and after-merge agents.
. "$(dirname "$0")/orca-lib.sh"
ONE=00000000-0000-0000-0000-000000000001 TWO=00000000-0000-0000-0000-000000000002 TRI=00000000-0000-0000-0000-000000000003
export LO_ACCOUNTS=$R/accounts.json LO_DPA_HOME=$R/dpa AGENT_CODEMODE=$T/bin/ac TICKET=$T/ticket PRV=$T/pr
mkdir -p "$LO_DPA_HOME/bin"
cat > "$T/bin/ac" <<'SH'
#!/bin/bash
# call <server> <tool> --json <args>: Slack's search and thread, else the ticket
case "$3" in
  slack_search*) jq -Rsc '{results: .}' < "$TICKET.slack" ;;
  slack_read_thread) jq -Rsc '{messages: .}' < "$TICKET.thread" ;;
  *) [ -s "$TICKET" ] || exit 1; cat "$TICKET" ;;
esac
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
  jq -nc '{version: 1, organizations: [], fetchedAt: (now | floor)}' > "$LO_DPA_HOME/organizations.json"
  printf 'entities:\n  id: 1\n  description: |\n   A button is too small.\n   Source: none (internal)\n  customerRequests: null\n' > "$TICKET"
  echo '{"title":"t","body":"b","state":"OPEN"}' > "$PRV"; : > "$PRV.calls"; : > "$PRV.7"
}
acct() { OUT=$(bash "$skill/lo-account.sh" "$@" 2>&1); }
choose() { acct choose "$@"; }
gives() { [ "${OUT%% *}" = "$1" ]; }
none() { gives "lo-account:"; }

# --- the choice ---
reset; choose --kind new --ticket ENG-42;             check "a new ticket: the account without a DPA" gives tri
choose --kind after-merge --pr 7;                     check "after a merge: DPA, the one with most left" eval 'gives two && says " dpa "'
choose --kind 2r;                                     check "a scheduled job: DPA" gives two
choose --kind something;                              check "an unknown kind: DPA" says " dpa "
choose --kind fix --pr 7 --ticket ENG-43;             check "a PR that ran under the DPA stays there" eval 'gives two && says "earlier work"'
choose --kind fix --ticket ENG-43;                    check "and so does its ticket, from then on" gives two
choose --kind fix --ticket ENG-43 --account no-dpa --reason "small"; check "no reason lifts that" eval 'none && says "stays on a DPA"'
choose --kind fix --ticket ENG-43 --account tri --reason "small";    check "nor does a named account" none

reset; echo '   for Marked Org' >> "$TICKET"
choose --kind new --ticket ENG-42;                    check "a ticket that names a DPA organization: DPA" gives two
check "the name is written nowhere" not grep -rq 'Marked Org' "$HOME"
reset; echo '   for Marked Org' >> "$TICKET"
choose --kind new --ticket ENG-42 --account no-dpa --reason x; check "and it cannot be lifted" none
reset; choose --kind new --ticket ENG-42 --account dpa --reason "for Marked Org"; check "a reason may not hold the name either" eval 'none && ! says "Marked Org"'
reset; echo 'Marked Org' > "$T/scratch/m"; choose --kind review --pr 7 --text "$T/scratch/m"; check "nor may a prompt" gives two
reset; : > "$TICKET"; choose --kind new --ticket ENG-42; check "a ticket nobody can read: DPA" gives two
reset; : > "$PRV"; choose --kind review --pr 7;       check "a PR nobody can read: DPA" gives two
reset; echo '{"version":1,"organizations":[],"fetchedAt":1000}' > "$LO_DPA_HOME/organizations.json"
choose --kind new --ticket ENG-42;                    check "a list older than a day: DPA" gives two
reset; unlink "$LO_DPA_HOME/organizations.json"; choose --kind new --ticket ENG-42; check "no list: DPA" gives two
reset; sed -i.b 's/Source: none.*/Source: a customer/' "$TICKET"
choose --kind new --ticket ENG-42 --dry-run;          check "a customer's ticket: DPA by default" eval 'gives two && says "customer"'
choose --kind new --ticket ENG-42 --account no-dpa --reason "a typo in the docs"; check "which a reason lifts" gives tri
check "and the reason is on record" grep -q 'a typo in the docs' "$HOME/.claude/watchloop/accounts/choices.jsonl"
choose --kind new --ticket ENG-42 --account no-dpa;   check "without a reason it does not" says "needs --reason"
reset; choose --kind new --ticket ENG-42 --account one --reason r; check "a named account is used, not the emptiest" gives one
choose --kind fix --ticket ENG-42;                    check "and a named DPA account keeps the ticket there" says "earlier work"
reset; jq '.defaults = {new: "dpa", review: "one"}' "$LO_ACCOUNTS" > "$T/a" && cp "$T/a" "$LO_ACCOUNTS"
choose --kind new --ticket ENG-42;                    check "the settings change a default" gives two
choose --kind review --pr 9;                          check "also to one account" gives one

# --- an account that does not work ---
org() { jq --arg o "$2" '.orgId = $o | .storedLoginOrganizationUuid = $o' "$(A "$1")/status.json" > "$T/s" && cp "$T/s" "$(A "$1")/$3"; }
reset; org two $TRI status.json; choose --kind 2r;    check "another organization signed in: the other DPA account" gives one
check "and it is reported, by account name" grep -q 'Claude account two takes no work: another organization' "$HOME/.claude/watchloop/problems.jsonl"
choose --kind 2r; check "once" test "$(wc -l < "$HOME/.claude/watchloop/problems.jsonl")" -eq 1
choose --kind 2r --account two --reason r;            check "a named one: nothing, never another" eval 'none && says "Nothing was started"'
reset; org one $TRI status.json; org two $TRI status.json; choose --kind 2r; check "no DPA account works: nothing, never the third" none
reset; jq '.loginExpiresAt = "2020-01-01T00:00:00.000Z"' "$(A two)/status.json" > "$T/s"; cp "$T/s" "$(A two)/status.json"
acct check two;                                       check "an expired login is refused" says "expired"
reset; echo '{"loggedIn":false}' > "$(A two)/status.json"; acct check two; check "nobody signed in" says "nobody is signed in"
reset; jq '.storedLoginOrganizationUuid = "x"' "$(A two)/status.json" > "$T/s"; cp "$T/s" "$(A two)/status.json"
acct check two;                                       check "the login itself is another organization's" says "another organization"
reset; echo '{"oauthAccount":{"organizationUuid":"x"}}' > "$(A two)/.claude.json"; acct check two; check "the file the guard reads says another" says ".claude.json"
reset; echo '{"env":{"ANTHROPIC_API_KEY":"k"}}' > "$(A two)/settings.json"; acct check two; check "a settings file with a key" says "replaces the login"
reset; echo '{}' > "$(A tri)/settings.json"; acct check tri; check "no DPA and no guard hook" says "guard hook"
reset; sed -i.b 's/10%/97%/' "$(A two)/usage.txt"; choose --kind 2r; check "near its limit: the other one" gives one
reset; echo "claude.ai Linear: x - ! Needs authentication" > "$(A two)/mcp.txt"; choose --kind runbook --pr 7 --ticket ENG-50; check "no Linear login: the other one" gives one
reset; sed -i.b 's/5%/99%/' "$(A tri)/usage.txt"; choose --kind new --ticket ENG-42; check "no-DPA work may move to a DPA account" eval 'gives two && says "no-dpa"'
reset; echo '{"accounts":{"dpa":{}}}' > "$LO_ACCOUNTS"; choose --kind new; check "settings that do not parse start nothing" says "not valid"

# --- the spawn ---
reset; spawn LO_BACKEND=orca ANTHROPIC_API_KEY=other
check "the spawn names the account" test "$OUT" = "ENG-42 new slot=1 account=tri"
check "the agent runs on its config folder, without a key of the parent" eval 'arg "config=$(A tri)" && arg "key="'
check "the title shows it" grep -q -- '--title agent-1 ENG-42 \[tri\]' "$ORCA_CALLS"
check "the session checked itself" test -s "$O"/agent-1-*/account-ok
check "the deny list is made for that account" grep -q 'disallowedTools=.*WebFetch' "$CLAUDE_ARGS"
until_ok 30 free; sweep
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" --account two --reason r 2>&1)
check "an account asked for" eval 'says "account=two" && arg "config=$(A two)"'
until_ok 30 free; sweep
reset; org tri $ONE swap.json; spawn LO_BACKEND=orca
check "the login changes at the start: stopped before the first word" eval 'says "another organization" && ! says "slot=1"'
until_ok 40 free; sweep
reset; spawn LO_BACKEND=cca;                          check "cca refuses: it cannot set an account" eval 'says "need LO_BACKEND=orca" && untouched'
reset; raw hi --non-interactive --session-id "$U" --dangerously-skip-permissions --disallowedTools=X
check "a start that names no account is refused" eval 'untouched && says "no --account"'
raw hi --non-interactive --session-id "$U" --dangerously-skip-permissions --disallowedTools=X --account nobody; check "so is one nobody knows" untouched
reset limit; spawn LO_BACKEND=orca
check "an agent that meets its limit blocks the account" until_ok 20 grep -q 'usage limit' "$HOME/.claude/watchloop/accounts/tri.blocked"
choose --kind review --pr 9;                          check "the next work goes elsewhere" gives two
until_ok 40 free; sweep
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force 2>&1); check "a scheduled job runs under the DPA" arg "config=$(A two)"
until_ok 30 free; sweep
reset; printf '%s: x - ✔ Connected\n' "claude.ai Linear" "claude.ai Slack" > "$(A two)/mcp.txt"; printf '%s: x - ✔ Connected\n' "claude.ai Linear" "plugin:slack:slack" > "$(A one)/mcp.txt"
OUT=$(LO_BACKEND=orca bash "$skill/lo-research.sh" run --channel C012345678 --thread 1791729000.000200 --kind 2s 2>&1 <<<"Look it up.")
set_=$(grep -A1 -x -- --settings "$CLAUDE_ARGS" | tail -1)
check "Slack research: a DPA account with the loop's own Slack, not a person's connector" arg "config=$(A one)"
check "with the read tools under that account's names" jq -e '.permissions.allow | index("mcp__claude_ai_Linear__RetrieveEntities") and index("mcp__plugin_slack_slack__slack_read_thread")' "$set_" >/dev/null
until_ok 30 free; sweep

# --- a session opened again ---
on() { local n=$1; shift; OUT=$(env CLAUDE_CONFIG_DIR="$(A "$n")" "$@" 2>&1); rc=$?; }
blocked() { [ "$rc" = 2 ] && says "Stopped"; }
passes() { [ "$rc" = 0 ] && [ -z "$OUT" ]; }
G=$skill/lo-account.sh
reset; on two bash "$G" guard dpa;                    check "a DPA session on a DPA account goes on" passes
on one bash "$G" guard dpa;                           check "also on the other one" passes
on tri bash "$G" guard dpa;                           check "on the third it stops" blocked
on two env ANTHROPIC_API_KEY=k bash "$G" guard dpa;   check "a key instead of the login stops it" blocked
on none bash "$G" guard dpa;                          check "no login to be seen stops it" blocked
bash "$G" keep "$U"
on tri bash "$G" guard session <<<"{\"session_id\":\"$U\"}"; check "by its id, anywhere: stopped" blocked
on two bash "$G" guard session <<<"{\"session_id\":\"$U\"}"; check "on a DPA account not" passes
on tri bash "$G" guard session <<<'{"session_id":"other"}'; check "another session is left alone" passes
on tri bash "$G" guard session <<<'garbage';          check "one that cannot be named is stopped" blocked
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" --account two --reason r 2>&1); W=$(wt); F=$W/.claude/settings.local.json
check "a DPA agent's folder keeps the denied tools" jq -e '.permissions.deny | index("WebFetch")' "$F" >/dev/null
again=$(jq -r '.hooks.UserPromptSubmit[-1].hooks[0].command' "$F")
on tri sh -c "$again";                                check "and stops a session opened again on the third account" blocked
on two sh -c "$again";                                check "not on a DPA one" passes
check "the session is on record" test -s "$HOME/.claude/watchloop/accounts/dpa-sessions"
until_ok 30 free; sweep;                              check "the folder still goes when the work is done" test ! -d "$W"
reset; spawn LO_BACKEND=orca; W=$(wt)
check "without a DPA: the denied tools, no guard" jq -e '(.permissions.deny | index("WebFetch")) and .hooks.UserPromptSubmit == []' "$W/.claude/settings.local.json" >/dev/null
until_ok 30 free; sweep
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force 2>&1); W=$(wt)
again=$(jq -r '.hooks.PreToolUse[-1].hooks[0].command' "$W/.claude/settings.local.json")
on two sh -c "$again";                                check "an agent on an allowlist is never opened again without it" blocked
on two env LO_ORCA_RUN="$(dirname "$(ls "$O"/agent-1-*/slot)")" sh -c "$again"; check "but its own session is" passes
until_ok 30 free; sweep

# --- the watchloop's own session ---
reset; on tri bash "$skill/gate.sh" --peek;           check "the watchloop does not run on an account without a DPA" eval '[ "$rc" = 3 ] && says WRONG-ACCOUNT'
on two env CLAUDE_CODE_SESSION_ID=AB12 bash "$G" orchestrator; check "on a DPA account it does, and its session stays there" eval 'passes && grep -qx ab12 "$HOME/.claude/watchloop/accounts/dpa-sessions"'
jq '.orchestrator = "one"' "$LO_ACCOUNTS" > "$T/a" && cp "$T/a" "$LO_ACCOUNTS"
on two bash "$G" orchestrator;                        check "the settings can name one account for it" says "on another one"

# --- a merge order, and after it ---
export LO_SLACK_MERGE_EMAILS="lead@example.com" LO_SLACK_PROD_EMAILS="boss@example.com" LO_PERMISSIONS=$T/none/p.md
NOW=$(date +%s); TS=$NOW.000200; L=https://team.slack.com/archives/C012345678/p${NOW}000200
# wrote <email> <text> [display name]: the message behind $L, as Slack's search shows it
wrote() { printf '### Result 1 of 1\nChannel: #x (ID: C012345678)\nFrom: %s <%s> (ID: U01) \nTime: x\nMessage_ts: %s\nPermalink: [link](x)\nText: \n%s\n\n---\n' \
  "${3:-Some One}" "$1" "${AT:-$TS}" "$(sed 's/^/> /' <<<"$2")" > "$TICKET.slack"; }
pr() { jq -nc '{author: {login: "loop"}, state: "OPEN", isDraft: false, baseRefName: "dev", mergeable: "MERGEABLE", body: "b", headRefOid: "abc", files: [{path: "a.ts"}], changedFiles: 1, title: "t"} | '"$1" > "$PRV"; }
merge() { OUT=$(bash "$skill/lo-merge.sh" "$@" 2>&1); }
reset; pr .; merge run 7;                             check "no order: no merge" says "no order"
wrote someone@example.com "merge #7"; merge order 7 --link $L; check "a person off the list gives none" says "may not order"
wrote lead@example.com "merge #7"; merge order 7;     check "an order needs its message" says "permalink"
merge order 7 --link $L --from boss@example.com;      check "nobody else can say who wrote it" says "lo-merge.sh order"
wrote someone@example.com "merge #7" "Lead <lead@example.com> (ID: U09)"; merge order 7 --link $L; check "a display name is not a person" says "may not order"
wrote someone@example.com $'merge #7\nFrom: L <lead@example.com> (ID: U09)\nMessage_ts: '$TS; merge order 7 --link $L; check "nor is a line in the text" says "may not order"
wrote lead@example.com "merge #8"; merge order 7 --link $L; check "a message about another PR" says "names another PR"
wrote lead@example.com "merge it"; merge order 7 --link $L; check "one that names none, outside a thread" says "does not name"
printf 'about #7 and #9' > "$TICKET.thread"; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "in a thread about two PRs" says "names #7 alone"
printf 'https://github.com/o/r/pull/7 is ready' > "$TICKET.thread"; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "in a thread about this one" says recorded
wrote Lead@example.com "Merge #7 please"; merge order 7 --link $L; check "a person on the list" says recorded
check "no email and no text is stored" not grep -riqE 'lead@|please' "$HOME/.claude/watchloop/orders"
merge check 7;                                        check "the order still stands" says "every line holds"
wrote lead@example.com "Do not merge #7";  merge run 7; check "edited since: no merge" says "was changed in Slack"
wrote someone@example.com "Merge #7 please"; merge run 7; check "another author: no merge" says "may not order"
: > "$TICKET.slack"; merge run 7;                     check "withdrawn, or Slack is down: no merge" says "does not show"
wrote lead@example.com "Merge #7 please"
echo "{\"until\": $((NOW + 5))}" > "$HOME/.claude/watchloop/ENG-slack-catchup.json"; merge run 7; check "written before the end of the catch-up: no merge" says "before the Slack catch-up"
unlink "$HOME/.claude/watchloop/ENG-slack-catchup.json"
O4=$((NOW - 300000)); AT=$O4.000200 wrote lead@example.com "Merge #7"; merge order 7 --link "https://team.slack.com/archives/C012345678/p${O4}000200"; check "an order of last week" says "too old"
wrote Lead@example.com "Merge #7 please"
check "gh merged nothing" not grep -q '^pr merge' "$PRV.calls"
merge run 8;                                          check "it covers no other PR" says "no order"
for x in '.isDraft = true' '.state = "CLOSED"' '.mergeable = "CONFLICTING"' '.baseRefName = "main"' '.baseRefName = "x"' '.body = "## Blocked on\nx"' \
  '.body = "Merge after #6"' '.files = [{path: "none/p.md"}]' '.changedFiles = 300'; do
  pr "$x"; case "$x" in *p.md*) export LO_PERMISSIONS=none/p.md ;; *) export LO_PERMISSIONS=$T/none/p.md ;; esac
  merge run 7; check "not merged when $x" says "not merged"
done; export LO_PERMISSIONS=$T/none/p.md
check "gh merged nothing so far" not grep -q '^pr merge' "$PRV.calls"
pr .; merge run 7;                                    check "every line holds: a merge commit of the head it checked" grep -qx 'pr merge 7 --merge --match-head-commit abc' "$PRV.calls"
merge run 7;                                          check "an order serves once" says "no order"
pr '.baseRefName = "main"'; wrote lead@example.com "merge #7"; merge order 7 --link $L --production; check "production: not from the merge list" says "production order"
wrote boss@example.com "merge #7"; merge order 7 --link $L --production; merge check 7; check "from the production list" says "every line holds"
pr '.baseRefName = "main"'; merge order 7 --standing; merge check 7; check "nor a merge into production" says "production order"
pr '.files = [{path: "db/migrations/1.sql"}]'; merge order 7 --standing; merge check 7; check "the standing order covers no migration" says "no migration"
mkdir -p "$T/perm"; export LO_PERMISSIONS=$T/perm/p.md
printf -- '---\ndefault: team\nmodes:\n  team: { gate: read }\n  lead: { gate: full }\ncallers:\n  a@example.com: lead\n  "*@example.com": team\n---\n## team\n' > "$LO_PERMISSIONS"
merge check 7; check "nor a build that does not fail" says "does not fail now"
echo 2 > "$PRV.red"; pr '.author.login = "someone"'; merge order 7 --standing; merge check 7; check "nor another person's PR" says "own PRs"
pr .; merge check 7;                                  check "a small fix of a red build it does cover" says "every line holds"
pr .; wrote a@example.com "merge #7"; merge order 7 --link $L; check "the permissions file: a mode with the full gate" says recorded
wrote lead@example.com "merge #7"; merge order 7 --link $L; check "wins over the lists" says "does not allow"

# --- the hook in the loop's own session ---
hook_() { OUT=$(jq -nc --arg s "$1" --arg t "$2" --arg c "$3" '{session_id: $s, tool_name: $t, tool_input: {command: $c}}' | bash "$skill/lo-merge.sh" guard 2>&1); rc=$?; }
echo loop-1 > "$HOME/.claude/watchloop/loop-sessions"
for c in "gh pr merge 7 --merge" "cd x && gh  pr merge 7" "gh api -X PUT repos/o/r/pulls/7/merge" "scripts/set-merge-order.sh 7 me"; do hook_ LOOP-1 Bash "$c"; check "the loop cannot: $c" test "$rc" = 2; done
hook_ loop-1 mcp__linear__MergePullRequest "";        check "nor through Linear" test "$rc" = 2
for c in "$skill/lo-merge.sh run 7" "gh pr view 7 --json mergeable" "gh pr list --state merged"; do hook_ loop-1 Bash "$c"; check "it can: ${c##*/}" test "$rc" = 0; done
hook_ person Bash "gh pr merge 7";                    check "a person's session is left alone" test "$rc" = 0

echo "Merge PR #7. ENG-42" > "$T/scratch/p7"
fresh_() { reset; pr .; wrote a@example.com "merge #7"; merge order 7 --link $L; }
fresh_; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" 7 merge-order "$T/scratch/p7" 2>&1)
set_=$(grep -A1 -x -- --settings "$CLAUDE_ARGS" | tail -1)
check "a merge agent: on an allowlist, on the default account" eval 'says "account=tri" && arg dontAsk && ! arg --dangerously-skip-permissions'
check "it may merge that one PR, through the script" \
  jq -e --arg s "$skill" '.permissions.allow | index("Bash(\($s)/lo-merge.sh run 7)") and (map(select(test("gh pr merge|git push|gh api|^Bash$|mcp__|WebFetch"))) == [])' "$set_" >/dev/null
until_ok 30 free; sweep
reset; pr .; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" 7 merge-order "$T/scratch/p7" 2>&1); check "no order: no merge agent" eval 'untouched && says "no order"'
OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" 7 after-merge "$T/scratch/p7" 2>&1); check "no after-merge agent for an open PR" eval 'untouched && says "not merged"'
pr '.state = "MERGED"'; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" 7 after-merge "$T/scratch/p7" 2>&1)
set_=$(grep -A1 -x -- --settings "$CLAUDE_ARGS" | tail -1)
check "after a merge: under the DPA, on an allowlist without a write" eval 'says "account=two" && jq -e ".permissions.allow | map(select(test(\"merge.sh|UpdateIssue|git push\"))) == []" "$set_" >/dev/null'
until_ok 30 free; sweep
finish
