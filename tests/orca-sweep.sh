#!/bin/bash
# How an agent in Orca ends, and what happens to its worktree: removed when it
# is clean and pushed, else kept and reported.
. "$(dirname "$0")/orca-lib.sh"

fresh job; spawn LO_BACKEND=orca
check "background work: it ends" until_ok 40 free
check "but only after that work" grep -q job-over "$PLAN.job"
W=$(wt); git -C "$W" checkout -q -b feature/x; echo 1 > "$W/x"; git -C "$W" add x; git -C "$W" commit -qm x
sweep
check "commits nobody pushed: kept and said" eval 'says "kept worktree" && says "1 commit(s) not pushed" && [ -e "$W/x" ]'
check "the branch is free for the next agent" eval 'git rev-parse -q --verify feature/x >/dev/null && [ -z "$(git -C "$W" branch --show-current)" ]'
check "a problem report is written" grep -q 'not pushed' "$HOME/.claude/watchloop/problems.jsonl"
sweep; check "said once" test -z "$OUT"

# --- it is not ended while it works ---
for p in again sent-on; do
  fresh $p; spawn LO_BACKEND=orca; until_ok 40 free
  check "$p: not ended in its second stretch of work" grep -q second-over "$PLAN.job"
  grep -q second-over "$PLAN.job" || tail -n 5 "$O"/agent-1-*/{ended,refused} "$R/terminal.log" 2>/dev/null
  sweep
done

# --- the branches and the stash are the person's too ---
fresh; mkdir -p "$REPO/.hooks"; printf '#!/bin/sh\necho own-hook >> "%s"\n' "$T/own" > "$REPO/.hooks/post-commit"; chmod +x "$REPO/.hooks/post-commit"; : > "$T/own"
git config core.hooksPath "$REPO/.hooks"
git branch -q person origin/dev; git worktree add -q "$R/p" person; echo 1 > "$R/p/mine"; git -C "$R/p" add mine; git -C "$R/p" commit -qm mine; git worktree remove "$R/p"; mine=$(git rev-parse person)
git branch -q pushed origin/dev; echo s > "$REPO/s"; git add s; git stash push -q; stash=$(git rev-parse refs/stash)
spawn LO_BACKEND=orca; W=$(wt); until_ok 20 test -s "$PLAN.env"
check "a branch with commits on no remote is not moved" not as_agent checkout -q -f -B person origin/dev
check "and the agent hears why" git_says "on no remote"
check "nor deleted" not as_agent branch -q -D person
check "nor renamed" not as_agent branch -q -M person other
check "it is as it was" test "$(git rev-parse person)" = "$mine"
git init -q "$R/scratch"; as_agent -C "$R/scratch" -c user.name=t -c user.email=t@t.invalid commit -q --allow-empty -m s
check "a branch of that name in another repository" as_agent -C "$R/scratch" branch -q person
check "opens nothing here" not as_agent branch -q -D person
check "a pushed one may move" as_agent checkout -q -f -B pushed origin/dev
as_agent checkout -q -b own origin/dev; echo 1 > "$W/o"; git -C "$W" add o
check "the agent's own branch works: commit" as_agent -c user.name=t -c user.email=t@t.invalid commit -q -m o
check "the repository's own hook still runs" grep -q own-hook "$T/own"
check "amend" as_agent -c user.name=t -c user.email=t@t.invalid commit -q --amend -m o2
check "push" as_agent push -q -u origin own
check "not to the base branch" eval '! as_agent push -q origin HEAD:dev && git_says "no agent pushes to dev"'
check "nor to main or master, when nobody says what the default branch is" eval '! as_agent push -q origin HEAD:main && ! as_agent push -q origin HEAD:master'
check "switch away and delete" eval 'as_agent checkout -q --detach && as_agent branch -q -D own'
echo x >> "$W/.gitignore"; check "no stash is made" not as_agent stash push -q
check "nor dropped" eval '! as_agent stash drop -q && [ "$(git rev-parse refs/stash)" = "$stash" ]'
as_agent checkout -q -f; git branch -q person2 person; as_agent checkout -q person2; echo 2 > "$W/more"; git -C "$W" add more
check "a new commit on top of a person's branch is fine" as_agent -c user.name=t -c user.email=t@t.invalid commit -q -m more
as_agent checkout -q --detach; check "but not a step back" not as_agent branch -q -f person2 "$mine"
git push -q origin person2
as_agent checkout -q -f; git config --unset core.hooksPath
until_ok 30 free; sweep; check "amended commits do not keep a worktree" eval 'says "removed worktree"'
check "a person is not held to this" git branch -q -D person

# --- work that is easy to miss ---
fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free
echo 1 > "$W/d"; git -C "$W" add d; git -C "$W" commit -qm d; git -C "$W" checkout -q -b clean origin/dev
sweep; check "a commit on no branch, then a switch: kept" eval 'says "1 commit(s) not pushed" && [ -d "$W" ]'
fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free
git -C "$W" checkout -q -b back origin/dev; echo 1 > "$W/k"; git -C "$W" add k; git -C "$W" commit -qm k; git -C "$W" checkout -q --detach origin/dev
git -C "$W" checkout -q back; git -C "$W" commit -q --amend -m k2; git -C "$W" push -q -u origin back
sweep; check "a branch left, amended later and pushed: nothing is missing" eval 'says "removed worktree" && [ ! -d "$W" ]'
git branch -q mine2 origin/dev; git worktree add -q "$R/p" mine2; echo 1 > "$R/p/mine2"; git -C "$R/p" add mine2; git -C "$R/p" commit -qm mine2; git worktree remove "$R/p"
fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free; git -C "$W" checkout -q mine2; git -C "$W" checkout -q --detach origin/dev
sweep; check "a look at a person's branch keeps nothing" eval 'says "removed worktree" && git rev-parse -q --verify mine2 >/dev/null'
fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free; echo KEY=new > "$W/.env"
sweep; check "a changed .env: kept" eval 'says "1 changed file(s) that git ignores" && [ -d "$W" ]'
fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free
git -C "$W" checkout -q -b m1 origin/dev; echo 1 > "$W/f"; git -C "$W" add f; git -C "$W" commit -qm 1
git -C "$W" checkout -q -b m2 origin/dev; echo 2 > "$W/f"; git -C "$W" add f; git -C "$W" commit -qm 2; git -C "$W" merge m1 >/dev/null 2>&1
sweep; check "half a merge: kept as it is" eval 'says "middle of a merge" && git -C "$W" rev-parse -q --verify MERGE_HEAD >/dev/null'

# --- only its own processes ---
git push -q origin dev:trunk; git --git-dir="$R/remote.git" symbolic-ref HEAD refs/heads/trunk
fresh; spawn LO_BACKEND=orca; W=$(wt); check "the default branch is asked from the remote" grep -qx refs/heads/trunk "$O"/agent-1-*/protected
until_ok 30 free; n=$(dirname "$(ls "$O"/agent-1-*/slot)")
perl -e 'sleep 60' "$W/file" & editor=$!
# macOS hides the environment of its own programs; node, a real dev server, shows it.
if [ -d /proc/self ]; then LO_ORCA_RUN=$n perl -e 'sleep 60' & server=$!; LO_ORCA_RUN=/other$n perl -e 'sleep 60' & other=$!
elif type -P node >/dev/null; then LO_ORCA_RUN=$n node -e 'setTimeout(() => {}, 60000)' & server=$!; LO_ORCA_RUN=/other$n node -e 'setTimeout(() => {}, 60000)' & other=$!
else server=""; fi
sleep 1; sweep
[ -z "$server" ] || check "a server it left running is ended" not kill -0 "$server" 2>/dev/null
[ -z "$server" ] || check "one of an agent with the same name in another home is not" kill "$other"
check "a person's program with its path in the arguments is not" kill "$editor"

fresh; spawn LO_BACKEND=orca; W=$(wt); kill -9 "$(lock)"
check "a killed agent leaves a lock with a dead pid, which the gate reads as died" eval '[ -n "$(lock)" ] && ! held'
until_ok 10 eval '! kill -0 "$(cat "$O"/agent-1-*/claude.pid)" 2>/dev/null' || kill "$(cat "$O"/agent-1-*/claude.pid)"
echo new > "$W/new"
sweep; check "a new file: kept" eval 'says "1 changed or new file(s)" && [ -e "$W/new" ]'

fresh; spawn LO_BACKEND=orca; W=$(wt); until_ok 30 free
git -C "$W" checkout -q -b feature/y; echo 1 > "$W/y"; git -C "$W" add y; git -C "$W" commit -qm y; git -C "$W" push -q -u origin feature/y
OUT=$(LO_SLOT_SCAN=1 LO_BACKEND=orca LO_SLACK=0 LO_SWEEP=0 LO_FEEDBACK_SINCE=2000-01-01T00:00:00Z AGENT_CODEMODE=/none bash "$skill/gate.sh" 2>&1)
check "pushed: the gate's own sweep removes it" eval '[ ! -d "$W" ] && says "removed worktree"'
check "with the local branch" not git rev-parse -q --verify feature/y

fresh silent; spawn LO_BACKEND=orca LO_ORCA_START_MAX=2
check "no turn ever starts: ended" until_ok 20 free
check "and reported" grep -q 'never started its turn' "$HOME/.claude/watchloop/problems.jsonl"
sweep

check "nothing ever used --force" not grep -rq -- --force "$ORCA_CALLS"
finish
