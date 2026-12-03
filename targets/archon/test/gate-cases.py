#!/usr/bin/env python3
"""gate-cases.py — the pack's own decisions, offline: no model, no Archon, no network.

Runs the node scripts of the generated pack (targets/archon/pack) the way
Archon would, with a fake `gh` (test/gate/fake-gh) that serves one PR and a
fake `archon` (test/gate/fake-archon) that records each `trigger fire`.
Each PR comes from a recorded GraphQL reply of checks/test/fixtures, read by
classify-draft.sh as it is and turned into the REST replies pr-gate.sh reads.

The cases:

  fork      a fork's PR that carries the marker: no poll fires it, and a
            comment's start ignores it (B1)
  outsider  a stranger's comment on the loop's PR dispatches nothing; a member's
            does; FEEDBACK_LOGINS, when set, wins (B1)
  stuck     a stage that left no new evidence ends the run as stuck; the record
            holds the PR until it changes, in the router, the drafts poll and a
            comment's start; a stranger's comment or review does not release it,
            a trusted person's comment does; a failed run is fired again in the
            next hour (B2, S8, N1)
  nothing   a steward's start with no comment left to answer runs no agent (N2)
  protect   a pack built with --protect denies a push to that branch too; --out
            writes only a new or empty directory, or one an earlier build marked

Usage: targets/archon/test/gate-cases.py [work-dir]. By default each run works
in a new folder of its own under <base>/watchloop-gate-cases-<hash of this
checkout>, where <base> is $RUNNER_TEMP in GitHub Actions and
${XDG_CACHE_HOME:-~/.cache}/watchloop elsewhere (this user's own, mode 700),
so two checkouts, or two runs at once, share no file. It is left in place for
inspection; nothing is deleted. Exit 0 when every case passes.
"""
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
PACK = os.path.join(ROOT, "targets", "archon", "pack")
FIX = os.path.join(ROOT, "checks", "test", "fixtures")
NOW = "2026-12-02T10:00:00Z"
REPO = "acme/widgets"

failures = []
passed = [0]


def ok(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else ": " + detail))
    if not cond:
        failures.append(name)
    else:
        passed[0] += 1


# --- the pack's nodes ---------------------------------------------------------

def node_script(workflow, node_id):
    """The bash of one node of a generated workflow."""
    with open(os.path.join(PACK, workflow, workflow + ".yaml"), encoding="utf-8") as f:
        lines = f.read().split("\n")
    for i, line in enumerate(lines):
        if re.match(r"^\s*- id: %s$" % re.escape(node_id), line):
            for j in range(i + 1, len(lines)):
                m = re.match(r"^(\s*)bash: \|$", lines[j])
                if m:
                    ind = len(m.group(1))
                    out = []
                    for l in lines[j + 1:]:
                        if l.strip() and len(l) - len(l.lstrip()) <= ind:
                            break
                        out.append(l[ind + 2:])
                    return "\n".join(out)
    raise SystemExit("no bash node %s in %s" % (node_id, workflow))


def substitute(script, outputs):
    """Archon's `$node.output.field`, shell-quoted as Archon quotes it."""
    def rep(m):
        node, field = m.group(1), m.group(2)
        return shlex.quote(str(outputs[node][field]).lower() if isinstance(outputs[node][field], bool)
                           else str(outputs[node][field]))
    return re.sub(r"\$([a-z][a-z0-9-]*)\.output\.([a-z_]+)", rep, script)


class Case:
    def __init__(self, work, name, fixture, assoc=None, draft=None, start="classify",
                 feedback_logins=""):
        self.dir = os.path.join(work, name)
        self.state = os.path.join(work, name + "-state")
        os.makedirs(self.dir, exist_ok=True)
        os.makedirs(self.state, exist_ok=True)
        self.fixture = os.path.join(FIX, fixture)
        self.start = start
        self.feedback_logins = feedback_logins
        # The fake gh first, before anything can run: nothing here may reach GitHub.
        self.bindir = os.path.join(self.dir, "bin")
        os.makedirs(self.bindir, exist_ok=True)
        gh = os.path.join(self.bindir, "gh")
        if not os.path.lexists(gh):
            os.symlink(os.path.join(HERE, "gate", "fake-gh"), gh)
        self.ghconfig = os.path.join(self.dir, "gh-config")
        os.makedirs(self.ghconfig, exist_ok=True)
        # A work directory used before: start from nothing. Files are emptied,
        # never deleted; an empty stuck record is no record.
        for f in ("fired", "gh-calls", os.path.join(self.state, "watchloop-build", "stuck", "pr-42")):
            p = os.path.join(self.dir, f)
            if os.path.exists(p):
                open(p, "w").close()
        with open(self.fixture, encoding="utf-8") as f:
            pr = json.load(f)["data"]["repository"]["pullRequest"]
        self.number = pr["number"]
        self.write_rest(pr, assoc or {}, draft)

    def write_rest(self, pr, assoc, draft):
        def user(a):
            return None if a is None else {"login": a["login"], "type": "Bot" if a.get("__typename") == "Bot" else "User"}
        is_draft = pr["isDraft"] if draft is None else draft
        merged = pr["state"] == "MERGED"
        head_repo = "someone/widgets" if pr["isCrossRepository"] else REPO
        pull = {"number": pr["number"], "state": "closed" if pr["state"] != "OPEN" else "open",
                "merged_at": "2026-12-01T00:00:00Z" if merged else None, "draft": is_draft,
                "body": pr["body"], "user": user(pr["author"]),
                "head": {"sha": pr["headRefOid"], "ref": pr["headRefName"], "repo": {"full_name": head_repo}},
                "base": {"ref": pr["baseRefName"], "repo": {"full_name": REPO}}}
        comments = [{"id": c["databaseId"], "user": user(c["author"]), "body": c["body"],
                     "created_at": c["updatedAt"], "updated_at": c.get("lastEditedAt") or c["updatedAt"],
                     "author_association": assoc.get((c["author"] or {}).get("login"), "NONE")}
                    for c in pr["comments"]["nodes"]]
        reviews = [{"id": r["databaseId"], "user": user(r["author"]), "body": r.get("bodyText") or "",
                    "state": r["state"], "submitted_at": r["submittedAt"],
                    "author_association": assoc.get((r["author"] or {}).get("login"), "NONE")}
                   for r in (pr.get("reviews") or {}).get("nodes", [])]
        prs = [{"number": pr["number"], "isDraft": is_draft, "isCrossRepository": pr["isCrossRepository"],
                "state": pr["state"], "body": pr["body"], "updatedAt": "2026-12-01T00:00:00Z"}]
        for name, data in (("pull", pull), ("comments", comments), ("reviews", reviews), ("prs", prs)):
            with open(os.path.join(self.dir, name + ".json"), "w", encoding="utf-8") as f:
                json.dump(data, f)

    def edit(self, name, fn):
        p = os.path.join(self.dir, name + ".json")
        with open(p, encoding="utf-8") as f:
            data = json.load(f)
        data = fn(data)
        with open(p, "w", encoding="utf-8") as f:
            json.dump(data, f)

    def fired(self):
        p = os.path.join(self.dir, "fired")
        if not os.path.exists(p):
            return []
        with open(p, encoding="utf-8") as f:
            return [json.loads(l) for l in f if l.strip()]

    def clear_fired(self):
        open(os.path.join(self.dir, "fired"), "w").close()

    def env(self, bindir, outcomes):
        assert os.path.exists(os.path.join(bindir, "gh"))
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("LO_", "INPUTS_", "CLASSIFY_", "PG_", "GH_", "GITHUB_"))}
        e.update({
            # Should a call miss the fake gh, the real one has no login and no host.
            "GH_CONFIG_DIR": self.ghconfig, "GH_HOST": "github.invalid", "GH_TOKEN": "",
            "PATH": bindir + os.pathsep + e.get("PATH", ""),
            "GATE_CASE": self.dir, "GATE_LOGIN": "acme-dev",
            "PACK_DIR": PACK, "STATE_DIR": self.state,
            "NODE_SCRATCH_DIR": self.dir, "NODE_OUTCOMES_FILE": outcomes,
            "ARCHON_CLI_COMMAND": json.dumps([os.path.join(HERE, "gate", "fake-archon")]),
            "CLASSIFY_FIXTURE": self.fixture, "CLASSIFY_NOW": NOW, "CLASSIFY_RETRY_DELAYS": "0 0 0",
            "INPUTS_REPO": REPO, "INPUTS_OWNER": "night", "INPUTS_BASE_BRANCH": "dev",
            "INPUTS_REQUIRED_CHECK": "", "INPUTS_FEEDBACK_LOGINS": self.feedback_logins,
            "INPUTS_FEEDBACK_SINCE": "", "INPUTS_LOG_AUTHORS": "acme-dev", "INPUTS_UI_PATHS": "",
            "INPUTS_CORE_DIR": ROOT, "INPUTS_TRACKER": "", "INPUTS_TICKET_BINDING": "",
            "INPUTS_PR_BINDING": "pr.json", "INPUTS_POLLS": "tickets drafts comments",
            "INPUTS_PR": str(self.number), "INPUTS_START": self.start,
        })
        return e

    def run(self, workflow, node, outputs=None, nodes=None):
        """Run one node; return (exit, stdout JSON or text, stderr)."""
        outcomes = os.path.join(self.dir, "outcomes.json")
        with open(outcomes, "w", encoding="utf-8") as f:
            json.dump({"nodes": nodes or []}, f)
        bindir = self.bindir
        script = substitute(node_script(workflow, node), outputs or {})
        # The node runs in a directory outside any git repository: the router
        # cleans the run's own worktree, and this is not one.
        p = subprocess.run(["bash", "-c", script], cwd=self.dir, env=self.env(bindir, outcomes),
                           capture_output=True, text=True, timeout=120)
        out = p.stdout.strip()
        try:
            out = json.loads(out.split("\n")[-1])
        except ValueError:
            pass
        return p.returncode, out, p.stderr

    def gate(self, *args):
        bindir = self.bindir
        env = self.env(bindir, os.path.join(self.dir, "outcomes.json"))
        env.update({"LO_OWNER": "night", "LO_LOG_AUTHORS": "acme-dev", "LO_BASE": "dev",
                    "LO_FEEDBACK_LOGINS": self.feedback_logins,
                    "PG_STATE": os.path.join(self.state, "watchloop-build"),
                    "PG_CLASSIFY": os.path.join(ROOT, "checks", "classify-draft.sh")})
        p = subprocess.run(["bash", os.path.join(PACK, ".shared", "bin", "pr-gate.sh")] + list(args),
                           cwd=self.dir, env=env, capture_output=True, text=True, timeout=60)
        try:
            return p.returncode, json.loads(p.stdout)
        except ValueError:
            return p.returncode, p.stdout + p.stderr


def classify_done(output, iteration):
    """A completed router node of an earlier pass, as $NODE_OUTCOMES_FILE lists it."""
    return {"node_id": "pass.classify", "state": "completed", "output": output,
            "loop_group_path": [{"id": "pass", "iteration": iteration}]}


# --- the cases ----------------------------------------------------------------

def fork_case(work):
    print("# fork: a fork's PR that carries the marker")
    c = Case(work, "fork", "fork.json", assoc={"acme-pm": "MEMBER"})
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a fork's PR is not the loop's", code == 0 and v["ours"] is False and v["why"] == "from a fork", str(v))
    ok("pr-gate: its comments are no one's asks", v.get("asks") == "", str(v))
    code, out, err = c.run("build-sweep", "drafts")
    ok("drafts poll: fires nothing for it", code == 0 and c.fired() == [], "%s %s %s" % (out, c.fired(), err))
    c.edit("prs", lambda prs: [dict(p, isDraft=False) for p in prs])
    c.edit("pull", lambda p: dict(p, draft=False))
    code, out, err = c.run("build-sweep", "comments")
    ok("comment poll: a member's comment on it fires nothing", code == 0 and c.fired() == [],
       "%s %s %s" % (out, c.fired(), err))
    c.start = "steer"
    code, out, err = c.run("build-pr", "held")
    ok("a comment's start: ignored, no agent", code == 0 and out.get("go") is False and out.get("kind") == "ignored",
       "%s %s" % (out, err))
    code, out, err = c.run("build-pr", "enter", outputs={"held": out})
    ok("enter: the run ends as ignored", code == 0 and out.get("go") is False and out.get("kind") == "ignored",
       "%s %s" % (out, err))


def outsider_case(work):
    print("# outsider: a stranger's comment on the loop's PR")
    c = Case(work, "outsider", "unanswered-comment.json", assoc={"acme-pm": "NONE"}, draft=False)
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: the PR is the loop's", code == 0 and v["ours"] is True, str(v))
    ok("pr-gate: a stranger's comment is no ask", v["asks"] == "" and v["ids"] == "", str(v))
    ok("pr-gate: classify-draft.sh hears no one", v["feedback"] == "-", str(v))
    code, out, err = c.run("build-sweep", "comments")
    ok("comment poll: fires nothing", code == 0 and c.fired() == [], "%s %s %s" % (out, c.fired(), err))
    c.edit("pull", lambda p: dict(p, draft=True))
    code, v = c.gate("classify", REPO, str(c.number))
    ok("router: a draft with only a stranger's comment is not needs-answer",
       code == 0 and v["state"] == "ready", str(v))

    print("# member: the same comment by a member of the repository")
    c = Case(work, "member", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False)
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a member's comment is an ask", v["asks"] == "comment 1000000003 by acme-pm", str(v))
    code, out, err = c.run("build-sweep", "comments")
    f = c.fired()
    ok("comment poll: fires the steward once, on that comment",
       code == 0 and len(f) == 1 and "start=steer" in f[0] and
       any(re.fullmatch(r"steer-%d-1000000003-\d{10}" % c.number, a) for a in f[0]), "%s %s" % (f, err))
    c.edit("pull", lambda p: dict(p, draft=True))
    code, v = c.gate("classify", REPO, str(c.number))
    ok("router: needs-answer, with the ask for the steward",
       v["state"] == "needs-answer" and v["asks"] == "comment 1000000003 by acme-pm", str(v))

    print("# feedback_logins: set, it wins over membership")
    c = Case(work, "logins", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False,
             feedback_logins="acme-lead")
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a member not in FEEDBACK_LOGINS is no ask", v["asks"] == "", str(v))
    code, out, err = c.run("build-sweep", "comments")
    ok("comment poll: fires nothing", code == 0 and c.fired() == [], "%s %s" % (c.fired(), err))


def stuck_case(work):
    print("# stuck: a stage that left no new evidence")
    c = Case(work, "stuck", "no-review.json", assoc={})
    code, first, err = c.run("build-pr", "classify")
    ok("router: needs-review, not stuck", code == 0 and first.get("state") == "needs-review"
       and first.get("stuck") is False, "%s %s" % (first, err))
    # Pass 2 of the same run: the reviewer ran, and nothing on the PR changed.
    code, again, err = c.run("build-pr", "classify", nodes=[classify_done(first, 1)])
    ok("router, next pass, same evidence: stuck", code == 0 and again.get("stuck") is True, "%s %s" % (again, err))
    leaves_out = run_next(c, again)
    ok("next: the pass ends the loop as stuck", leaves_out.get("outcome") == "stuck", str(leaves_out))
    res = run_result(c, again, leaves_out)
    ok("result: the run's outcome is stuck", res.get("outcome") == "stuck", str(res))
    code, fresh, err = c.run("build-pr", "classify")
    ok("router, a new run: the record holds it", fresh.get("stuck") is True, "%s %s" % (fresh, err))
    code, out, err = c.run("build-sweep", "drafts")
    ok("drafts poll: does not fire a stuck draft", code == 0 and c.fired() == [], "%s %s" % (c.fired(), err))

    # N1: a stranger comments, and reviews, then edits the comment. None of it
    # is evidence: the record still holds the PR.
    stranger = {"id": 4000000001, "user": {"login": "mallory", "type": "User"}, "body": "bump",
                "created_at": "2026-12-02T09:00:00Z", "updated_at": "2026-12-02T09:30:00Z",
                "author_association": "NONE"}
    c.edit("comments", lambda cs: cs + [stranger])
    c.edit("reviews", lambda rs: rs + [{"id": 4000000002, "user": {"login": "mallory", "type": "User"},
                                         "body": "lgtm", "state": "COMMENTED",
                                         "submitted_at": "2026-12-02T09:40:00Z", "author_association": "NONE"}])
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a stranger's comment and review leave the record in force",
       v.get("stuck_at") == "needs-review" and v.get("asks") == "", str(v))
    code, held_s, err = c.run("build-pr", "classify")
    ok("router, a new run after a stranger's comment: still stuck", held_s.get("stuck") is True,
       "%s %s" % (held_s, err))
    code, out, err = c.run("build-sweep", "drafts")
    ok("drafts poll: a stranger's comment fires nothing", code == 0 and c.fired() == [],
       "%s %s" % (c.fired(), err))
    # A trusted person's comment is evidence: it releases the PR.
    member = dict(stranger, id=4000000003, user={"login": "acme-pm", "type": "User"},
                  body="please look again", author_association="MEMBER",
                  created_at="2026-12-02T09:50:00Z", updated_at="2026-12-02T09:50:00Z")
    c.edit("comments", lambda cs: cs + [member])
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a member's comment releases it", v.get("stuck_at") == "", str(v))
    c.edit("comments", lambda cs: [x for x in cs if x["id"] != member["id"]])
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: the record is untouched; the evidence decides", v.get("stuck_at") == "needs-review", str(v))

    # Something changes on the PR: a push.
    c.edit("pull", lambda p: dict(p, head=dict(p["head"], sha="0" * 40)))
    code, moved, err = c.run("build-pr", "classify")
    ok("router, after a push: not stuck", moved.get("stuck") is False, "%s %s" % (moved, err))
    code, moved2, err = c.run("build-pr", "classify", nodes=[classify_done(first, 1)])
    ok("router, after a push, next pass: not stuck either", moved2.get("stuck") is False, str(moved2))
    code, out, err = c.run("build-sweep", "drafts")
    f = c.fired()
    ok("drafts poll: fires it again, keyed by verdict, evidence and hour",
       code == 0 and len(f) == 1 and any(re.fullmatch(r"pr-%d-needs-review-\d+-\d{10}" % c.number, a) for a in f[0]),
       "%s %s" % (f, err))
    # S8: the same draft, unchanged, fired again: the same delivery id within
    # the hour (Archon drops it), a new one the next hour (a failed run retries).
    c.clear_fired()
    c.run("build-sweep", "drafts")
    g = c.fired()
    ok("drafts poll: an unchanged draft gets the same delivery id within the hour",
       len(g) == 1 and g[0] == f[0], "%s vs %s" % (g, f))

    print("# stuck steward: a comment's start that changed nothing")
    c = Case(work, "steer", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    code, held, err = c.run("build-pr", "held")
    ok("held: free, with the member's ask", held.get("go") is True and "1000000003" in held.get("asks", ""),
       "%s %s" % (held, err))
    steer = {"node_id": "pr-comment-steer", "state": "completed", "output": {"route": "answered", "request": ""}}
    code, enter, err = c.run("build-pr", "enter", outputs={"held": held}, nodes=[steer])
    ok("enter: the steward left no evidence: stuck", enter.get("kind") == "stuck" and enter.get("go") is False,
       "%s %s" % (enter, err))
    code, held2, err = c.run("build-pr", "held")
    ok("held, next start: the record holds it", held2.get("kind") == "stuck", "%s %s" % (held2, err))
    code, out, err = c.run("build-sweep", "comments")
    ok("comment poll: does not fire it again", code == 0 and c.fired() == [], "%s %s" % (c.fired(), err))


def nothing_case(work):
    print("# nothing: a steward's start with no comment left to answer")
    c = Case(work, "nothing", "unanswered-comment.json", assoc={"acme-pm": "NONE"}, draft=False, start="steer")
    code, held, err = c.run("build-pr", "held")
    ok("held: stopped, no agent", code == 0 and held.get("kind") == "stopped" and held.get("go") is False,
       "%s %s" % (held, err))
    code, enter, err = c.run("build-pr", "enter", outputs={"held": held})
    ok("enter: does not go on", enter.get("go") is False and enter.get("kind") == "stopped", "%s %s" % (enter, err))
    nodes = [{"node_id": "held", "state": "completed", "output": held},
             {"node_id": "enter", "state": "completed", "output": enter}]
    code, res, err = c.run("build-pr", "result", nodes=nodes)
    ok("result: the run's outcome is stopped", isinstance(res, dict) and res.get("outcome") == "stopped",
       "%s %s" % (res, err))
    # The steward node itself: its when needs held to go.
    text = open(os.path.join(PACK, "build-pr", "build-pr.yaml"), encoding="utf-8").read()
    ok("the steward runs only when held goes", "$held.output.go == true && $INPUTS.start == 'steer'" in text)


def protect_case(work):
    print("# protect: a pack built for another base branch")
    # Reused across runs: the build's own marker lets it write here again.
    out = os.path.join(work, "protect-out")
    p = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build-target"), "archon",
                        "--protect", "release/2026", "--out", out], capture_output=True, text=True, timeout=120)
    ok("build-target --protect --out: writes the pack", p.returncode == 0, p.stdout + p.stderr)
    text = open(os.path.join(out, "build-pr", "build-pr.yaml"), encoding="utf-8").read()
    ok("its agents are denied a push to that branch", "Bash(git push * release/2026)" in text
       and "Bash(git push *:release/2026)" in text)
    own = open(os.path.join(PACK, "build-pr", "build-pr.yaml"), encoding="utf-8").read()
    ok("the repository's pack keeps the fixed names only", "release/2026" not in own
       and "Bash(git push * main)" in own)
    p = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build-target"), "archon",
                        "--protect", "x"], capture_output=True, text=True, timeout=120)
    ok("--protect without --out is refused", p.returncode != 0, p.stdout + p.stderr)
    p = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build-target"), "archon",
                        "--protect", "release/2027", "--out", out], capture_output=True, text=True, timeout=120)
    ok("--out: a directory of an earlier build (its marker) is written over",
       p.returncode == 0 and os.path.isfile(os.path.join(out, ".build-target")), p.stdout + p.stderr)
    other = os.path.join(work, "not-a-pack")
    os.makedirs(other, exist_ok=True)
    with open(os.path.join(other, "notes.txt"), "w", encoding="utf-8") as f:
        f.write("someone's files\n")
    p = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build-target"), "archon",
                        "--protect", "x", "--out", other], capture_output=True, text=True, timeout=120)
    ok("--out: a non-empty directory without the marker is refused, and left as it was",
       p.returncode == 2 and "not empty" in p.stdout and os.listdir(other) == ["notes.txt"],
       p.stdout + p.stderr)


def run_next(c, classify_out):
    nodes = [dict(classify_done(classify_out, 2))]
    code, out, err = c.run("build-pr", "next", nodes=nodes)
    return out if isinstance(out, dict) else {"error": "%s %s" % (out, err)}


def run_result(c, classify_out, next_out):
    nodes = [{"node_id": "enter", "state": "completed", "output": {"go": True, "kind": "free", "why": ""}},
             dict(classify_done(classify_out, 2)),
             {"node_id": "pass.next", "state": "completed", "output": next_out,
              "loop_group_path": [{"id": "pass", "iteration": 2}]}]
    code, out, err = c.run("build-pr", "result", nodes=nodes)
    return out if isinstance(out, dict) else {"error": "%s %s" % (out, err)}


def own_folder(path):
    """Make `path` (mode 700) and refuse it when it is a link or another
    user's: a shared temp folder must never hold this user's work files."""
    import stat
    os.makedirs(path, mode=0o700, exist_ok=True)
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        sys.exit("%s is not a folder of this user's own" % path)
    os.chmod(path, 0o700)
    return path


def run_folder(name):
    """A work folder of this run's own: a new run-* folder under
    <base>/<name>-<hash of this checkout>, where <base> is $RUNNER_TEMP in
    GitHub Actions and ${XDG_CACHE_HOME:-~/.cache}/watchloop elsewhere, this
    user's own, mode 700. Two checkouts, or two runs of one at the same time,
    never share a file. Nothing is deleted: a person clears it. <base>
    itself is left as it is: only the folders under it are made private."""
    import hashlib
    base = os.environ.get("RUNNER_TEMP") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "watchloop")
    os.makedirs(base, exist_ok=True)
    sub = own_folder(os.path.join(base, "%s-%s" % (name, hashlib.sha256(ROOT.encode()).hexdigest()[:12])))
    return tempfile.mkdtemp(prefix="run-", dir=sub)


def main(argv):
    work = argv[0] if argv else run_folder("watchloop-gate-cases")
    os.makedirs(work, exist_ok=True)
    inside = subprocess.run(["git", "-C", work, "rev-parse", "--is-inside-work-tree"],
                            capture_output=True, text=True).stdout.strip()
    if inside == "true":
        raise SystemExit("gate-cases.py: %s is inside a git repository; use a directory outside one" % work)
    print("# work directory: %s" % work)
    fork_case(work)
    outsider_case(work)
    stuck_case(work)
    nothing_case(work)
    protect_case(work)
    print("gate-cases: %s" % ("FAILED (%d)" % len(failures) if failures else "passed, %d cases" % passed[0]))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
