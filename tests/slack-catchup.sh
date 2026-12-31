#!/bin/bash
# The one-time Slack catch-up: lo-slack-catchup.sh, and its line in the gate.
# A fake agent-codemode answers the search from pages in $FIX.
. "$(dirname "$0")/lib.sh"
make_repo dev
write_board

export AC_CALLS=$T/ac-calls
cat > "$T/bin/fake-ac" <<'SH'
#!/bin/bash
# call <server> <tool> --json <args> --text
printf '%s %s\n' "$3" "$5" >> "$AC_CALLS"
case "$3" in
  slack_read_thread) jq -nc --arg t "$(cat "$FIX/thread" 2>/dev/null)" '{messages: $t}'; exit ;;
  slack_search_public_and_private) ;;
  *) echo '{}'; exit 0 ;;
esac
page=$(printf '%s' "$5" | jq -r '.cursor // "p1"')
# A search from the end moment on has pages of its own, when a test made them.
[ ! -s "$FIX/slack-new-$page.json" ] || [ "$(printf '%s' "$5" | jq -r '.after // "0"')" -lt "$(cat "$FIX/new-from")" ] || page=new-$page
cat "$FIX/slack-$page.json" 2>/dev/null
SH
chmod +x "$T/bin/fake-ac"

# msg <ts> <channel> <author id> [thread ts] [text]
msg() {
  printf '### Result 1 of 9\nChannel: #x (ID: %s)\nFrom: Someone <s@example.com> (ID: %s)%s\nTime: x\nMessage_ts: %s\nPermalink: [link](https://x.example/archives/%s/p1%s)\nText: \n> %s\n\n---\n\n' \
    "$2" "$3" "$([ "$3" = U00 ] && echo '  [BOT]')" "$1" "$2" "${4:+?thread_ts=$4&cid=$2}" "${5:-hello}"
}
page() {  # page <name> <pagination info>, the results on stdin
  jq -Rsc --arg p "$2" '{results: ("# Search Results for: \n\n" + .), pagination_info: $p}' > "$FIX/slack-$1.json"
}
END='End of results - No more pages available.'
S=1798025220     # 2026-12-23T11:27:00Z
new_home() {
  runs=$((runs + 1)); export HOME=$T/home$runs; W=$HOME/.claude/watchloop; mkdir -p "$W"
  printf 'C1\nC2\nD1\n' > "$W/gate-slack-channels"
  jq -nc '{since: "1791876775.000000", self: "ULOOP", channels: {C1: "1798021891.000100"},
           threads: [{channel: "C1", ts: "1798000000.000100", status: "answered", handled: "1798000000.000100"}],
           pending_prod_orders: [1]}' > "$W/T-slack.json"
  : > "$AC_CALLS"; guard_hook
}
# guard_hook [matcher] [command]: the merge guard in the settings of the session
guard_hook() { jq -nc --arg m "${1:-Bash|mcp__.*}" --arg c "${2:-$skill/lo-merge.sh guard}" \
  '{hooks: {PreToolUse: [{matcher: $m, hooks: [{type: "command", command: $c}]}]}}' > "$HOME/.claude/settings.json"; }
cu() { OUT=$(env LO_PREFIX=T LO_SLACK=1 LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z AGENT_CODEMODE="$T/bin/fake-ac" \
         ${CU_ENV:-} bash "$skill/lo-slack-catchup.sh" "$@" 2>&1); }
is() { printf '%s' "$OUT" | jq -e "$1" >/dev/null; }
state() { jq -e "$1" "$W/T-slack-catchup.json" >/dev/null; }
record() { jq -e "$@" "$W/T-slack.json" >/dev/null; }

{ msg $((S+10)).000100 C1 U1; msg $((S+20)).000100 C1 U1 1798000000.000100
  msg $((S+30)).000100 C9 U1; msg $((S+40)).000100 C1 U00; msg $((S+50)).000100 D1 ULOOP; } | page p1 'For the next page of results use cursor `p2`'
{ msg $((S+60)).000100 D1 U2 '' 'Message_ts: 1.1'; msg $((S+70)).000100 C1 U2; } | page p2 "$END"

new_home
CU_ENV=LO_SLACK=0 cu line;               check "off without LO_SLACK" test -z "$OUT"
CU_ENV=LO_SLACK_CATCHUP_SINCE= cu line;  check "off without a start moment" test -z "$OUT"
check "off calls nothing" test ! -s "$AC_CALLS"
CU_ENV=LO_SLACK_CATCHUP_SINCE=yesterday-ish cu line
check "a start moment that is no time is an error" is '.error | test("not a time")'

cu line --peek;  check "a peek starts nothing, and says there is no list yet" eval '[ ! -s "$W/T-slack-catchup.json" ] && is .error'
cu line
check "every page is read, from the start moment" test "$(grep -c slack_search "$AC_CALLS")" = 2
check "the search starts at the start moment" grep -q '"after":"1798025220"' "$AC_CALLS"
check "a thread, a channel and a DM are listed; bots, own and unwatched are not" \
  is '[.next[] | [.channel, .thread, .n]] == [["C1", null, 2], ["C1", "1798000000.000100", 1], ["D1", null, 1]]'
check "listed, with the end moment" is '.listed and .left == 3 and (.until | tonumber) > 1798025220'
check "which lies two minutes back: the search shows a message late" is '(now - (.until | tonumber)) | . >= 119 and . < 170'
: > "$AC_CALLS"; cu line; check "the list is made once" test ! -s "$AC_CALLS"

cu done C2;      check "a conversation that is not listed is refused" state '.done == []'
cu done C1/1798000000.000100; check "done takes one off" test "$OUT" = "slack catch-up: 2 conversation(s) left"
check "the watch's record stays as it was" record '.since == "1791876775.000000"'
cu done C1 D1
check "the last one finishes it" state '.finished'
check "the usual watch goes on from the end moment" record --slurpfile s "$W/T-slack-catchup.json" \
  '"\($s[0].until).000000" as $u | .since == $u and .channels.C1 == $u and .threads[0].handled == $u and .pending_prod_orders == [1]'
cu line;         check "finished is quiet" test -z "$OUT"

# A search that fails is said, never taken for an empty list.
new_home; : > "$FIX/slack-p2.json"
cu line; check "a failed page: an error, not a full list" is '(.listed | not) and (.error | test("search failed")) and .left == 2'
{ msg $((S+20)).000100 C1 U1 1798000000.000100; msg $((S+60)).000100 D1 U2; } | page p1 "$END"
: > "$AC_CALLS"; cu line
check "the next run goes on from the newest message" grep -q "\"after\":\"$((S+50))\"" "$AC_CALLS"
check "and lists nothing twice" is '.listed and [.next[].n] == [1, 1, 1]'
# A list that is not complete shows no conversation, and none comes off.
new_home; : > "$FIX/slack-p2.json"; msg $((S+10)).000100 C1 U1 | page p1 'For the next page of results use cursor `p2`'; cu line
check "not complete: no conversation is shown" is '(has("next") | not) and .left == 1'
cu done C1; check "and none can be taken off" eval 'state ".done == []" && printf "%s" "$OUT" | grep -q "not complete"'
# A message that started a thread is part of that thread.
new_home; { msg $((S+10)).000100 C1 U1; msg $((S+20)).000100 C1 U1 $((S+10)).000100; msg $((S+30)).000100 C1 U2; } | page p1 "$END"; cu line
check "a message and its replies are one conversation" is "[.next[] | [.thread, .n]] == [[\"$((S+10)).000100\", 2], [null, 1]]"
cu old $((S+10)).000100; r=$?; cu done C1 C1/$((S+10)).000100
check "after the end, a message from before it is still old" eval '[ "$r" = 0 ] && cu old $((S+10)).000100'
check "a new one is not" eval '! cu old $(( $(date +%s) + 60 )).000100'
new_home; echo '' | page p1 "$END"; cu line
check "nothing missed: finished at once" test -z "$OUT"
check "nothing missed: state says so" state '.finished'

# The gate.
gate() { KEEP_STATE=1 run_gate LO_PREFIX=T LO_SLACK=1 AGENT_CODEMODE="$T/bin/fake-ac" "$@"; }
new_home; msg $((S+10)).000100 C1 U1 | page p1 "$END"
gate; check "no setting: no line" test -z "$(line SLACK-CATCHUP)"
gate LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z
check "the gate prints the line" on SLACK-CATCHUP '.left == 1'
check "and remembers that it did" test "$(cut -d" " -f1 "$W/gate-slack-catchup-shown")" -gt 0
gate LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z
check "shown and untouched: not work again at once" test -z "$(line SLACK-CATCHUP)"
again() { echo "$(( $(date +%s) - $1 )) $2" > "$W/gate-slack-catchup-shown"; gate LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z; }
again 2000 1; check "half an hour later it wakes again" on SLACK-CATCHUP '.left == 1'
again 2000 2; check "the next time only after an hour" test -z "$(line SLACK-CATCHUP)"
again 50000 40; check "16 hours at most" test -z "$(line SLACK-CATCHUP)"
again 58000 40; check "and then again" on SLACK-CATCHUP '.left == 1'
cu done C1
gate LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z
check "finished: the gate is quiet" test -z "$(line SLACK-CATCHUP)"

# A reply that came right before the first run, in an older thread nobody
# watches: the search finds it, and the first watch shows it.
SINCE=LO_SLACK_CATCHUP_SINCE=2026-12-23T11:27:00Z
new_home; msg $((S+10)).000100 C1 U1 | page p1 "$END"; gate $SINCE
U=$(jq .until "$W/T-slack-catchup.json"); echo "$U" > "$FIX/new-from"; echo "a reply" > "$FIX/thread"
{ msg $((U+60)).000100 C1 U2 1790000000.000100; msg $((U+61)).000100 C1 ULOOP 1790000001.000100; msg $((U+62)).000100 C1 U00 1790000002.000100
  msg $((U+63)).000100 C9 U2 1790000003.000100; } | page new-p1 'For the next page of results use cursor `new-p2`'
msg $((U+64)).000100 D1 U2 | page new-p2 "$END"
gate $SINCE; check "right after the first run the search is not complete yet" eval '! line SLACK | grep -q 1790000000'
jq '.until -= 300' "$W/T-slack-catchup.json" > "$T/s" && cp "$T/s" "$W/T-slack-catchup.json"; echo $((U-300)) > "$FIX/new-from"
KEEP=$(cat "$W/T-slack-catchup.json"); GATE_ARG=--peek gate $SINCE; check "a peek takes nothing over" test "$(cat "$W/T-slack-catchup.json")" = "$KEEP"
: > "$FIX/slack-new-p2.json"; gate $SINCE; check "a search that fails is tried again" state '.taken != true'
msg $((U+64)).000100 D1 U2 | page new-p2 "$END"
gate $SINCE; check "then every newer message of a person is shown, its thread too" on SLACK 'map([.channel, .thread]) | index([["C1", "1790000000.000100"]])'
check "and only those: no own, no bot, no channel it does not watch" on SLACK 'map(.thread // empty) | map(select(startswith("17900000"))) == ["1790000000.000100"]'
GATE_ARG=--slack-ack gate $SINCE
gate $SINCE; check "and is shown once" eval '! line SLACK | grep -q 1790000000'
unlink "$FIX/slack-new-p1.json"; unlink "$FIX/slack-new-p2.json"

# Without the hook only words keep the loop from posting: no Slack at all.
off() { check "$1" eval 'grep -q "^SLACK-ERROR: .*lo-merge.sh guard" <<<"$OUT" && [ "$(grep -c "^SLACK" <<<"$OUT")" = 1 ] && ! grep -q slack_ "$AC_CALLS"'; }
new_home; unlink "$HOME/.claude/settings.json"; gate $SINCE; off "no settings: no Slack work, and one error"
GATE_ARG=--peek gate $SINCE;                                   off "also on a peek"
guard_hook Bash; gate $SINCE;                         off "a hook that does not see the Slack tools"
guard_hook 'mcp__.*'; gate $SINCE;                    off "or not the shell"
guard_hook '.*' "$skill/lo-merge.sh guard agent"; gate $SINCE; off "the hook of a coding agent"
guard_hook '.*' "/nowhere/lo-merge.sh guard"; gate $SINCE; off "a script that is not there"
guard_hook; jq '.disableAllHooks = true' "$HOME/.claude/settings.json" > "$T/s"; cp "$T/s" "$HOME/.claude/settings.json"; gate $SINCE; off "hooks that are switched off"
echo '{' > "$HOME/.claude/settings.json"; gate $SINCE; off "settings that cannot be read"
gate $SINCE LO_SLACK_POST=1; off "a loop that may post needs it too"
guard_hook; gate $SINCE LO_SLACK_POST=1; check "and reads Slack with it" eval '! grep -q SLACK-ERROR <<<"$OUT" && grep -q slack_ "$AC_CALLS"'
mkdir -p "$T/conf"; guard_hook '*'; mv "$HOME/.claude/settings.json" "$T/conf/"; gate $SINCE CLAUDE_CONFIG_DIR="$T/conf"; check "the settings are those of the session's own folder" eval '! grep -q SLACK-ERROR <<<"$OUT" && grep -q slack_ "$AC_CALLS"'
gate LO_SLACK=0; check "Slack off: no error" eval '! grep -q SLACK-ERROR <<<"$OUT"'

# --- reading and posting are two settings ---
D=/tmp/lo-research-$(id -u)/test-$$; mkdir -p "$D"; echo hello > "$D/a.md"; : > "$AC_CALLS"
rep() { OUT=$(env LO_REPO="$T" AGENT_CODEMODE="$T/bin/fake-ac" "$@" bash "$skill/lo-research.sh" reply C012345678 1791729000.000200 "$D" a.md 2>&1); }
rep LO_SLACK=1; check "LO_SLACK=1 alone posts nothing" eval 'grep -q "not posted" <<<"$OUT" && [ ! -s "$AC_CALLS" ]'
rep LO_SLACK=1 LO_SLACK_POST=1; check "with LO_SLACK_POST=1 it posts" grep -q slack_send_message "$AC_CALLS"
unlink "$D/a.md"; rmdir "$D"
finish
