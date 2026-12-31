#!/bin/bash
# lo-account.sh and accounts.json: which Claude account an agent runs on, that
# it never moves to another one silently.
. "$(dirname "$0")/accounts-lib.sh"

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
reset; echo '{"version":1,"organizations":[{"id":"m"}],"fetchedAt":1000}' > "$LO_DPA_HOME/organizations.json"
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
reset; echo 'Current week (Opus): 100% used' >> "$(A two)/usage.txt"; choose --kind 2r; check "the limit of the agents' own model counts" gives one
reset; echo 'Current week (Sonnet only): 100% used' >> "$(A two)/usage.txt"; choose --kind 2r; check "that of another model does not" gives two
choose --kind 2r --model claude-sonnet-5-6; check "unless the job runs on it" gives one
reset; echo "claude.ai Linear: x - ! Needs authentication" > "$(A two)/mcp.txt"; choose --kind runbook --pr 7 --ticket ENG-50; check "no Linear login: the other one" gives one
reset; sed -i.b 's/5%/99%/' "$(A tri)/usage.txt"; choose --kind new --ticket ENG-42; check "no-DPA work may move to a DPA account" eval 'gives two && says "no-dpa"'
reset; echo '{"accounts":{"dpa":{}}}' > "$LO_ACCOUNTS"; choose --kind new; check "settings that do not parse start nothing" says "not valid"

reset; echo "x: x - ! Needs authentication" > "$HOME/.claude/mcp.txt"; OUT=$(cd "$R" && LO_REPO=$REPO LO_ACCOUNTS=accounts.json bash "$skill/lo-account.sh" choose --kind runbook --pr 7 --ticket ENG-50 2>&1)
check "a relative LO_ACCOUNTS reads the logins of the right account" gives two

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
finish
