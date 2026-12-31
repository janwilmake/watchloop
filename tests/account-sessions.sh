#!/bin/bash
# lo-account.sh guard and orchestrator: a session opened again on another
# account, and the account of the watchloop itself.
. "$(dirname "$0")/accounts-lib.sh"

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
mkdir -p "$HOME/.claude/watchloop/accounts"; ST=$HOME/.claude/watchloop/accounts
chmod 000 "$ST/dpa-sessions"; on tri bash "$G" guard session <<<'{"session_id":"other"}'; check "a record that cannot be read stops it" test "$rc" = 2; chmod 600 "$ST/dpa-sessions"
echo 'X=$NOT_SET_ANYWHERE' > "$skill/.env"; on tri bash "$G" guard dpa; check "an unset variable in .env does not let it go on" test "$rc" = 2; unlink "$skill/.env"
on tri env -u HOME bash "$G" guard dpa;               check "nor a failure of the guard itself" test "$rc" = 2
reset; OUT=$(LO_BACKEND=orca bash "$skill/lo-spawn.sh" ENG-42 new "$T/scratch/p" --account two --reason r 2>&1); W=$(wt); F=$W/.claude/settings.local.json
check "a DPA agent's folder keeps the denied tools" jq -e '.permissions.deny | index("WebFetch")' "$F" >/dev/null
again=$(jq -r '.hooks.UserPromptSubmit[-1].hooks[0].command' "$F")
on tri sh -c "$again";                                check "and stops a session opened again on the third account" blocked
on two sh -c "$again";                                check "not on a DPA one" passes
mv "$skill/lo-account.sh" "$T/kept"; on two sh -c "$again"; check "a guard that is gone stops it" test "$rc" = 2; mv "$T/kept" "$skill/lo-account.sh"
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
finish
