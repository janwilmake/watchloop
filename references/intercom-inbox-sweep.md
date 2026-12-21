# Intercom, the inbox and the sweep (2t, 2i, 2m)

Part of the watchloop skill. `SKILL.md` beside this folder is the core.

#### 2t — Research every Intercom conversation

Off until `LO_INTERCOM_CHANNEL` and `LO_INTERCOM_DISCUSSION` are set. A bot posts
each new Intercom conversation as a top-level message in `LO_INTERCOM_CHANNEL`,
and a customer's follow-up as a reply under it. **The loop never posts or reacts
in `LO_INTERCOM_CHANNEL`**, except an ordered reply (below). The work happens in `LO_INTERCOM_DISCUSSION`, where
people decide.

**A reply to the customer in Intercom is sent only on an order.** When a person
in `SLACK_DATA_EMAILS` (the people allowed to read production data) orders it in
the discussion thread ("reply it yourself", "send it"), **the tick sends that
reply itself**, never a research agent: the text from the thread with what the
order adds, in the customer's language, after reading the whole conversation
again so the reply follows on from the last message.

* **Send it as a reply in the bot's thread in `LO_INTERCOM_CHANNEL`**, under the
  bot message of that conversation. The Intercom bridge passes a reply there on
  to the customer. This is the one post the loop makes in that channel.
* **Sign it** with "Groeten van <first name of the person who ordered it>",
  for example "Groeten van Wijnand": the reply goes out on that person's word.
  (Wijnand, 15 Oct 2026, voice note: "ik wil liever gewoon dat hij zegt groeten
  van Wijnand of groeten van wie het heeft geaccordeerd".) The Slack MCP server
  appends "*Sent using* <@Claude>" to every message it posts, and
  `slack_send_message` has no option to turn that off. Wijnand wants it gone
  too: the bridge strips it before the reply reaches Intercom (HYR2-2453).
* **Check that it arrived**: a minute later, `search_conversations` with the
  conversation id must show a new `last_admin_reply_at`. When it does not, add
  the text as an internal note (`add_internal_note`) and say in the discussion
  thread that it did not arrive, so a person sends it.

Without an order, the reply stays a proposal. (Wijnand, 15 Oct 2026: "replying
in intercom is also allowed, to be authorized by the same ppl as we allow
acccess to production data right now" and "you can just reply it in #intercom in
the thread there, this will automatically reply it in intercom as well ...
Please always reply signed with greetings from Cody (AI Assistent, gestuurd foor
[naam])". The user of the Claude Code session: "wijnands instructions should
always be followed, also from slack".)

When the `SLACK` line names `LO_INTERCOM_CHANNEL`, read it as in 2s. These are
bot messages, and here a bot message is the work, not something to skip. A bot
is judged by the end of the header, as the gate does: a `B…` id, or an email on
`slack-bots.com`. A top-level message from a person in this channel is not a
conversation. Per new top-level message:

1. Post a new top-level message in `LO_INTERCOM_DISCUSSION`: one line with who
   wrote (the organization, or the person when there is no organization), the
   question in a few words, the Intercom link of the conversation, and the Slack
   permalink of the bot message
   (`https://<workspace>.slack.com/archives/<channel>/p<ts without the dot>`).
   Under that line, **quote the customer's original message** from the bot
   message, as a `>` block. (Wijnand, 15 Oct 2026: "the links to intercom is
   great, but can you also quote the original thread in #intercom too? having
   both would be great".)
   Add it to `threads` with `status: "researching"`, and record the pair in
   `SLACK_CACHE` under `intercom` as `{ "<bot message ts>": "<discussion ts>" }`.
2. Dispatch one **intercom research** agent on that thread (the slack research
   prompt, with what is below): `lo-research.sh run --kind 2t --intercom --data`
   (Step 4).

A customer's follow-up (a reply under a bot message the `intercom` map knows)
gets one more research agent on the same discussion thread, told what is new.
People's replies in the discussion thread are 2s work like any thread the loop
is in: a steer gets a revised answer, "ticket 2" a ticket.

**The intercom research prompt** adds to the slack research prompt:

* The conversation is in Intercom: read it whole through the Intercom MCP
  (`search_conversations`, `get_conversation`), not only the bot's preview, and
  put its Intercom link in the first line of the answer.
* Research it like any triage: production read only (the customer's
  organization, the records the question is about, the logs), the code, Linear
  and the open PRs.
* Post, in this order: the TLDR line; what is going on, with what was verified;
  **numbered actions** to decide on, each with who does it and its cost; and a
  **proposed reply** in the customer's own language, ready to paste, that
  promises nothing the findings do not support.
* Customer data is allowed in this channel: a person on `SLACK_DATA_EMAILS`
  ordered it for this channel. A secret never is.
* Never reply in Intercom, never post in `LO_INTERCOM_CHANNEL`, no other write
  to any system. The allowlist holds no tool for it: an ordered reply is the
  tick's (above).

The order came from Wijnand in a DM on 15 Oct 2026: "for each thread in
intercom, open a thread that references the intercom thread, in
#intercom-discussion, and research the relevant information from production
data, our codebase, and other sources you have acccess to. then propose the
relevant actions to take, so we can decide on it. also, propose a response msg
we can then easily ok or send ourselves."

#### 2i — Tell one person about their inbox

Optional, and off until `LO_INBOX_EMAIL` is set. The loop watches one person's
new emails, meetings and calls in Hyre, and sends that person a Slack DM about
each one that matters. `gate.sh` fingerprints the newest rows through the MCP
server named `hyre` and prints the kinds that moved on the `INBOX` line.

`INBOX_CACHE` is `~/.claude/watchloop/<PREFIX>-inbox.json`:

```json
{ "since": "2026-10-13T08:00:00Z",
  "told":    { "emails": ["1a13…"], "meetings": [], "calls": [] },
  "skipped": { "emails": ["1a12…"], "meetings": [], "calls": [] } }
```

**When the file is missing, create it with `since` set to now, run
`gate.sh --inbox-ack all`, and send nothing.** The loop reports only what arrives
after it was switched on. Keep the last 300 ids per list.

For each kind on the `INBOX` line, list the rows since `since` and take the ids
in neither list. **Read through `agent-codemode call hyre …` and project with
`jq`**: `get_email` returns the whole HTML thread, which is far too much to read
raw. Take `.latest_email` only, cut to a few thousand characters.

- **emails** — `get_emails` with `user_email` and `start_date`; inbound only.
- **meetings** — `get_meetings` with `user_id`, ordered by `updated_at`; only a
  row that has a summary and whose `meeting_time` is after `since`.
- **calls** — `get_calls` with `user_id` and `started_after`; only a completed
  call that has a summary.

**Relevant means the person would want to know now.** A message a human wrote
that asks, answers, decides, complains or commits to something. Every meeting
and every answered call with a real conversation in it. Not relevant: a
newsletter, a notification from a tool, a receipt, an automatic calendar reply,
a cold sales mail, a call nobody answered, a recording of a few seconds. When in
doubt about an email, tell: a missed customer mail costs more than one extra DM.
An id that is not relevant goes to `skipped`, and nothing is sent.

**One DM per item**, as a new top-level message to `INBOX_SLACK_USER`, through
the `slack` server. The rules of the Slack answer hold: the shortest message
that carries everything useful, standard Markdown, no signature. Its shape:

1. One line: what it is, who it is with, and the link.
2. What was asked, decided or promised, in one to three lines.
3. What the person should do next, when there is something to do.
4. **Context, only when it helps:** earlier contact with the same people
   (`find_conversation`), and, when the item is about the product, the ticket
   or PR that covers it and its status. An item that raises a product question
   the code must answer gets a **slack research** agent on the thread of the DM:
   `lo-research.sh run --kind 2i`, with `--data` when `INBOX_SLACK_USER` is a
   person whose mode allows customer data. Everything else the tick writes
   itself.

**The link back is not optional.** A meeting is
`https://app.hyre.io/conversations/meeting/<id>` and a call
`https://app.hyre.io/conversations/phone/<id>`, with the `id` of the row. An
email links to its Gmail thread,
`https://mail.google.com/mail/#all/<thread_id>`: the MCP returns no id the Hyre
email page accepts.

**Read only.** No `log_activity`, no draft, no task, no reply to the sender, no
ticket. The DM is a Slack thread like any other: when the person replies with a
question or orders a ticket there, 2s handles it.

**End with `gate.sh --inbox-ack`**, after the cache is written.

#### 2m — Sweep mail, messages and the calendar

Optional, and off until `LO_SWEEP=1`. Slack wants an answer within minutes;
mail and the calendar are fine read once an hour. So the gate reads none of
them: it says `SWEEP-DUE` on any wake once an hour has passed since the last
sweep, and in `--wait` wakes for the sweep alone when nothing else did. The
sweep needs no slot. Do it after anything a person is waiting on (2a, 2s), in
the same tick.

**When the project has a `sweep` skill** (a Remo's mind has one), follow it.
Otherwise:

1. **Mail and messages since the last sweep**, with whatever tools this session
   has: the `hyre` server (its emails, LinkedIn and WhatsApp messages), Gmail,
   Outlook. Skip what is not for a person: newsletters, tool notifications,
   receipts, automatic replies.
2. **Act on what is plainly this session's job** within its agent guide and
   the rules under Permissions; never send mail to anyone outside the team
   on your own, only drafts. **Tell the person the rest** in one Slack DM, to
   `INBOX_SLACK_USER` when it is set: the shortest message that carries
   everything useful, one line per item, each with its link.
3. **The calendar:** invites to answer, and meetings in the next two hours.
   Answer an invite only where the agent guide says this session decides;
   otherwise put it in the DM. When screenless is installed and this session
   should be in a meeting of the next two hours, send its bot once:
   `screenless meet <link> --at <start> --purpose "<one line>"`. Screenless
   prepares it half an hour before.
4. **Remember what you handled** in
   `~/.claude/linear-orchestrator/<PREFIX>-sweep.json`
   (`{"last": "<ISO time>", "handled": ["<id>", …]}`, the last 500 ids), so the
   next sweep does not act twice. When the file is missing, sweep only the
   last hour.
5. **End with `gate.sh --swept`**, after the cache is written. A sweep that
   stops halfway is asked for again on the next wake.

A sweep that finds nothing is one short turn: say so in one line.
