#!/usr/bin/env python3
"""customer-watch report: one overview across every customer ledger. No model, like note.py.

Usage:
  report.py daily            for me: what is late, the calls to make, the drafts to send, today's meetings
  report.py drafts           for me, as one email: every open draft of every customer, numbered, with
                             its context and full text; the admin changes that come first, the
                             hand-overs to teammates, and the decisions only I can take. Prints
                             "Subject: …", "Attachment: sha256:<hex>:<path>" (the full list as an
                             HTML file), a blank line, and the short HTML body.
  report.py sent <n> [<n>…]  mark those drafts of the last drafts list as sent
  report.py weekly           for the team: status per customer, the most-asked wishes, what shipped,
                             who is at risk, and my trust work. Company names and counts only, unless
                             config.json sets "report": {"names": true}: then it also names the
                             champion, the individual trials and the reporter of each fix. Never a
                             phone number or message text.
  report.py roost <session>  post the daily overview to that session's Roost note (Late badge)

It prints Markdown that Slack and most chat tools render. The session that runs the report sends it.
"""
import datetime as dt
import os
import re
import statistics
import sys

import core
import note
from core import HOME, load
from note import parse, when

NOW = core.now()
ME = core.me()
STALE_HOURS = 12  # a watched customer whose session has not run its full check for this long


def ledgers():
    root = os.path.join(HOME, "customers")
    out = {}
    for slug in sorted(os.listdir(root)) if os.path.isdir(root) else []:
        led = load(os.path.join(root, slug, "ledger.json"), None)
        if led:
            out[slug] = led
    return out


def name(slug, led):
    return (led.get("customer") or {}).get("name") or slug


def is_person(led):
    """A trial of one person (no company domain): never named in the team report."""
    c = led.get("customer") or {}
    return not c.get("domains") or c.get("name_match") is False


def watchers():
    """{slug: hours since its session's last full check}, for every live session that watches it."""
    try:
        import roster
        live = roster.live_sessions()
    except SystemExit:
        live = set(os.listdir(os.path.join(HOME, "sessions")))
    out = {}
    for sid in live:
        sdir = os.path.join(HOME, "sessions", sid)
        watch = load(os.path.join(sdir, "watch.json"), {})
        last = load(os.path.join(sdir, "state.json"), {}).get("last_full")
        age = (NOW.timestamp() - last) / 3600 if last else None
        for slug in watch.get("slugs", []):
            if slug not in out or (age is not None and (out[slug] is None or age < out[slug])):
                out[slug] = age
    return out


def plural(n, word):
    return f"{n} {word}" if n == 1 else f"{n} {word}s"


def short(text, limit=110):
    text = re.sub(r"\s+", " ", text or "").strip()
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "…"


def counts(led):
    convs = [c for c in led.get("conversations", []) if c.get("status") == "open" and not note.delegated(c)]
    ours = [c for c in convs if c.get("ball") == "us" and not note.in_progress(c, NOW)]
    promises = [p for p in led.get("promises", []) if p.get("status") == "open" and not note.delegated(p)]
    theirs = [c for c in convs if c.get("ball") == "them"]
    return len(ours) + len(promises), len(theirs)


# ---- daily, for me ------------------------------------------------------------------------------

def daily():
    leds = ledgers()
    watched = watchers()
    late = {s: note.late_items(l, NOW) for s, l in leds.items()}
    calls = [(s, c) for s, l in leds.items() for c in note.calls(l)]
    drafts = [(s, d) for s, l in leds.items() for d in note.drafts(l)]
    untold = [(s, w) for s, l in leds.items() for w, _ in note.untold(l, NOW)]
    soon = []
    for s, l in leds.items():
        nxt = ((l.get("meetings") or {}).get("next") or {})
        at = parse(nxt.get("at"))
        if at and NOW <= at <= NOW + dt.timedelta(hours=36):
            soon.append((at, s, nxt))
    n_late = sum(len(v) for v in late.values())
    out = [f"**Customers, {NOW.astimezone(core.tz()).strftime('%a %-d %b')}** — "
           f"{n_late} late at {plural(sum(1 for v in late.values() if v), 'customer')} · "
           f"{plural(len(calls), 'call')} to make · {plural(len(drafts), 'draft')} to send · "
           f"{plural(len(untold), 'fix')} not told".replace("fixs", "fixes")]

    if n_late:
        out.append("\n**Late**")
        rows = sorted(((len(v), s) for s, v in late.items() if v), reverse=True)
        shown = 0
        for _, s in rows:
            for item in late[s]:
                if shown < 15:
                    out.append(f"• {name(s, leds[s])}: {short(item)}")
                shown += 1
        if shown > 15:
            out.append(f"• … and {shown - 15} more")
    if calls:
        out.append("\n**Calls to make**")
        out += [f"• {c.get('contact')} ({name(s, leds[s])}) {c.get('phone') or ''}: {short(c.get('why'), 90)}".replace("  ", " ")
                for s, c in calls[:8]]
    if drafts:
        admin = sum(1 for _, d in drafts if d.get("admin"))
        out.append(f"\n**Drafts to send**: {len(drafts)}" + (f", {admin} after an admin change" if admin else "")
                   + " (the drafts email has them all)")
    if soon:
        out.append("\n**Meetings in the next 36 hours**")
        for at, s, m in sorted(soon, key=lambda r: r[0]):
            ask = (m.get("prep") or {}).get("ask")
            out.append(f"• {when(core.iso(at))}: {m.get('who')}" + (f" — ask: {short(ask, 60)}" if ask else ""))
    stale = [s for s in leds if s in watched and watched[s] is not None and watched[s] > STALE_HOURS]
    unwatched = [s for s in leds if s not in watched and not is_person(leds[s])]
    if stale or unwatched:
        out.append("\n**Check the watch**")
        if stale:
            out.append("• no full check for 12 h+: " + ", ".join(name(s, leds[s]) for s in stale[:10]))
        if unwatched:
            out.append("• no live session: " + ", ".join(name(s, leds[s]) for s in unwatched[:10]))
    return "\n".join(out)


# ---- drafts, for me: everything ready to send, across all customers -----------------------------

def decisions(led):
    items = [*led.get("promises", []), *led.get("wishes", []), *led.get("conversations", [])]
    return [i for i in items if i.get("decision") and i.get("status", "open") == "open"]


def link(d):
    return d.get("link") or d.get("url") or d.get("where") or ""


def plain(text):
    """A draft written as HTML, as the plain text it reads as."""
    if not re.match(r"\s*<(p|div|br|ul|ol)\b", text or ""):
        return text
    from html import unescape
    text = re.sub(r"(?i)<br\s*/?>|</p>|</div>|</li>|</ul>|</ol>", "\n", text)
    text = re.sub(r"(?i)<li[^>]*>", "- ", text)
    return unescape(re.sub(r"<[^>]+>", "", text)).strip()


def drafts_list():
    """Every open draft of every customer, numbered, and the decisions only the user can take.

    Returns (subject, html, index). The html is one email: per draft the context, the full text and
    where it goes. index maps each number to its draft, so "send 3 5 8" can be resolved later."""
    from html import escape as e
    leds = ledgers()
    rows = sorted(((d.get("at") or "", s, i, d) for s, l in leds.items()
                   for i, d in enumerate(l.get("drafts") or []) if d in note.drafts(l)), key=lambda r: r[0])
    team = [r for r in rows if r[3].get("channel") == "slack"]
    admin = [r for r in rows if r[3].get("admin") and r not in team]
    ready = [r for r in rows if r not in team and r not in admin]
    index, out, n, brief = {}, [], 0, []

    def card(r, head):
        nonlocal n
        n += 1
        s, i, d = r[1], r[2], r[3]
        index[str(n)] = {"slug": s, "draft": i, "link": link(d) or None}
        brief.append(f"<li value=\"{n}\">{e(name(s, leds[s]))} · {e(str(d.get('to') if d.get('channel') == 'slack' else note.draft_line(d)[0]))}"
                     f" ({e(d.get('channel') or 'draft')}): {e(short(d.get('summary') or d.get('step') or d.get('what') or '', 110))}"
                     + (" <b>(admin first)</b>" if d.get("admin") and d.get("channel") != "slack" else "") + "</li>")
        who = d.get("to") if d.get("channel") == "slack" else note.draft_line(d)[0]
        parts = [f"<h3>{n}. {e(name(s, leds[s]))} · {e(str(who))} ({e(d.get('channel') or 'draft')})</h3>"]
        if head:
            parts.append(f"<p><b>{head}</b> {e(d['admin'])}</p>")
        if d.get("context"):
            parts.append(f"<p><b>Context:</b> {e(d['context'])}</p>")
        gist = d.get("summary") or d.get("step") or d.get("what")
        if gist and not d.get("text"):
            parts.append(f"<p>{e(gist)}</p>")
        if d.get("text"):
            parts.append(f"<blockquote style=\"white-space:pre-wrap\">{e(plain(d['text']))}</blockquote>")
        if link(d):
            parts.append(f"<p><a href=\"{e(link(d))}\">{e(link(d))}</a></p>")
        return "\n".join(parts)

    day = NOW.astimezone(core.tz()).strftime('%a %-d %b')
    asks = [(s, i) for s, l in leds.items() for i in decisions(l)]
    subject = f"Drafts {day}: {len(rows)} to send" + (f", {len(asks)} decisions" if asks else "")
    out.append(f"<p>{len(ready)} ready to send · {len(admin)} after an admin change · {len(team)} to hand over · "
               f"{len(asks)} decisions. Answer with <b>send all</b> or <b>send 3 5 8</b>.</p>")
    if admin:
        out.append("<h2>Admin change first, then send</h2>")
        out += [card(r, "Change first:") for r in admin]
    if ready:
        out.append("<h2>Ready to send</h2>")
        out += [card(r, None) for r in ready]
    if team:
        out.append("<h2>Hand over</h2>")
        out += [card(r, None) for r in team]
    if asks:
        out.append("<h2>Decisions for you</h2><ul>")
        out += [f"<li><b>{e(name(s, leds[s]))}</b>: {e(i['decision'])}</li>" for s, i in asks]
        out.append("</ul>")
    summary = out[0] + "<ol>" + "".join(brief) + "</ol>"
    if asks:
        summary += f"<p>{len(asks)} decisions, each with its question, are in the attachment.</p>"
    summary += "<p>The attachment has the context and the full text of every draft.</p>"
    return subject, "\n".join(out), index, summary


def mark_sent(numbers):
    """Mark the drafts with these numbers of the last drafts list as sent. Returns what it marked."""
    index = load(os.path.join(HOME, "reports", "drafts.json"), {}).get("drafts", {})
    done = []
    for n in numbers:
        ref = index.get(str(n))
        if not ref:
            continue
        path = core.ledger_path(ref["slug"])
        led = load(path, {})
        drafts = led.get("drafts") or []
        if ref["draft"] < len(drafts):
            drafts[ref["draft"]].update(status="sent", sent_at=core.iso(NOW))
            core.save(path, led)
            done.append(f"{n}. {ref['slug']}")
    return done


def drafts():
    """The email: a short numbered list as the body, and every draft in full as an HTML attachment.

    A model sends it, and a body it must write out costs as many tokens as it is long; the
    attachment goes by file reference, so the full list costs none."""
    import hashlib
    subject, html, index, summary = drafts_list()
    core.save(os.path.join(HOME, "reports", "drafts.json"), {"at": core.iso(NOW), "drafts": index})
    path = os.path.join(HOME, "reports", f"drafts-{NOW.astimezone(core.tz()).strftime('%Y-%m-%d')}.html")
    doc = (f"<!doctype html><html><head><meta charset=\"utf-8\"><title>{subject}</title>"
           f"<meta name=\"viewport\" content=\"width=device-width\"></head><body>{html}</body></html>")
    with open(path, "w") as f:
        f.write(doc)
    digest = hashlib.sha256(doc.encode()).hexdigest()
    return f"Subject: {subject}\nAttachment: sha256:{digest}:{path}\n\n{summary}"


# ---- weekly, for the team -----------------------------------------------------------------------

def champion(led):
    for p in (led.get("customer") or {}).get("contacts", []):
        if "champion" in (p.get("role") or "").lower() and p.get("name"):
            return p["name"]
    return None


def weekly():
    names = bool((core.config().get("report") or {}).get("names"))
    leds = ledgers()
    week = NOW - dt.timedelta(days=7)
    me = ME.get("first_name") or "me"
    companies = {s: l for s, l in leds.items() if names or not is_person(l)}
    people = {s: l for s, l in leds.items() if not names and is_person(l)}

    touches = [e for l in leds.values() for e in l.get("trust_log") or [] if parse(e.get("at")) and parse(e["at"]) >= week]
    asks = [e for e in touches if e.get("kind") == "ask"]
    in_contact = {s for s, l in leds.items() if parse(l.get("last_contact_at")) and parse(l["last_contact_at"]) >= week}
    shipped = [(s, w) for s, l in leds.items() for w in l.get("wishes", [])
               if w.get("status") == "shipped" and parse(w.get("shipped_at")) and parse(w["shipped_at"]) >= week]
    told_h = [(parse(w["told_at"]) - parse(w["shipped_at"])).total_seconds() / 3600 for _, w in shipped if parse(w.get("told_at"))]
    n_late = sum(len(note.late_items(l, NOW)) for l in leds.values())

    iso = NOW.astimezone(core.tz()).isocalendar()
    out = [f"**{me}'s customers, week {iso[1]}**",
           f"{len(in_contact)} of {len(leds)} customers in contact this week · {n_late} things late · "
           f"{len(shipped)} wishes shipped, {len(told_h)} told"
           + (f" (median {statistics.median(told_h):.0f} h from live to told)" if told_h else "")
           + f" · {plural(len(touches), 'personal touch').replace('touchs', 'touches')} by {me}"
           + (f" · {len(asks)} asks, {sum(1 for a in asks if a.get('outcome') == 'yes')} yes" if asks else "")]

    out.append("\n**Per customer**")
    rows = []
    for s, l in companies.items():
        late, (ours, theirs) = len(note.late_items(l, NOW)), counts(l)
        u = l.get("usage") or {}
        users = f" · users {u.get('active_users_14d')} ({u.get('active_users_prev_14d')} before)" if u.get("active_users_14d") is not None else ""
        nxt = parse(((l.get("meetings") or {}).get("next") or {}).get("at"))
        champ = champion(l) if names else None
        line = (f"• **{name(s, l)}**" + (f" ({champ})" if champ else "") + f" — late {late} · waiting for us {ours} · for them {theirs} · "
                f"last contact {when(l.get('last_contact_at'))[:10].rstrip()}"
                + (f" · next meeting {when(core.iso(nxt))[:10].rstrip()}" if nxt and nxt >= NOW else "") + users)
        rows.append((-late, -ours, name(s, l).lower(), line))
    busy = [r for r in sorted(rows) if r[0] or r[1]]
    out += [r[3] for r in busy[:12]]
    rest = len(rows) - min(len(busy), 12)
    if rest:
        out.append(f"• {plural(rest, 'more customer')}: nothing late or waiting on us" if len(busy) <= 12
                   else f"• {plural(rest, 'more customer')}, with less waiting")
    if people:
        late_p = sum(len(note.late_items(l, NOW)) for l in people.values())
        out.append(f"• {len(people)} individual trials — late {late_p}")

    wishes = {}
    for s, l in leds.items():
        for w in l.get("wishes", []):
            if w.get("status") == "open" and w.get("name"):
                g = wishes.setdefault(w["name"], {"customers": set(), "must": 0, "kind": w.get("kind", "feature")})
                g["customers"].add(s)
                g["must"] += w.get("priority") == "must-have"
    if wishes:
        out.append("\n**Most asked for** (open)")
        top = sorted(wishes.items(), key=lambda kv: (-len(kv[1]["customers"]), -kv[1]["must"], kv[0]))[:8]
        for wname, g in top:
            n = len(g["customers"])
            out.append(f"• `{wname}` ({g['kind']}) — {n} customer{'s' if n > 1 else ''}"
                       + (f", must-have for {g['must']}" if g["must"] else ""))

    if shipped:
        out.append("\n**Shipped this week**")
        for s, w in shipped[:10]:
            who = name(s, leds[s]) if names or not is_person(leds[s]) else "an individual trial"
            if names and w.get("reporter"):
                who += f" ({w['reporter']})"
            out.append(f"• `{w.get('name')}` for {who} — " + ("told ✅" if w.get("told_at") else "not told yet"))

    risk = []
    for s, l in companies.items():
        why = []
        u = l.get("usage") or {}
        prev, cur = u.get("active_users_prev_14d") or 0, u.get("active_users_14d") or 0
        if prev >= 3 and cur <= 0.7 * prev:
            why.append(f"usage {prev} → {cur}")
        last = parse(l.get("last_contact_at"))
        nxt = parse(((l.get("meetings") or {}).get("next") or {}).get("at"))
        if (not last or (NOW - last).days > 14) and not (nxt and nxt >= NOW):
            why.append("no contact for 2 weeks")
        late = len(note.late_items(l, NOW))
        if late >= 3:
            why.append(f"{late} things late")
        if why:
            risk.append(f"• **{name(s, l)}**: " + ", ".join(why))
    if risk:
        out.append("\n**Needs attention**")
        out += risk[:10]
    return "\n".join(out)


def roost(session):
    leds = ledgers()
    text = note.compact(leds, NOW).split("\n", 1)
    body = text[1] if len(text) > 1 else ""
    # Roost adds up the Late of every customer header, so no total line: it would count twice.
    notes = f"About: overview of all {len(leds)} customers (report.py).\n" + body
    out = core.roost(session)
    if not out:
        print(notes)
        return
    import json
    import subprocess
    r = subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "-X", "POST", "-H",
                        "content-type: application/json", "-d", json.dumps({"notes": notes[:3000]}), out],
                       capture_output=True, text=True)
    print(r.stdout)


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else ""
    if mode == "daily":
        print(daily())
    elif mode == "drafts":
        print(drafts())
    elif mode == "sent" and len(sys.argv) > 2:
        print("\n".join(mark_sent(sys.argv[2:])) or "nothing marked")
    elif mode == "weekly":
        print(weekly())
    elif mode == "roost" and len(sys.argv) > 2:
        roost(sys.argv[2])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
