#!/usr/bin/env python3
"""feedback-cross.py: classify-draft.sh and pr-gate.sh agree on what needs an answer.

  python3 checks/test/feedback-cross.py

Both scripts carry the feedback rule byte for byte (JQ_FEEDBACK); each feeds
it what it reads, classify-draft.sh from GitHub's GraphQL API, pr-gate.sh from
its REST API plus one GraphQL read of when each comment was last edited. This runs every fixture of classify-draft.test.sh through both:
the fixture itself to classify-draft.sh, and the same PR as the REST endpoints
would give it to pr-gate.sh, through a fake `gh`. For each fixture, in the
file mode (Archon) and the log mode (Warp, gh-aw), it checks:

  - the two copies of the rule are the same bytes;
  - pr-gate.sh classify never passes on needs-answer with empty asks;
  - on a PR of the loop, the ids pr-gate.sh pr lists (REST) are the ids of
    the verdict (GraphQL): the same set, the same order.

and a few cases by name, the inline-only review among them, and an acked
comment whose updated_at moved without an edit. A stub verdict
of needs-answer with no asks must come out as unknown.

Offline: no network, no repository. Its work folder is one per checkout and
user, reused: $RUNNER_TEMP in GitHub Actions, otherwise
${XDG_CACHE_HOME:-~/.cache}/watchloop, mode 700; files in it are
overwritten, and nothing is deleted.
"""
import glob
import hashlib
import json
import os
import re
import stat
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
CHECKS = os.path.dirname(HERE)
GATE = os.path.join(CHECKS, "pr-gate.sh")
CLASSIFY = os.path.join(CHECKS, "classify-draft.sh")
REPO = "acme/web"
NOW = "2026-12-02T10:00:00Z"
results = []


def ok(name, cond, detail=""):
    results.append(bool(cond))
    print("%s %s%s" % ("ok  " if cond else "FAIL", name, "" if cond else ": %s" % str(detail)[:600]))
    return bool(cond)


def work_dir(name):
    """A folder of this user's own: refused when it is a link or someone
    else's, so nothing here writes through another user's folder."""
    base = os.environ.get("RUNNER_TEMP") or os.path.join(
        os.environ.get("XDG_CACHE_HOME") or os.path.join(os.path.expanduser("~"), ".cache"), "watchloop")
    os.makedirs(base, mode=0o700, exist_ok=True)
    d = os.path.join(base, "%s-%s" % (name, hashlib.sha256(HERE.encode()).hexdigest()[:12]))
    os.makedirs(d, mode=0o700, exist_ok=True)
    st = os.lstat(d)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode) or st.st_uid != os.getuid():
        sys.exit("feedback-cross: %s is not a folder of this user's own" % d)
    os.chmod(d, 0o700)
    return d


def rest_of(pr, user, assoc):
    """A classify fixture's comments, reviews and review line comments, as the
    REST endpoints give them. REST has one time for an edit and an update: a
    comment edited (lastEditedAt) is created before it and updated at the later
    of the two. When it was last edited comes from GraphQL, as pr-gate.sh reads
    it (the fake `gh` serves last_edited_at). A test-only _createdAt sets the
    REST created_at, for an update that is no edit. A review's line comments
    are its comments' nodes, padded to their totalCount."""
    def who(a):
        return assoc.get((a or {}).get("login"), "NONE")
    comments = []
    for c in pr["comments"]["nodes"]:
        upd = max(c["updatedAt"], c.get("lastEditedAt") or "")
        made = c.get("_createdAt") or ("2026-11-01T00:00:00Z" if c.get("lastEditedAt") else c["updatedAt"])
        comments.append({"id": c["databaseId"], "user": user(c["author"]), "body": c["body"],
                         "created_at": made, "updated_at": upd, "last_edited_at": c.get("lastEditedAt"),
                         "author_association": who(c["author"])})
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


def user(a):
    return None if a is None else {"login": a["login"], "type": "Bot" if a.get("__typename") == "Bot" else "User"}


def write_case(case, pr, repo=REPO):
    assoc = {}
    for x in pr["comments"]["nodes"] + (pr.get("reviews") or {}).get("nodes", []):
        if x.get("author"):
            assoc[x["author"]["login"]] = x.get("authorAssociation") or "NONE"
    comments, reviews, lines = rest_of(pr, user, assoc)
    head_repo = "someone/web" if pr["isCrossRepository"] else repo
    pull = {"number": pr["number"], "state": "closed" if pr["state"] != "OPEN" else "open",
            "merged_at": "2026-12-01T00:00:00Z" if pr["state"] == "MERGED" else None,
            "draft": pr["isDraft"], "body": pr["body"], "user": user(pr["author"]),
            "updated_at": "2026-12-01T00:00:00Z",
            "head": {"sha": pr["headRefOid"], "ref": pr["headRefName"], "repo": {"full_name": head_repo}},
            "base": {"ref": pr["baseRefName"], "repo": {"full_name": repo}}}
    for name, data in (("pull", pull), ("comments", comments), ("reviews", reviews), ("line-comments", lines)):
        with open(os.path.join(case, name + ".json"), "w", encoding="utf-8") as f:
            json.dump(data, f)


def env(case, bindir, fixture, mode, classify=CLASSIFY):
    e = {k: v for k, v in os.environ.items() if not k.startswith(("LO_", "PG_", "CLASSIFY_", "GH_", "GITHUB_"))}
    e.update({"PATH": bindir + os.pathsep + e.get("PATH", ""), "GATE_CASE": case,
              "LO_OWNER": "night", "LO_BASE": "dev", "LO_LOG_AUTHORS": "acme-dev",
              "CLASSIFY_NOW": NOW, "CLASSIFY_RETRY_DELAYS": "0 0 0", "CLASSIFY_FIXTURE": fixture,
              "PG_CLASSIFY": classify, "PG_RECORD": mode})
    return e


def gate(e, *args):
    p = subprocess.run(["bash", GATE] + list(args), env=e, stdin=subprocess.DEVNULL,
                       capture_output=True, text=True, timeout=120)
    try:
        return p.returncode, json.loads(p.stdout.strip().split("\n")[-1]), p.stderr
    except (ValueError, IndexError):
        return p.returncode, {}, p.stdout + p.stderr


def block(path):
    with open(path, encoding="utf-8") as f:
        m = re.search(r"^# --- the feedback rule.*?^# --- end of the feedback rule ---$", f.read(), re.S | re.M)
    return m.group(0) if m else None


def main():
    work = work_dir("feedback-cross")
    case = os.path.join(work, "case")
    bindir = os.path.join(work, "bin")
    os.makedirs(case, exist_ok=True)
    os.makedirs(bindir, exist_ok=True)
    with open(os.path.join(bindir, "gh"), "w", encoding="utf-8") as f:
        f.write('#!/bin/sh\nexec python3 "%s" "$@"\n' % os.path.join(HERE, "fake-gh"))
    os.chmod(os.path.join(bindir, "gh"), 0o700)

    a, b = block(CLASSIFY), block(GATE)
    ok("the feedback rule is the same bytes in classify-draft.sh and pr-gate.sh", a is not None and a == b)

    named = {}
    compared = 0
    for fixture in sorted(glob.glob(os.path.join(HERE, "fixtures", "*.json"))):
        with open(fixture, encoding="utf-8") as f:
            try:
                data = json.load(f)
            except ValueError:
                continue  # a reply that is not JSON, for the unknown verdict
        if not isinstance(data, dict):
            continue  # a paged reply: the live path's test, not this one's
        name = os.path.basename(fixture)[:-5]
        try:
            pr = data["data"]["repository"]["pullRequest"]
            write_case(case, pr)
        except (KeyError, TypeError, AttributeError):
            continue  # a broken reply, for classify-draft.sh's unknown: nothing to compare
        for mode in ("file", "log"):
            e = env(case, bindir, fixture, mode)
            _, v, verr = gate(e, "pr", REPO, str(pr["number"]))
            rc, c, cerr = gate(e, "classify", REPO, str(pr["number"]))
            named[(name, mode)] = (v, c)
            if not ok("%s (%s): no needs-answer without asks" % (name, mode),
                      c.get("state") != "needs-answer" or c.get("asks"), c):
                continue
            if v.get("ours") and c.get("state") not in (None, "unknown"):
                compared += 1
                ok("%s (%s): pr-gate.sh and classify-draft.sh list the same feedback" % (name, mode),
                   v.get("ids") == c.get("ids") and v.get("asks") == c.get("asks"),
                   "pr: %r, classify: %r (%s)" % (v.get("asks"), c.get("asks"), c.get("reasons")))
    ok("most fixtures were compared on both sides", compared > 200, compared)

    for mode in ("file", "log"):
        v, c = named.get(("inline-review", mode), ({}, {}))
        ok("a review with only line comments needs an answer, in both (%s)" % mode,
           c.get("state") == "needs-answer" and c.get("asks") == "review 1000000104 by acme-pm"
           and v.get("asks") == "review 1000000104 by acme-pm", (v.get("asks"), c))
        v, c = named.get(("member-moon-prose", mode), ({}, {}))
        ok("a member's 🌙 in prose needs an answer, in both (%s)" % mode,
           c.get("state") == "needs-answer" and v.get("asks") == "comment 1000000013 by acme-pm", (v.get("asks"), c))
        v, c = named.get(("empty-approval", mode), ({}, {}))
        ok("an empty approval needs none, in both (%s)" % mode, c.get("asks") == "" and v.get("asks") == "", (v, c))
    v, c = named.get(("own-line-replies", "file"), ({}, {}))
    ok("the loop's own replies in a review thread need none, in both",
       c.get("asks") == "" and v.get("asks") == "", (v.get("asks"), c))

    # An update that is no edit: REST's updated_at moves
    # past the ack, lastEditedAt stays empty. The acked comment needs no answer.
    with open(os.path.join(HERE, "fixtures", "edited-after-ack.json"), encoding="utf-8") as f:
        data = json.load(f)
    pr = data["data"]["repository"]["pullRequest"]
    for c in pr["comments"]["nodes"]:
        if c["databaseId"] == 1000000003:
            c.update({"lastEditedAt": None, "updatedAt": "2026-12-01T08:00:00Z", "_createdAt": "2026-11-30T23:25:31Z"})
    fixture = os.path.join(work, "updated-not-edited.json")
    with open(fixture, "w", encoding="utf-8") as f:
        json.dump(data, f)
    write_case(case, pr)
    for mode in ("file", "log"):
        e = env(case, bindir, fixture, mode)
        _, v, verr = gate(e, "pr", REPO, str(pr["number"]))
        _, c, cerr = gate(e, "classify", REPO, str(pr["number"]))
        ok("an acked comment updated but not edited needs no answer, in both (%s)" % mode,
           c.get("state") not in (None, "unknown") and "1000000003" not in (c.get("ids") or "")
           and v.get("ours") and "1000000003" not in (v.get("ids") or "")
           and v.get("ids") == c.get("ids"), (v, c, verr, cerr))

    # A repository whose owner or name reads as a number or a boolean: both
    # go to GraphQL as strings, so pr-gate.sh still reads the PR.
    fixture = os.path.join(HERE, "fixtures", "unanswered-comment.json")
    with open(fixture, encoding="utf-8") as f:
        pr = json.load(f)["data"]["repository"]["pullRequest"]
    for repo in ("acme/2048", "true/web"):
        write_case(case, pr, repo)
        e = env(case, bindir, fixture, "log")
        rc, v, verr = gate(e, "pr", repo, str(pr["number"]))
        _, c, cerr = gate(e, "classify", repo, str(pr["number"]))
        ok("the repository %s is read, its owner and name as strings" % repo,
           rc == 0 and v.get("ours") and v.get("ids") and v.get("ids") == c.get("ids"), (rc, v, verr, c, cerr))

    # The guard: a verdict of needs-answer with nothing to answer is unknown.
    stub = os.path.join(bindir, "needs-answer-without-asks")
    with open(stub, "w", encoding="utf-8") as f:
        f.write("printf '%s\\n' '{\"state\":\"needs-answer\",\"held\":false,\"head\":\"x\",\"asks\":\"\",\"ids\":\"\","
                "\"reasons\":\"unanswered: something\"}'\n")
    fixture = os.path.join(HERE, "fixtures", "unanswered-comment.json")
    with open(fixture, encoding="utf-8") as f:
        write_case(case, json.load(f)["data"]["repository"]["pullRequest"])
    for mode in ("file", "log"):
        rc, c, err = gate(env(case, bindir, fixture, mode, classify=stub), "classify", REPO, "42")
        ok("needs-answer without asks comes out as unknown, exit 3 (%s)" % mode,
           rc == 3 and c.get("state") == "unknown" and "nothing to answer" in c.get("reasons", ""), (rc, c, err))

    failed = results.count(False)
    print("feedback-cross: %s" % ("passed, %d cases" % len(results) if not failed
                                  else "%d of %d failed" % (failed, len(results))))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
