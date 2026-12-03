#!/usr/bin/env bash
# Ported copy, for the Warp factory: lo-log.sh as of the stack's last change
# to lo-log.sh: 7d515ab, fix/trust-log-and-acks (#37) ("Trust only the loop's
# own login for its log, its acks and its PRs"); later branches of the stack
# (#35 -> #42 -> #36 -> #37 -> #38 -> #39 -> #40 -> #41) do not touch
# lo-log.sh. Its base is
# the repository's lo-log.sh (sha256 addb5110cabf3e6099d2c929c26bb8faa07d19deb2620ec7e103920e82809947)
# plus two fixes of that stack: fix/no-deletes (66e0fb9) writes no temp file and
# deletes nothing, passing the data through variables and stdin (it still
# re-reads the comment right before the write); and fix/trust-log-and-acks
# writes only into a log comment of the loop's own login (LO_GH_LOGIN) and
# defuses markers in what it quotes. Only this header and the usage line numbers below
# differ from 7d515ab's file. tools/build-target refuses to build when the
# repository's lo-log.sh no longer has that checksum: port the change here, or,
# once the stack has landed, delete this copy and ship the repository's again.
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

[ $# -ge 4 ] || { sed -n '18,34p' "$0" >&2; exit 2; }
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
# loop's record where its author can edit it. LO_GH_LOGIN names the login (a
# GitHub App token cannot ask `gh api user`); otherwise gh must answer with
# exit 0 and a login, since on an HTTP error it prints the error body instead.
# When gh fails, the last good login the gate cached stands in, as it does in
# the gate: otherwise a brief failure lets the gate list a comment that the
# tick then cannot ack, and the next tick dispatches it again.
login_re='^[a-z0-9][a-z0-9_-]*(\[bot\])?$'
login_norm() {
  local l
  l=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
  case $l in app/*) l="${l#app/}[bot]" ;; esac
  printf '%s' "$l"
}
if [ -n "${LO_GH_LOGIN:-}" ]; then
  me=$(login_norm "$LO_GH_LOGIN")
  # Set but wrong: say so, as the gate does; gh is not asked.
  [[ $me =~ $login_re ]] || { echo "lo-log: LO_GH_LOGIN is not a GitHub login: '$LO_GH_LOGIN'" >&2; exit 1; }
else
  me=$(gh api user --jq .login 2>/dev/null) || me=""
  me=$(login_norm "$me")
  if ! [[ $me =~ $login_re ]]; then
    me=$(login_norm "$(head -1 ~/.claude/watchloop/gh-login 2>/dev/null)")
    if [[ $me =~ $login_re ]]; then
      echo "lo-log: gh api user failed; using the last good login, $me, from ~/.claude/watchloop/gh-login" >&2
    fi
  fi
fi
[[ $me =~ $login_re ]] || { echo "lo-log: cannot tell the loop's GitHub login (gh api user failed); set LO_GH_LOGIN" >&2; exit 1; }

# No temp files: the data moves through variables and pipes. Python reads the
# detail and the log on stdin (a NUL between them; a shell variable holds no
# NUL) and prints the log's id on the first line, then the new body and a
# final `.`, which keeps the body's trailing newline through $( ).
# The program is in single quotes, so it holds no single quote.
py='
import json, re, sys, datetime, zoneinfo
tag, kind, summary, sha, ack = sys.argv[1:6]
# What the entry quotes must never read as a marker: a comment by a person can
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
detail, _, raw = sys.stdin.buffer.read().decode("utf-8").partition("\0")
detail = defuse(detail.strip())
summary = defuse(summary)
raw = raw.strip()
old = json.loads(raw) if raw else None
now = datetime.datetime.now(datetime.timezone.utc)
local = now.astimezone(zoneinfo.ZoneInfo("Europe/Amsterdam")).strftime("%Y-%m-%d %H:%M")
at = now.strftime("%Y-%m-%dT%H:%M:%SZ")
marker = f"<!-- {tag} entry kind={kind} at={at} sha={sha}"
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
sys.stdout.buffer.write(((str(old["id"]) if old else "") + "\n" + body + ".").encode("utf-8"))
'

# Re-read the comment right before the write, so an entry another writer added
# a moment ago is kept.
out=$({ printf '%s\0' "$detail"
        gh api "repos/$repo/issues/$pr/comments?per_page=100" --paginate 2>/dev/null \
          | jq -sc --arg me "$me" --arg head "<!-- $tag log -->" '[ (add // [])[]
              | select(((.user.login // "") | ascii_downcase) == $me)
              | select((.body // "") | contains($head)) | {id, body} ] | first // empty' || true
      } | python3 -c "$py" "$tag" "$kind" "$summary" "$sha" "$ack")
out=${out%.}
id=${out%%$'\n'*}
body=${out#*$'\n'}

if [ "$dry" = 1 ]; then printf '%s' "$body"; exit 0; fi
# -F body=@- reads the body from stdin, as gh reads a file.
if [ -n "$id" ]; then
  printf '%s' "$body" | gh api -X PATCH "repos/$repo/issues/comments/$id" -F body=@- --jq .html_url
else
  printf '%s' "$body" | gh api -X POST "repos/$repo/issues/$pr/comments" -F body=@- --jq .html_url
fi
