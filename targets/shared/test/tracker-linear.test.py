#!/usr/bin/env python3
"""tracker-linear.test.py — targets/shared/tracker-linear against a stub of Linear.

A GraphQL stub on 127.0.0.1 holds one team and its tickets, answers the
operations tracker-linear sends (by operation name), and checks the key on
every request. Nothing reaches Linear: this is the only validation the command
has. A fake `gh` serves the open PRs for LINEAR_REPO. Exit 0 when every case
passes. Python standard library only. Each run writes its fake `gh` into a new
folder in watchloop-tracker-linear-test (this user's own, mode 700), under
$RUNNER_TEMP in GitHub Actions, ${XDG_CACHE_HOME:-~/.cache}/watchloop
elsewhere; nothing is deleted.
"""
import json
import os
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
CMD = os.path.join(os.path.dirname(HERE), "tracker-linear")
KEY = "lin_api_stub"


def own_base():
    """<base>/watchloop-tracker-linear-test, where <base> is $RUNNER_TEMP or
    ${XDG_CACHE_HOME:-~/.cache}/watchloop: made mode 700, and refused when it
    is a link or another user's. <base> itself is left as it is."""
    import stat
    base = os.environ.get("RUNNER_TEMP") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "watchloop")
    os.makedirs(base, exist_ok=True)
    path = os.path.join(base, "watchloop-tracker-linear-test")
    os.makedirs(path, mode=0o700, exist_ok=True)
    st = os.lstat(path)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        sys.exit("%s is not a folder of this user's own" % path)
    os.chmod(path, 0o700)
    return path

STATES = {"Todo": ("s-todo", "unstarted"), "Backlog": ("s-backlog", "backlog"),
          "In Progress": ("s-prog", "started"), "Done": ("s-done", "completed")}
USERS = {"u-1": "tier-one", "u-2": "tier-two", "u-9": "someone-else"}


def ticket(n, state, assignee, priority=0, updated="2026-11-01T00:00:00Z", blocked_by=None, archived=False,
           project=None):
    return {"id": "i-%d" % n, "identifier": "ENG-%d" % n, "title": "Ticket %d" % n,
            "description": "Do the thing %d." % n, "branchName": "eng-%d-ticket" % n, "priority": priority,
            "updatedAt": updated, "archivedAt": "2026-11-20T00:00:00Z" if archived else None,
            "state": state, "assignee": assignee, "project": project, "blocked_by": blocked_by or []}


def model():
    t = {}
    for x in [
        ticket(1, "Todo", "u-2", 2, "2026-11-01T00:00:00Z"),
        ticket(2, "Todo", "u-1", 3, "2026-11-05T00:00:00Z"),
        ticket(3, "Todo", "u-1", 1, "2026-11-10T00:00:00Z", project="p-web"),
        ticket(4, "Todo", "u-9", 1),
        ticket(5, "Todo", None, 2),
        ticket(6, "Todo", "u-1", 1, blocked_by=["ENG-7"]),
        ticket(7, "In Progress", "u-1", 1),
        ticket(8, "Todo", "u-1", 2, "2026-11-02T00:00:00Z", blocked_by=["ENG-9"]),
        ticket(9, "Done", "u-1", 2),
        ticket(10, "Todo", "u-1", 1, archived=True),
        ticket(11, "Todo", "u-1", 0, "2026-10-01T00:00:00Z"),
        ticket(20, "Backlog", "u-1", 1),
    ]:
        t[x["identifier"]] = x
    return t


class Stub:
    def __init__(self):
        self.tickets = model()
        self.calls = []
        self.projects = [{"id": "p-web", "name": "Web", "description": "The web app.\nPages and flows."},
                         {"id": "p-bugs", "name": "Bugs", "description": "Defects no topic owns."}]
        # Called on each Issue read, before the answer: a person acting between reads.
        self.on_issue = None

    @staticmethod
    def page(nodes, v):
        """A connection page as Linear gives it: `first` nodes after the cursor `after`."""
        start = int(v["after"]) if v.get("after") else 0
        end = start + v["first"]
        return {"nodes": nodes[start:end],
                "pageInfo": {"hasNextPage": end < len(nodes), "endCursor": str(end) if end < len(nodes) else None}}

    def view(self, t):
        st = t["state"]
        out = {k: v for k, v in t.items() if k != "blocked_by"}
        out["state"] = {"id": STATES[st][0], "name": st, "type": STATES[st][1]}
        out["assignee"] = None if t["assignee"] is None else {"id": t["assignee"], "name": USERS[t["assignee"]]}
        out["project"] = None if not t["project"] else {"id": t["project"], "name": t["project"]}
        out["inverseRelations"] = {"nodes": [
            {"type": "blocks", "issue": {"identifier": b, "state": {"type": STATES[self.tickets[b]["state"]][1]}}}
            for b in t["blocked_by"]]}
        return out

    def answer(self, op, v):
        self.calls.append((op, v))
        if op == "Team":
            if v["key"] != "ENG":
                return {"teams": {"nodes": []}}
            return {"teams": {"nodes": [{"id": "team-1", "key": "ENG", "states": {"nodes": [
                {"id": i, "name": n, "type": ty} for n, (i, ty) in STATES.items()]}}]}}
        if op == "Ready":
            if v["key"] != "ENG":
                return {"issues": self.page([], v)}
            return {"issues": self.page([self.view(t) for t in self.tickets.values() if t["state"] == v["state"]], v)}
        if op == "Issue":
            if self.on_issue:
                self.on_issue(v["id"])
            t = self.tickets.get(v["id"])
            return {"issue": None if t is None else self.view(t)}
        if op in ("Claim", "Unclaim"):
            t = next(x for x in self.tickets.values() if x["id"] == v["id"])
            inp = v["input"]
            t["state"] = next(n for n, (i, _) in STATES.items() if i == inp["stateId"])
            if "assigneeId" in inp:
                t["assignee"] = inp["assigneeId"]
            if "projectId" in inp:
                t["project"] = inp["projectId"]
            return {"issueUpdate": {"success": True, "issue": {
                "branchName": t["branchName"], "state": {"id": STATES[t["state"]][0]},
                "assignee": None if t["assignee"] is None else {"id": t["assignee"]}}}}
        if op == "Search":
            return {"searchIssues": {"nodes": [
                {"identifier": t["identifier"], "title": t["title"], "state": {"name": t["state"]}}
                for t in self.tickets.values() if v["term"].lower() in t["title"].lower()]}}
        if op == "Projects":
            return {"projects": self.page(self.projects, v)}
        if op == "Create":
            inp = v["input"]
            n = max(int(k.split("-")[1]) for k in self.tickets) + 1
            st = next(n2 for n2, (i, _) in STATES.items() if i == inp["stateId"])
            self.tickets["ENG-%d" % n] = ticket(n, st, None, project=inp["projectId"])
            self.tickets["ENG-%d" % n].update(title=inp["title"], description=inp["description"])
            return {"issueCreate": {"success": True, "issue": {"identifier": "ENG-%d" % n}}}
        raise KeyError(op)


def serve(stub):
    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if self.headers.get("Authorization") != KEY:
                out = {"errors": [{"message": "authentication failed"}]}
            else:
                try:
                    out = {"data": stub.answer(body["operationName"], body["variables"])}
                except KeyError as e:
                    out = {"errors": [{"message": "unknown operation %s" % e}]}
            data = json.dumps(out).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    srv = HTTPServer(("127.0.0.1", 0), H)
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv


failures = []


def ok(name, cond, detail=""):
    print(("ok   " if cond else "FAIL ") + name + ("" if cond else ": " + detail))
    if not cond:
        failures.append(name)


def main():
    stub = Stub()
    srv = serve(stub)
    work = tempfile.mkdtemp(prefix="tracker-linear.", dir=own_base())
    with open(os.path.join(work, "gh"), "w") as f:
        f.write('#!/bin/sh\necho \'[{"headRefName": "eng-11-ticket"}]\'\n')
    os.chmod(os.path.join(work, "gh"), 0o755)
    base = {k: v for k, v in os.environ.items() if not k.startswith(("LINEAR_", "GH_", "GITHUB_"))}
    base.update({"LINEAR_API_URL": "http://127.0.0.1:%d/graphql" % srv.server_port, "LINEAR_API_KEY": KEY,
                 "LINEAR_TEAM": "ENG", "LINEAR_TIER_IDS": "u-1,u-2", "PATH": work + os.pathsep + base["PATH"],
                 "TRACKER_LINEAR_TEST": "1"})

    def run(*args, **extra):
        e = dict(base)
        e.update(extra)
        p = subprocess.run([sys.executable, CMD] + list(args), env=e, capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout, p.stderr

    code, out, err = run("list")
    ids = [l.split(" ")[0] for l in out.strip().split("\n")]
    ok("list: tier 1 before tier 2, by priority (0 last), then oldest; others, blocked and archived out",
       ids == ["ENG-3", "ENG-8", "ENG-2", "ENG-11", "ENG-1"], "%s %s" % (ids, err))
    ok("list: the version is updatedAt", out.split("\n")[0] == "ENG-3 2026-11-10T00:00:00Z", out)
    code, out, _ = run("list", LINEAR_ALLOW_UNASSIGNED="1")
    ok("list: unassigned last, only when allowed", out.strip().split("\n")[-1].startswith("ENG-5 "), out)
    code, out, _ = run("list", LINEAR_REPO="acme/widgets")
    ok("list: a ticket whose branch has an open PR is out", "ENG-11" not in out and "ENG-3" in out, out)
    code, out, _ = run("list", LINEAR_ALLOW_BACKLOG="1")
    ok("list: Backlog only when Todo has nothing", "ENG-20" not in out, out)

    code, out, err = run("read", "ENG-3")
    ok("read: title, status, project, description", code == 0 and out.startswith("# ENG-3 Ticket 3\nstatus: Todo\nproject: p-web")
       and "Do the thing 3." in out, out + err)

    code, out, err = run("claim", "ENG-4")
    ok("claim: someone else's ticket is not taken", code == 0 and json.loads(out) == {"claimed": False, "branch": ""}, out + err)
    code, out, err = run("claim", "ENG-1", LINEAR_DEFAULT_PROJECT="p-bugs")
    ok("claim: a tier-2 ticket is claimed", code == 0 and json.loads(out) == {"claimed": True, "branch": "eng-1-ticket"}, out + err)
    t = stub.tickets["ENG-1"]
    ok("claim: In Progress, assigned to tier 1, the default project, in one write",
       t["state"] == "In Progress" and t["assignee"] == "u-1" and t["project"] == "p-bugs"
       and [c for c, _ in stub.calls].count("Claim") == 1, str(t))
    code, out, _ = run("claim", "ENG-1")
    ok("claim: a ticket no longer ready is not claimed again", json.loads(out)["claimed"] is False, out)
    code, out, _ = run("claim", "ENG-3")
    ok("claim: a ticket with a project keeps it", stub.tickets["ENG-3"]["project"] == "p-web", str(stub.tickets["ENG-3"]))

    # Compare-and-set: a person takes ENG-2 between the first read and the write.
    reads = []

    def person_takes(ident):
        reads.append(ident)
        if ident == "ENG-2" and len(reads) == 2:
            stub.tickets["ENG-2"]["assignee"] = "u-9"
    stub.on_issue = person_takes
    before = [c for c, _ in stub.calls].count("Claim")
    code, out, err = run("claim", "ENG-2")
    stub.on_issue = None
    ok("claim: a ticket a person took between the reads is not taken, and not written",
       code == 0 and json.loads(out) == {"claimed": False, "branch": ""} and "changed while" in err
       and [c for c, _ in stub.calls].count("Claim") == before and stub.tickets["ENG-2"]["assignee"] == "u-9",
       out + err)
    stub.tickets["ENG-2"]["assignee"] = "u-1"

    # unclaim: ENG-1 is as claim left it (In Progress, tier 1).
    code, out, err = run("unclaim", "ENG-1")
    ok("unclaim: a claimed ticket goes back to the ready status, still tier 1's",
       code == 0 and json.loads(out) == {"unclaimed": True} and stub.tickets["ENG-1"]["state"] == "Todo"
       and stub.tickets["ENG-1"]["assignee"] == "u-1", out + err + str(stub.tickets["ENG-1"]))
    stub.tickets["ENG-1"]["state"] = "In Progress"
    stub.tickets["ENG-1"]["assignee"] = "u-9"
    before = [c for c, _ in stub.calls].count("Unclaim")
    code, out, err = run("unclaim", "ENG-1")
    ok("unclaim: a ticket a person took is left alone, not written, exit 3",
       code == 3 and json.loads(out) == {"unclaimed": False} and stub.tickets["ENG-1"]["state"] == "In Progress"
       and [c for c, _ in stub.calls].count("Unclaim") == before, out + err)
    stub.tickets["ENG-1"]["assignee"] = "u-1"

    code, out, _ = run("search", "ticket 3")
    ok("search: <id> <status> <title>, the status one word", out.strip() == "ENG-3 In-Progress Ticket 3", out)
    code, out, _ = run("projects")
    ok("projects: <id> <name>: <summary>, one line each",
       out.strip().split("\n") == ["p-web Web: The web app. Pages and flows.", "p-bugs Bugs: Defects no topic owns."], out)

    body = os.path.join(work, "body.md")
    with open(body, "w") as f:
        f.write("> the person's words\n\nFrom PR #42.\n")
    code, out, err = run("create", "Follow up", body, "p-web")
    new = out.strip()
    ok("create: prints the new id", code == 0 and new == "ENG-21", out + err)
    ok("create: ready status, in the project, with the body",
       stub.tickets.get(new, {}).get("state") == "Todo" and stub.tickets[new]["project"] == "p-web"
       and stub.tickets[new]["description"].startswith("> the person's words"), str(stub.tickets.get(new)))
    code, out, err = run("create", "No project", body, "")
    ok("create: refuses a ticket without a project", code == 2, out + err)

    code, out, err = run("list", LINEAR_API_KEY="wrong")
    ok("a wrong key: exit 1, said plainly", code == 1 and "authentication failed" in err, err)
    e = dict(base)
    del e["LINEAR_API_KEY"]
    p = subprocess.run([sys.executable, CMD, "list"], env=e, capture_output=True, text=True)
    ok("no key: exit 2", p.returncode == 2 and "LINEAR_API_KEY" in p.stderr, p.stderr)
    code, out, err = run("list", LINEAR_TEAM="NOPE")
    ok("an unknown team: exit 1, said plainly", code == 1 and "no team with the key NOPE" in err, err)
    code, out, err = run("frobnicate")
    ok("an unknown call: exit 2", code == 2, err)

    # https only: the key never goes out in clear text.
    n = len(stub.calls)
    code, out, err = run("list", LINEAR_API_URL="http://linear.invalid/graphql")
    ok("an http URL: refused before any request", code == 2 and "https" in err and len(stub.calls) == n, err)
    code, out, err = run("list", TRACKER_LINEAR_TEST="")
    ok("the stub's http URL without the test flag: refused", code == 2 and len(stub.calls) == n, err)

    # Paging: more ready tickets than one page (and than Linear's 250).
    for k in range(100, 400):
        stub.tickets["ENG-%d" % k] = ticket(k, "Todo", "u-1", 4, "2026-11-20T00:00:00Z")
    code, out, err = run("list")
    got = {l.split(" ")[0] for l in out.strip().split("\n")}
    ok("list: every page, past 250 tickets", code == 0 and {"ENG-%d" % k for k in range(100, 400)} <= got
       and "ENG-2" in got, "%d ids %s" % (len(got), err))
    ok("list: the stub was asked page by page", sum(1 for c, v in stub.calls if c == "Ready" and v.get("after")) >= 3)

    srv.shutdown()
    print("tracker-linear.test: %s (against a stub of Linear only)"
          % ("FAILED (%d)" % len(failures) if failures else "passed"))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
