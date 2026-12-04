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
  notes     a stage that only adds a note to the PR's log made no progress: the
            next pass is stuck; a review entry is progress. A note that looks
            like a stuck record neither holds nor releases a PR: only the
            gate's own form, at the current evidence, holds one
  author    the log author's own comment is a person's request here (the Warp
            target, whose runs write as a login of their own, ignores it)
  nothing   a steward's start with no comment left to answer runs no agent (N2)
  redraft   a rework's re-draft is the redraft node, with no model, never the
            steward's: the steward is told so, and the node drafts only an open
            PR of the loop's
  protect   a pack built with --protect denies a push to that branch too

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


def archon_quote(value):
    """How Archon 0.18.0 puts a node's output field into a bash node (its
    shell surface; read from the engine): a number or a boolean raw, anything
    else in single quotes with each ' written as '\\'' and an empty value as ''.
    A value it spills to a file (over 32 KiB) comes as $(cat '<file>'), which
    the pack only ever assigns, so it is not split either."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    return "'%s'" % str(value).replace("'", "'\\''")


def substitute(script, outputs):
    """Archon's `$node.output.field`, quoted as Archon quotes it."""
    def rep(m):
        node, field = m.group(1), m.group(2)
        return archon_quote(outputs[node][field])
    return re.sub(r"\$([a-z][a-z0-9-]*)\.output\.([a-z_]+)", rep, script)



def point_at(target, link):
    """Make `link` a symlink to `target`, this checkout's file, on every run: a
    work folder used before may hold a link to another checkout's fake. A new
    link is made beside it and renamed over it; nothing is deleted."""
    tmp = "%s.%d" % (link, os.getpid())
    if os.path.lexists(tmp):
        os.replace(tmp, link)
    os.symlink(target, tmp)
    os.replace(tmp, link)

def rest_of(pr, user, assoc):
    """A classify fixture's comments, reviews and review line comments, as the
    REST endpoints give them. REST has one time for an edit and an update: a
    comment edited (lastEditedAt) is created before it and updated at the later
    of the two; a review's line comments are its comments' nodes, padded to
    their totalCount."""
    def who(a):
        return assoc.get((a or {}).get("login"), "NONE")
    comments = []
    for c in pr["comments"]["nodes"]:
        upd = max(c["updatedAt"], c.get("lastEditedAt") or "")
        comments.append({"id": c["databaseId"], "user": user(c["author"]), "body": c["body"],
                         "created_at": "2026-11-01T00:00:00Z" if c.get("lastEditedAt") else c["updatedAt"],
                         "updated_at": upd, "author_association": who(c["author"])})
    reviews, lines = [], []
    for r in (pr.get("reviews") or {}).get("nodes", []):
        reviews.append({"id": r["databaseId"], "user": user(r["author"]),
                        "body": r.get("body", r.get("bodyText")) or "", "state": r["state"],
                        "submitted_at": r["submittedAt"], "author_association": who(r["author"])})
        rc = r.get("comments") or {}
        nodes = rc.get("nodes") or []
        for i in range(rc.get("totalCount") or 0):
            lines.append({"id": 7000000000 + len(lines), "pull_request_review_id": r["databaseId"],
                          "user": user(r["author"]),
                          "body": nodes[i].get("body") or "" if i < len(nodes) else "A line comment."})
    return comments, reviews, lines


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
        point_at(os.path.join(HERE, "gate", "fake-gh"), gh)
        self.ghconfig = os.path.join(self.dir, "gh-config")
        os.makedirs(self.ghconfig, exist_ok=True)
        # A work directory used before: start from nothing. Files are emptied,
        # never deleted; an empty stuck record is no record.
        for f in ("fired", "gh-calls", "ready-fails", os.path.join(self.state, "watchloop-build", "stuck", "pr-42")):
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
        comments, reviews, lines = rest_of(pr, user, assoc)
        prs = [{"number": pr["number"], "isDraft": is_draft, "isCrossRepository": pr["isCrossRepository"],
                "state": pr["state"], "body": pr["body"], "updatedAt": "2026-12-01T00:00:00Z"}]
        for name, data in (("pull", pull), ("comments", comments), ("reviews", reviews), ("prs", prs),
                           ("line-comments", lines)):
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
            # classify-draft.sh's work folder (and its lock) defaults to ~/.cache, which
            # every checkout shares: this case's own folder instead.
            "CLASSIFY_TMPDIR": os.path.join(self.dir, "classify"),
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

    def gate(self, *args, extra=None):
        bindir = self.bindir
        env = self.env(bindir, os.path.join(self.dir, "outcomes.json"))
        env.update(extra or {})
        env.update({"LO_OWNER": "night", "LO_LOG_AUTHORS": "acme-dev", "LO_BASE": "dev",
                    "LO_FEEDBACK_LOGINS": self.feedback_logins,
                    "PG_STATE": os.path.join(self.state, "watchloop-build"),
                    "PG_CLASSIFY": os.path.join(ROOT, "checks", "classify-draft.sh")})
        p = subprocess.run(["bash", os.path.join(PACK, ".shared", "bin", "pr-gate.sh")] + list(args),
                           cwd=self.dir, env=env, capture_output=True, text=True, timeout=60)
        self.gate_err = p.stderr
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
    # A reason with an apostrophe, quotes, $( ), backticks and a newline reaches
    # the node as one value, unexpanded (review A, 9).
    why = "the run's lease: \"x\" $(touch pwned) `id` $HOME\nnext line"
    code, out, err = c.run("build-pr", "enter", outputs={"held": {"go": False, "kind": "held", "why": why,
                                                                  "evidence": "e'1"}})
    ok("enter: a why with an apostrophe and shell syntax comes out byte for byte",
       code == 0 and out.get("kind") == "held" and out.get("why") == why
       and not os.path.exists(os.path.join(c.dir, "pwned")), "%s %s" % (out, err))


def outsider_case(work):
    print("# outsider: a stranger's comment on the loop's PR")
    c = Case(work, "outsider", "unanswered-comment.json", assoc={"acme-pm": "NONE"}, draft=False)
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: the PR is the loop's", code == 0 and v["ours"] is True, str(v))
    ok("pr-gate: a stranger's comment is no ask", v["asks"] == "" and v["ids"] == "", str(v))
    ok("pr-gate: classify-draft.sh hears no one", v["feedback"] == "-", str(v))
    ok("pr-gate: it counts the comment the author association left out, and says so",
       v.get("left_out") == 1 and "PR %d: 1 comment(s) left out" % c.number in c.gate_err, "%s %s" % (v, c.gate_err))
    code, out, err = c.run("build-sweep", "comments")
    ok("comment poll: fires nothing", code == 0 and c.fired() == [], "%s %s %s" % (out, c.fired(), err))
    c.edit("pull", lambda p: dict(p, draft=True))
    code, v = c.gate("classify", REPO, str(c.number))
    ok("router: a draft with only a stranger's comment is not needs-answer",
       code == 0 and v["state"] == "ready", str(v))
    ok("router: … and passes the count on", v.get("left_out") == 1 and "left out" in c.gate_err, "%s %s" % (v, c.gate_err))

    print("# member: the same comment by a member of the repository")
    c = Case(work, "member", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False)
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate: a member's comment is an ask", v["asks"] == "comment 1000000003 by acme-pm", str(v))
    ok("pr-gate: nothing left out, nothing said", v.get("left_out") == 0 and "left out" not in c.gate_err,
       "%s %s" % (v, c.gate_err))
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
    ok("pr-gate: with FEEDBACK_LOGINS, the user's own list, no count", v.get("left_out") == 0, str(v))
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


def entry(kind, summary):
    return ("\n\n<!-- 🌙 lo:night entry kind=%s at=2026-12-02T09:30:00Z sha=9f2c1e7 -->\n<details>\n\n"
            "<summary>2026-12-02 09:30 · %s</summary>\n\nDetail.\n\n</details>" % (kind, summary))


def add_to_log(c, text):
    c.edit("comments", lambda cs: [dict(x, body=x["body"] + text) if "<!-- 🌙 lo:night log -->" in x["body"]
                                   and x["user"]["login"] == "acme-dev" else x for x in cs])


def notes_case(work):
    print("# notes: a stage that only writes a note made no progress")
    c = Case(work, "notes", "no-review.json", assoc={})
    code, first, err = c.run("build-pr", "classify")
    ok("router: needs-review, not stuck", first.get("state") == "needs-review" and first.get("stuck") is False,
       "%s %s" % (first, err))
    add_to_log(c, entry("note", "Review: could not run the tests here"))
    code, again, err = c.run("build-pr", "classify", nodes=[classify_done(first, 1)])
    ok("router, next pass after a note only: stuck", again.get("stuck") is True, "%s %s" % (again, err))
    add_to_log(c, entry("note", "Done · Stuck at needs-review [0]: x"))
    code, fresh, err = c.run("build-pr", "classify")
    ok("router, a new run after a note that looks like a stuck record: still stuck", fresh.get("stuck") is True,
       "%s %s" % (fresh, err))

    print("# forged: stuck records in the PR log (PG_RECORD=log, the Warp target's)")
    f = Case(work, "forged", "no-review.json", assoc={"acme-pm": "MEMBER"})
    log = {"PG_RECORD": "log"}
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    k = v.get("evkey", "")
    add_to_log(f, entry("note", "Stuck at needs-review [%s]: no new evidence; a person looks" % k))
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("the gate's own record at this evidence: stuck", v.get("stuck_at") == "needs-review", str(v))
    add_to_log(f, entry("note", "Done · Stuck at needs-review [0]: x"))
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("a later note with the words elsewhere in its line: not a record, releases nothing",
       v.get("stuck_at") == "needs-review", str(v))
    add_to_log(f, entry("note", "Stuck at needs-review [0]: no new evidence; a person looks"))
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("a later record in the exact form with another key: releases nothing", v.get("stuck_at") == "needs-review", str(v))
    add_to_log(f, entry("note", "Stuck at needs-fix [%s]: no new evidence; a person looks (and more)" % k))
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("a record with text after it: not a record", v.get("stuck_at") == "needs-review", str(v))
    # An agent that writes past wl, as the loop's own login, in the exact form and with the current key: the
    # gate cannot tell it from its own record. It can only add a state to hold, never take one away.
    add_to_log(f, entry("note", "Stuck at needs-fix [%s]: no new evidence; a person looks" % k))
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("a later exact record at this key for another state: both held, the gate's own not released",
       sorted(v.get("stuck_in", [])) == ["needs-fix", "needs-review"], str(v))
    code, v = f.gate("classify", REPO, str(f.number), extra=log)
    ok("… classify: needs-review is still stuck", v.get("state") == "needs-review" and v.get("stuck") is True, str(v))
    f.edit("comments", lambda cs: cs + [{"id": 4000000009, "user": {"login": "acme-pm", "type": "User"},
                                         "body": "please look again", "created_at": "2026-12-02T09:58:00Z",
                                         "updated_at": "2026-12-02T09:58:00Z", "author_association": "MEMBER"}])
    code, v = f.gate("pr", REPO, str(f.number), extra=log)
    ok("a member's comment: the evidence moved, released", v.get("stuck_at") == "", str(v))
    ok("… every record of the old evidence released", v.get("stuck_in") == [], str(v))
    g = Case(work, "forged-hold", "no-review.json", assoc={})
    code, v = g.gate("pr", REPO, str(g.number), extra=log)
    add_to_log(g, entry("note", "Stuck at needs-review [%s]: no new evidence; a person looks" % v.get("evkey", "")))
    code, v = g.gate("classify", REPO, str(g.number), extra=log)
    ok("an agent's exact record on a PR the gate never held: it holds, the PR is stuck (fail closed)",
       v.get("state") == "needs-review" and v.get("stuck") is True, str(v))
    code, v = g.gate("pr", REPO, str(g.number), extra={"PG_RECORD": "file"})
    ok("… file mode: a note in the log is no record", v.get("stuck_in") == [] and v.get("stuck_at") == "", str(v))
    d = Case(work, "notes-review", "no-review.json", assoc={})
    code, first, err = d.run("build-pr", "classify")
    add_to_log(d, entry("note", "Review: starting"))
    add_to_log(d, entry("review", "Review: 1 blocker"))
    code, again, err = d.run("build-pr", "classify", nodes=[classify_done(first, 1)])
    ok("router, next pass after a review entry: not stuck", again.get("stuck") is False, "%s %s" % (again, err))


def author_case(work):
    print("# author: in Archon the log author is the person whose login the loop borrows")
    c = Case(work, "author", "no-review.json", assoc={"acme-dev": "MEMBER"})
    c.edit("comments", lambda cs: cs + [{"id": 5000000001, "user": {"login": "acme-dev", "type": "User"},
                                         "body": "Please also cover the empty state.",
                                         "created_at": "2026-12-02T09:55:00Z", "updated_at": "2026-12-02T09:55:00Z",
                                         "author_association": "MEMBER"}])
    code, v = c.gate("pr", REPO, str(c.number))
    ok("pr-gate (file record): their plain comment is an ask", "comment 5000000001 by acme-dev" in v.get("asks", ""), str(v))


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


def redraft_case(work):
    print("# redraft: the re-draft before a rework is a node with no model")
    text = open(os.path.join(PACK, "build-pr", "build-pr.yaml"), encoding="utf-8").read()
    steer = open(os.path.join(PACK, "build-pr", "commands", "steer.md"), encoding="utf-8").read()
    # The standing rules forbid any agent to change a draft state it did not set:
    # a steward told to re-draft would not, and the rework would land on a ready PR.
    for p in ("", "pr-comment-"):
        ok("%sredraft runs on the steward's route rework, and the rework only on drafted = true" % p,
           re.search(r"- id: %sredraft\n.*\n\s+depends_on: \[%ssteer\]\n\s+when: \"\$%ssteer\.output\.route == 'rework'\"\n\s+bash: \|"
                     % (p, p, p), text) is not None
           and re.search(r"- id: %srework\n(?:.*\n){2}\s+depends_on: \[%sredraft\]\n(?:.*\n){2}\s+when: \"\$%sredraft\.output\.drafted == true\""
                         % (p, p, p), text) is not None, p)
    ok("the steward is never told to re-draft, nor to ack a comment it routes to rework",
       "gh pr ready --undo" not in steer and "re-draft it, write" not in steer
       and "Never change a PR's draft state yourself." in steer
       and "write no `human` entry for them" in steer and "in `acks`" in steer, steer[:300])
    skill = open(os.path.join(PACK, ".shared", "skills", "one-log-comment", "SKILL.md"), encoding="utf-8").read()
    ok("… nor by the one-log-comment skill the agents read", "re-draft (`gh pr ready --undo" not in skill
       and "write no `human` entry for them. The loop's redraft step (no model) re-drafts the PR, never you" in skill
       and "in `understood`" in skill)
    for rel in ("build-pr/commands/steer.md", ".shared/skills/one-log-comment/SKILL.md"):
        t = open(os.path.join(PACK, rel), encoding="utf-8").read()
        ok("%s: no sentence points at the `invalid` paragraph it leaves out" % rel,
           "invalid` label on the same PR" not in t and "**The `invalid` label**" not in t)
    t = open(os.path.join(PACK, ".shared", "skills", "draft-means-something", "SKILL.md"), encoding="utf-8").read()
    ok("draft-means-something: no agent is told to re-draft or promote (2b, 2b2, Terms)", "gh pr ready" not in t
       and "2. Re-draft it: not in this flow, and never an agent's work." in t
       and "re-draft even when none can" not in t.replace("\n", " ")
       and "is re-drafted first" not in t.replace("\n", " "))
    sp = open(os.path.join(PACK, "build-pr", "commands", "split.md"), encoding="utf-8").read()
    ok("split: the agent leaves the original PR open, as the deny list makes it", "Close the original" not in sp
       and "Leave the original PR open" in sp and "Bash(gh pr close" in text, "")

    def gh_calls(c):
        return [json.loads(l) for l in open(os.path.join(c.dir, "gh-calls"), encoding="utf-8") if l.strip()]

    def log_body(c):
        cs = json.load(open(os.path.join(c.dir, "comments.json"), encoding="utf-8"))
        return "".join(x["body"] for x in cs if "<!-- 🌙 lo:night log -->" in x["body"])

    def view(c):
        code, v = c.gate("pr", REPO, str(c.number))
        return v if isinstance(v, dict) else {}

    def unanswered(c):
        return [i for i in view(c).get("ids", "").split("-") if i]

    def steer(acks, understood="Make the button blue"):
        return {"steer": {"acks": acks, "understood": understood}}

    c = Case(work, "redraft", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    v0 = view(c)
    ids = unanswered(c)
    first = v0.get("bodies", {}).get(ids[0], "") if ids else ""
    ok("the case has a trusted person's unanswered comment, and pr-gate.sh gives its words",
       len(ids) >= 1 and first != "", v0.get("bodies"))
    code, out, err = c.run("build-pr", "redraft", outputs=dict(steer(" ".join(ids) + " 123"),
                                                                classify={"evidence": v0["evidence"]}))
    calls, body = gh_calls(c), log_body(c)
    undo = next((i for i, a in enumerate(calls) if a[:2] == ["pr", "ready"] and "--undo" in a), None)
    write = next((i for i, a in enumerate(calls) if a[:3] == ["api", "-X", "POST"] or a[:3] == ["api", "-X", "PATCH"]), None)
    ok("redraft on the loop's open, promoted PR: back in draft, then an ack per comment routed to rework",
       code == 0 and out.get("drafted") is True and json.load(open(os.path.join(c.dir, "pull.json")))["draft"] is True
       and undo is not None and write is not None and undo < write
       and all("ack:%s -->" % i in body for i in ids)
       and "kind=note" not in body, "%s %s %s" % (out, err[-300:], body[-600:]))
    ok("… each entry: what the steward understood, and the comment quoted",
       "Make the button blue" in body and "> " + first.split("\n")[0] in body, body[-600:])
    ok("… only for the unanswered comments: an id that is not one gets no ack", "ack:123" not in body
       and "123 is not an unanswered comment" in err and unanswered(c) == [], err[-300:])

    d = Case(work, "redraft-draft", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=True, start="steer")
    ids = unanswered(d)
    code, out, err = d.run("build-pr", "redraft", outputs=dict(steer(",".join(ids)), classify={"evidence": "x"}))
    ok("redraft on a PR that is already a draft: no gh pr ready, and the acks", out.get("drafted") is True
       and "already" in out.get("why", "") and not any(a[:2] == ["pr", "ready"] for a in gh_calls(d))
       and unanswered(d) == [], "%s %s" % (out, err[-300:]))

    # The gh-aw pattern: an ack is written only once the PR is a draft. A failed
    # re-draft leaves the comment unanswered, with a note, for the next steward,
    # and, when the steward's pass changed nothing else, the stuck record holds it.
    f = Case(work, "redraft-fails", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    with open(os.path.join(f.dir, "ready-fails"), "w") as fh:
        fh.write("1")
    v0 = view(f)
    ids = unanswered(f)
    code, out, err = f.run("build-pr", "redraft", outputs=dict(steer(" ".join(ids)), classify={"evidence": v0["evidence"]}))
    body = log_body(f)
    ok("a failed gh pr ready --undo: no rework, a note, and the comment stays unanswered",
       code == 0 and out.get("drafted") is False and "gh pr ready --undo failed" in out.get("why", "")
       and "kind=note" in body and "Rework not started" in body and "ack:" not in body
       and unanswered(f) == ids, "%s %s %s" % (out, err[-300:], body[-400:]))
    ok("… and nothing else changed since the steward started: stuck at needs-answer, so no hourly steward",
       "needs-answer" in (view(f).get("stuck_in") or []), view(f).get("stuck_in"))
    e = Case(work, "redraft-fails-entry", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    with open(os.path.join(e.dir, "ready-fails"), "w") as fh:
        fh.write("1")
    v0 = view(e)
    code, out, err = e.run("build-pr", "pr-comment-redraft",
                           outputs={"pr-comment-steer": {"acks": " ".join(unanswered(e)), "understood": "x"},
                                    "held": {"evidence": v0["evidence"]}})
    ok("… from a comment's start: stuck at steer, which the held node reads", out.get("drafted") is False
       and "steer" in (view(e).get("stuck_in") or []), "%s %s" % (out, view(e).get("stuck_in")))
    g = Case(work, "redraft-fails-moved", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    with open(os.path.join(g.dir, "ready-fails"), "w") as fh:
        fh.write("1")
    code, out, err = g.run("build-pr", "redraft", outputs=dict(steer(" ".join(unanswered(g))),
                                                               classify={"evidence": "an older evidence"}))
    ok("… but not when the steward's pass changed something else (it answered another comment)",
       out.get("drafted") is False and not view(g).get("stuck_in"), view(g).get("stuck_in"))

    # An ack whose write fails: the others are still written, the rework still
    # runs, and that comment comes back to the next steward.
    w = Case(work, "redraft-ack-fails", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    w.edit("comments", lambda cs: cs + [{"id": 1000000010, "user": {"login": "acme-pm", "type": "User"},
                                         "body": "And rename the label.", "created_at": "2026-12-01T09:00:00Z",
                                         "updated_at": "2026-12-01T09:00:00Z", "author_association": "MEMBER"}])
    ids = unanswered(w)
    with open(os.path.join(w.dir, "ack-fails"), "w") as fh:
        fh.write(ids[0])
    code, out, err = w.run("build-pr", "redraft", outputs=dict(steer(" ".join(ids)), classify={"evidence": "x"}))
    ok("an ack that cannot be written: the other is, the rework still runs, that comment stays unanswered",
       len(ids) == 2 and code == 0 and out.get("drafted") is True and "an ack could not be written" in out.get("why", "")
       and unanswered(w) == ids[:1], "%s %s %s" % (ids, out, err[-300:]))

    n = Case(work, "redraft-noacks", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    ids = unanswered(n)
    code, out, err = n.run("build-pr", "redraft", outputs=dict(steer("$(touch x) 99", "$(touch y)"),
                                                               classify={"evidence": "x"}))
    ok("acks that name no unanswered comment: no re-draft, a note, nothing acked, nothing run",
       out.get("drafted") is False and "named none" in out.get("why", "")
       and not any(a[:2] == ["pr", "ready"] for a in gh_calls(n)) and "kind=note" in log_body(n)
       and unanswered(n) == ids and not os.path.exists(os.path.join(n.dir, "x"))
       and not os.path.exists(os.path.join(n.dir, "y")), "%s %s" % (out, err[-300:]))

    m = Case(work, "redraft-merged", "unanswered-comment.json", assoc={"acme-pm": "MEMBER"}, draft=False, start="steer")
    m.edit("pull", lambda p: dict(p, state="closed", merged_at="2026-12-02T09:00:00Z"))
    code, out, err = m.run("build-pr", "redraft", outputs=dict(steer(" ".join(ids)), classify={"evidence": "x"}))
    ok("redraft on a merged PR: no, no gh pr ready, a note and no ack", out.get("drafted") is False
       and "not open" in out.get("why", "") and not any(a[:2] == ["pr", "ready"] for a in gh_calls(m))
       and "kind=note" in log_body(m) and "ack:" not in log_body(m), "%s %s" % (out, err[-300:]))
    fk = Case(work, "redraft-fork", "fork.json", draft=False, start="steer")
    code, out, err = fk.run("build-pr", "redraft", outputs=dict(steer("1"), classify={"evidence": "x"}))
    ok("redraft on a PR that is not the loop's: no, and nothing written to it", out.get("drafted") is False
       and "not the loop" in out.get("why", "")
       and not any(a[:2] == ["api", "-X"] for a in gh_calls(fk)), "%s %s" % (out, err[-300:]))


def protect_case(work):
    print("# protect: a pack built for another base branch")
    out = os.path.join(work, "protect-pack")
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
    notes_case(work)
    author_case(work)
    nothing_case(work)
    redraft_case(work)
    protect_case(work)
    print("gate-cases: %s" % ("FAILED (%d)" % len(failures) if failures else "passed, %d cases" % passed[0]))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
