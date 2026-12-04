#!/usr/bin/env python3
"""warp-cases.py — the Warp factory's own decisions, offline: no model, no Warp, no network.

Builds a factory with tools/build-target warp --set … --out into a work
directory and runs its `scripts/wl` the way the foreman would, with a fake `gh`
(test/fake-gh) that serves one PR and records what is written to it. Each PR
comes from a recorded GraphQL reply of checks/test/fixtures, read by
classify-draft.sh as it is and turned into the REST replies pr-gate.sh reads,
as targets/archon/test/gate-cases.py does. A Warp run keeps no disk: a run is
its id, which a step makes when it is given none, and everything else is in the
PR's comments.

The cases:

  log        the log writer writes one comment and adds to it; the marker and the
             HTML comments of each entry arrive as written (through gh); it never
             writes into a stranger's header comment, and that comment holds nothing
  fork       a fork's PR with the marker: comment-gate, the router and the sweep
             act on nothing
  outsider   a stranger's comment starts no steward; a member's does;
             FEEDBACK_LOGINS, when set, wins; a comment starts a run only in a
             factory with FEEDBACK_LOGINS, and only by those logins
  stuck      a stage that left no evidence: the next router step finds the PR
             stuck and writes a note to its log; a new run reads the note and holds
             the PR; the sweep skips it; a stranger's or a bot's comment does not
             release it, a member's comment or a push does
  died       a run that died after a dispatch: once its lease ends, the next run
             finds the stage left nothing (B1)
  notes      a stage that only writes notes is a stage that did nothing (B1)
  budget     a stage that changes the body but not the verdict: two dispatches at
             one head, then the PR is held, across runs (B1)
  lease      two routers at one head: the second is busy; two that raced: the
             lower comment id wins and the other takes its comment back; a
             release, or the lease's end, lets the next run in; an agent's hold;
             a log write renews; a stranger's lease comment is nothing (B2)
  sweep      several drafts: one stuck, held or out of budget does not block the
             next; the drafts that name a merged PR go first (B1, S7)
  steer      a steward that left no evidence holds the PR's comments, across runs
  nothing    a comment start with nothing to answer runs no steward
  redraft    a rework's re-draft is the foreman's `wl redraft`, never the steward's:
             the steward is told so, and the step drafts only an open PR of the
             loop's that no other run holds
  promote    gh pr ready only on `ready` and at the verdict's head
  exhausted  a run dispatches at most MAX_PASSES stages
  claim      a malformed ticket id is refused before any tracker call; no key, no claim
  closed     the repository's own factory (no log_authors) refuses every step,
             the claim included (S2)
  validate   tools/validate-warp passes the generated factory and fails broken copies
  settings   --set refuses an unknown key, a value it cannot carry, and a build without --out
  snapshot   the files of a --set build match test/snapshot.sha256

Usage: targets/warp/test/warp-cases.py [--update-snapshot] [work-dir]. By
default each run works in a new folder of its own under
<base>/watchloop-warp-cases-<hash of this checkout>, where <base> is
$RUNNER_TEMP in GitHub Actions and ${XDG_CACHE_HOME:-~/.cache}/watchloop
elsewhere (this user's own, mode 700), so runs of two checkouts,
or two runs at once, share no file; a work-dir given is reused, its files
emptied, never deleted. Nothing is deleted. Exit 0 when every case passes.
"""
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
FIX = os.path.join(ROOT, "checks", "test", "fixtures")
OWN = os.path.join(ROOT, "targets", "warp", "factory")
SNAPSHOT = os.path.join(HERE, "snapshot.sha256")
NOW = "2026-12-02T10:00:00Z"
REPO = "acme/widgets"
SETTINGS = ["repo=acme/widgets", "owner=night", "base_branch=dev", "log_authors=acme-dev",
            "required_check=", "tracker_team=Engineering", "ticket_prefix=ENG",
            "assignee_tier_ids=11111111-2222-3333-4444-555555555555"]
MAX = 12

failures = []
passed = [0]


def ok(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else ": " + str(detail)))
    if not cond:
        failures.append(name)
    else:
        passed[0] += 1


def empty_tree(d):
    """Empty every file under d: the work directory is reused, never deleted from."""
    for dirpath, _, names in os.walk(d):
        for n in names:
            p = os.path.join(dirpath, n)
            if os.path.isfile(p) and not os.path.islink(p):
                open(p, "w").close()


def build(out, extra=()):
    p = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build-target"), "warp", "--out", out]
                       + [a for s in list(SETTINGS) + list(extra) for a in ("--set", s)],
                       capture_output=True, text=True, timeout=120)
    if p.returncode:
        raise SystemExit("build-target warp --out %s failed:\n%s%s" % (out, p.stdout, p.stderr))
    return out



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
    def __init__(self, work, name, fixture, factory, assoc=None, draft=None):
        self.dir = os.path.join(work, name)
        os.makedirs(self.dir, exist_ok=True)
        empty_tree(self.dir)
        self.factory = factory
        self.fixture = os.path.join(FIX, fixture)
        # The fake gh first, before anything can run: nothing here may reach GitHub.
        self.bindir = os.path.join(self.dir, "bin")
        os.makedirs(self.bindir, exist_ok=True)
        gh = os.path.join(self.bindir, "gh")
        point_at(os.path.join(HERE, "fake-gh"), gh)
        self.ghconfig = os.path.join(self.dir, "gh-config")
        os.makedirs(self.ghconfig, exist_ok=True)
        with open(self.fixture, encoding="utf-8") as f:
            pr = json.load(f)["data"]["repository"]["pullRequest"]
        self.number = pr["number"]
        self.write_rest(pr, assoc or {}, draft)
        self.now = NOW

    def write_rest(self, pr, assoc, draft):
        def user(a):
            return None if a is None else {"login": a["login"], "type": "Bot" if a.get("__typename") == "Bot" else "User"}
        is_draft = pr["isDraft"] if draft is None else draft
        merged = pr["state"] == "MERGED"
        head_repo = "someone/widgets" if pr["isCrossRepository"] else REPO
        pull = {"number": pr["number"], "state": "closed" if pr["state"] != "OPEN" else "open",
                "merged_at": "2026-12-01T00:00:00Z" if merged else None, "draft": is_draft,
                "body": pr["body"], "user": user(pr["author"]), "updated_at": "2026-12-01T00:00:00Z",
                "head": {"sha": pr["headRefOid"], "ref": pr["headRefName"], "repo": {"full_name": head_repo}},
                "base": {"ref": pr["baseRefName"], "repo": {"full_name": REPO}}}
        comments, reviews, lines = rest_of(pr, user, assoc)
        prs = [{"number": pr["number"], "isDraft": is_draft, "isCrossRepository": pr["isCrossRepository"],
                "state": pr["state"], "body": pr["body"], "updatedAt": "2026-12-01T00:00:00Z"}]
        for name, data in (("pull", pull), ("comments", comments), ("reviews", reviews), ("prs", prs),
                           ("line-comments", lines)):
            self.save(name, data)

    def load(self, name):
        with open(os.path.join(self.dir, name + ".json"), encoding="utf-8") as f:
            return json.load(f)

    def save(self, name, data):
        with open(os.path.join(self.dir, name + ".json"), "w", encoding="utf-8") as f:
            json.dump(data, f)

    def edit(self, name, fn):
        self.save(name, fn(self.load(name)))

    def calls(self):
        p = os.path.join(self.dir, "gh-calls")
        if not os.path.exists(p):
            return []
        with open(p, encoding="utf-8") as f:
            return [json.loads(l) for l in f if l.strip()]

    def env(self, extra=None):
        e = {k: v for k, v in os.environ.items()
             if not k.startswith(("LO_", "WL_", "CLASSIFY_", "PG_", "GH_", "GITHUB_", "LINEAR_", "TRACKER_"))}
        e.update({
            # Should a call miss the fake gh, the real one has no login and no host.
            "GH_CONFIG_DIR": self.ghconfig, "GH_HOST": "github.invalid", "GH_TOKEN": "",
            "PATH": self.bindir + os.pathsep + e.get("PATH", ""),
            "GATE_CASE": self.dir, "GATE_LOGIN": "acme-dev",
            "CLASSIFY_FIXTURE": self.fixture, "CLASSIFY_NOW": self.now, "CLASSIFY_RETRY_DELAYS": "0 0 0",
            # classify-draft.sh's work folder (and its lock) defaults to ~/.cache, which
            # every checkout shares: this case's own folder instead.
            "CLASSIFY_TMPDIR": os.path.join(self.dir, "classify"),
            # A tracker call that got this far would be refused before sending anything.
            "LINEAR_API_URL": "http://127.0.0.1:9/graphql",
        })
        e.update(extra or {})
        return e

    def wl(self, *args, factory=None, extra=None, stdin="Detail.\n"):
        script = os.path.join(factory or self.factory, "skills", "watchloop", "scripts", "wl")
        p = subprocess.run(["bash", script] + [str(a) for a in args], cwd=self.dir, env=self.env(extra),
                           input=stdin, capture_output=True, text=True, timeout=120)
        out = p.stdout.strip()
        try:
            out = json.loads(out.split("\n")[-1])
        except ValueError:
            pass
        return p.returncode, out, p.stderr

    def gate_view(self):
        """pr-gate.sh's view of the PR, as the factory runs it."""
        script = os.path.join(self.factory, "skills", "watchloop", "scripts", "pr-gate.sh")
        e = self.env({"LO_OWNER": "night", "LO_LOG_AUTHORS": "acme-dev", "PG_RECORD": "log"})
        p = subprocess.run(["bash", script, "pr", REPO, str(self.number)], cwd=self.dir, env=e,
                           stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
        return json.loads(p.stdout) if p.returncode == 0 else {"error": p.stdout + p.stderr}


def log_comments(c, name="comments"):
    return [x for x in c.load(name) if "<!-- 🌙 lo:night log -->" in x["body"]]


def lease_comments(c, name="comments"):
    return [x for x in c.load(name) if x["body"].startswith("<!-- 🌙 lo:night lease run=")]


def stuck_notes(c):
    return [x for x in log_comments(c) if "Stuck at " in x["body"]]


def push(c, sha):
    c.edit("pull", lambda p: dict(p, head=dict(p["head"], sha=sha)))


def later(ts, hours):
    import datetime
    d = datetime.datetime.strptime(ts, "%Y-%m-%dT%H:%M:%SZ") + datetime.timedelta(hours=hours)
    return d.strftime("%Y-%m-%dT%H:%M:%SZ")


def lease_comment(cid, run, state, head, until, login="acme-dev", at="2026-12-02T09:59:00Z"):
    """A lease comment as pr-gate.sh writes it, for a run other than the case's."""
    body = "\n".join(["<!-- 🌙 lo:night lease run=%s -->" % run, "🌙 lo:night A run of this loop is working on this PR.", "",
                      "<!-- 🌙 lo:night dispatch run=%s state=%s head=%s ids= ev=1 at=%s until=%s -->"
                      % (run, state, head, at, until)])
    return {"id": cid, "user": {"login": login, "type": "User"}, "body": body, "created_at": at,
            "updated_at": at, "author_association": "NONE"}


# --- the cases ------------------------------------------------------------------

def log_case(work, fac):
    print("# log: the log writer, through the factory's pinned lo-log.sh")
    c = Case(work, "log", "no-review.json", fac)
    c.save("comments", [])  # a PR with no log yet
    code, out, err = c.wl("log", c.number, "note", "First: a note", "-")
    ok("wl log: writes the log comment", code == 0 and len(log_comments(c)) == 1, "%s %s" % (out, err))
    code, out, err = c.wl("log", c.number, "note", "Second: another", "-")
    logs = log_comments(c)
    ok("wl log: adds to the same comment", code == 0 and len(logs) == 1
       and logs[0]["body"].count("<!-- 🌙 lo:night entry kind=note ") == 2, "%s %s" % (logs, err))
    ok("the entries' HTML comments reach gh as written",
       len(re.findall(r"<!-- 🌙 lo:night entry kind=note at=\S+ sha=[0-9a-f]{7} -->\n<details>\n\n<summary>",
                      logs[0]["body"])) == 2 if logs else False, logs)
    posts = [a for a in c.calls() if "-X" in a]
    ok("one POST, then a PATCH of that comment", [a[a.index("-X") + 1] for a in posts] == ["POST", "PATCH"], posts)
    # The writer keeps the detail and the body in variables and pipes: with a
    # mktemp and an rm first on PATH that fail and record each call, the write
    # still works, neither is called, and the detail on stdin arrives.
    stubs = os.path.join(c.dir, "no-temp-bin")
    os.makedirs(stubs, exist_ok=True)
    called = os.path.join(c.dir, "no-temp-calls")
    for name in ("mktemp", "rm", "rmdir", "unlink"):
        path = os.path.join(stubs, name)
        with open(path, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\necho "%s $*" >> "%s"\nexit 1\n' % (name, called))
        os.chmod(path, 0o755)
    code, out, err = c.wl("log", c.number, "note", "Third: from stdin", "-",
                          extra={"PATH": stubs + os.pathsep + c.env()["PATH"]},
                          stdin="Read from stdin, not a file.\n")
    logs = log_comments(c)
    ok("wl log: the detail on stdin reaches the comment, with no mktemp and no rm",
       code == 0 and len(logs) == 1 and "Read from stdin, not a file." in logs[0]["body"]
       and not os.path.exists(called),
       "%s %s %s" % (open(called).read() if os.path.exists(called) else "", logs, err))

    print("# log: a stranger's header comment (S4)")
    d = Case(work, "log-stranger", "no-review.json", fac)
    forged = {"id": 1000000001, "user": {"login": "mallory", "type": "User"}, "body": "<!-- 🌙 lo:night log -->\nmine now",
              "created_at": "2026-12-01T00:00:00Z", "updated_at": "2026-12-01T00:00:00Z", "author_association": "NONE"}
    d.save("comments", [forged])
    code, out, err = d.wl("log", d.number, "note", "First: a note", "-")
    mine = [x for x in log_comments(d) if x["user"]["login"] == "acme-dev"]
    ok("wl log: writes a log comment of its own, not into the stranger's",
       code == 0 and len(mine) == 1 and d.load("comments")[0]["body"] == forged["body"], "%s %s" % (d.load("comments"), err))
    e = Case(work, "log-hijacked", "hijacked-log.json", fac)
    code, v, err = e.wl("classify", e.number)
    ok("router: a stranger's header comment first holds nothing",
       v.get("state") not in ("needs-human", None) and "taken" not in v.get("reasons", ""), "%s %s" % (v, err))


def fork_case(work, fac):
    print("# fork: a fork's PR that carries the marker")
    c = Case(work, "fork", "fork.json", fac, assoc={"acme-pm": "MEMBER"})
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate: not the loop's PR, no steward", code == 0 and out.get("go") is False
       and "from a fork" in out.get("why", ""), "%s %s" % (out, err))
    code, out, err = c.wl("classify", c.number)
    ok("router: skip", code == 0 and out.get("state") == "skip", "%s %s" % (out, err))
    code, out, err = c.wl("sweep")
    ok("sweep: nothing to do", code == 0 and out.get("pr") is None, "%s %s" % (out, err))
    ok("… and no lease is taken on it", lease_comments(c) == [], c.load("comments"))


def outsider_case(work, fac, fac_logins):
    print("# outsider: a stranger's comment on the loop's PR")
    c = Case(work, "outsider", "unanswered-comment.json", fac, assoc={"acme-pm": "NONE"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate: a stranger's comment starts no steward", code == 0 and out.get("go") is False, "%s %s" % (out, err))
    c.edit("pull", lambda p: dict(p, draft=True))
    code, out, err = c.wl("classify", c.number)
    ok("router: a draft with only a stranger's comment is not needs-answer", out.get("state") == "ready",
       "%s %s" % (out, err))

    print("# member: the same comment by a member of the repository")
    c = Case(work, "member", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate: a member's comment starts the steward, with that ask",
       out.get("go") is True and out.get("asks") == "comment 1000000003 by acme-pm", "%s %s" % (out, err))
    c.edit("pull", lambda p: dict(p, draft=True))
    code, out, err = c.wl("classify", c.number)
    ok("router: needs-answer, with the ask for the steward",
       out.get("state") == "needs-answer" and out.get("asks") == "comment 1000000003 by acme-pm", "%s %s" % (out, err))

    print("# feedback_logins: set, it wins over membership")
    c = Case(work, "logins", "unanswered-comment.json", fac_logins, assoc={"acme-pm": "MEMBER"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate: a member not in FEEDBACK_LOGINS starts nothing", out.get("go") is False, "%s %s" % (out, err))

    print("# which comments start a run at all (S1)")
    ok("without FEEDBACK_LOGINS, no comment starts a run: no comment automation",
       not os.path.exists(os.path.join(fac, "automations", "pr-comment")), os.listdir(os.path.join(fac, "automations")))
    auto = os.path.join(fac_logins, "automations", "pr-comment", "automation.md")
    text = open(auto, encoding="utf-8").read() if os.path.exists(auto) else ""
    ok("with FEEDBACK_LOGINS, only those logins' comments start one (the authors filter)",
       text.count("authors: ['acme-lead']") == 2, text)
    fm = open(os.path.join(fac, "workers", "foreman", "worker.md"), encoding="utf-8").read()
    ok("the foreman holds no secret and reaches GitHub, and the runner's package hosts, only",
       "secrets" not in fm.split("\n---\n")[0]
       and "allowedHosts: ['api.github.com', 'github.com', 'archive.ubuntu.com', 'security.ubuntu.com']" in fm, fm[:400])
    ok("the foreman's own stages do not name the claim, which runs on its own worker",
       "(`classify`, `redraft`, `promote`, `comment-gate`, `sweep`, `release`)" in fm, fm[:900])


def stuck_case(work, fac):
    print("# stuck: a stage that left no new evidence")
    c = Case(work, "stuck", "no-review.json", fac)
    code, first, err = c.wl("classify", c.number)
    run = first.get("run", "")
    ok("router: needs-review, not stuck, a run id", code == 0 and first.get("state") == "needs-review"
       and first.get("stuck") is False and re.fullmatch(r"[0-9a-f]{12}", run) is not None, "%s %s" % (first, err))
    ok("the dispatch is recorded in a lease comment of the loop's own",
       len(lease_comments(c)) == 1 and "dispatch run=%s state=needs-review" % run in lease_comments(c)[0]["body"],
       c.load("comments"))
    # The reviewer ran (or failed: its failure edge comes back here), and nothing on the PR changed.
    code, again, err = c.wl("classify", c.number, run)
    ok("router, the next step of the run, same evidence: stuck", again.get("stuck") is True, "%s %s" % (again, err))
    notes = log_comments(c)
    ok("the stuck record is a note in the PR's log",
       len(notes) == 1 and re.search(r"<!-- 🌙 lo:night entry kind=note [^>]*-->\n<details>\n\n<summary>[^<]* · "
                                     r"Stuck at needs-review \[\d+\]: ", notes[0]["body"]) is not None,
       notes[0]["body"][:400] if notes else c.load("comments"))
    ok("… and the run let go of the PR", "release run=%s" % run in lease_comments(c)[0]["body"], c.load("comments"))
    code, fresh, err = c.wl("classify", c.number)
    ok("router, a new run: the note holds it", fresh.get("stuck") is True, "%s %s" % (fresh, err))
    # An agent of a later run writes notes that look like a newer record.
    for forged in ("Done · Stuck at needs-review [0]: x",
                   "Stuck at needs-review [0]: no new evidence; a person looks",
                   "Tried again: no new evidence; a person looks"):
        code, out, err = c.wl("log", c.number, "note", forged, "-")
        ok("wl log refuses a note with the stuck record's words: %r" % forged[:30], code == 2 and "gate" in err,
           "%s %s %s" % (code, out, err))
        # An agent that goes around wl, as the loop's own login: the note lands.
        c.edit("comments", lambda cs, s=forged: [dict(x, body=x["body"] + (
            "\n\n<!-- 🌙 lo:night entry kind=note at=2026-12-02T09:59:00Z sha=9f2c1e7 -->\n<details>\n\n"
            "<summary>2026-12-02 10:59 · %s</summary>\n\nDetail.\n\n</details>" % s))
            if "<!-- 🌙 lo:night log -->" in x["body"] and x["user"]["login"] == "acme-dev" else x for x in cs])
        code, v, err = c.wl("classify", c.number)
        ok("a note %r in the log: releases nothing, still stuck" % forged[:30], code == 0 and v.get("stuck") is True,
           "%s %s" % (v, err))
    # The same agent writes a record in the exact form, with the current key, for another state: the gate
    # cannot tell it from its own, so it holds that state too, and needs-review stays held.
    key = c.gate_view().get("evkey", "")
    c.edit("comments", lambda cs: [dict(x, body=x["body"] + (
        "\n\n<!-- 🌙 lo:night entry kind=note at=2026-12-02T09:59:30Z sha=9f2c1e7 -->\n<details>\n\n"
        "<summary>2026-12-02 10:59 · Stuck at needs-fix [%s]: no new evidence; a person looks</summary>\n\n"
        "Detail.\n\n</details>" % key))
        if "<!-- 🌙 lo:night log -->" in x["body"] and x["user"]["login"] == "acme-dev" else x for x in cs])
    ok("an exact record at this key for another state, by an agent: both states held",
       sorted(c.gate_view().get("stuck_in", [])) == ["needs-fix", "needs-review"], c.gate_view())
    code, v, err = c.wl("classify", c.number)
    ok("… classify: still stuck at needs-review", code == 0 and v.get("state") == "needs-review"
       and v.get("stuck") is True, "%s %s" % (v, err))
    code, out, err = c.wl("sweep")
    ok("sweep: skips the stuck draft", code == 0 and out.get("pr") is None, "%s %s" % (out, err))

    stranger = {"id": 4000000001, "user": {"login": "mallory", "type": "User"}, "body": "bump",
                "created_at": "2026-12-02T09:00:00Z", "updated_at": "2026-12-02T09:30:00Z",
                "author_association": "NONE"}
    bot = dict(stranger, id=4000000004, user={"login": "warp-factories[bot]", "type": "Bot"},
               body="Working on it", author_association="NONE")
    c.edit("comments", lambda cs: cs + [stranger, bot])
    c.edit("reviews", lambda rs: rs + [{"id": 4000000002, "user": {"login": "mallory", "type": "User"},
                                         "body": "lgtm", "state": "COMMENTED",
                                         "submitted_at": "2026-12-02T09:40:00Z", "author_association": "NONE"}])
    code, v, err = c.wl("classify", c.number)
    ok("a stranger's comment and review, and a bot's comment, leave it stuck", v.get("stuck") is True,
       "%s %s" % (v, err))
    member = dict(stranger, id=4000000003, user={"login": "acme-pm", "type": "User"},
                  body="please look again", author_association="MEMBER",
                  created_at="2026-12-02T09:50:00Z", updated_at="2026-12-02T09:50:00Z")
    c.edit("comments", lambda cs: cs + [member])
    ok("pr-gate: a member's comment releases it, every record of the old evidence",
       c.gate_view().get("stuck_at") == "" and c.gate_view().get("stuck_in") == [], c.gate_view())
    c.edit("comments", lambda cs: [x for x in cs if x["id"] != member["id"]])
    ok("pr-gate: without it the note is in force again", "needs-review" in c.gate_view().get("stuck_in", []),
       c.gate_view())
    push(c, "0" * 40)
    code, out, err = c.wl("sweep")
    ok("sweep, after a push: takes it up again", out == {"pr": c.number, "state": "needs-review"}, "%s %s" % (out, err))
    code, moved, err = c.wl("classify", c.number)
    ok("router, after a push: not stuck, dispatched", moved.get("stuck") is False and moved.get("busy") is False,
       "%s %s" % (moved, err))
    code, out, err = c.wl("sweep")
    ok("sweep: leaves a draft alone that a run holds", out.get("pr") is None and "holds it" in err, "%s %s" % (out, err))


def died_case(work, fac):
    print("# died: a run that ended after a dispatch, and never came back (B1)")
    c = Case(work, "died", "no-review.json", fac)
    code, first, err = c.wl("classify", c.number)
    ok("router: needs-review, dispatched", first.get("state") == "needs-review" and first.get("stuck") is False,
       "%s %s" % (first, err))
    code, other, err = c.wl("classify", c.number)
    ok("another run while the lease lives: busy, no stuck note", other.get("busy") is True
       and other.get("stuck") is False and not stuck_notes(c), "%s %s" % (other, err))
    c.now = later(NOW, 2)
    code, after, err = c.wl("classify", c.number)
    ok("a run after the lease ended: the stage left nothing, stuck", after.get("stuck") is True
       and after.get("busy") is False, "%s %s" % (after, err))
    code, again, err = c.wl("classify", c.number)
    ok("and the run after that: still stuck, no agent", again.get("stuck") is True, "%s %s" % (again, err))
    code, out, err = c.wl("sweep")
    ok("sweep: skips it", out.get("pr") is None, "%s %s" % (out, err))


def notes_case(work, fac):
    print("# notes: a stage that only writes notes (B1)")
    c = Case(work, "notes", "astro-no-screenshot.json", fac)
    code, v, err = c.wl("classify", c.number)
    run = v.get("run", "")
    ok("router: needs-screenshot, dispatched", v.get("state") == "needs-screenshot" and v.get("stuck") is False,
       "%s %s" % (v, err))
    code, out, err = c.wl("log", c.number, "note", "Screenshot: no browser here", "-", extra={"WL_RUN": run})
    ok("the stage writes a note", code == 0, "%s %s" % (out, err))
    code, v2, err = c.wl("classify", c.number, run)
    ok("router: the note is not evidence: stuck", v2.get("stuck") is True, "%s %s" % (v2, err))
    ok("pr-gate: a note does not count as progress in the evidence",
       c.gate_view().get("evidence", "").split("|")[1:2] == [str(len(re.findall(r"entry kind=(?!note)",
                                                             " ".join(x["body"] for x in log_comments(c)))))],
       c.gate_view())


def budget_case(work, fac):
    print("# budget: a stage that edits the body and never moves the gate (B1)")
    c = Case(work, "budget", "no-review.json", fac)
    code, v, err = c.wl("classify", c.number)
    run = v.get("run", "")
    outs = []
    for i in range(2):
        c.edit("pull", lambda p, i=i: dict(p, body=p["body"] + "\nEdit %d." % i))
        code, o, err = c.wl("classify", c.number, run)
        outs.append(o)
    ok("dispatch 2 at the same head: allowed", outs[0].get("stuck") is False and outs[0].get("busy") is False,
       "%s" % outs[0])
    ok("dispatch 3 at the same head and asks: the budget is spent, stuck",
       outs[1].get("stuck") is True and "budget" in outs[1].get("why", ""), "%s" % outs[1])
    c.edit("pull", lambda p: dict(p, body=p["body"] + "\nOne more."))
    code, o, err = c.wl("classify", c.number)
    ok("a new run after one more edit: still held", o.get("stuck") is True and o.get("busy") is False, "%s %s" % (o, err))
    push(c, "1" * 40)
    code, o, err = c.wl("classify", c.number)
    ok("a push: a new head, a new budget", o.get("stuck") is False and o.get("busy") is False, "%s %s" % (o, err))


def lease_case(work, fac):
    print("# lease: two runs on one PR (B2)")
    c = Case(work, "lease", "no-review.json", fac)
    code, a, err = c.wl("classify", c.number)
    ra = a.get("run", "")
    ok("router of run A: dispatched", a.get("busy") is False and a.get("state") == "needs-review", "%s %s" % (a, err))
    code, b, err = c.wl("classify", c.number)
    ok("router of run B at the same head: busy, ends", b.get("busy") is True and ra in b.get("why", "")
       and b.get("stuck") is False, "%s %s" % (b, err))
    ok("… and B wrote nothing", len(lease_comments(c)) == 1 and not stuck_notes(c), c.load("comments"))
    code, h, err = c.wl("hold", c.number, ra)
    ok("an agent of run A: hold renews", h.get("held") is True and "renew run=%s" % ra in lease_comments(c)[0]["body"],
       "%s %s" % (h, err))
    code, h, err = c.wl("hold", c.number, "b" * 12)
    ok("an agent of run B: hold refuses", h.get("held") is False, "%s %s" % (h, err))
    code, out, err = c.wl("log", c.number, "review", "Review: 0 blockers", "-", extra={"WL_RUN": ra})
    ok("a log write of run A renews the lease", code == 0 and lease_comments(c)[0]["body"].count("renew run=%s" % ra) == 2,
       "%s %s" % (lease_comments(c), err))
    code, out, err = c.wl("log", c.number, "note", "x", "-", extra={"WL_RUN": "b" * 12})
    ok("a log write of run B says it no longer holds the PR", "no longer holds" in err, err)
    code, r, err = c.wl("release", c.number, ra)
    ok("run A lets go", r.get("released") is True, "%s %s" % (r, err))
    code, b2, err = c.wl("classify", c.number)
    ok("then run B is not busy", b2.get("busy") is False, "%s %s" % (b2, err))

    print("# lease: two routers that raced")
    d = Case(work, "lease-race", "no-review.json", fac)
    race = os.path.join(d.dir, "race.json")
    with open(race, "w", encoding="utf-8") as f:
        json.dump([lease_comment(8000000001, "a" * 12, "needs-review", "0" * 40, later(NOW, 1))], f)
    code, b, err = d.wl("classify", d.number, extra={"GATE_RACE": race})
    ok("run B wrote at the same moment as run A: A's lower comment id wins, B is busy",
       b.get("busy") is True and "a" * 12 in b.get("why", ""), "%s %s" % (b, err))
    ok("… and B took its comment back", [x["id"] for x in lease_comments(d)] == [8000000001]
       and any(a[:3] == ["api", "-X", "DELETE"] for a in d.calls()), d.load("comments"))

    print("# lease: a run whose lease ended, on a stale read (review A, 2)")
    # Run A's lease (comment 100) ended. A's router read the PR as free; run B
    # wrote its lease (comment 5000) a moment before A's write. Reviving
    # comment 100 would make A the lowest live id, and both runs would hold.
    r = Case(work, "lease-revive", "no-review.json", fac)
    head = r.load("pull")["head"]["sha"]
    r.save("comments", r.load("comments") + [lease_comment(100, "a" * 12, "needs-review", head, later(NOW, -1),
                                                           at="2026-12-02T08:00:00Z")])
    race = os.path.join(r.dir, "race.json")
    with open(race, "w", encoding="utf-8") as f:
        json.dump([lease_comment(5000, "b" * 12, "needs-review", head, later(NOW, 1))], f)
    old = next(x["body"] for x in r.load("comments") if x["id"] == 100)
    code, a, err = r.wl("classify", r.number, "a" * 12, extra={"GATE_RACE": race})
    ok("run A does not take the PR back from run B: busy",
       a.get("busy") is True and "b" * 12 in a.get("why", ""), "%s %s" % (a, err))
    ok("… its ended comment is not revived, and its new one is taken back",
       next(x["body"] for x in r.load("comments") if x["id"] == 100) == old
       and [x["id"] for x in lease_comments(r)] == [100, 5000], lease_comments(r))

    print("# lease: the lease ends by itself")
    e = Case(work, "lease-ends", "no-review.json", fac)
    e.save("comments", e.load("comments") + [lease_comment(8000000002, "a" * 12, "needs-review",
                                                           e.load("pull")["head"]["sha"], later(NOW, 1))])
    code, b, err = e.wl("classify", e.number)
    ok("another run's live lease: busy", b.get("busy") is True, "%s %s" % (b, err))
    e.now = later(NOW, 2)
    push(e, "2" * 40)
    code, b, err = e.wl("classify", e.number)
    ok("after its until: free", b.get("busy") is False and b.get("stuck") is False, "%s %s" % (b, err))

    print("# lease: a stranger's lease comment")
    s = Case(work, "lease-stranger", "no-review.json", fac)
    s.save("comments", s.load("comments") + [lease_comment(1, "c" * 12, "needs-review", "0" * 40, later(NOW, 9),
                                                           login="mallory")])
    code, b, err = s.wl("classify", s.number)
    ok("is nothing: not busy", b.get("busy") is False, "%s %s" % (b, err))


def sweep_case(work, fresh):
    print("# sweep: several drafts (B1, S7)")
    fac = build(os.path.join(fresh, "factory-multi"))
    # The recorded GraphQL reply of each PR: classify-draft.sh reads one fixture,
    # so this copy picks it by the PR's number.
    scripts = os.path.join(fac, "skills", "watchloop", "scripts")
    os.rename(os.path.join(scripts, "classify-draft.sh"), os.path.join(scripts, "classify-draft.real.sh"))
    with open(os.path.join(scripts, "classify-draft.sh"), "w", encoding="utf-8") as f:
        f.write('#!/usr/bin/env bash\nCLASSIFY_FIXTURE="$GATE_CASE/fixture-$2.json" exec bash "%s" "$@"\n'
                % os.path.join(scripts, "classify-draft.real.sh"))
    c = Case(work, "sweep", "no-review.json", fac)
    with open(c.fixture, encoding="utf-8") as f:
        fx = json.load(f)
    prs = []
    for n, updated, extra in ((41, "2026-11-30T00:00:00Z", ""), (43, "2026-12-01T00:00:00Z", ""),
                              (44, "2026-12-01T06:00:00Z", "\n⚠️ Merge after #40.")):
        g = json.loads(json.dumps(fx))
        g["data"]["repository"]["pullRequest"]["number"] = n
        g["data"]["repository"]["pullRequest"]["body"] += extra
        with open(os.path.join(c.dir, "fixture-%d.json" % n), "w", encoding="utf-8") as f:
            json.dump(g, f)
        pull = dict(c.load("pull"), number=n, body=g["data"]["repository"]["pullRequest"]["body"])
        c.save("pull-%d" % n, pull)
        c.save("comments-%d" % n, c.load("comments"))
        c.save("reviews-%d" % n, c.load("reviews"))
        prs.append(dict(c.load("prs")[0], number=n, body=pull["body"], updatedAt=updated))
    c.save("prs", prs)
    code, out, err = c.wl("sweep")
    ok("the oldest draft first", out == {"pr": 41, "state": "needs-review"}, "%s %s" % (out, err))
    code, v, err = c.wl("classify", 41)
    code, v2, err = c.wl("classify", 41, v.get("run", ""))
    ok("41 is now stuck", v2.get("stuck") is True, "%s %s" % (v2, err))
    code, out, err = c.wl("sweep")
    ok("sweep: a stuck draft does not block the next", out == {"pr": 43, "state": "needs-review"}, "%s %s" % (out, err))
    code, v, err = c.wl("classify", 43)
    code, out, err = c.wl("sweep")
    ok("sweep: nor does a draft another run holds", out == {"pr": 44, "state": "needs-review"}, "%s %s" % (out, err))
    code, out, err = c.wl("sweep", 40)
    ok("sweep after PR 40 merged: the draft that names it, whatever its age",
       out == {"pr": 44, "state": "needs-review"}, "%s %s" % (out, err))
    # 44's budget at its head: two dispatches, by two runs that each let go.
    for _ in range(2):
        code, v, err = c.wl("classify", 44)
        c.wl("release", 44, v.get("run", ""))
        c.edit("pull-44", lambda p: dict(p, body=p["body"] + "\nEdited."))
    code, out, err = c.wl("sweep")
    ok("sweep: nor does a draft whose budget is spent; nothing is left",
       out.get("pr") is None and "budget spent" in err, "%s %s" % (out, err))


def steer_case(work, fac):
    print("# steer: a steward that left no evidence")
    c = Case(work, "steer", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    run = out.get("run", "")
    ok("comment-gate: go", out.get("go") is True, "%s %s" % (out, err))
    # The steward answered nothing; its run comes back to the gate.
    code, out, err = c.wl("comment-gate", c.number, run)
    ok("comment-gate, again in the run, no evidence: stuck at needs-answer, no steward",
       out.get("go") is False and "stuck at needs-answer" in out.get("why", ""), "%s %s" % (out, err))
    ok("a note says so in the log", any("Stuck at needs-answer [" in x["body"] for x in log_comments(c)),
       c.load("comments"))
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate, a new run: the note holds it", out.get("go") is False and "stuck at needs-answer" in out.get("why", ""),
       "%s %s" % (out, err))


def redraft_case(work, fac):
    print("# redraft: the re-draft before a rework is a step with no model")
    text = open(os.path.join(fac, "factory.yaml"), encoding="utf-8").read()
    steer = text.split("\n    steer:\n", 1)[1].split("\n    redraft:\n", 1)[0]
    redraft = text.split("\n    redraft:\n", 1)[1].split("\n    rework:\n", 1)[0]
    # The standing rules forbid any agent to change a draft state it did not set:
    # a steward told to re-draft would not, and the rework would land on a ready PR.
    ok("the steward's rework route goes to the redraft stage, not to the rework",
       "- stage: 'redraft'\n          when: 'The steer stage reported route = `rework`.'" in steer
       and "- stage: 'rework'" not in steer, steer[-900:])
    ok("the steward is never told to re-draft, nor to ack a comment it routes to rework",
       "gh pr ready --undo" not in steer and "re-draft it, write" not in steer
       and "Never change a PR's draft state yourself." in steer and "`wl redraft`" in steer
       and "write no `human` entry for them" in steer and "in `acks`" in steer, steer[:400])
    ok("the redraft stage is the foreman's one command, and only drafted = true reaches the rework",
       "worker: 'foreman'" in redraft and "bash \"$WL\" redraft <pr> <run> '<acks>' <<'WL_UNDERSTOOD'" in redraft
       and "- stage: 'rework'\n          when: 'The redraft stage reported drafted = true.'" in redraft, redraft)
    ok("no sentence points at the `invalid` paragraph the agents' copies leave out",
       "invalid` label on the same PR" not in text, "")
    for w in ("steer", "review"):
        t = open(os.path.join(fac, "workers", w, "skills", "draft-means-something", "SKILL.md"), encoding="utf-8").read() \
            if os.path.exists(os.path.join(fac, "workers", w, "skills", "draft-means-something", "SKILL.md")) else ""
        o = open(os.path.join(fac, "workers", w, "skills", "one-log-comment", "SKILL.md"), encoding="utf-8").read()
        ok("%s's skills: no agent is told to re-draft, and none points at a dropped paragraph" % w,
           "ready --undo" not in t + o and "invalid` label on the same PR" not in o
           and "write no `human` entry for them. The foreman's `wl redraft` (no model) re-drafts the PR, never you" in o
           and "re-draft even when none can" not in t.replace("\n", " ") and "gh pr ready" not in t + o, w)
    ok("split: the agent leaves the original PR open, as the runner's deny list makes it",
       "Close the original" not in text and "Leave the original PR open" in text, "")

    def unanswered(c):
        return [i for i in c.gate_view().get("ids", "").split("-") if i]

    def log_body(c):
        return "".join(x["body"] for x in log_comments(c))

    c = Case(work, "redraft", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    run = out.get("run", "")
    ids = unanswered(c)
    ok("the case has a trusted person's unanswered comment", len(ids) >= 1, ids)
    n0, notes0 = len(c.calls()), log_body(c).count("kind=note")
    first = c.gate_view().get("bodies", {}).get(ids[0], "")
    code, out, err = c.wl("redraft", c.number, run, " ".join(ids) + " 123", stdin="Make the button blue\n")
    calls, body = c.calls()[n0:], log_body(c)
    undo = next((i for i, a in enumerate(calls) if a[:2] == ["pr", "ready"] and "--undo" in a), None)
    write = next((i for i, a in enumerate(calls) if a[:1] == ["api"] and "-X" in a), None)
    ok("wl redraft on the loop's open, promoted PR: back in draft, then an ack per comment routed to rework",
       code == 0 and out.get("drafted") is True and c.load("pull")["draft"] is True
       and undo is not None and write is not None and undo < write
       and all("ack:%s -->" % i in body for i in ids) and body.count("kind=note") == notes0,
       "%s %s %s %s" % (out, err, calls, body[-500:]))
    ok("… each entry: what the steward understood, and the comment quoted",
       first != "" and "Make the button blue" in body and "> " + first.split("\n")[0] in body, body[-500:])
    ok("… only for the unanswered comments: an id that is not one gets no ack", "ack:123" not in body
       and "123 is not an unanswered comment" in err and unanswered(c) == [], err[-300:])
    n = len(c.calls())
    code, out, err = c.wl("redraft", c.number, run, " ".join(ids))
    ok("… again: the comments are answered, so no re-draft and no second ack",
       out.get("drafted") is False and "named none" in out.get("why", "")
       and not any(a[:2] == ["pr", "ready"] for a in c.calls()[n:]), "%s %s" % (out, c.calls()[n:]))
    code, out, err = c.wl("redraft", c.number, run)
    ok("wl redraft without the acks argument: refused", code == 2, "%s %s" % (out, err))

    d = Case(work, "redraft-draft", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=True)
    ids = unanswered(d)
    code, out, err = d.wl("redraft", d.number, "e" * 12, ",".join(ids))
    ok("wl redraft on a PR that is already a draft: no gh pr ready, and the acks", out.get("drafted") is True
       and "already" in out.get("why", "") and not any(a[:2] == ["pr", "ready"] for a in d.calls())
       and unanswered(d) == [], "%s %s" % (out, err))

    # The gh-aw pattern: an ack is written only once the PR is a draft. A failed
    # re-draft leaves the comment unanswered, with a note, for the next steward.
    f = Case(work, "redraft-fails", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    with open(os.path.join(f.dir, "ready-fails"), "w") as fh:
        fh.write("1")
    ids = unanswered(f)
    code, out, err = f.wl("redraft", f.number, "e" * 12, " ".join(ids))
    body = log_body(f)
    ok("a failed gh pr ready --undo: no rework, a note, and the comment stays unanswered",
       code == 0 and out.get("drafted") is False and "gh pr ready --undo failed" in out.get("why", "")
       and "kind=note" in body and "Rework not started" in body and "ack:" not in body
       and unanswered(f) == ids, "%s %s %s" % (out, err, body[-400:]))

    h = Case(work, "redraft-held", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    h.save("comments", h.load("comments") + [lease_comment(8000000003, "d" * 12, "needs-answer", "0" * 40, later(NOW, 1))])
    ids = unanswered(h)
    code, out, err = h.wl("redraft", h.number, "e" * 12, " ".join(ids))
    ok("wl redraft while another run holds the PR: no gh pr ready, a note, and the comment stays unanswered",
       out.get("drafted") is False and "holds" in out.get("why", "") and h.load("pull")["draft"] is False
       and not any(a[:2] == ["pr", "ready"] for a in h.calls()) and "kind=note" in log_body(h)
       and unanswered(h) == ids, "%s %s" % (out, err))
    m = Case(work, "redraft-merged", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    m.edit("pull", lambda p: dict(p, state="closed", merged_at="2026-12-02T09:00:00Z"))
    code, out, err = m.wl("redraft", m.number, "e" * 12, " ".join(ids))
    ok("wl redraft on a merged PR: no, a note and no ack", out.get("drafted") is False and "not open" in out.get("why", "")
       and not any(a[:2] == ["pr", "ready"] for a in m.calls()) and "kind=note" in log_body(m)
       and "ack:" not in log_body(m), "%s %s" % (out, err))


def redraft_quoting_case(work, fac):
    print("# redraft: the foreman's command, as its prompt writes it, runs nothing it is given")
    q = Case(work, "redraft-quoting", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    ids = [i for i in q.gate_view().get("ids", "").split("-") if i]
    script = os.path.join(fac, "skills", "watchloop", "scripts", "wl")
    line = "$(touch z) `touch z2` Make it blue"
    cmd = "WL='%s'\nbash \"$WL\" redraft %s %s '%s' <<'WL_UNDERSTOOD'\n%s\nWL_UNDERSTOOD\n" % (
        script, q.number, "e" * 12, " ".join(ids), line)
    p = subprocess.run(["bash", "-c", cmd], cwd=q.dir, env=q.env(), capture_output=True, text=True, timeout=120)
    body = "".join(x["body"] for x in log_comments(q))
    ok("the steward's line on stdin, in a quoted heredoc: written as it is, never run",
       p.returncode == 0 and '"drafted":true' in p.stdout.replace(" ", "") and line in body
       and not os.path.exists(os.path.join(q.dir, "z")) and not os.path.exists(os.path.join(q.dir, "z2")),
       p.stdout + p.stderr[-300:])
    w = Case(work, "redraft-acks-shell", "unanswered-comment.json", fac, assoc={"acme-pm": "MEMBER"}, draft=False)
    code, out, err = w.wl("redraft", w.number, "e" * 12, "%s; touch w" % " ".join(ids))
    ok("acks with anything but digits, spaces and commas: none taken, no re-draft, a note",
       out.get("drafted") is False and "acks hold more than ids" in err and w.load("pull")["draft"] is False,
       "%s %s" % (out, err[-300:]))


def nothing_case(work, fac):
    print("# nothing: a comment start with nothing to answer")
    c = Case(work, "nothing", "unanswered-comment.json", fac, assoc={"acme-pm": "NONE"}, draft=False)
    code, out, err = c.wl("comment-gate", c.number)
    ok("comment-gate: nothing to answer, no steward", out.get("go") is False and "nothing to answer" in out.get("why", ""),
       "%s %s" % (out, err))


def promote_case(work, fac):
    print("# promote: only on ready, only at the verdict's head")
    c = Case(work, "promote", "unanswered-comment.json", fac, assoc={"acme-pm": "NONE"}, draft=True)
    code, v, err = c.wl("classify", c.number)
    run = v.get("run", "")
    ok("router: ready", v.get("state") == "ready", "%s %s" % (v, err))
    code, out, err = c.wl("promote", c.number, "f" * 40, run)
    ok("promote at another head: no", out.get("promoted") is False and "head" in out.get("why", ""), "%s %s" % (out, err))
    ok("… and gh pr ready is not called", not any(a[:2] == ["pr", "ready"] for a in c.calls()), c.calls())
    c.save("comments", c.load("comments") + [lease_comment(8000000003, "d" * 12, "needs-review", "0" * 40, later(NOW, 1))])
    code, out, err = c.wl("promote", c.number, v.get("head"), run)
    ok("promote while another run holds the PR: no", out.get("promoted") is False and "holds" in out.get("why", ""),
       "%s %s" % (out, err))
    c.edit("comments", lambda cs: [x for x in cs if x["id"] != 8000000003])
    code, out, err = c.wl("promote", c.number, v.get("head"), run)
    ok("promote at the verdict's head: yes", out.get("promoted") is True, "%s %s" % (out, err))
    ok("… through gh pr ready", any(a[:2] == ["pr", "ready"] for a in c.calls()) and c.load("pull")["draft"] is False,
       c.calls())
    d = Case(work, "promote-not-ready", "no-review.json", fac)
    code, v, err = d.wl("classify", d.number)
    code, out, err = d.wl("promote", d.number, v.get("head"), v.get("run"))
    ok("promote on needs-review: no, whatever the foreman says", out.get("promoted") is False
       and "needs-review" in out.get("why", "") and not any(a[:2] == ["pr", "ready"] for a in d.calls()),
       "%s %s" % (out, err))
    ok("… and the run let go of the PR", "release run=%s" % v.get("run") in lease_comments(d)[0]["body"],
       d.load("comments"))
    code, out, err = d.wl("promote", d.number, "main", v.get("run"))
    ok("promote with no sha: refused", code == 2, "%s %s %s" % (code, out, err))


def exhausted_case(work, fac):
    print("# exhausted: a run dispatches at most %d stages" % MAX)
    c = Case(work, "exhausted", "no-review.json", fac)
    run = "a1" * 6
    # The run's lease, with MAX - 1 earlier dispatches at other states (the
    # per-state budgets would stop one state long before MAX).
    states = ["needs-fix", "needs-mergeable", "needs-split", "needs-screenshot", "needs-answer"]
    lines = ["<!-- 🌙 lo:night dispatch run=%s state=%s head=%040x ids= ev=%d at=2026-12-02T0%d:%02d:00Z until=%s -->"
             % (run, states[k % len(states)], k + 1, k + 1, 8 + k // 6, (k % 6) * 10, later(NOW, 1))
             for k in range(MAX - 1)]
    body = "\n".join(["<!-- 🌙 lo:night lease run=%s -->" % run, "🌙 lo:night A run of this loop is working on this PR.", ""]
                     + lines)
    c.save("comments", c.load("comments") + [{"id": 8000000020, "user": {"login": "acme-dev", "type": "User"},
                                             "body": body, "created_at": "2026-12-02T08:00:00Z",
                                             "updated_at": "2026-12-02T09:50:00Z", "author_association": "NONE"}])
    code, v, err = c.wl("classify", c.number, run)
    ok("dispatch %d of the run: allowed" % MAX, v.get("exhausted") is False and v.get("stuck") is False
       and v.get("busy") is False, "%s %s" % (v, err))
    push(c, "%040x" % 0xfeed)
    code, v, err = c.wl("classify", c.number, run)
    ok("dispatch %d of the run: exhausted" % (MAX + 1), v.get("exhausted") is True, "%s %s" % (v, err))


def self_case(work, fac):
    print("# self: the loop's own login is not a person (PG_RECORD=log)")
    c = Case(work, "self", "no-review.json", fac, assoc={"acme-dev": "MEMBER"})
    code, v, err = c.wl("classify", c.number)
    run = v.get("run", "")
    ok("router: needs-review, dispatched", v.get("state") == "needs-review" and v.get("stuck") is False, "%s %s" % (v, err))
    before = c.gate_view()
    # An agent breaks the no-comment rule: a plain comment by the loop's login,
    # which GitHub reports as a member's.
    c.edit("comments", lambda cs: cs + [{"id": 5000000001, "user": {"login": "acme-dev", "type": "User"},
                                         "body": "Done: I looked at the diff.", "created_at": "2026-12-02T09:55:00Z",
                                         "updated_at": "2026-12-02T09:55:00Z", "author_association": "MEMBER"}])
    after = c.gate_view()
    ok("pr-gate: no ask from the loop's own comment", "5000000001" not in after.get("asks", "") and
       after.get("ids") == before.get("ids"), after)
    ok("pr-gate: and no evidence: the key is unchanged", after.get("evkey") == before.get("evkey"),
       "%s / %s" % (before.get("evidence"), after.get("evidence")))
    ok("pr-gate: and the log author is not passed on as feedback", "acme-dev" not in after.get("feedback", ""), after)
    code, v2, err = c.wl("classify", c.number, run)
    ok("router, next step: stuck, not a new request", v2.get("stuck") is True and v2.get("state") != "needs-answer",
       "%s %s" % (v2, err))


def daycap_case(work, fac):
    print("# daycap: a stage that pushes a new head each time, while CI stays red (N4)")
    c = Case(work, "daycap", "ci-red.json", fac)
    outs = []
    for i in range(6):
        push(c, "%040x" % (0xabc0 + i))
        code, v, err = c.wl("classify", c.number)
        outs.append(v)
        c.wl("release", c.number, v.get("run", "0" * 12))
        c.now = later(c.now, 0.25)
    ok("router: needs-mergeable at every head", all(o.get("state") == "needs-mergeable" for o in outs), outs)
    ok("dispatches 1-5 in a day, one per head: allowed", all(o.get("stuck") is False and o.get("busy") is False
                                                             for o in outs[:5]), outs[:5])
    ok("dispatch 6 in 24 hours, at a new head: the day's budget is spent, stuck",
       outs[5].get("stuck") is True and "24 hours" in outs[5].get("why", ""), outs[5])
    c.now = later(c.now, 25)
    push(c, "%040x" % 0xabcf)
    code, v, err = c.wl("classify", c.number)
    ok("a day later, at a new head: allowed again", v.get("stuck") is False and v.get("busy") is False, "%s %s" % (v, err))


def lease_limits_case(work, fac):
    print("# lease limits: an end time too far ahead; a renewal after the end")
    c = Case(work, "lease-ceiling", "no-review.json", fac)
    c.save("comments", c.load("comments") + [lease_comment(8000000009, "e" * 12, "needs-review",
                                                           c.load("pull")["head"]["sha"], "2099-01-01T00:00:00Z")])
    code, v, err = c.wl("classify", c.number)
    ok("a lease until 2099, by the loop's own login: ignored, not busy", v.get("busy") is False, "%s %s" % (v, err))
    d = Case(work, "lease-late", "no-review.json", fac)
    code, v, err = d.wl("classify", d.number)
    run = v.get("run", "")
    d.now = later(NOW, 2)
    code, h, err = d.wl("hold", d.number, run)
    ok("hold after the lease ended: refused, the run no longer holds the PR",
       h.get("held") is False and "ended" in h.get("why", ""), "%s %s" % (h, err))
    code, out, err = d.wl("log", d.number, "note", "late", "-", extra={"WL_RUN": run})
    ok("a log write after the end: says the run no longer holds the PR", "no longer holds" in err, err)
    code, h, err = d.wl("hold", d.number, "f" * 12)
    ok("hold by a run that never held the PR, now free: takes it (the author after opening it)",
       h.get("held") is True, "%s %s" % (h, err))
    code, out, err = d.wl("release", d.number, "f" * 12)
    code, h, err = d.wl("hold", d.number, "f" * 12)
    ok("hold after a release: refused", h.get("held") is False, "%s %s" % (h, err))


def example_case(work):
    print("# example: blueprint-script-gate's draft-gate (N3, S5, E1)")
    src = os.path.join(ROOT, "targets", "warp", "example", "blueprint-script-gate", "skills", "draft-gate")
    d = os.path.join(work, "example")
    os.makedirs(os.path.join(d, "skill", "scripts"), exist_ok=True)
    os.makedirs(os.path.join(d, "bin"), exist_ok=True)
    script = os.path.join(d, "skill", "scripts", "draft-gate")
    with open(os.path.join(src, "scripts", "draft-gate"), encoding="utf-8") as f, open(script, "w", encoding="utf-8") as g:
        g.write(f.read())
    gh = os.path.join(d, "bin", "gh")
    with open(gh, "w", encoding="utf-8") as f:
        f.write("#!/usr/bin/env python3\nimport os, sys\n"
                "if sys.argv[1:3] == ['pr', 'view']:\n    sys.stdout.write(open(os.environ['DG_PR']).read())\n"
                "elif sys.argv[1] == 'api' and '/comments' in sys.argv[2]:\n"
                "    sys.stdout.write(open(os.environ['DG_COMMENTS']).read())\n"
                "elif sys.argv[1:3] == ['pr', 'ready']:\n    open(os.environ['DG_LOG'], 'a').write('ready\\n')\n"
                "else:\n    sys.exit(9)\n")
    os.chmod(gh, 0o755)
    head = "c" * 40
    pushed = "2026-12-01T00:00:00Z"

    def url(i):
        return "https://github.invalid/acme/api-service/pull/7#issuecomment-%d" % (100 + i)

    def cm(login, body, assoc="NONE", at="2026-12-02T00:00:00Z", kind=None):
        """A comment as REST gives it: an app's login ends in [bot], and its type is Bot."""
        return {"user": {"login": login, "type": kind or ("Bot" if login.endswith("[bot]") else "User")}, "body": body,
                "author_association": assoc, "created_at": at}

    def run(reviewers, comments, ci="SUCCESS", extra=(), pushed=pushed):
        with open(os.path.join(d, "skill", "reviewers"), "w", encoding="utf-8") as f:
            f.write("# reviewers\n" + "".join(r + "\n" for r in reviewers))
        with open(os.path.join(d, "pr.json"), "w", encoding="utf-8") as f:
            json.dump({"state": "OPEN", "isDraft": True, "headRefOid": head, "statusCheckRollup": [{"conclusion": ci}],
                       "commits": [{"oid": "b" * 40, "committedDate": "2026-11-30T00:00:00Z"},
                                   {"oid": head, "committedDate": pushed}]}, f)
        with open(os.path.join(d, "comments.json"), "w", encoding="utf-8") as f:
            json.dump([dict(c, html_url=url(i), id=100 + i) for i, c in enumerate(comments)], f)
        open(os.path.join(d, "ready.log"), "w").close()
        env = {k: v for k, v in os.environ.items() if not k.startswith(("GH_", "GITHUB_"))}
        env.update({"PATH": os.path.join(d, "bin") + os.pathsep + env.get("PATH", ""), "GH_HOST": "github.invalid",
                    "GH_TOKEN": "", "DG_PR": os.path.join(d, "pr.json"), "DG_COMMENTS": os.path.join(d, "comments.json"),
                    "DG_LOG": os.path.join(d, "ready.log")})
        p = subprocess.run(["bash", script, "acme/api-service", "7"] + list(extra), env=env, capture_output=True,
                           text=True, timeout=60)
        try:
            return json.loads(p.stdout.strip().split("\n")[-1])
        except (ValueError, IndexError):
            return {"raw": p.stdout + p.stderr}
    mark = "<!-- draft-gate review sha=%s blockers=0 -->\nLooks fine." % head
    R = ["acme-reviewer"]
    ok("a listed reviewer's review, CI green: ready", run(R, [cm("acme-reviewer", mark)]).get("state") == "ready")
    ok("the same, CI red: waiting", run(R, [cm("acme-reviewer", mark)], ci="FAILURE").get("state") == "waiting")
    ok("no review: needs-review", run(R, []).get("state") == "needs-review")
    # A stranger counts for nothing (E1, the reviewer's ex2 and ex3).
    ok("a stranger's marker at the head: ignored, needs-review", run(R, [cm("mallory", mark)]).get("state") == "needs-review")
    ok("a stranger's marker, then the reviewer's: ready",
       run(R, [cm("mallory", mark), cm("acme-reviewer", mark)]).get("state") == "ready")
    ok("a marker not at the start of the comment: not a review",
       run(R, [cm("acme-reviewer", "x " + mark)]).get("state") == "needs-review")
    ok("10 broken markers by a stranger, since the push: needs-review",
       run(R, [cm("mallory", "<!-- draft-gate review sha=junk")] * 10).get("state") == "needs-review")
    ok("3 markers at the head by a stranger: needs-review", run(R, [cm("mallory", mark)] * 3).get("state") == "needs-review")
    # Accounts that can hold the gate.
    v = run(R, [cm("acme-dev", mark, "MEMBER")])
    ok("a member's marker at the head, not listed: held, with the login",
       v.get("state") == "held" and "acme-dev" in v.get("why", ""), v)
    v = run(R, [cm("acme-review-app[bot]", mark)])
    ok("a misconfigured app (its login not listed, no association): held at its first review, without --review",
       v.get("state") == "held" and "an app" in v.get("why", ""), v)
    v = run(R, [cm("acme-review-app[bot]", mark)], extra=("--review", url(0)))
    ok("… and with --review: held, naming the login", v.get("state") == "held" and "acme-review-app" in v.get("why", ""), v)
    # The per-head backstop: review passes since the push that counted for nothing.
    wrong = "<!-- draft-gate review sha=%s -->\nreview" % head[:7]
    v = run(R, [cm("acme-reviewer", wrong)] * 3)
    ok("3 review comments by the listed reviewer since the push, none a review of the head: held",
       v.get("state") == "held" and "since" in v.get("why", ""), v)
    ok("2 of them: needs-review", run(R, [cm("acme-reviewer", wrong)] * 2).get("state") == "needs-review")
    ok("3 such comments before the push: not this head's, needs-review",
       run(R, [cm("acme-reviewer", wrong, at="2026-11-30T12:00:00Z")] * 3).get("state") == "needs-review")
    v = run(R, [cm("acme-review-app[bot]", wrong)] * 3)
    ok("3 by an app since the push: held", v.get("state") == "held", v)
    before = [cm("acme-reviewer", wrong, at="2026-11-30T12:00:00Z")] * 3
    v = run(R, before, pushed="2099-01-01T00:00:00Z")
    ok("a head commit dated in the future: every review comment counts, held", v.get("state") == "held", v)
    ok("a head commit with no date: the same", run(R, before, pushed="").get("state") == "held")
    v = run(R, [cm("acme-reviewer", mark)], extra=("--review", url(5)))
    ok("--review naming no comment of the PR: held", v.get("state") == "held", v)
    v = run(R, [cm("acme-reviewer", "<!-- draft-gate review sha=%s -->" % ("e" * 40))], extra=("--review", url(0)))
    ok("--review: a listed reviewer's review of another head: held", v.get("state") == "held", v)
    ok("--review: a listed reviewer's review at the head, CI green: ready",
       run(R, [cm("acme-reviewer", mark)], extra=("--review", url(0))).get("state") == "ready")
    # Logins as GitHub compares them.
    ok("logins match with case ignored", run(["ACME-Reviewer"], [cm("acme-reviewer", mark)]).get("state") == "ready")
    ok("an app listed with [bot]: ready", run(["acme-review-app[bot]"], [cm("acme-review-app[bot]", mark)]).get("state") == "ready")
    # x and x[bot] are two accounts (review A, 6).
    v = run(["acme-review-app"], [cm("acme-review-app[bot]", mark)])
    ok("an app whose name is listed without [bot]: not that reviewer, held", v.get("state") == "held", v)
    v = run(["acme-reviewer[bot]"], [cm("acme-reviewer", mark, "MEMBER")])
    ok("a person whose name is listed as an app: not that reviewer, held", v.get("state") == "held", v)
    v = run(["acme-reviewer[bot]"], [cm("acme-reviewer[bot]", mark, kind="User")])
    ok("a [bot] login that is not an app: not listed, needs-review", v.get("state") == "needs-review", v)
    v = run(["acme-reviewer"], [cm("acme-reviewer", mark, kind="Bot")])
    ok("an app with a listed person's login: not listed, held", v.get("state") == "held", v)
    # A review that found blockers is never marked ready (review A, 6).
    blocking = "<!-- draft-gate review sha=%s blockers=2 -->\nTwo blockers." % head
    v = run(R, [cm("acme-reviewer", blocking)])
    ok("a listed review at the head with blockers, CI green: blocked", v.get("state") == "blocked" and "2" in v.get("why", ""), v)
    v = run(R, [cm("acme-reviewer", mark), cm("acme-reviewer", blocking)])
    ok("… also with a clean review beside it: blocked", v.get("state") == "blocked", v)
    v = run(R, [cm("acme-reviewer", blocking)], extra=("--review", url(0)))
    ok("… with --review: blocked", v.get("state") == "blocked", v)
    v = run(R, [cm("acme-reviewer", blocking)], extra=("--ready", head))
    ok("… and --ready at that head: not ready, gh pr ready not run", v.get("ready") is False
       and open(os.path.join(d, "ready.log")).read() == "", v)
    bare = "<!-- draft-gate review sha=%s -->\nNo count." % head
    v = run(R, [cm("acme-reviewer", bare)])
    ok("a listed review that does not say blockers=: held", v.get("state") == "held" and "blockers" in v.get("why", ""), v)
    v = run(R, [cm("acme-reviewer", bare)], extra=("--ready", head))
    ok("… and --ready: not ready", v.get("ready") is False and open(os.path.join(d, "ready.log")).read() == "", v)
    # The total cap: reviews of earlier heads.
    old = [cm("acme-reviewer", "<!-- draft-gate review sha=%040x -->\nold" % i, at="2026-11-30T12:00:00Z") for i in range(10)]
    v = run(R, old)
    ok("10 reviews by listed reviewers, none at this head: held, a person looks",
       v.get("state") == "held" and "10 reviews" in v.get("why", ""), v)
    ok("9 of them: needs-review", run(R, old[:9]).get("state") == "needs-review")
    members = [cm("acme-dev", "<!-- draft-gate review sha=%040x -->" % i, "MEMBER", at="2026-11-30T12:00:00Z")
               for i in range(10)]
    ok("10 old-head markers by an unlisted member: not reviews, needs-review", run(R, members).get("state") == "needs-review")
    ok("no reviewer login listed: unknown", run([], [cm("acme-reviewer", mark)]).get("state") == "unknown")
    v = run(R, [cm("acme-reviewer", mark)], extra=("--ready", "d" * 40))
    ok("--ready at another head: not ready, gh pr ready not run", v.get("ready") is False
       and open(os.path.join(d, "ready.log")).read() == "", v)
    v = run(R, [cm("acme-reviewer", mark)], extra=("--ready", head))
    ok("--ready at the reviewed head: gh pr ready", v.get("ready") is True
       and open(os.path.join(d, "ready.log")).read() == "ready\n", v)


def claim_case(work, fac):
    print("# claim: the ticket id, and no claim without the tracker")
    c = Case(work, "claim", "no-review.json", fac)
    for bad in ("ENG-0", "OPS-42", "ENG-42; true", "eng-42"):
        code, out, err = c.wl("claim", bad)
        ok("claim %r: refused" % bad, code == 2, "%s %s %s" % (code, out, err))
    code, out, err = c.wl("claim", "ENG-42")
    ok("claim without LINEAR_API_KEY: fails, claims nothing", code != 0 and not isinstance(out, dict), "%s %s" % (out, err))


def closed_case(work, fac):
    print("# closed: the repository's own factory has no log_authors")
    c = Case(work, "closed", "no-review.json", fac)
    for args in (["classify", c.number], ["comment-gate", c.number], ["sweep"], ["promote", c.number, "a" * 40, "b" * 12],
                 ["log", c.number, "note", "x", "-"], ["claim", "ENG-42"], ["hold", c.number, "b" * 12],
                 ["release", c.number, "b" * 12]):
        code, out, err = c.wl(*args, factory=OWN)
        ok("%s: refused (exit 2) until log_authors is set" % args[0], code == 2 and "log_authors" in err,
           "%s %s %s" % (code, out, err))
    ok("… and GitHub is never read", c.calls() == [], c.calls())


def validate_case(work, fac):
    print("# validate: tools/validate-warp")
    tool = os.path.join(ROOT, "tools", "validate-warp")

    def run(d):
        p = subprocess.run([sys.executable, tool, d], capture_output=True, text=True, timeout=120)
        return p.returncode, p.stdout + p.stderr
    code, out = run(fac)
    ok("the --set factory passes", code == 0, out)
    schema = "Warp's schema v1alpha1" in out

    def broken(name, fn, want, needs_schema=False):
        if needs_schema and not schema:
            print("skip %s: no cached schema (tools/validate-warp --fetch)" % name)
            return
        d = os.path.join(work, "broken-" + name)
        if os.path.isdir(d):
            empty_tree(d)
        shutil.copytree(fac, d, dirs_exist_ok=True)
        fn(d)
        code, out = run(d)
        ok("a broken copy fails: %s" % name, code == 1 and want in out, out)

    def sub(rel, old, new):
        def fn(d):
            p = os.path.join(d, rel)
            with open(p, encoding="utf-8") as f:
                t = f.read()
            assert old in t, (rel, old)
            with open(p, "w", encoding="utf-8") as f:
                f.write(t.replace(old, new, 1))
        return fn
    broken("two foremen", sub("workers/review/worker.md", "---\ndescription:", "---\nworkerRole: 'FOREMAN'\ndescription:"),
           "exactly one worker")
    broken("an edge to nowhere", sub("factory.yaml", "- stage: 'fix'", "- stage: 'fixx'"), "neither a stage nor end")
    broken("an automation's stage", sub("automations/sweep/automation.md", "stage: 'sweep'", "stage: 'sweeps'"),
           "not in the blueprint")
    broken("a prompt with a parameter", sub("factory.yaml", "# Review: ", "# Review {{name}}: "),
           "read as a parameter")
    broken("a cron", sub("automations/sweep/automation.md", "cron: '*/30 * * * *'", "cron: '*/30 * * *'"),
           "five fields")
    broken("vcpus 3", sub("runners/linux-standard.yaml", "vcpus: 4", "vcpus: 3"), "power of two", needs_schema=True)
    broken("an alias with !", sub("factory.yaml", "alias: 'watchloop'", "alias: 'watchloop!'"),
           "character outside", needs_schema=True)
    broken("an unknown filter key", sub("automations/sweep/automation.md", "cron: '*/30 * * * *'",
                                        "cron: '*/30 * * * *'\n      timezone: 'UTC'"), "not allowed",
           needs_schema=True)
    broken("model and harness", sub("workers/review/worker.md", "---\ndescription:",
                                    "---\nmodel: 'auto'\nharness:\n  type: 'claude'\ndescription:"),
           "mutually exclusive")


def settings_case(fresh):
    print("# settings: --set")
    bt = os.path.join(ROOT, "tools", "build-target")

    def run(*args):
        p = subprocess.run([sys.executable, bt] + list(args), capture_output=True, text=True, timeout=120)
        return p.returncode, p.stdout + p.stderr
    out = os.path.join(fresh, "settings-out")
    who = ["--set", "log_authors=acme-dev"]
    code, o = run("warp", "--set", "nosuch=1", "--out", out, *who)
    ok("an unknown key: refused", code == 2 and "no such setting" in o, o)
    code, o = run("warp", "--set", "owner=a'b", "--out", out, *who)
    ok("a quote in a value: refused", code == 2 and "cannot carry" in o, o)
    code, o = run("warp", "--set", "owner=night")
    ok("--set without --out: refused", code == 2, o)
    code, o = run("warp", "--out", out)
    ok("--out without log_authors: refused (S2)", code == 2 and "log_authors" in o, o)
    code, o = run("warp", "--set", "log_authors=acme-dev,acme-bot", "--out", out)
    ok("log_authors is one login", code == 2 and "one GitHub login" in o, o)
    code, o = run("warp", "--set", "ticket_prefix=ENG|X", "--out", out, *who)
    ok("ticket_prefix is a team key, not a regex", code == 2 and "ticket_prefix" in o, o)
    code, o = run("warp", "--set", "credential_strategy=ANYONE", "--out", out, *who)
    ok("credential_strategy is CREATOR or EXECUTOR", code == 2 and "credential_strategy" in o, o)
    code, o = run("warp", "--set", "base_branch=release/2026", "--set", "ui_paths=\\.tsx$|^app/",
                  "--set", "credential_strategy=EXECUTOR", "--out", out, *who)
    deny = open(os.path.join(out, "runners", "linux-standard.yaml"), encoding="utf-8").read() if code == 0 else ""
    ok("base_branch: its push is denied too", code == 0 and "Bash(git push * release/2026)" in deny, o)
    ok("the deny list names close, approve and force-push", all(x in deny for x in (
        "Bash(gh pr close:*)", "Bash(gh pr review *--approve*)", "Bash(git push *--force*)", "Bash(git push * -f*)",
        "Bash(git push * +*)")), deny[:300])
    ok("… and a + inside a branch name is not a force-push", "Bash(git push *+*)" not in deny, deny[:300])
    env = open(os.path.join(out, "skills", "watchloop", "settings.env"), encoding="utf-8").read() if code == 0 else ""
    ok("ui_paths may be a jq regex with | \\ and $", "WL_UI_PATHS='\\.tsx$|^app/'" in env, env[-400:])
    fy = open(os.path.join(out, "factory.yaml"), encoding="utf-8").read() if code == 0 else ""
    ok("credentialStrategy is written, as set (S3)", "credentialStrategy: 'EXECUTOR'" in fy, fy[:600])


def snapshot_case(fac, update):
    print("# snapshot: the files of the --set build")
    lines = []
    for dirpath, _, names in os.walk(fac):
        for n in names:
            p = os.path.join(dirpath, n)
            with open(p, "rb") as f:
                lines.append("%s  %s" % (hashlib.sha256(f.read()).hexdigest(), os.path.relpath(p, fac)))
    text = "\n".join(sorted(lines, key=lambda l: l.split("  ", 1)[1])) + "\n"
    if update:
        with open(SNAPSHOT, "w", encoding="utf-8") as f:
            f.write(text)
        print("wrote %s" % os.path.relpath(SNAPSHOT, ROOT))
    with open(SNAPSHOT, encoding="utf-8") as f:
        want = f.read()
    if text != want:
        a, b = set(want.splitlines()), set(text.splitlines())
        detail = "changed: " + ", ".join(sorted(l.split("  ", 1)[1] for l in a ^ b))
    else:
        detail = ""
    ok("the build matches test/snapshot.sha256 (--update-snapshot after a reviewed change)", text == want, detail)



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
    base = os.environ.get("RUNNER_TEMP") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "watchloop")
    os.makedirs(base, exist_ok=True)
    sub = own_folder(os.path.join(base, "%s-%s" % (name, hashlib.sha256(ROOT.encode()).hexdigest()[:12])))
    return tempfile.mkdtemp(prefix="run-", dir=sub)

def main(argv):
    update = "--update-snapshot" in argv
    argv = [a for a in argv if a != "--update-snapshot"]
    work = argv[0] if argv else run_folder("watchloop-warp-cases")
    os.makedirs(work, exist_ok=True)
    p = subprocess.run(["git", "-C", work, "rev-parse", "--is-inside-work-tree"], capture_output=True, text=True)
    if p.returncode == 0:
        raise SystemExit("warp-cases: %s is inside a git repository; use a directory outside one" % work)
    # Each run builds into new directories: a file an earlier build wrote and this
    # one does not would fail the build, and nothing here deletes.
    fresh = tempfile.mkdtemp(prefix="builds-", dir=work)
    fac = build(os.path.join(fresh, "factory"))
    fac_logins = build(os.path.join(fresh, "factory-logins"), ["feedback_logins=acme-lead"])
    log_case(work, fac)
    fork_case(work, fac)
    outsider_case(work, fac, fac_logins)
    stuck_case(work, fac)
    died_case(work, fac)
    notes_case(work, fac)
    budget_case(work, fac)
    lease_case(work, fac)
    lease_limits_case(work, fac)
    self_case(work, fac)
    daycap_case(work, fac)
    sweep_case(work, fresh)
    steer_case(work, fac)
    redraft_case(work, fac)
    redraft_quoting_case(work, fac)
    nothing_case(work, fac)
    promote_case(work, fac)
    exhausted_case(work, fac)
    claim_case(work, fac)
    closed_case(work, fac)
    validate_case(work, fac)
    settings_case(fresh)
    example_case(work)
    snapshot_case(fac, update)
    if failures:
        print("warp-cases: %d of %d failed" % (len(failures), len(failures) + passed[0]))
        return 1
    print("warp-cases: passed, %d cases" % passed[0])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
