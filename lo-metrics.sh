#!/usr/bin/env bash
# lo-metrics.sh — a read-only baseline of what the loop delivers and what it costs.
#
#   lo-metrics.sh [--since 30d|YYYY-MM-DD] [--json] [--repo owner/name]
#
# Per week (by the day a PR opened) and for the whole window: the loop's PRs
# opened, merged and closed without a merge; hours from claim and from open to
# ready and to merge; tokens and cost per merged PR; review findings, fix,
# rework and CI-fix passes per PR; agents that ended without a PR or without a
# log entry. Each number carries its source and says whether it is exact or an
# estimate.
#
# It writes nothing: no ledger line, no cache, no GitHub write. It reads
#   ~/.claude/watchloop/usage/tags.jsonl   session -> ticket, kind, PR (lo-spawn.sh)
#   ~/.claude/projects/*/*.jsonl           the transcripts: tokens, and each
#                                          agent's lo-log.sh and `gh pr create` calls
#   GitHub, through `gh api graphql`       the loop's PRs: state, ready and draft
#                                          events, the log comment's entries
# Claude Code deletes a transcript after cleanupPeriodDays (30 by default), so
# a window longer than that undercounts tokens. Prices come from lo-usage.sh's
# PRICES table, at API list price.
#
# Settings: LO_OWNER, LO_PREFIX and LO_GH_LOGIN (else ~/.claude/watchloop/gh-login)
# from the environment or the .env beside this script; the repo from --repo,
# LO_LOG_REPO, or `gh repo view` in LO_REPO.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a

since=30d json=0 repo=${LO_LOG_REPO:-}
while [ $# -gt 0 ]; do
  case $1 in
    --since) since=$2; shift 2 ;;
    --json) json=1; shift ;;
    --repo) repo=$2; shift 2 ;;
    -h|--help) sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "unknown flag $1" >&2; exit 2 ;;
  esac
done
if [ -z "$repo" ]; then
  repo=$(cd "${LO_REPO:-.}" && gh repo view --json nameWithOwner --jq .nameWithOwner)
fi
login=${LO_GH_LOGIN:-$(head -1 "$HOME/.claude/watchloop/gh-login" 2>/dev/null || true)}
[ -n "$login" ] || { echo "lo-metrics: set LO_GH_LOGIN, the loop's GitHub login" >&2; exit 2; }

python3 -I - "$here/lo-usage.sh" "$since" "$json" "$repo" "$login" "${LO_OWNER:-}" "${LO_PREFIX:-}" <<'PY'
import ast, collections, datetime as dt, glob, json, os, re, statistics, subprocess, sys, time

usage_sh, since_arg, as_json, repo, login, owner, prefix = sys.argv[1:8]
as_json = as_json == "1"
home = os.path.expanduser("~")
now = time.time()
UTC = dt.timezone.utc

m = re.fullmatch(r"(\d+)d", since_arg)
if m:
    start = now - int(m.group(1)) * 86400
else:
    start = dt.datetime.fromisoformat(since_arg).replace(tzinfo=UTC).timestamp()

def ts(s):
    return dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp() if s else None

def iso(e):
    return dt.datetime.fromtimestamp(e, UTC).strftime("%Y-%m-%dT%H:%M:%SZ")

def week(e):
    y, w, _ = dt.datetime.fromtimestamp(e, UTC).isocalendar()
    return f"{y}-W{w:02d}"

# --- prices: lo-usage.sh's table, so the two scripts price a token alike ------
src = open(usage_sh).read()
hit = re.search(r"^PRICES = (\{.*?^\})", src, re.S | re.M)
if not hit:
    sys.exit("lo-metrics: no PRICES table in " + usage_sh)
PRICES = ast.literal_eval(hit.group(1))

def price(model, u):
    inp, out, read = PRICES.get(re.sub(r"-\d{8}$", "", model or ""), PRICES["claude-opus-5-5"])
    cc = u.get("cache_creation") or {}
    w1h = cc.get("ephemeral_1h_input_tokens", 0)
    w5m = cc.get("ephemeral_5m_input_tokens", u.get("cache_creation_input_tokens", 0) - w1h)
    mult = 2 if u.get("speed") == "fast" else 1
    return mult * (u.get("input_tokens", 0) * inp + u.get("output_tokens", 0) * out
                   + u.get("cache_read_input_tokens", 0) * read
                   + w5m * inp * 1.25 + w1h * inp * 2) / 1e6

# --- spawns ---------------------------------------------------------------
tags = {}
try:
    for line in open(f"{home}/.claude/watchloop/usage/tags.jsonl"):
        if line.strip():
            r = json.loads(line)
            tags[r["session"]] = r
except FileNotFoundError:
    pass
ticket_re = re.compile(rf"\b({re.escape(prefix)}-\d+)\b", re.I) if prefix else None
def norm_ticket(t):
    return t.upper() if t and ticket_re and ticket_re.fullmatch(t) else None

# --- transcripts ------------------------------------------------------------
# A session's subagents belong to it. Only lines that carry usage, a tool
# result the script needs, or the first lines (cwd, branch) are parsed.
agents_dir = f"{home}/.claude/agents/"
LOG_CALL = re.compile(r"lo-log\.sh['\"]?\s+(\d+)\s+([a-z-]+)")
sess = {}
for f in glob.glob(f"{home}/.claude/projects/*/*.jsonl"):
    if os.path.getmtime(f) < start - 2 * 86400:
        continue
    sid = os.path.basename(f)[:-6]
    s = sess.setdefault(sid, {"usd": 0.0, "tok": collections.Counter(), "first": None, "last": None, "cwd": None,
                              "branches": collections.Counter(), "loop": False, "msgs": [], "prompt": None,
                              "logs": [], "created": [], "pending": {}})
    paths = [(f, False)] + [(g, True) for g in glob.glob(f"{f[:-6]}/subagents/**/agent-*.jsonl", recursive=True)]
    for path, sub in paths:
        seen = set()
        for line in open(path, "rb"):
            if not sub and b"<command-name>/watchloop" in line:
                s["loop"] = True
            want = (b'"usage"' in line or (b'"tool_result"' in line and s["pending"]
                    and (b"issuecomment-" in line or b"/pull/" in line)) or s["cwd"] is None
                    or (s["prompt"] is None and not sub))
            if not want:
                continue
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if not sub:
                s["cwd"] = s["cwd"] or r.get("cwd")
                if r.get("gitBranch") and r["gitBranch"] != "HEAD":
                    s["branches"][r["gitBranch"]] += 1
                if s["prompt"] is None and r.get("type") == "user" and isinstance((r.get("message") or {}).get("content"), str):
                    s["prompt"] = r["message"]["content"][:500]
            msg = r.get("message") or {}
            content = msg.get("content") if isinstance(msg.get("content"), list) else []
            if r.get("type") == "assistant":
                for c in content:
                    cmd = ((c.get("input") or {}).get("command") or "") if c.get("type") == "tool_use" else ""
                    if "lo-log.sh" in cmd and "--dry-run" not in cmd:
                        call = LOG_CALL.search(cmd)
                        if call:
                            s["pending"][c.get("id")] = ("log", int(call.group(1)), call.group(2))
                    elif "gh pr create" in cmd and not sub:
                        s["pending"][c.get("id")] = ("create",)
                u, mid, model = msg.get("usage"), msg.get("id"), msg.get("model")
                if not u or not mid or mid in seen or model == "<synthetic>" or "timestamp" not in r:
                    continue
                seen.add(mid)
                e, usd = ts(r["timestamp"]), price(model, u)
                s["usd"] += usd
                s["msgs"].append((e, usd, sum(u.get(k, 0) for k in ("input_tokens", "output_tokens",
                                 "cache_read_input_tokens", "cache_creation_input_tokens"))))
                for k in ("input_tokens", "output_tokens", "cache_read_input_tokens", "cache_creation_input_tokens"):
                    s["tok"][k] += u.get(k, 0)
                s["first"] = e if s["first"] is None else min(s["first"], e)
                s["last"] = e if s["last"] is None else max(s["last"], e)
            elif r.get("type") == "user":
                for c in content:
                    call = s["pending"].pop(c.get("tool_use_id"), None) if c.get("type") == "tool_result" else None
                    if not call or c.get("is_error"):
                        continue
                    out = c.get("content")
                    out = out if isinstance(out, str) else " ".join(x.get("text", "") for x in out or [] if isinstance(x, dict))
                    if call[0] == "log" and "issuecomment-" in out:
                        s["logs"].append((call[1], call[2]))
                    elif call[0] == "create":
                        s["created"] += [int(n) for n in re.findall(r"/pull/(\d+)", out)]
sess = {k: v for k, v in sess.items() if v["first"] is not None}

# --- GitHub: the loop's PRs opened in the window -----------------------------
author = "app/" + login[:-5] if login.endswith("[bot]") else login
QUERY = """query($q: String!, $after: String) { search(query: $q, type: ISSUE, first: 25, after: $after) {
  pageInfo { hasNextPage endCursor }
  nodes { ... on PullRequest { number createdAt mergedAt closedAt state isDraft headRefName body
    author { login }
    timelineItems(first: 100, itemTypes: [READY_FOR_REVIEW_EVENT, CONVERT_TO_DRAFT_EVENT]) {
      nodes { __typename ... on ReadyForReviewEvent { createdAt } ... on ConvertToDraftEvent { createdAt } } }
    comments(first: 100) { nodes { author { login } body } } } } } }"""
q = f"repo:{repo} is:pr author:{author} created:>={iso(start)[:10]}"
prs, after = [], None
while True:
    args = ["gh", "api", "graphql", "-f", f"query={QUERY}", "-f", f"q={q}"] + (["-f", f"after={after}"] if after else [])
    p = subprocess.run(args, capture_output=True, text=True)
    if p.returncode != 0:
        sys.exit(f"lo-metrics: gh failed: {p.stderr.strip()[:300]}")
    page = json.loads(p.stdout)["data"]["search"]
    prs += [n for n in page["nodes"] if n]
    if not page["pageInfo"]["hasNextPage"]:
        break
    after = page["pageInfo"]["endCursor"]

tag = "🌙" + (f" lo:{owner}" if owner else "")
ENTRY = re.compile(r"^<!-- " + re.escape(tag) + r" entry kind=([a-z-]+) at=(\S+)[^\n]*-->\n<details>\n\n<summary>([^\n]*)</summary>", re.M)
REVIEW = re.compile(r"(\d+|no)\s+blockers?\b.*?(\d+|no)\s+follow[- ]?ups?\b", re.I)
num = lambda x: 0 if x.lower() == "no" else int(x)

# GraphQL names a bot without its [bot] suffix.
me = login.lower().removesuffix("[bot]")
by_me = lambda node: ((node.get("author") or {}).get("login") or "").lower().removesuffix("[bot]") == me
loop_prs = {}
for n in prs:
    if not by_me(n) or tag not in (n.get("body") or "") or ts(n["createdAt"]) < start:
        continue
    log = next((c["body"] for c in n["comments"]["nodes"] if by_me(c) and f"<!-- {tag} log -->" in c["body"]), "")
    entries = [(k, ts(at), summ) for k, at, summ in ENTRY.findall(log)]
    kinds = collections.Counter(k for k, _, _ in entries)
    findings = parsed = 0
    blockers = 0
    for k, _, summ in entries:
        if k in ("review", "adopt-review"):
            hit = REVIEW.search(summ)
            if hit:
                parsed += 1
                blockers += num(hit.group(1))
                findings += num(hit.group(1)) + num(hit.group(2))
    events = n["timelineItems"]["nodes"]
    ready = sorted(ts(e["createdAt"]) for e in events if e["__typename"] == "ReadyForReviewEvent")
    tk = ticket_re.search(n["headRefName"]) if ticket_re else None
    loop_prs[n["number"]] = {
        "pr": n["number"], "ticket": tk.group(1).upper() if tk else None, "branch": n["headRefName"],
        "opened": ts(n["createdAt"]), "merged": ts(n["mergedAt"]), "closed": ts(n["closedAt"]),
        "state": n["state"], "draft": n["isDraft"], "first_ready": ready[0] if ready else None,
        "redrafts": sum(e["__typename"] == "ConvertToDraftEvent" for e in events),
        "has_log": bool(log), "entries": dict(kinds), "reviews": kinds["review"] + kinds["adopt-review"],
        "reviews_parsed": parsed, "findings": findings, "blockers": blockers,
        "sessions": [], "agents": collections.Counter(), "usd": 0.0, "tokens": 0, "output_tokens": 0}

# --- sessions -> PRs ------------------------------------------------------
by_branch = {p["branch"]: p for p in loop_prs.values()}
by_ticket = collections.defaultdict(list)
for p in sorted(loop_prs.values(), key=lambda p: p["opened"]):
    if p["ticket"]:
        by_ticket[p["ticket"]].append(p)
CODING = {"new", "review", "adopt-review", "fix", "rework", "merge", "restack", "runbook", "followups",
          "2a", "2b", "2c", "2e"}
RESEARCH = {"2s", "2t", "2i"}

def session_pr(sid, t, s):
    if t.get("pr") and t["pr"] in loop_prs:
        return loop_prs[t["pr"]], "tag"
    if s:
        for n in s["created"]:
            if n in loop_prs:
                return loop_prs[n], "transcript"
        for b, _ in s["branches"].most_common():
            if b in by_branch:
                return by_branch[b], "branch"
    ticket = norm_ticket(t.get("ticket"))
    at = ts(t.get("at"))
    if ticket and t.get("kind") == "new":
        after = [p for p in by_ticket.get(ticket, []) if p["opened"] >= at - 600]
        if after:
            return after[0], "ticket"
    return None, None

# An agent started without a tag (a failed tag, or a spawn before lo-spawn.sh)
# gets its kind, PR and ticket from the opening words of its prompt.
PROMPT_KINDS = [(r"needs-mergeable", "merge"), (r"needs-review|review pr", "review"), (r"needs-fix", "fix"),
                (r"(small )?rework", "rework"), (r"restack", "restack"), (r"adopted pr", "adopt-review"),
                (r"work ticket", "new")]
inferred = 0
for sid, s in sess.items():
    if sid in tags or s["loop"] or not (s["cwd"] or "").startswith(agents_dir) or not s["prompt"]:
        continue
    text = s["prompt"]
    kind = next((k for pat, k in PROMPT_KINDS if re.match(pat, text, re.I)), "?")
    pr = re.search(r"PR \*{0,2}#(\d+)", text)
    tk = ticket_re.search(text) if ticket_re else None
    tags[sid] = {"session": sid, "at": iso(s["first"]), "kind": kind, "pr": int(pr.group(1)) if pr else None,
                 "ticket": tk.group(1).upper() if tk else None, "inferred": True}
    inferred += 1

idle = 30 * 60
spend = collections.Counter()
tok_total = collections.Counter()
agents = []
for sid, t in tags.items():
    at = ts(t.get("at"))
    if at is None or at < start:
        continue
    s = sess.get(sid)
    kind = t.get("kind") or "?"
    p, how = session_pr(sid, t, s)
    how = "prompt" if t.get("inferred") and how == "tag" else how
    row = {"session": sid, "kind": kind, "at": at, "pr": p["pr"] if p else None, "match": how,
           "transcript": s is not None, "running": bool(s and now - s["last"] < idle),
           "usd": s["usd"] if s else 0.0, "logged": [k for n, k in s["logs"]] if s else [],
           "created": bool(s and s["created"])}
    agents.append(row)
    group = "coding" if kind in CODING else "research" if kind in RESEARCH else "schedules" if kind == "2r" else "other"
    spend[group] += row["usd"]
    if s:
        tok_total[group] += sum(s["tok"].values())
    if p and s:
        p["sessions"].append(sid)
        p["agents"][kind] += 1
        p["usd"] += s["usd"]
        p["tokens"] += sum(s["tok"].values())
        p["output_tokens"] += s["tok"]["output_tokens"]
    elif p:
        p["agents"][kind] += 1
# The orchestrator's own session, and any session no spawn tagged, by message time.
for sid, s in sess.items():
    if sid in tags:
        continue
    group = "orchestrator" if s["loop"] or not (s["cwd"] or "").startswith(agents_dir) else "untagged agents"
    for e, usd, n in s["msgs"]:
        if e >= start:
            spend[group] += usd
            tok_total[group] += n

# Claim: the first `new` spawn for the ticket. The tracker move happens a
# moment before it (Step 3), so this is an estimate of the claim.
first_new = {}
for t in tags.values():
    tk = norm_ticket(t.get("ticket"))
    if tk and t.get("kind") == "new":
        first_new[tk] = min(first_new.get(tk, 9e18), ts(t["at"]))

# --- aggregate ---------------------------------------------------------------
def hours(a, b):
    return (b - a) / 3600 if a is not None and b is not None and b >= a else None

def stats(xs):
    xs = sorted(x for x in xs if x is not None)
    if not xs:
        return {"n": 0, "median": None, "p90": None, "mean": None}
    return {"n": len(xs), "median": round(statistics.median(xs), 2),
            "p90": round(xs[min(len(xs) - 1, int(0.9 * len(xs)))], 2), "mean": round(sum(xs) / len(xs), 2)}

def summarize(ps, ags):
    merged = [p for p in ps if p["merged"]]
    closed = [p for p in ps if p["state"] == "CLOSED"]
    still = [p for p in ps if p["state"] == "OPEN"]
    claim = lambda p: first_new.get(p["ticket"]) if p["ticket"] and first_new.get(p["ticket"], 9e18) <= p["opened"] else None
    with_cost = [p for p in merged if p["sessions"]]
    on_pr = [a for a in ags if a["pr"] and a["kind"] != "new" and a["transcript"] and not a["running"]]
    new_done = [a for a in ags if a["kind"] == "new" and not a["running"]]
    per = lambda key: round(sum(p["entries"].get(key, 0) for p in ps) / len(ps), 2) if ps else None
    return {
        "prs_opened": len(ps), "prs_merged": len(merged), "prs_closed_unmerged": len(closed),
        "prs_open_draft": sum(p["draft"] for p in still), "prs_open_ready": sum(not p["draft"] for p in still),
        "merge_rate": round(len(merged) / len(ps), 3) if ps else None,
        "hours_open_to_ready": stats(hours(p["opened"], p["first_ready"]) for p in ps),
        "hours_open_to_merge": stats(hours(p["opened"], p["merged"]) for p in merged),
        "hours_claim_to_open": stats(hours(claim(p), p["opened"]) for p in ps),
        "hours_claim_to_ready": stats(hours(claim(p), p["first_ready"]) for p in ps),
        "hours_claim_to_merge": stats(hours(claim(p), p["merged"]) for p in merged),
        "usd_per_merged_pr": stats(p["usd"] for p in with_cost),
        "tokens_per_merged_pr": stats(p["tokens"] for p in with_cost),
        "output_tokens_per_merged_pr": stats(p["output_tokens"] for p in with_cost),
        "merged_prs_with_transcripts": len(with_cost),
        "usd_on_prs_closed_unmerged": round(sum(p["usd"] for p in closed), 2),
        "review_entries_per_pr": per("review"), "fix_entries_per_pr": per("fix"),
        "rework_entries_per_pr": per("rework"), "ci_entries_per_pr": per("ci"),
        "merge_entries_per_pr": per("merge"), "human_entries_per_pr": per("human"),
        "findings_per_reviewed_pr": stats(p["findings"] for p in ps if p["reviews_parsed"]),
        "blockers_per_reviewed_pr": stats(p["blockers"] for p in ps if p["reviews_parsed"]),
        "review_summaries_parsed": f"{sum(p['reviews_parsed'] for p in ps)}/{sum(p['reviews'] for p in ps)}",
        "redrafts_per_pr": round(sum(p["redrafts"] for p in ps) / len(ps), 2) if ps else None,
        "agents_per_pr": stats(sum(p["agents"].values()) for p in ps),
        "agents_per_merged_pr": stats(sum(p["agents"].values()) for p in merged),
        "rework_agents_per_pr": round(sum(p["agents"]["rework"] for p in ps) / len(ps), 2) if ps else None,
        "ci_fix_agents_per_pr": round(sum(1 for a in ags if a["pr"] and "ci" in a["logged"]) / len(ps), 2) if ps else None,
        "prs_without_log": sum(not p["has_log"] for p in ps),
        "new_agents": len(new_done),
        "new_agents_without_pr": sum(1 for a in new_done if not a["pr"]),
        "pr_agents_without_log_entry": sum(1 for a in on_pr if not a["logged"]),
        "pr_agents_checked_for_log_entry": len(on_pr),
        "pr_agents_without_log_entry_by_kind": dict(collections.Counter(a["kind"] for a in on_pr if not a["logged"])),
        "agents_without_transcript": sum(1 for a in ags if not a["transcript"]),
    }

all_prs = sorted(loop_prs.values(), key=lambda p: p["opened"])
weeks = collections.defaultdict(list)
for p in all_prs:
    weeks[week(p["opened"])].append(p)
agent_weeks = collections.defaultdict(list)
for a in agents:
    agent_weeks[week(a["at"])].append(a)

merged_in_window = sum(1 for p in all_prs if p["merged"])
out = {
    "window": {"since": iso(start), "until": iso(now), "repo": repo, "login": login, "owner": owner},
    "total": summarize(all_prs, agents),
    "weeks": {w: summarize(weeks[w], agent_weeks[w]) for w in sorted(set(weeks) | set(agent_weeks))},
    "spend_usd": {k: round(v, 2) for k, v in spend.most_common()},
    "spend_tokens": dict(tok_total.most_common()),
    "usd_all_in_per_merged_pr": round(sum(spend.values()) / merged_in_window, 2) if merged_in_window else None,
    "usd_coding_per_merged_pr": round(spend["coding"] / merged_in_window, 2) if merged_in_window else None,
    "agents_by_kind": dict(collections.Counter(a["kind"] for a in agents).most_common()),
    "transcripts": {"agent_sessions_in_window": len(agents),
                    "with_transcript": sum(a["transcript"] for a in agents),
                    "untagged_kind_from_prompt": sum(1 for a in agents if tags[a["session"]].get("inferred")),
                    "pr_matched_by": dict(collections.Counter(a["match"] or "none" for a in agents).most_common()),
                    # A PR opened before the window, a person's PR, or no PR at all (research, schedules).
                    "no_loop_pr_in_window_by_kind": dict(collections.Counter(a["kind"] for a in agents if not a["pr"]).most_common())},
    "accuracy": {
        "exact": ["PR counts, states, open/ready/merge times (GitHub)",
                  "log entries per PR by kind (the loop's log comment on GitHub)",
                  "agents per PR by spawn kind (tags.jsonl)",
                  "tokens (transcripts still on disk)",
                  "PR agents without a log entry (no lo-log.sh call that returned a comment URL, transcript)"],
        "estimate": ["USD: API list price from lo-usage.sh's PRICES, not the plan's real charge",
                     "claim time: the first `new` spawn for the ticket, a moment after the tracker move",
                     "review findings: parsed from the review summary line ('N blockers, M follow-ups')",
                     "new agents without a PR: no PR in the transcript, on the branch, or for the ticket",
                     "an agent with no tag: its kind and PR read from the opening words of its prompt",
                     "per-PR cost: only sessions whose transcript is still on disk (cleanupPeriodDays)",
                     "all-in USD per merged PR: all spend in the window over PRs opened and merged in it"]},
    "prs": [{**{k: v for k, v in p.items() if k not in ("sessions", "agents", "branch")},
             "agents": dict(p["agents"]), "usd": round(p["usd"], 2),
             **{k: iso(p[k]) if p[k] else None for k in ("opened", "merged", "closed", "first_ready")}}
            for p in all_prs],
}
if as_json:
    print(json.dumps(out, indent=1))
    sys.exit(0)

def fmt(st, unit=""):
    return "-" if not st["n"] else f"{st['median']:,.1f}{unit} med · {st['p90']:,.1f}{unit} p90 (n={st['n']})"
T = out["total"]
print(f"lo-metrics · {repo} · PRs by {login} opened {out['window']['since'][:10]} → {out['window']['until'][:10]}")
print()
print("| week | opened | merged | closed unmerged | open (draft/ready) | open→ready h (med) | open→merge h (med) | $/merged PR (med) | findings/review (med) | fix/PR | rework/PR | ci/PR | new agents w/o PR | PR agents w/o log |")
print("|---|---|---|---|---|---|---|---|---|---|---|---|---|---|")
for w, r in list(out["weeks"].items()) + [("**total**", T)]:
    med = lambda st: "-" if st["median"] is None else f"{st['median']:,.1f}"
    print(f"| {w} | {r['prs_opened']} | {r['prs_merged']} | {r['prs_closed_unmerged']} | {r['prs_open_draft']}/{r['prs_open_ready']} "
          f"| {med(r['hours_open_to_ready'])} | {med(r['hours_open_to_merge'])} | {med(r['usd_per_merged_pr'])} "
          f"| {med(r['findings_per_reviewed_pr'])} | {r['fix_entries_per_pr']} | {r['rework_entries_per_pr']} | {r['ci_entries_per_pr']} "
          f"| {r['new_agents_without_pr']}/{r['new_agents']} | {r['pr_agents_without_log_entry']}/{r['pr_agents_checked_for_log_entry']} |")
print()
print(f"claim→open     {fmt(T['hours_claim_to_open'], 'h')}   (estimate)")
print(f"claim→ready    {fmt(T['hours_claim_to_ready'], 'h')}   (estimate)")
print(f"claim→merge    {fmt(T['hours_claim_to_merge'], 'h')}   (estimate)")
print(f"open→ready     {fmt(T['hours_open_to_ready'], 'h')}   (exact)")
print(f"open→merge     {fmt(T['hours_open_to_merge'], 'h')}   (exact)")
print(f"$ per merged PR, its own sessions  {fmt(T['usd_per_merged_pr'])}   (estimate, list price)")
print(f"tokens per merged PR               {fmt(T['tokens_per_merged_pr'])}   (exact)")
print(f"output tokens per merged PR        {fmt(T['output_tokens_per_merged_pr'])}   (exact)")
print(f"$ all-in per merged PR             {out['usd_all_in_per_merged_pr']}   (all spend / merged; estimate)")
print(f"$ coding agents per merged PR      {out['usd_coding_per_merged_pr']}   (estimate)")
print(f"$ on PRs closed unmerged           {T['usd_on_prs_closed_unmerged']}")
print("spend: " + " · ".join(f"{k} ${v:,.0f}" for k, v in out["spend_usd"].items()))
print(f"agents per PR {fmt(T['agents_per_pr'])} · per merged PR {fmt(T['agents_per_merged_pr'])} · "
      f"rework agents/PR {T['rework_agents_per_pr']} · CI-fix agents/PR {T['ci_fix_agents_per_pr']}")
print(f"review findings per reviewed PR {fmt(T['findings_per_reviewed_pr'])}, blockers {fmt(T['blockers_per_reviewed_pr'])}, "
      f"summaries parsed {T['review_summaries_parsed']}")
print(f"re-drafts per PR {T['redrafts_per_pr']} · PRs without a log {T['prs_without_log']} · "
      f"agents without a transcript {T['agents_without_transcript']}/{out['transcripts']['agent_sessions_in_window']}")
print(f"agent sessions with no tag, kind read from the prompt: {out['transcripts']['untagged_kind_from_prompt']} · "
      f"PR matched by: {out['transcripts']['pr_matched_by']}")
print(f"PR agents without a log entry by kind: {T['pr_agents_without_log_entry_by_kind']}")
print("agents by kind: " + " · ".join(f"{k} {v}" for k, v in out["agents_by_kind"].items()))
PY
