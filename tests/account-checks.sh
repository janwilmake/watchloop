#!/bin/bash
# lo-account.sh when something is missing, cannot be read or cannot be checked:
# the work goes to a DPA account or does not start. And a PR and its tickets.
. "$(dirname "$0")/accounts-lib.sh"

# --- a PR has the level of its tickets ---
reset; choose --kind new --ticket ENG-42 --account dpa --reason r
for x in '{"title":"ENG-42: x","body":"","headRefName":"x"}' '{"title":"x","body":"Closes ENG-42","headRefName":"x"}' '{"title":"x","body":"","headRefName":"feature/eng-42-button"}'; do
  for k in review fix rework merge restack followups; do echo "$x" > "$PRV"; : > "$HOME/.claude/watchloop/accounts/x"; choose --kind $k --pr 80 --dry-run; check "$k: a PR has the level of its ticket: $x" eval 'gives two && says "earlier work"'; done
done
choose --kind review --pr 80 --account no-dpa --reason r; check "and no reason lifts it" none
reset; sed 's/Source: none.*/Source: a customer/' "$TICKET" > "$TICKET.ENG-7"
echo '{"title":"ENG-42 and ENG-7","body":"","headRefName":"x"}' > "$PRV"
choose --kind review --pr 80 --dry-run;               check "also when its second ticket is a customer's" eval 'gives two && says "customer"'
choose --kind review --pr 81 --account no-dpa --reason r; check "which a reason lifts" gives tri
reset; echo '   for Marked Org' | cat "$TICKET" - > "$TICKET.ENG-7"; echo '{"title":"ENG-42","body":"see ENG-7","headRefName":"x"}' > "$PRV"
choose --kind fix --pr 80;                            check "or names a DPA organization" eval 'gives two && says "names an org"'
reset; echo '{"title":"x","body":"XENG-42 PENG-4","headRefName":"y"}' > "$PRV"
choose --kind review --pr 80;                         check "a PR without a ticket: DPA" eval 'gives two && says "no ticket"'
choose --kind review --pr 81 --account no-dpa --reason r; check "or a reason" gives tri
reset; echo '{"title":"ENG-5","body":"","headRefName":"x"}' > "$PRV"; choose --kind review --pr 80 --account dpa --reason r; choose --kind new --ticket ENG-5
check "and its own ticket has the level of the PR" eval 'gives two && says "earlier work"'

# --- what cannot be checked ---
reset; jq -nc '{version: 1, organizations: [], fetchedAt: (now | floor)}' > "$LO_DPA_HOME/organizations.json"
choose --kind new --ticket ENG-42;                    check "an empty list is not a list: DPA" gives two
reset; jq -nc '{version: 1, organizations: [], fetchedAt: (now | floor)}' > "$LO_DPA_HOME/organizations.json"; jq '.organizationsConfirmedEmpty = true' "$LO_DPA_HOME/config.json" > "$T/a"; cp "$T/a" "$LO_DPA_HOME/config.json"
choose --kind new --ticket ENG-42;                    check "unless the owner confirmed that it is empty" gives tri
for l in '{"version":1,"organizations":[],"fetchedAt":1000}' ''; do reset; echo "$l" > "$LO_DPA_HOME/organizations.json"
  choose --kind new --ticket ENG-42 --account dpa --reason "for Secret Co"; check "a reason nobody could check is not written down" eval 'gives two && ! grep -rq "Secret Co" "$HOME"'; done
for x in '  attachments:\n   -\n    id: 1\n    url: https://x' '   ![shot](https://uploads.linear.app/a)' '   <img src="x">' '   https://x.example/cv.pdf' '  page:\n   hasMore: true'; do
  reset; printf "$x\n" >> "$TICKET"; choose --kind new --ticket ENG-42; check "a ticket with a file, or cut off: DPA: $x" gives two
done
for x in '![a](https://github.com/user-attachments/assets/1)' '<img width=1 src=x>' 'https://github.com/o/r/files/1/cv.docx'; do
  reset; jq -nc --arg b "ENG-42 $x" '{title: "t", body: $b, headRefName: "x"}' > "$PRV"; choose --kind review --pr 80; check "a PR with a file: DPA: $x" gives two
  reset; jq -nc --arg b "$x" '{title: "ENG-42", body: "", headRefName: "x", comments: [{body: $b}]}' > "$PRV"; choose --kind review --pr 80; check "also in a comment" gives two
done
for x in slack slackAsks email microsoftTeams intercom '"slack"'; do reset; echo "  integrationSourceType: $x" >> "$TICKET"; choose --kind new --ticket ENG-42; check "a ticket from $x: DPA" gives two; done
for x in null github sentry; do reset; echo "  integrationSourceType: $x" >> "$TICKET"; choose --kind new --ticket ENG-42; check "a ticket from $x: not" gives tri; done
S='asked in https://team.slack.com/archives/C012345678/p1791729000000200'
reset; echo "   $S" >> "$TICKET"; choose --kind new --ticket ENG-42; check "a ticket written from a Slack message: DPA" gives two
for x in "$S" 'thread C012345678/1791729000.000200'; do reset; echo "$x" > "$T/scratch/m"; choose --kind new --ticket ENG-42 --text "$T/scratch/m"; check "a prompt written from one: DPA" gives two; done
reset; OUT=$(LO_CUSTOMER_TICKET_RE='(' bash "$skill/lo-account.sh" choose --kind new --ticket ENG-42 2>&1); check "a pattern that is no pattern stops the work" eval 'none && says LO_CUSTOMER_TICKET_RE'
ST=$HOME/.claude/watchloop/accounts
for f in levels dpa-sessions; do reset; ST=$HOME/.claude/watchloop/accounts; mkdir -p "$ST"; echo x > "$ST/$f"; chmod 000 "$ST/$f"
  choose --kind new --ticket ENG-42; check "$f that cannot be read: nothing starts" none; chmod 600 "$ST/$f"
  reset; ST=$HOME/.claude/watchloop/accounts; choose --kind new --ticket ENG-42; unlink "$ST/$f"; choose --kind new --ticket ENG-42; check "$f that is gone: nothing starts" none; done

# --- a ticket that is only mentioned ---
M=$T/scratch/m
reset; choose --kind new --ticket ENG-42 --account dpa --reason r
echo 'Work ENG-50, the follow-up of ENG-42.' > "$M"; choose --kind new --ticket ENG-50 --text "$M" --dry-run; check "the prompt names a DPA ticket: DPA" eval 'gives two && says "names ENG-42"'
choose --kind new --ticket ENG-50 --text "$M" --account no-dpa --reason r; check "and no reason lifts it" none
sed 's/too small/too small, see eng-42/' "$TICKET" > "$TICKET.ENG-50"; choose --kind new --ticket ENG-50 --dry-run; check "another ticket's text does" gives two; : > "$TICKET.ENG-50"
jq -nc --arg b $'more\nENG-42 has the rest' '{title: "ENG-50", body: "", headRefName: "x", comments: [{body: $b}]}' > "$PRV"; choose --kind review --pr 80 --dry-run; check "a comment on the PR does" gives two
echo 'Work ENG-50, next to ENG-43.' > "$M"; choose --kind new --ticket ENG-50 --text "$M"; check "one that never ran under the DPA does not count" gives tri

# --- a PR that could not be read ---
echo 'Fix it, for ENG-44.' > "$M"
reset; : > "$PRV"; choose --kind fix --pr 60 --text "$M"; check "a PR that cannot be read: DPA" eval 'gives two && says "could not be read"'
choose --kind new --ticket ENG-44 --dry-run; check "so is the ticket of its prompt" eval 'gives two'
choose --kind new --ticket ENG-45 --account no-dpa --reason r; check "until it can be read, any ticket may be its own" eval 'none && says "PR #60"'
echo '{"title":"ENG-45: x","body":"","headRefName":"feature/eng-46"}' > "$PRV.60"
choose --kind new --ticket ENG-45 --dry-run; check "then its own tickets are DPA, also in a dry run" eval 'gives two && says "earlier work"'
choose --kind new --ticket ENG-47; check "and others are free again" gives tri
choose --kind new --ticket ENG-46; check "its tickets stay DPA" eval 'gives two && says "earlier work"'
: > "$PRV.60"; choose --kind new --ticket ENG-47; check "it is asked once" gives tri
reset; : > "$PRV"; choose --kind runbook --pr 60; choose --kind new --ticket ENG-45; check "also when the kind of work was DPA by itself" eval 'gives two && says "PR #60"'
echo "GraphQL: Could not resolve to a PullRequest with the number of 60." > "$PRV.err"; choose --kind new --ticket ENG-48; check "a PR that does not exist holds nothing up" gives tri

# --- where a ticket comes from ---
reset; acct origin eng-42 slack; choose --kind new --ticket ENG-42; check "a ticket recorded as Slack work: DPA" eval 'gives two && says Slack'
acct origin ENG-42 linear; choose --kind new --ticket ENG-42 --dry-run; check "which stays" gives two
export LO_SLACK=1
reset; choose --kind new --ticket ENG-42 --dry-run; check "with Slack on, an origin nobody recorded: DPA" eval 'gives two && says "nobody recorded"'
acct origin ENG-42 linear; choose --kind new --ticket ENG-42; check "a ticket made in Linear: not" gives tri
unset LO_SLACK
acct origin ENG-42 mail; check "no other origin" says usage; acct origin 42 slack; check "and only for a ticket" says "no ticket"
OUT=$(env -u LO_ACCOUNTS HOME="$T/scratch" bash "$skill/lo-account.sh" origin ENG-42 slack 2>&1); rc=$?; check "without accounts it does nothing" eval '[ $rc = 0 ] && [ -z "$OUT" ] && [ ! -e "$T/scratch/.claude/watchloop/accounts" ]'

# --- the folder of the records cannot be read ---
for d in accounts ""; do reset; D=$HOME/.claude/watchloop/$d; mkdir -p "$HOME/.claude/watchloop/accounts"; tr A-Z a-z <<<"$U" > "$HOME/.claude/watchloop/accounts/dpa-sessions"
  g() { OUT=$(jq -nc --arg s "$U" '{session_id: $s}' | CLAUDE_CONFIG_DIR=$(A tri) bash "$skill/lo-account.sh" guard session 2>&1); rc=$?; }
  g; check "a DPA session stops" [ $rc = 2 ]; for m in 000 600; do chmod $m "$D"; g; chmod 700 "$D"; check "also when the folder ${d:-above} has mode $m" eval '[ $rc = 2 ] && says "cannot be read"'; done
done

# --- the accounts themselves are gone ---
stops() { [ -s "$ORCA_CALLS" ] || [ -s "$CLAUDE_ARGS" ] && return 1; return 0; }
sched() { OUT=$(env "$@" bash "$skill/lo-schedule.sh" run hello --force 2>&1); }
slack_() { OUT=$(env "$@" bash "$skill/lo-research.sh" run --channel C012345678 --thread 1791729000.000200 --kind 2s 2>&1 <<<"Look it up."); }
all_stop() { spawn LO_BACKEND=orca "${@:2}"; check "$1: no new ticket" stops; sched LO_BACKEND=orca "${@:2}"; check "$1: no scheduled job" stops
  slack_ LO_BACKEND=orca "${@:2}"; check "$1: no research" stops
  OUT=$(cd "$REPO" && env "${@:2}" "$skill/lo-orca-spawn.sh" hi --non-interactive --session-id "$U" --dangerously-skip-permissions --disallowedTools=X 2>&1); check "$1: no start by hand" stops
  OUT=$(env "${@:2}" bash "$skill/gate.sh" --peek 2>&1); rc=$?; check "$1: no loop" eval '[ $rc = 3 ] && says WRONG-ACCOUNT'; }
reset; all_stop "LO_ACCOUNTS names a file that is gone" LO_ACCOUNTS="$R/gone.json"
reset; mkdir -p "$HOME/.claude/watchloop/accounts"; echo x > "$HOME/.claude/watchloop/accounts/levels"; all_stop "accounts were used here before" -u LO_ACCOUNTS
reset; chmod -x "$skill/lo-account.sh"; all_stop "lo-account.sh cannot run" X=1; chmod +x "$skill/lo-account.sh"
reset; mv "$skill/lo-account.sh" "$T/kept"; all_stop "lo-account.sh is gone" X=1; mv "$T/kept" "$skill/lo-account.sh"
reset; echo 'X=$NOT_SET_ANYWHERE' > "$skill/.env"; OUT=$(env -u LO_ACCOUNTS bash "$skill/lo-account.sh" on 2>&1); check "who never set up accounts notices nothing" eval '[ $? = 10 ] || [ -z "$OUT" ]'
on_gate=$(env -u LO_ACCOUNTS bash "$skill/gate.sh" --peek 2>&1); check "nor does their loop" not grep -q WRONG-ACCOUNT <<<"$on_gate"
unlink "$skill/.env"
OUT=$(env -u LO_ACCOUNTS LO_BACKEND=orca bash "$skill/lo-schedule.sh" run hello --force 2>&1); check "and their jobs start" test -s "$CLAUDE_ARGS"; until_ok 30 free; sweep
reset; OUT=$(env -u LO_ACCOUNTS LO_BACKEND=orca bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" 2>&1); check "and so do their tickets" says "ENG-42 new slot=1"; until_ok 30 free; sweep
check "nothing about accounts is left behind" test ! -e "$HOME/.claude/watchloop/accounts"
finish
