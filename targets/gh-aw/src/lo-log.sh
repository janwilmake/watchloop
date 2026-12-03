#!/usr/bin/env bash
# Ported copy, for targets/gh-aw: the repository's lo-log.sh
# (sha256 addb5110cabf3e6099d2c929c26bb8faa07d19deb2620ec7e103920e82809947)
# with the trust fix as of the stack's last change to lo-log.sh: 7d515ab,
# fix/trust-log-and-acks (#37); later branches do not touch lo-log.sh. It
# writes only into the log comment of the loop's own login, never into a
# comment someone else posted with the log header, and it escapes `<!--` in
# what an entry quotes so a quoted marker cannot read as one. tools/build-target
# refuses to build when the repository's lo-log.sh no longer has that checksum:
# port the change here, or, once the stack has landed, ship the repository's.
# Changes for Actions, where several jobs write one comment:
#   - the login comes from LO_GH_LOGIN only (no `gh api user`, no cache
#     under ~/.claude);
#   - after the write the comment is read again, and when the entry is not in
#     it (another writer's PATCH of an older read won), it is written again,
#     up to LO_LOG_TRIES times (default 3, LO_LOG_VERIFY_DELAY seconds apart,
#     default 2);
#   - a write is confirmed by GitHub's 2xx answer with the comment's id; an
#     answer without it is ambiguous, and the writer stops (exit 1) without
#     writing again. A read that fails before the write stops it too: it
#     never posts a log comment it cannot first look for, and a run posts at
#     most one, so a log comment is never doubled. A read-back that fails
#     after a confirmed write leaves the entry as written (exit 0), so the
#     dispatch record a router just wrote still stands;
#   - the work files live in one reused folder of this user's own (LO_LOG_TMP,
#     default $RUNNER_TEMP in Actions, else ${XDG_CACHE_HOME:-~/.cache}/watchloop,
#     then watchloop-lo-log-<checksum of this script's folder>, mode 700),
#     which nothing deletes.
# lo-log.sh — append one entry to the loop's single log comment on a PR.
#
# Every PR the loop touches carries ONE comment from the loop, a timeline of
# collapsed entries, oldest at the top and newest at the bottom. This script is
# the only writer, so every agent writes the same shape.
#
#   lo-log.sh <PR#> <kind> "<one-line summary>" <detail-file | -> [--ack <comment-id>]
#
#   kind      review | fix | merge | ci | rework | human | adopt-review | split | restack | note
#   summary   what the collapsed line says, e.g. "Review: 0 blockers, 3 follow-ups"
#   detail    markdown shown when the entry is expanded ("-" reads stdin)
#   --ack     the id of the human comment this entry answers (kind human)
#   --dry-run print the new comment body and write nothing
#
# The entry carries a hidden marker the gate and the tick read:
#   <!-- 🌙 lo:<owner> entry kind=<kind> at=<UTC ISO> sha=<head sha> [ack:<id>] -->
# `ack:<id>` is what tells the gate a human comment is answered, and
# `lo:<owner> adopt-review` is what tells it an adopted PR was reviewed.
#
# The repo is the one of the current checkout; set LO_LOG_REPO=owner/name to override.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
# shellcheck disable=SC1091
[ -f "$here/.env" ] && set -a && . "$here/.env" && set +a
owner="${LO_OWNER:-}"
tag="🌙${owner:+ lo:$owner}"

[ $# -ge 4 ] || { sed -n '31,47p' "$0" >&2; exit 2; }
pr=$1 kind=$2 summary=$3 detail_src=$4; shift 4
ack="" dry=0
while [ $# -gt 0 ]; do
  case $1 in
    --ack) ack=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    *) echo "unknown flag $1" >&2; exit 2 ;;
  esac
done
case $kind in review|fix|merge|ci|rework|human|adopt-review|split|restack|note) ;; *) echo "unknown kind $kind" >&2; exit 2 ;; esac
[ "$kind" = human ] && [ -z "$ack" ] && { echo "kind human needs --ack <comment-id>" >&2; exit 2; }
[ -z "$ack" ] || [[ $ack =~ ^[0-9]+$ ]] || { echo "--ack takes a numeric comment id, got '$ack'" >&2; exit 2; }
case $summary in *$'\n'*) echo "summary must be one line" >&2; exit 2 ;; esac

if [ "$detail_src" = - ]; then detail=$(cat); else detail=$(cat "$detail_src"); fi
repo="${LO_LOG_REPO:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}"
sha=$(gh pr view "$pr" --repo "$repo" --json headRefOid --jq .headRefOid | cut -c1-7)
# The log is the comment the loop's own login wrote. Anybody can post a comment
# that carries the log header; writing into theirs would fail, or put the
# loop's record where its author can edit it. LO_GH_LOGIN names the login: an
# Actions or App token cannot ask `gh api user`, so there is no fallback here.
login_re='^[a-z0-9][a-z0-9_-]*(\[bot\])?$'
login_norm() {
  local l
  l=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case $l in app/*) l="${l#app/}[bot]" ;; esac
  printf '%s' "$l"
}
me=$(login_norm "${LO_GH_LOGIN:-}")
[[ $me =~ $login_re ]] || { echo "lo-log: set LO_GH_LOGIN to the login this token writes as, e.g. github-actions[bot]" >&2; exit 1; }

# The work folder: this user's own, never a shared /tmp. A folder that is a
# link, or not this user's, is refused, so no write lands elsewhere. Only that
# folder is made private; $RUNNER_TEMP itself is left as the runner made it.
if [ -n "${LO_LOG_TMP:-}" ]; then
  tmp=$LO_LOG_TMP
else
  base="${RUNNER_TEMP:-${XDG_CACHE_HOME:-$HOME/.cache}/watchloop}"
  tmp="$base/watchloop-lo-log-$(printf '%s' "$here" | cksum | cut -d' ' -f1)"
  mkdir -p "$base"
fi
mkdir -p "$tmp"
{ [ -d "$tmp" ] && [ ! -L "$tmp" ] && [ -O "$tmp" ]; } || { echo "lo-log: $tmp is not a folder of this user's own" >&2; exit 1; }
chmod 700 "$tmp"
printf '%s' "$detail" > "$tmp/detail"
# The loop's own log comment, as {id, body}, or nothing. Fails when the
# comments cannot be read: then nobody knows whether a log exists.
read_log() {
  local all
  all=$(gh api "repos/$repo/issues/$pr/comments?per_page=100" --paginate 2>/dev/null) || return 1
  printf '%s' "$all" | jq -sc --arg me "$me" --arg head "<!-- $tag log -->" '[ (add // [])[]
      | select(((.user.login // "") | ascii_downcase) == $me)
      | select((.body // "") | contains($head)) | {id, body} ] | first // empty' > "$1" || return 1
}

compose() {
# Re-read the comment right before the write, so an entry another writer added
# a moment ago is kept. A failed read writes nothing: posting a new log
# comment then could double the log.
read_log "$tmp/log.json" || { echo "lo-log: cannot read the comments of PR $pr; stopping, nothing more written" >&2; exit 1; }
python3 - "$tmp" "$tag" "$kind" "$summary" "$sha" "$ack" <<'PY'
import json, os, re, sys, datetime, zoneinfo
tmp, tag, kind, summary, sha, ack = sys.argv[1:7]
# What the entry quotes must never read as a marker: a person's comment can
# hold `<!-- 🌙 entry kind=review … ack:<id> -->`. Every reader takes a marker
# only from a line that starts with `<!-- 🌙`, so escaping `<!--` is enough:
# outside code it renders the same. Inside fenced code an entity would show
# as typed, so there only the marker opener is escaped, which no code holds.
FENCE = re.compile(r"^(?:\s*>)*\s{0,3}(```|~~~)")
def defuse(text):
    out, fence = [], None
    for line in text.split("\n"):
        m = FENCE.match(line)
        if fence:
            out.append(line.replace("<!-- 🌙", "&lt;!-- 🌙"))
            if m and m.group(1) == fence:
                fence = None
            continue
        out.append(line.replace("<!--", "&lt;!--"))
        if m:
            fence = m.group(1)
    return "\n".join(out)
detail = defuse(open(os.path.join(tmp, "detail")).read().strip())
summary = defuse(summary)
raw = open(os.path.join(tmp, "log.json")).read().strip()
old = json.loads(raw) if raw else None
now = datetime.datetime.now(datetime.timezone.utc)
local = now.astimezone(zoneinfo.ZoneInfo("Europe/Amsterdam")).strftime("%Y-%m-%d %H:%M")
marker = f"<!-- {tag} entry kind={kind} at={now.strftime('%Y-%m-%dT%H:%M:%SZ')} sha={sha}"
if ack:
    marker += f" ack:{ack}"
if kind == "adopt-review":
    marker += f" {tag} adopt-review"
marker += " -->"
line = f"<b>{local} - 🧍 Request (Human Input) - {summary}</b>" if kind == "human" else f"{local} · {summary}"
entry = f"{marker}\n<details>\n\n<summary>{line}</summary>\n\n{detail}\n\n</details>\n"
head = f"<!-- {tag} log -->\n**watchloop log** — newest at the bottom. Expand a line for the details.\n\n"
body = (old["body"].rstrip() + "\n\n" + entry) if old else head + entry
# GitHub caps a comment at 65,536 characters. Shrink the oldest entries to
# their summary line until the body fits.
LIMIT = 60000
if len(body) > LIMIT:
    parts = re.split(r"(?=<!-- " + re.escape(tag) + r" entry )", body)
    top, entries = parts[0], parts[1:]
    for i, e in enumerate(entries[:-1]):
        if len(top + "".join(entries)) <= LIMIT:
            break
        entries[i] = re.sub(r"(</summary>\n\n).*?(\n\n</details>)", r"\1(trimmed to fit the comment limit)\2", e, count=1, flags=re.S)
    body = top + "".join(entries)
open(os.path.join(tmp, "body"), "w").write(body)
open(os.path.join(tmp, "id"), "w").write(str(old["id"]) if old else "")
open(os.path.join(tmp, "needle"), "w").write(f"{marker}\n<details>\n\n<summary>{line}</summary>")
PY
}

compose
if [ "$dry" = 1 ]; then cat "$tmp/body"; exit 0; fi
tries=${LO_LOG_TRIES:-3}
n=1
posted=0
while :; do
  id=$(cat "$tmp/id")
  # A write is done when GitHub answers it with a 2xx and the comment's id.
  # Any other answer is ambiguous (the comment may or may not have been
  # written): then nothing more is written, and the run fails closed.
  if [ -n "$id" ]; then
    ans=$(gh api -X PATCH "repos/$repo/issues/comments/$id" -F body=@"$tmp/body" --jq '"\(.id) \(.html_url)"') \
      && [[ $ans =~ ^[0-9]+\  ]] \
      || { echo "lo-log: the edit of log comment $id got no clear answer; it may or may not be written, so nothing more is written" >&2; exit 1; }
  else
    # At most one new log comment per run: when the one this run posted
    # cannot be found again, a second would split the log in two.
    [ "$posted" = 0 ] || { echo "lo-log: the log comment this run posted is not found again; not posting a second one" >&2; exit 1; }
    posted=1
    ans=$(gh api -X POST "repos/$repo/issues/$pr/comments" -F body=@"$tmp/body" --jq '"\(.id) \(.html_url)"') \
      && [[ $ans =~ ^[0-9]+\  ]] \
      || { echo "lo-log: the new log comment got no clear answer; it may or may not exist, so nothing more is written" >&2; exit 1; }
  fi
  got=${ans%% *}
  printf '%s\n' "${ans#* }"
  sleep "${LO_LOG_VERIFY_DELAY:-2}"
  # The read-back only looks for another writer that won. The write itself is
  # confirmed: when the log cannot be read back, the entry stands as written
  # (exit 0), so a dispatch record that was written is never undone by a read.
  if ! read_log "$tmp/check.json"; then
    echo "lo-log: comment $got was written; the log cannot be read back to check that no other writer replaced it, so it stands as written" >&2
    exit 0
  fi
  if python3 -c 'import json,sys; raw=open(sys.argv[1]).read().strip(); n=open(sys.argv[2]).read(); sys.exit(0 if raw and n in json.loads(raw)["body"] else 1)' \
      "$tmp/check.json" "$tmp/needle"; then
    exit 0
  fi
  [ "$n" -lt "$tries" ] || { echo "lo-log: the entry is not in the log after $n writes; another writer keeps winning" >&2; exit 1; }
  echo "lo-log: the entry was lost to another writer; writing it again ($((n + 1)) of $tries)" >&2
  n=$((n + 1))
  compose
done
