#!/usr/bin/env python3
"""watch-ticket gate: tells a session when its Linear tickets, or the PRs linked to them, change.

No model call. Linear is read through agent-codemode (Claude Code's own Linear MCP login), GitHub
through `gh api graphql`, one query for every watched PR.

    gate.py add <session> <ID>...     watch tickets; prints their state now, as the baseline
    gate.py remove <session> <ID>...  stop watching tickets
    gate.py status <session>          print the state now; changes nothing
    gate.py wait <session> [seconds]  block until something changed (probe every 60s), print it
    gate.py stop <session>            forget the session and end its waiter

Home: ~/.ticket-watch, or $WATCH_TICKET_HOME.
"""
import json
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

HOME = Path(os.environ.get("WATCH_TICKET_HOME", Path.home() / ".ticket-watch"))
AC = os.environ.get("AGENT_CODEMODE") or "agent-codemode"
PROBE_SECONDS = 60
WAIT_MAX = 40 * 60
CACHE_SECONDS = 55
ID_RE = re.compile(r"^[A-Za-z][A-Za-z0-9]*-\d+$")
PR_RE = re.compile(r"^https://github\.com/([^/]+)/([^/]+)/pull/(\d+)")
# CANCELLED is a superseded duplicate run, not a failure; SKIPPED and NEUTRAL say nothing.
RED = {"FAILURE", "TIMED_OUT", "ERROR", "STARTUP_FAILURE", "ACTION_REQUIRED"}
QUIET = {"CANCELLED", "SKIPPED", "NEUTRAL", "STALE"}
DONE_TYPES = {"completed", "canceled"}


def now_hm():
    return time.strftime("%H:%M %Z")


def session_dir(sid):
    d = HOME / "sessions" / sid
    d.mkdir(parents=True, exist_ok=True)
    return d


def read_json(path, default):
    try:
        return json.loads(Path(path).read_text())
    except (OSError, ValueError):
        return default


def write_json(path, value):
    path = Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(value, indent=1, sort_keys=True))
    tmp.replace(path)


def watched(sid):
    return read_json(session_dir(sid) / "watch.json", {"tickets": []})["tickets"]


# --- Linear ---------------------------------------------------------------------------------


def fetch_ticket(tid):
    """The fields that matter, from a cache shared by every session, at most one read a minute."""
    cache = HOME / "cache" / "linear" / f"{tid}.json"
    hit = read_json(cache, None)
    if hit and time.time() - hit.get("at", 0) < CACHE_SECONDS:
        return hit["ticket"]
    try:
        out = subprocess.run(
            [AC, "call", "linear", "get_issue", "--json", json.dumps({"id": tid}), "--text"],
            capture_output=True, text=True, timeout=60,
        ).stdout
        raw = json.loads(out)
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None
    if not isinstance(raw, dict) or "status" not in raw:
        return None
    prs = sorted({m.group(0) for a in raw.get("attachments") or [] if (m := PR_RE.match(a.get("url") or ""))})
    ticket = {
        "id": raw.get("id", tid),
        "title": raw.get("title", ""),
        "url": raw.get("url", ""),
        "status": raw.get("status"),
        "statusType": raw.get("statusType"),
        "assignee": raw.get("assignee"),
        "prs": prs,
    }
    write_json(cache, {"at": time.time(), "ticket": ticket})
    return ticket


# --- GitHub ---------------------------------------------------------------------------------

PR_FIELDS = """number url title state isDraft mergeable headRefOid reviewDecision
  commits { totalCount } reviews { totalCount }
  comments(last: 100) { nodes { body author { __typename } } }
  last: commits(last: 1) { nodes { commit { statusCheckRollup { contexts(first: 100) { nodes {
    __typename ... on CheckRun { name conclusion status } ... on StatusContext { context state } } } } } } }"""


def ci_summary(pr):
    nodes = (((pr.get("last") or {}).get("nodes") or [{}])[0].get("commit") or {}).get("statusCheckRollup") or {}
    nodes = (nodes.get("contexts") or {}).get("nodes") or []
    if not nodes:
        return "none"
    results = []
    for n in nodes:
        if n.get("__typename") == "CheckRun":
            results.append(n.get("conclusion") or "PENDING")
        else:
            results.append({"SUCCESS": "SUCCESS", "PENDING": "PENDING", "EXPECTED": "PENDING"}.get(n.get("state"), "FAILURE"))
    results = [r for r in results if r not in QUIET]
    if any(r in RED for r in results):
        return "red"
    if any(r == "PENDING" for r in results):
        return "running"
    return "green" if results else "none"


def person_comments(pr):
    """Comments a person wrote. A bot's, and the orchestrator's own log comment (marked with a
    hidden 🌙 line), are no news: the loop's log changes by edits, and bots post on every PR."""
    nodes = (pr.get("comments") or {}).get("nodes") or []
    return sum(1 for n in nodes
               if (n.get("author") or {}).get("__typename") != "Bot" and not (n.get("body") or "").startswith("<!-- 🌙"))


def fetch_prs(urls):
    """Every PR in one GraphQL query. A PR that cannot be read is left out, so an outage is no change."""
    if not urls:
        return {}
    parts = []
    for i, url in enumerate(urls):
        owner, repo, num = PR_RE.match(url).groups()
        parts.append(f'p{i}: repository(owner: "{owner}", name: "{repo}") {{ pullRequest(number: {num}) {{ {PR_FIELDS} }} }}')
    query = "query { " + " ".join(parts) + " }"
    try:
        out = subprocess.run(["gh", "api", "graphql", "-f", f"query={query}"], capture_output=True, text=True, timeout=60).stdout
        data = json.loads(out).get("data") or {}
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {}
    prs = {}
    for i, url in enumerate(urls):
        pr = ((data.get(f"p{i}") or {}).get("pullRequest")) or None
        if not pr:
            continue
        prs[url] = {
            "name": f"{PR_RE.match(url).group(2)}#{pr['number']}",
            "title": pr["title"],
            "state": pr["state"],
            "draft": pr["isDraft"],
            "conflict": pr["mergeable"] == "CONFLICTING",
            "head": pr["headRefOid"],
            "commits": pr["commits"]["totalCount"],
            "comments": person_comments(pr),
            "reviews": pr["reviews"]["totalCount"],
            "review": pr["reviewDecision"] or "none",
            "ci": ci_summary(pr),
        }
    return prs


# --- Snapshot and changes -------------------------------------------------------------------


def snapshot(sid):
    """{tickets: {id: ticket}, prs: {url: pr}}. A ticket that cannot be read keeps its last state."""
    last = read_json(session_dir(sid) / "shown.json", {"tickets": {}, "prs": {}})
    tickets = {}
    for tid in watched(sid):
        tickets[tid] = fetch_ticket(tid) or last["tickets"].get(tid)
    urls = sorted({u for t in tickets.values() if t for u in t["prs"]})
    prs = fetch_prs(urls)
    for url in urls:
        if url not in prs and url in last["prs"]:
            prs[url] = last["prs"][url]
    return {"tickets": {k: v for k, v in tickets.items() if v}, "prs": prs}


def pr_line(pr):
    bits = ["draft" if pr["draft"] else "ready"] if pr["state"] == "OPEN" else [pr["state"].lower()]
    bits.append(f"CI {pr['ci']}")
    if pr["review"] != "none":
        bits.append(pr["review"].lower().replace("_", " "))
    if pr["conflict"]:
        bits.append("conflict")
    return f"{pr['name']} {' · '.join(bits)}"


def pr_changes(old, new):
    """(lines, wakes). New commits are reported but do not wake on their own: an agent pushes many."""
    out, wake = [], False
    if old is None:
        return [f"new PR {pr_line(new)}"], True
    for key, label in (("state", "state"), ("draft", "draft"), ("ci", "CI"), ("review", "review"), ("conflict", "conflict")):
        if old[key] != new[key]:
            a, b = old[key], new[key]
            if key == "draft":
                a, b = ("draft" if a else "ready"), ("draft" if b else "ready")
            elif key == "conflict":
                a, b = ("no" if not a else "yes"), ("yes" if b else "no")
            out.append(f"{label + ' ' if key != 'draft' else ''}{str(a).lower()} → {str(b).lower()}")
            # CI that starts running follows every push; only its result is news, and only on a
            # ready PR: a draft is still the orchestrator's work.
            wake = wake or not (key == "ci" and (b in ("running", "none") or new["draft"]))
    for key, label in (("reviews", "review"), ("comments", "comment")):
        if new[key] > old[key]:
            n = new[key] - old[key]
            out.append(f"+{n} {label}{'s' if n > 1 else ''}")
            wake = True
    if new["commits"] > old["commits"]:
        out.append(f"+{new['commits'] - old['commits']} commits")
    if not out:
        return [], False
    return [f"{new['name']}: " + ", ".join(out)], wake


def changes(old, new):
    lines, wake = [], False
    for tid, t in new["tickets"].items():
        o = old["tickets"].get(tid)
        head = []
        if o is None:
            head.append(f"now watching, {t['status']}")
            wake = True
        else:
            if o["status"] != t["status"]:
                head.append(f"{o['status']} → {t['status']}")
                wake = True
            if o["assignee"] != t["assignee"]:
                head.append(f"assignee {o['assignee'] or 'none'} → {t['assignee'] or 'none'}")
                wake = True
        sub = []
        for url in t["prs"]:
            if url not in new["prs"]:
                continue
            pl, pw = pr_changes(old["prs"].get(url), new["prs"][url])
            sub += pl
            wake = wake or pw
        if head or sub:
            lines.append(f"{tid} {t['title'][:70]}" + (f": {', '.join(head)}" if head else ""))
            lines += [f"  {s}" for s in sub]
    return lines, wake


def all_done(snap):
    if not snap["tickets"]:
        return False
    tickets_done = all(t["statusType"] in DONE_TYPES for t in snap["tickets"].values())
    prs_done = all(p["state"] != "OPEN" for p in snap["prs"].values())
    return tickets_done and prs_done


def print_state(snap):
    for tid, t in snap["tickets"].items():
        print(f"{tid} {t['status']} · {t['assignee'] or 'unassigned'} · {t['title'][:70]}")
        print(f"  {t['url']}")
        for url in t["prs"]:
            if url in snap["prs"]:
                print(f"  {pr_line(snap['prs'][url])}  {url}")
        if not t["prs"]:
            print("  no PR yet")


# --- Commands -------------------------------------------------------------------------------


def waiter_pid(sid):
    pid = read_json(session_dir(sid) / "waiter.json", {}).get("pid")
    if not pid:
        return None
    try:
        os.kill(pid, 0)
        return pid
    except OSError:
        return None


def cmd_add(sid, ids):
    bad = [i for i in ids if not ID_RE.match(i)]
    if bad:
        sys.exit(f"not a ticket id: {' '.join(bad)}")
    path = session_dir(sid) / "watch.json"
    cur = watched(sid)
    cur += [i.upper() for i in ids if i.upper() not in cur]
    write_json(path, {"tickets": cur})
    snap = snapshot(sid)
    write_json(session_dir(sid) / "shown.json", snap)
    print_state(snap)
    missing = [i for i in cur if i not in snap["tickets"]]
    if missing:
        print(f"could not read: {' '.join(missing)} (Linear down, or no such ticket)")
    print(f"waiter: {'running, pid ' + str(waiter_pid(sid)) if waiter_pid(sid) else 'none'}")


def cmd_remove(sid, ids):
    drop = {i.upper() for i in ids}
    write_json(session_dir(sid) / "watch.json", {"tickets": [t for t in watched(sid) if t not in drop]})
    print(f"watching: {' '.join(watched(sid)) or 'nothing'}")


def cmd_status(sid):
    if not watched(sid):
        print("watching nothing")
        return
    print_state(snapshot(sid))
    print(f"waiter: {'running, pid ' + str(waiter_pid(sid)) if waiter_pid(sid) else 'none'}")


def cmd_stop(sid):
    pid = waiter_pid(sid)
    if pid:
        os.kill(pid, signal.SIGTERM)
    for name in ("watch.json", "shown.json", "waiter.json"):
        (session_dir(sid) / name).unlink(missing_ok=True)
    print("stopped" + (f", ended waiter {pid}" if pid else ""))


def cmd_wait(sid, max_seconds):
    other = waiter_pid(sid)
    if other and other != os.getpid():
        print(f"a waiter already runs for this session, pid {other}. Not starting a second one.")
        sys.exit(3)
    write_json(session_dir(sid) / "waiter.json", {"pid": os.getpid(), "since": time.time()})
    started = time.time()
    try:
        if not watched(sid):
            print("watching nothing; no waiter needed")
            return
        print(f"watching {' '.join(watched(sid))} - probe every {PROBE_SECONDS}s, give up after {max_seconds // 60}m")
        while True:
            old = read_json(session_dir(sid) / "shown.json", {"tickets": {}, "prs": {}})
            new = snapshot(sid)
            lines, wake = changes(old, new)
            # Saved only on a wake: a change that does not wake (new commits) rides along to the next one.
            if wake or all_done(new):
                write_json(session_dir(sid) / "shown.json", new)
            if wake:
                print(f"CHANGES {now_hm()}")
                print("\n".join(lines))
                if all_done(new):
                    print("ALL-DONE: every ticket is done or canceled, and every PR is merged or closed")
                print(f"--- woke after {int(time.time() - started) // 60}m ---")
                return
            if all_done(new):
                print("ALL-DONE: every ticket is done or canceled, and every PR is merged or closed")
                return
            if time.time() - started >= max_seconds:
                print(f"--- nothing changed in {max_seconds // 60}m, re-arm ---")
                return
            time.sleep(PROBE_SECONDS)
    finally:
        if read_json(session_dir(sid) / "waiter.json", {}).get("pid") == os.getpid():
            (session_dir(sid) / "waiter.json").unlink(missing_ok=True)


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    cmd, sid, rest = argv[1], argv[2], argv[3:]
    if cmd == "add" and rest:
        cmd_add(sid, rest)
    elif cmd == "remove" and rest:
        cmd_remove(sid, rest)
    elif cmd == "status":
        cmd_status(sid)
    elif cmd == "stop":
        cmd_stop(sid)
    elif cmd == "wait":
        cmd_wait(sid, int(rest[0]) if rest else WAIT_MAX)
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    main(sys.argv)
