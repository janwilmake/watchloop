#!/bin/bash
# lo-merge.sh: a merge order read in Slack, the merge guard, and the merge and
# after-merge agents.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
. "$(dirname "$0")/accounts-lib.sh"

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
TH() { printf '=== THREAD PARENT MESSAGE ===\nMessage TS: 1.1\n%s\n--- Reply 1 of 1 ---\nMessage TS: %s\nmerge it\n' "$1" "${2:-$TS}" > "$TICKET.thread"; }
TH 'about #7 and #9'; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "in a thread about two PRs" says "names #7 alone"
TH 'https://github.com/o/r/pull/7 is ready' 1.2; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "a link that names another thread" says "not in the thread"
wrote lead@example.com "merge #7"; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "also when the message names the PR" says "not in the thread"
for x in "Do not merge #7" "don’t merge #7" "never merge #7" "merge #7? no" "wait with the merge of #7" "#7 niet mergen" "hold off, merge #7 later" "please merge #7 without me... cancel that" \
  "merge #7 if Luc approves" "merge #7 when CI is green" "merge #7 once #8 is in" "merge #7 after lunch" "merge #7 tomorrow" "can we merge #7?" "I'd avoid merging #7" "#7 has merge conflicts, please fix" \
  "merge #7 als Luc akkoord is" "merge #7 zodra de build groen is" "merge #7 wanneer het kan" "merge #7 nadat #8 erin zit" "merge #7 na de lunch" "merge #7 morgen" "kan #7 gemerged worden?" "merge #7 straks" "vermijd een merge van #7" "merge #7 indien het mag" "merge #7 on Monday" \
  "merge #7 as soon as CI passes" "merge #7 at 5pm" "merge #7 at 5" "merge #7 by 5 p.m." "merge #7, 17:00" "merge #7 at noon" "merge #7 at five" "merge #7 in an hour" "merge #7 in 10 minutes" "merge #7 this afternoon" "merge #7 end of day" \
  "merge #7 zo gauw de build groen is" "merge #7 zo snel als het kan" "merge #7 om 17:00" "merge #7 om 5 uur" "merge #7 om vijf" "merge #7 om half zes" "merge #7 over een uur" "merge #7 over 10 min" "merge #7 vanmiddag" "merge #7 om 17.00" "merge #7 eind van de dag"; do
  wrote lead@example.com "$x"; merge order 7 --link $L; check "no order: $x" says "plain order"; done
for x in "7 people like it" "#7 looks nice" "submerged #7"; do wrote lead@example.com "$x"; merge order 7 --link $L; check "no order: $x" says "does not say to merge"; done
wrote lead@example.com "merge it, 7 people like it"; merge order 7 --link $L; check "a number that is no PR" says "does not name"
for x in "merge 7" "Merge PR 7 please" "https://github.com/o/r/pull/7 merge" "ok, #7 mag gemerged" "merge https://github.com/o/r/pull/7?w=1" "merge https://github.com/if/not/pull/7" "merge #7 at 5d3f9a1" "merge #7 now" "merge #7 (release 2.15)" "merge #7, om de demo te halen"; do wrote lead@example.com "$x"; merge order 7 --link $L; check "an order: $x" says recorded; done
wrote lead@example.com "merge it"; TH 'https://github.com/o/r/pull/7 is ready'; merge order 7 --link "$L?thread_ts=1.1&cid=C1"; check "in a thread about this one" says recorded
wrote Lead@example.com "Merge #7 please"; merge order 7 --link $L; check "a person on the list" says recorded
check "no email and no text is stored" not grep -riqE 'lead@|please' "$HOME/.claude/watchloop/orders"
merge check 7;                                        check "the order still stands" says "every line holds"
wrote lead@example.com "Merge #7 and #8";  merge run 7; check "edited since: no merge" says "was changed in Slack"
wrote lead@example.com "Do not merge #7";  merge run 7; check "edited into the opposite: no merge" says "plain order"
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
wrote a@example.com "merge #7"; merge order 7 --link $L --production; check "but the full gate alone is no production order" says "LO_SLACK_PROD_EMAILS"
LO_SLACK_PROD_EMAILS=a@example.com merge order 7 --link $L --production; check "with the production list it is" says recorded

# --- the hook in the loop's own session ---
hook_() { OUT=$(jq -nc --arg s "$1" --arg t "$2" --arg c "$3" '{session_id: $s, tool_name: $t, tool_input: {command: $c}}' | bash "$skill/lo-merge.sh" guard 2>&1); rc=$?; }
echo loop-1 > "$HOME/.claude/watchloop/loop-sessions"
export LO_BASE=dev
for c in 'gh pr merge 7' 'gh pr -R o/r merge 7' 'gh -R o/r pr merge 7' 'gh --repo=o/r pr merge 7' 'gh pr "merge" 7' "gh 'pr' merge 7" $'gh pr \\\n merge 7' $'cd x\ngh pr merge 7' 'x=$(gh pr merge 7)' 'echo "`gh pr merge 7`"' 'bash -c "gh pr merge 7"' 'for n in 7; do gh pr merge $n; done' 'GH_TOKEN=x timeout 5 gh pr merge 7' 'echo 7 | xargs -n1 gh pr merge' 'gh api -X PUT repos/o/r/pulls/7/merge' 'gh api --method=PUT repos/o/r/pulls/7/merge' 'gh api repos/o/r/merges -f base=dev -f head=x' "gh api graphql -f query='mutation{mergePullRequest(input:{}){x}}'" 'gh api graphql -F query=@/nowhere/q' 'gh api graphql -f query="$(cat q)"' 'gh api -X PATCH repos/o/r/git/refs/heads/dev -f sha=1' 'git push origin HEAD:dev' 'git push origin +x:refs/heads/dev' 'git -C . push origin main' 'git push --all' 'scripts/set-merge-order.sh 7 me' 'bash scripts/set-merge-order.sh 7' $'bash <<X\ngh pr merge 7\nX' 'eval "gh pr merge 7"' 'curl -X PUT https://api.github.com/repos/o/r/pulls/7/merge' 'cd /nowhere && git push origin dev' 'agent-codemode call slack slack_send_message --json {}' '(gh pr merge 7)' 'true && { gh pr merge 7; }' 'if gh pr merge 7; then echo; fi' 'gh $x merge 7'; do hook_ LOOP-1 Bash "$c"; check "the loop cannot: $c" test "$rc" = 2; done
for c in 'gh stack merge 7 --yes' 'gh stack -R o/r merge 7' 'gh extension exec stack merge 7' 'git checkout dev && git merge feature/x && git push' 'git switch dev; git push origin HEAD' 'git checkout -B dev origin/dev && git push' 'B=dev; git push origin "HEAD:$B"' 'export B=dev && git push origin HEAD:${B}' 'M=merge; gh pr $M 7' 'for b in dev; do git push origin $b; done' 'git push --repo origin HEAD:dev' 'git push --repo=origin dev' "git push origin 'refs/heads/*:refs/heads/*'" 'git push origin :' \
  $'git commit -m "$(cat <<\'EOF\'\nit doesn\'t (yet\nEOF\n)" && git push origin dev' $'git commit -m "$(cat <<\'EOF\'\nit doesn\'t\nEOF\n)"; gh pr merge 7' $'cat <<EOF\n$(gh pr merge 7)\nEOF' $'echo "$(cat <<-\'A\'\n\tdon\'t\n\tA\ngit push origin dev)"' 'echo $(( 1 << 2 )); gh pr merge 7' $'x=$(ls # don\'t\n); git push origin dev'; do hook_ LOOP-1 Bash "$c"; check "nor: $c" test "$rc" = 2; done
hook_ loop-1 Bash "git push origin HEAD";            check "nor push the base branch by standing on it" test "$rc" = 2
hook_ loop-1 mcp__linear__MergePullRequest "";        check "nor through Linear" test "$rc" = 2
echo 'mutation{mergePullRequest(input:{}){x}}' > "$T/q"; hook_ loop-1 Bash "gh api graphql -F query=@$T/q"; check "nor with a query in a file" test "$rc" = 2
for c in 'grep -rn "gh pr merge" .' 'gh pr comment 7 --body "do not gh pr merge this; git push origin dev"' $'cat > p <<\'X\'\nnever run gh pr merge\nit\'s bad\nX\necho done' 'gh pr view 7 --json mergeable,mergeStateStatus' 'gh pr list --state merged' 'git merge origin/dev' 'git push -u origin feature/x' 'gh api repos/o/r/pulls/7/merge' 'gh api repos/o/r/pulls/7/comments -f body=merge' 'cat scripts/set-merge-order.sh' './lo-merge.sh run 7' 'echo "gh pr merge 7" # gh pr merge' "gh api graphql -f query='query{repository{x}}' -f o=1" 'cd /tmp && ls' 'gh -R o/r pr view 7' 'agent-codemode call slack slack_read_thread' 'git log --oneline | grep merge' "jq '.a | select(.b)' f" 'echo $((1+2)) ${x:-y}' 'ls 2>&1 | tail -1' 'git commit -m "gh pr merge"' 'git checkout -b feature/x && git push -u origin HEAD' 'git checkout dev && git switch -c feature/x && git push -u origin HEAD' 'git checkout -b feature/x && git checkout dev -- a.ts && git push origin HEAD' 'B=feature/x; git push -u origin "$B"' \
  $'gh pr create --title t --body "$(cat <<\'EOF\'\n## Post-merge runbook\nIt doesn\'t (yet) `x` $(y\nEOF\n)"' $'git commit -m "$(cat <<\'EOF\'\nfix: it\'s the merge :)\nEOF\n)" && git push -u origin feature/x' $'git commit -F - <<\'EOF\'\nMerge: don\'t\nEOF'; do hook_ loop-1 Bash "$c"; check "it can: $c" test "$rc" = 0; done
hook_ loop-1 Bash "echo 'merge";                      check "a command nobody can read: it says how to write it" eval '[ "$rc" = 2 ] && says "--body-file" && says "git commit -F" && ! says "merges only"'
hook_ loop-1 Bash "git push origin dev 'x";           check "also one that holds a push" test "$rc" = 2
hook_ loop-1 Bash "echo 'x";                          check "one without either is left alone" test "$rc" = 0
# The real commit messages of this repository, in the form an agent writes them.
git -C "$ROOT" log -300 --format='%B%x00' > "$T/messages"
bad=0 all=0
while IFS= read -r -d '' m; do
  all=$((all + 1)); hook_ loop-1 Bash "$(printf $'git commit -m "$(cat <<\'EOF\'\n%s\nEOF\n)" && git push -u origin feature/x' "$m")"
  [ "$rc" = 0 ] || { bad=$((bad + 1)); echo "refused: $OUT: ${m:0:80}"; }
done < "$T/messages"
check "none of the $all commit messages here is refused" eval '[ "$bad" = 0 ] && [ "$all" -gt 0 ]'
hook_ loop-1 mcp__slack__slack_send_message "";       check "it does not post in Slack by default" eval '[ "$rc" = 2 ] && says LO_SLACK_POST'
hook_ loop-1 mcp__slack__slack_add_reaction "";       check "nor react" test "$rc" = 2
hook_ loop-1 mcp__slack__slack_read_thread "";        check "it reads" test "$rc" = 0
export LO_SLACK_POST=1; hook_ loop-1 mcp__slack__slack_send_message ""; check "with LO_SLACK_POST=1 it posts" test "$rc" = 0; unset LO_SLACK_POST
mv "$skill/lo-merge-guard.py" "$T/kept"; hook_ loop-1 Bash ls; check "a guard that fails refuses" test "$rc" = 2; hook_ person Bash ls; check "but not a person's call" test "$rc" = 0; mv "$T/kept" "$skill/lo-merge-guard.py"
hook_ person Bash "gh pr merge 7";                    check "a person's session is left alone" test "$rc" = 0

reset; spawn LO_BACKEND=orca; F=$(ls "$O"/agent-1-*/settings.json)
again=$(jq -r '.hooks.PreToolUse[].hooks[].command | select(test("lo-merge"))' "$F")
jq -nc '{session_id: "x", tool_name: "Bash", tool_input: {command: "gh pr -R o/r merge 7"}}' | sh -c "$again" 2>/dev/null; check "a coding agent has the same guard" test $? = 2
jq -nc --arg c "$skill/lo-merge.sh run 7" '{session_id: "x", tool_name: "Bash", tool_input: {command: $c}}' | sh -c "$again" 2>/dev/null; check "without the loop's own way" test $? = 2
until_ok 30 free; sweep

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
