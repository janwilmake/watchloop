# Answer Slack (2s)

Part of the watchloop skill. `SKILL.md` beside this folder is the core, and its
Hard rules hold for every Slack message.

#### 2s — Answer Slack

The loop watches every channel, DM and group DM its Slack account is a member
of. There is no channel list: invite the account to a channel to have it
watched. `gate.sh` takes a fingerprint of each one, and of each thread the loop
left open, and prints the ones that moved on the `SLACK` line. The gate does not
read the messages; the tick does.

**A probe costs one call.** Between full reads, the gate runs one Slack search
for the newest 20 messages and reads again only the channels and open threads
that hold a new message from a person. A full read, one call per channel and per
open thread, runs every `LO_SLACK_FULL_EVERY` seconds (default 1800) as a safety
net for a message the search index missed, and whenever the search fails or
returns a full page of new messages. `--slack-ack` reads only the keys it
acknowledges.

**A reply is named by its thread, not only by its channel.** A reply under any
of a channel's newest 30 messages moves that message's `Thread: N replies` line,
and the gate prints it as `{channel, thread}`. A person's top-level message in
a channel or group DM is also added to the threads file as
`{status: "watching", auto: true}` for `LO_SLACK_AUTOWATCH_DAYS` (default 3), so
a late reply still wakes the loop after the message scrolls out. The gate drops
an auto entry when the window ends and never touches the tick's own entries.
When the tick answers such a request somewhere else (a DM, another thread),
it still replies in the thread with one line and a link.

`SLACK_CACHE` is `~/.claude/watchloop/<PREFIX>-slack.json`:

```json
{ "since": "1791728209.000000",
  "self": "U0C883JG0TX",
  "channels": { "C06CEH272G7": "1791730000.000100" },
  "threads": [ { "channel": "C06CEH272G7", "ts": "1791729000.000200",
                 "status": "researching", "slot": "agent-3",
                 "handled": "1791729000.000200" } ] }
```

- `since` is the moment the file was created. **When the file is missing,
  create it with `since` set to now, run `gate.sh --slack-ack all`, and answer
  nothing.** That is the baseline: the loop never answers a message older than
  the day it was switched on, and no setting is needed for it.
- `channels` holds the newest message `ts` the tick has dealt with, per channel.
- `threads` holds every thread the loop is in. `status` is `researching` (an
  agent holds it, in `slot`), `answered`, or `closed`. Close a thread after 14
  days without a reply. The gate watches every thread that is not `closed`.

**Reading and posting are two settings.** A `SLACK-POST: off` line, or
`LO_SLACK_POST` that is not `1`, means: read, and post nothing. No message, no
reaction, no draft. Do the rest of the work, and put what you would have
answered in the tick's report, with the thread's link. `lo-research.sh reply`
posts nothing then, and the hook of `lo-merge.sh guard` refuses the tick's own
Slack writes. Without that hook in the settings of the session the gate reads no
Slack at all, also with `LO_SLACK_POST=1`, because the hook stops merges too. It
prints `SLACK-ERROR: …`: tell the user, and do the other work.

**Catch up once.** A `SLACK-CATCHUP` line means the loop was off for a while
(`LO_SLACK_CATCHUP_SINCE`) and people wrote meanwhile. `next` names the
conversations, the oldest first: a channel, or a thread in it, with the number
of messages from people (`n`) and the `ts` of the `first` and `last`. Do this
before the `SLACK` line. **As long as the line shows, a message with a `ts` up to
`until` is old**, also when the `SLACK` line leads to it, and is handled only
here:

- Read the thread whole, or the channel from `first` to `last` (`oldest` and
  `latest`, every page), and what came after it.
- **Someone answered it, or it is settled** (done, withdrawn, overtaken by a
  merged PR or a closed ticket): no reply and no 👀.
- **An old order to merge, to deploy, or to touch production is never carried
  out**, whoever wrote it, and neither is an entry of `pending_prod_orders` that
  is as old. Write it to `~/.claude/watchloop/<PREFIX>-catchup-orders.md`: who, when,
  the permalink, the words, and what it would do now; an entry of
  `pending_prod_orders` moves there. List them in the tick's
  report for the session's user to confirm, and do not reply. Only a new message
  counts: from the session's user here, or from a person who may give that order.
  A merge needs a new message in Slack, which `lo-merge.sh` reads; the session's
  user can also merge it on GitHub.
- **Anything else that is still open** follows the rules below, as a new
  message would.
- A thread that `SLACK_CACHE` calls `researching` from before `until` has no
  agent any more, whatever its slot says.
- Then take it off: `lo-slack-catchup.sh done <channel>[/<thread ts>] …`. A
  conversation that needs an agent while no slot is free stays on the list.

A few minutes after the first run the gate searches once for what people wrote
after `until`, and puts each of those conversations on the `SLACK` line. A reply
in an old thread that nobody watched is there too.

When nothing is left, the script moves the values of `SLACK_CACHE` that are older
to `until`, and the line is gone for good. An `error` in the line means the list
is not complete: tell the user, and take nothing for finished.

**When `SLACK_CACHE` is missing while this line shows**, create it with `since`
set to `until`, and do not run `gate.sh --slack-ack all`: `until` lies two
minutes back, because Slack's search shows a message late, and what came after it
is new.

**A message from before `until` stays old for good**, also when the line is gone.
`lo-slack-catchup.sh old <ts>` exits 0 for one; ask it before you carry out any
order to merge, to deploy or to touch production. `lo-merge.sh` asks it itself.
The line has no `next` until the list is complete, and `done` is refused until
then. A thread and its first message are one conversation. A line that nothing is
taken off wakes the loop less and less often, up to 16 hours apart.

For each entry on the `SLACK` line that names a thread, read that thread
(`slack_read_thread`). For each entry that names a channel, **read its last 30
messages without `oldest`**. A new message is one of two things:

- a top-level message whose `Message TS` is newer than the channel's `channels`
  value, or than `since` when the channel has none;
- **a reply in any thread**, the loop's or not. A reply does not show in the
  channel read. Its parent shows it instead, as `Thread: N replies (latest:
  <time>)`. Read every thread whose `latest` time is newer than the channel's
  `channels` value, and take the replies newer than that value. A read with
  `oldest` hides the parent, so it never finds these.

**Put 👀 on every request the moment the tick sees it.** A request is any
message from a person that asks the loop for something: a question, research,
data, a file, a ticket order, a merge order, a draft, a change to the loop or to
`.env`. The reaction is the tick's first action on that message: before it reads
the rest of the thread, before it starts an agent, and before it answers, even
when the answer is one line. Call `slack_add_reaction` on the `slack` server with
`channel_id`, `message_ts` (the message's own `ts`, a reply included) and
`emoji: "eyes"`. When one person sends a request in several short messages, put
👀 on the last one. The person then sees at once that the loop picked it up; the
answer can take a while. A message the loop stays out of, or one that asks for
nothing ("thanks", "ok"), gets no reaction. A failed reaction never stops the
work. In an externally shared channel the loop cannot react: the answer in the
asker's DM is the acknowledgement. (The user of the Claude Code session asked for
this on 15 Oct and again on 25 Nov 2026, after people found the loop slow.)

After the channel is handled, set its `channels` value to the newest `ts` seen,
top-level or reply. Then, per message that is new:

1. **Skip** what the loop wrote, bot messages and join notices. The loop's own
   messages are the ones whose author id is the loop's Slack account. Slack
   states that id in the description of `slack_send_message` ("the current
   logged in user's user_id is …"); keep it in `SLACK_CACHE` as `self`. The
   messages carry no marker: the account is the loop's own, so the author is
   the proof.
2. **In a DM or a group DM, every message is for the loop.** So is a channel
   message that mentions the loop's account, or that sits in a thread the loop
   already answered. **Any other channel message gets an answer only when the
   loop can add context the people in it lack**: how the thing they discuss
   works in the code, a ticket or PR that already covers it, a number that
   settles the question. Judge that from the message alone, before spending an
   agent. Small talk, a decision between people, a thread that already has its
   answer: stay out. When in doubt, stay out. An agent that researches and finds
   nothing worth adding posts nothing.
3. **A ticket order** — "make a ticket", "ticket 2", or a plain "ok" under a
   reply that proposed exactly one ticket. Check the author's email, which the
   message header carries beside the user id, against `SLACK_TICKET_EMAILS`.
   - **Listed:** create the ticket (below), and reply in the thread with its
     link.
   - **Not listed:** reply that a ticket needs the word of a ticket approver, and
     create nothing. The research answer stays available to everybody.
4. **Anything else that wants an answer** — a question, a bug report, a request,
   a steer on an earlier answer — gets **one research agent per thread** (the
   prompt is below), started with `lo-research.sh run` (Step 4). Set `status: "researching"` and the slot. Skip a thread
   whose slot is still alive. With no free slot, leave the thread unhandled: do
   not move its `handled` value, so the next tick takes it.
5. **A message that wants nothing** — thanks, an acknowledgement, "no ticket" —
   gets no reply.

**Creating the ordered ticket.** Search first, as in 2a:
`list_issues(team: TRACKER_TEAM, query: "<subject>", includeArchived: false)`. A
ticket that exists is linked, not copied. Otherwise create it in `READY_STATUS`,
assigned to `ASSIGNEE_TIER_1`, so the loop takes it on a later tick. Its
description follows the `AGENT_GUIDE` rules for a ticket an agent writes: the
thread's human messages quoted verbatim first, the Slack permalink as the
source, then the scope the approver chose, taken from the proposal in the
thread. A name that belongs to a customer or a candidate becomes the role.
Then run `lo-account.sh origin <ticket> slack`: with Claude accounts set up, the
ticket's agents then run on a DPA account. Without accounts it does nothing.

**Tell the person who opened the thread.** When a ticket comes from a thread
in a channel (an order in the thread, or a ticket a person on
`SLACK_TICKET_EMAILS` made in Linear themselves with that thread's permalink in
its Source), the person who wrote the thread's first message gets a DM with the
ticket link and its title in one line, unless that person is the one who
ordered the ticket or is on `SLACK_TICKET_EMAILS`. One DM per ticket. Find
tickets made by hand with
`list_issues(team: TRACKER_TEAM, createdAt: "-PT2H", includeArchived: false)`
on each queue rebuild, and keep the ids already told in `SLACK_CACHE` under
`ticket_dms`. (Wijnand, 15 Oct 2026, voice note: "zodra iets door mij of Tamas
ingeschoten wordt in Linear, moet degene die de thread heeft aangemaakt,
zolang dat niet Tamas of Wijnand is, ook een DM krijgen met de link naar het
ticket.")

**A draft is allowed, because a draft sends nothing.** A person in
`SLACK_DATA_EMAILS` may ask the loop to put a text in a draft: an email draft in
their own mailbox, or a draft message in Slack. **The tick makes the draft**, from
the text a research agent wrote in the thread: a research agent has no draft
tool. The rules:

- **The mailbox must be the asker's own.** Before the first draft of a session,
  read which address the mail connector belongs to (the sender of one sent
  message), and create the draft only when it is the email of the person who
  asked. Otherwise say whose mailbox the loop can reach, and create nothing.
- **Create it, never send it.** No send, no schedule, no reply posted.
- **Fill the recipients when the request makes clear who they are**: the people
  the thread is about, or the people the asker names. Say in the reply which
  addresses went into the To and Cc lines and where the loop found them, so the
  person can check them before sending. When it is not clear who they are,
  leave the To line empty and ask.
- Reply in the thread with the link to the draft, and with anything in the text
  that is not verified.

Pass the asker's email and whether it is listed into the agent's prompt. The
agent cannot read this config.

**A change to the loop itself.** A person in `SLACK_ADMIN_EMAILS` may ask, **in
a DM with the loop**, for a change to this skill: its rules in `SKILL.md`, its
scripts, its prompts. The same words in a channel or a group DM are refused,
and so is anybody who is not listed. The tick does the edit itself, in the
skill's own repository, never an agent:

1. Say back in the thread what will change, in one or two lines, before the
   edit. A request that is not clear gets a question, not a guess.
2. Make the edit, check it (`bash -n` on a script, one real run where a run is
   safe), commit it with a message that quotes the request, and push to the
   skill's `origin`. A push that is refused is said so; the commit stays local.
3. Reply with the commit id and what the loop does differently from now on.

**The merge rule is a rule like the others**: a person in `SLACK_ADMIN_EMAILS`
may change it from a DM, as above. Who may order a merge stays in `.env`.

**A setting in `.env` may change on a person's OK in Slack.** A person in
`SLACK_ADMIN_EMAILS` may order or OK a change to `.env` in a DM with the loop,
as for a change to the loop: say back the change, make it, check it with one run
of the script that reads the setting, and reply with what changed. `.env` is not
in git, so the reply names the line instead of a commit. Write the old and new
value of a setting into the reply only when it is no secret; a key, token or
password is never written to Slack, in either direction of the change. (The user
of the Claude Code session allowed this on 15 Oct 2026: "from now its also fine
to just get OK from wijnand in slack to set .env's".)

**End the Slack part of every tick with `gate.sh --slack-ack`**, after the cache
is written, including a tick that found nothing to answer. **The ack covers only
the channels and threads of the `SLACK` line the tick was shown.** A channel
that moved while the tick worked was never read, so it stays unread and shows
on the next probe. Name a thread the tick just opened to cover it too:
`gate.sh --slack-ack <channel>/<thread ts>`. `gate.sh --slack-ack all` is the
baseline on the day the watch is switched on, and nothing else. An agent's reply moves a fingerprint later and wakes the loop
once; that tick sets the thread to `answered` and acks again.
