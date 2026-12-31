#!/usr/bin/env python3
"""lo-merge-guard.py <loop|agent> - may this tool call run? For lo-merge.sh guard.

Reads the PreToolUse JSON on stdin. Prints why not and exits 2, or exits 0. It
looks at the commands a Bash call runs, not at its words: a grep, a comment or
a prompt file that only holds "gh pr merge" is fine. It stops a mistake, not a
detour: a script that merges inside itself is not seen.

LO_BASE, LO_REPO and LO_SLACK_POST come from the environment.
"""
import json
import os
import re
import subprocess
import sys

DYN = "\0"  # stands for a part the shell fills in: $x, $(…), `…`
API_WORDS = re.compile(r"mergePullRequest|enablePullRequestAutoMerge|enqueuePullRequest|mergeBranch|updateRefs?\b|createCommitOnBranch")
SLACK_READ = re.compile(r"^slack_(read|search|list|get)_")
WRAPPERS = {"command", "exec", "nohup", "time", "sudo", "builtin", "caffeinate", "nice", "setsid", "stdbuf", "if", "then", "else", "elif", "do", "while", "until", "!", "{"}
SHELLS = {"bash", "sh", "zsh", "dash", "ksh"}


class Unreadable(Exception):
    pass


def closing(s, i):
    """The index after the ) that closes the $( whose body starts at i."""
    depth = 1
    while i < len(s):
        c = s[i]
        if c == "\\":
            i += 1
        elif c == "'":
            i = s.find("'", i + 1)
            if i < 0:
                raise Unreadable
        elif c == '"':
            i += 1
            while i < len(s) and s[i] != '"':
                if s[i] == "\\":
                    i += 1
                elif s.startswith("$(", i):
                    i = closing(s, i + 2) - 1
                i += 1
        elif c == "(":
            depth += 1
        elif c == ")":
            depth -= 1
            if not depth:
                return i + 1
        i += 1
    raise Unreadable


def commands(s):
    """Every simple command in s as (words, stdin text), those of $(…) too."""
    out, words, inner, heredocs = [], [], [], []
    word, i, n = None, 0, len(s)

    def end_word():
        nonlocal word
        if word is not None:
            words.append(word)
            word = None

    def end_command():
        nonlocal words
        end_word()
        if words:
            out.append([words, ""])
        words = []

    def dollar(i):
        """What starts at the $ or ` at i: its end. Its commands go to inner."""
        if s.startswith("$((", i):
            j = s.find("))", i)
            return j + 2 if j >= 0 else n
        if s.startswith("$(", i):
            j = closing(s, i + 2)
            inner.append(s[i + 2:j - 1])
            return j
        if s[i] == "`":
            j = i + 1
            while j < n and s[j] != "`":
                j += 2 if s[j] == "\\" else 1
            if j >= n:
                raise Unreadable
            inner.append(s[i + 1:j].replace("\\`", "`"))
            return j + 1
        m = re.compile(r"\$(\{[^}]*\}|\w+|[@*#?$!-])").match(s, i)
        return m.end() if m else i

    while i < n:
        c = s[i]
        if c == "\\":
            if s.startswith("\\\n", i):
                i += 2
                continue
            word = (word or "") + s[i + 1:i + 2]
            i += 2
        elif c == "'" or s.startswith("$'", i):
            i += 1 if c == "'" else 2
            j = s.find("'", i)
            if j < 0:
                raise Unreadable
            word = (word or "") + s[i:j]
            i = j + 1
        elif c == '"':
            word = word or ""
            i += 1
            while True:
                if i >= n:
                    raise Unreadable
                if s[i] == '"':
                    break
                if s[i] == "\\" and s[i + 1:i + 2] in ('"', "\\", "$", "`", "\n"):
                    word += "" if s[i + 1] == "\n" else s[i + 1]
                    i += 2
                elif s[i] in "$`":
                    j = dollar(i)
                    word += DYN if j > i else "$"
                    i = max(j, i + 1)
                else:
                    word += s[i]
                    i += 1
            i += 1
        elif c in "$`":
            j = dollar(i)
            word = (word or "") + (DYN if j > i else "$")
            i = max(j, i + 1)
        elif c == "#" and word is None:
            j = s.find("\n", i)
            i = n if j < 0 else j
        elif s.startswith("<<<", i):
            end_word()
            words.append("<<<")
            i += 3
        elif s.startswith("<<", i):
            m = re.compile(r"<<(-?)[ \t]*(['\"\\]?)([\w.-]+)['\"]?").match(s, i)
            if not m:
                raise Unreadable
            end_word()
            heredocs.append((m.group(3), bool(m.group(1)), len(out)))
            i = m.end()
        elif s.startswith("<(", i) or s.startswith(">(", i):
            j = closing(s, i + 2)
            inner.append(s[i + 2:j - 1])
            word = (word or "") + DYN
            i = j
        elif c in "<>":
            if word is not None and word.isdigit():
                word = None
            end_word()
            m = re.compile(r"[<>]+[&|]?").match(s, i)
            words.append(m.group(0))
            i = m.end()
        elif c == "&" and s.startswith("&>", i):
            end_word()
            i += 1
        elif c in ";|&()\n":
            end_command()
            i += 1
            if c == "\n":
                for mark, dashed, at in heredocs:
                    body = []
                    while i < n:
                        j = s.find("\n", i)
                        j = n if j < 0 else j
                        line, i = s[i:j], min(j + 1, n)
                        if (line.lstrip("\t") if dashed else line) == mark:
                            break
                        body.append(line)
                    if at < len(out):
                        out[at][1] = "\n".join(body)
                heredocs = []
        elif c in " \t\r":
            end_word()
            i += 1
        else:
            word = (word or "") + c
            i += 1
    end_command()
    for text in inner:
        out.extend(commands(text))
    return out


def redirected(words):
    """The words without redirections, and the file on stdin."""
    out, stdin, i = [], None, 0
    while i < len(words):
        if re.fullmatch(r"[<>]+[&|]?", words[i]):
            if words[i] == "<" and i + 1 < len(words):
                stdin = words[i + 1]
            elif words[i] == "<<<" and i + 1 < len(words):
                stdin = "\1" + words[i + 1]
            i += 2
        else:
            out.append(words[i])
            i += 1
    return out, stdin


def bare(words):
    """The command itself, without assignments and what runs another command."""
    while words:
        w = words[0]
        name = os.path.basename(w)
        if re.match(r"^\w+\+?=", w) or w in WRAPPERS or name in WRAPPERS:
            words = words[1:]
            while words and name in ("sudo", "nice", "stdbuf", "caffeinate", "command", "exec", "time") and words[0].startswith("-"):
                words = words[1:]
        elif name in ("env", "xargs", "timeout", "gtimeout"):
            words = words[1:]
            valued = {"env": ("-u", "-C", "-S"), "xargs": ("-n", "-I", "-P", "-L", "-d", "-a", "-s", "-E"), "timeout": ("-s", "-k"), "gtimeout": ("-s", "-k")}[name]
            while words and (words[0].startswith("-") or re.match(r"^\w+=", words[0])):
                if words[0] == "-S" and len(words) > 1:
                    return words[1].split() + words[2:]
                words = words[2:] if words[0] in valued else words[1:]
            if name.endswith("timeout"):
                words = words[1:]
        elif name == "find" and any(x in words for x in ("-exec", "-execdir", "-ok")):
            words = words[min(words.index(x) for x in ("-exec", "-execdir", "-ok") if x in words) + 1:]
        else:
            return words
    return words


def read(path, cwd):
    try:
        with open(os.path.join(cwd, os.path.expanduser(path)), encoding="utf-8", errors="replace") as f:
            return f.read(1_000_000)
    except OSError:
        return None


def git(cwd, *args):
    try:
        r = subprocess.run(["git", "-C", cwd, *args], capture_output=True, text=True, timeout=5)
        return r.stdout.strip() if r.returncode == 0 else ""
    except (OSError, subprocess.SubprocessError):
        return ""


def protected():
    repo = os.environ.get("LO_REPO") or "."
    head = git(repo, "symbolic-ref", "-q", "--short", "refs/remotes/origin/HEAD")
    return {os.environ.get("LO_BASE") or "dev"} | ({head.split("/", 1)[-1]} if head else {"main", "master"})


def in_repo(cwd):
    """Is cwd in LO_REPO? A place nobody can read counts as one."""
    ask = ("rev-parse", "--path-format=absolute", "--git-common-dir")
    here = git(cwd, *ask) if DYN not in cwd else ""
    return not here or here == git(os.environ.get("LO_REPO") or ".", *ask)


def gh(words, cwd, stdin, heredoc):
    args, i = [], 1
    while i < len(words):  # the repository can be named before the subcommand
        if words[i] in ("-R", "--repo", "--hostname"):
            i += 2
        elif re.match(r"^(-R.|--repo=|--hostname=)", words[i]):
            i += 1
        else:
            args.append(words[i])
            i += 1
    if not args:
        return False
    if DYN in args[0] or (args[0] == "pr" and len(args) > 1 and DYN in args[1]):
        return "write the gh command out: what it does cannot be seen"
    if args[:2] == ["pr", "merge"]:
        return True
    if args[0] == "alias":
        return "merge" in " ".join(args)
    if args[0] != "api":
        return False
    method, fields, path, texts, i = "", False, "", [], 1
    while i < len(args):
        a, value = args[i], None
        m = re.match(r"^(--method|--field|--raw-field|--input|--header|--jq|--template|--preview|--cache)=(.*)$", a, re.S)
        if m:
            a, value = m.group(1), m.group(2)
        elif re.match(r"^-[XfFHqtp].", a):
            a, value = a[:2], a[2:].lstrip("=")
        elif a in ("-X", "-f", "-F", "-H", "-q", "-t", "-p", "--method", "--field", "--raw-field", "--input", "--header", "--jq", "--template", "--preview", "--cache"):
            i += 1
            value = args[i] if i < len(args) else ""
        if a in ("-X", "--method"):
            method = value.upper()
        elif a in ("-f", "-F", "--field", "--raw-field"):
            fields = True
            key, _, v = value.partition("=")
            texts.append((v[1:], True) if v.startswith("@") and a in ("-F", "--field") else (value if key != "query" or v != DYN else DYN, False))
        elif a == "--input":
            fields = True
            texts.append((value, True))
        elif value is None and not a.startswith("-") and not path:
            path = a
        i += 1
    writes = (method or ("POST" if fields else "GET")) != "GET"
    if writes and re.search(r"/pulls/[^/]+/merge/?$|/merges/?$|/merge-upstream/?$", path):
        return True
    if writes and re.search(r"/git/refs/?($|heads/)|/contents/", path):
        text = path + " ".join(t for t, f in texts if not f)
        return DYN in text or any(re.search(r"(heads/|branch=)" + re.escape(b) + r"$|heads/" + re.escape(b) + r"(\s|$)", x) for b in protected() for x in [path, *(t for t, f in texts)]) \
            or ("/contents/" in path and "branch=" not in text)
    if path.strip("/") == "graphql":
        for text, is_file in texts:
            if is_file:
                if text == "-":
                    text = heredoc or (stdin[1:] if (stdin or "").startswith("\1") else read(stdin, cwd) if stdin else None)
                else:
                    text = read(text, cwd)
            if text is None or text == DYN:
                return "put the GraphQL query in the command itself: this one cannot be seen"
            if API_WORDS.search(text):
                return True
        return False
    return DYN in path and writes and "write the path of the gh api call out: what it does cannot be seen"


def pushes(words, cwd):
    i = 1
    while i < len(words) and words[i].startswith("-"):
        if words[i] == "-C" and i + 1 < len(words):
            cwd = os.path.join(cwd, os.path.expanduser(words[i + 1]))
        i += 2 if words[i] in ("-C", "-c", "--git-dir", "--work-tree", "--namespace") else 1
    if words[i:i + 1] != ["push"]:
        return False
    args, flags, i = [], [], i + 1
    while i < len(words):
        if words[i].startswith("-"):
            flags.append(words[i])
            i += 2 if words[i] in ("-o", "--push-option", "--receive-pack", "--repo") else 1
        else:
            args.append(words[i])
            i += 1
    if "--dry-run" in flags or "-n" in flags or not in_repo(cwd):
        return False
    if any(f in ("--all", "--mirror", "--branches") for f in flags):
        return True
    names = protected()
    refs = args[1:] or ["HEAD"]
    for ref in refs:
        dst = ref.lstrip("+").split(":")[-1]
        if dst in ("HEAD", "@", ""):
            dst = git(cwd, "branch", "--show-current") if DYN not in cwd else ""
        if re.sub(r"^refs/heads/", "", dst) in names:
            return True
    return False


def refused(text, cwd, mode, depth=0):
    """Why text may not run, True for a merge, or False."""
    if depth > 5:
        return "too many shells inside each other"
    for words, heredoc in commands(text):
        words, stdin = redirected(words)
        words = bare(words)
        if not words:
            continue
        name = os.path.basename(words[0])
        why = False
        if name == "cd":
            cwd = os.path.join(cwd, os.path.expanduser(words[1] if len(words) > 1 else "~"))
        elif name == "gh" or (DYN in words[0] and "merge" in words[1:4]):
            why = gh(["gh", *words[1:]], cwd, stdin, heredoc)
        elif name == "git":
            why = pushes(words, cwd)
        elif name == "set-merge-order.sh" or (name == "lo-merge.sh" and mode == "agent"):
            why = True
        elif name == "eval":
            why = refused(" ".join(words[1:]), cwd, mode, depth + 1)
        elif name in SHELLS or name in ("source", "."):
            rest = words[1:]
            if name in SHELLS and any(re.match(r"^-[a-z]*c$", w) for w in rest):
                at = next(k for k, w in enumerate(rest) if re.match(r"^-[a-z]*c$", w))
                why = refused(rest[at + 1] if at + 1 < len(rest) else "", cwd, mode, depth + 1)
            else:
                rest = [w for w in rest if not w.startswith("-")]
                if rest:
                    script = os.path.basename(rest[0])
                    why = script == "set-merge-order.sh" or (script == "lo-merge.sh" and mode == "agent")
                else:
                    body = heredoc or (stdin[1:] if (stdin or "").startswith("\1") else read(stdin, cwd) if stdin else "")
                    why = refused(body or "", cwd, mode, depth + 1)
        elif name in ("curl", "wget"):
            line = " ".join(words)
            why = "api.github.com" in line and bool(re.search(r"/pulls/[^/ ]+/merge\b|/merges\b", line) or API_WORDS.search(line)) \
                and bool(re.search(r"(^| )(-X ?|--request[ =]|--method[ =])(PUT|POST)|(^| )(-d|--data|--json|--post)", line))
        elif name == "agent-codemode":
            tool = next((w for w in words[1:] if re.match(r"^slack_", w)), "")
            if tool and not SLACK_READ.match(tool) and os.environ.get("LO_SLACK_POST") != "1":
                why = "SLACK"
            elif any(re.fullmatch(r"(?i)merge_?pull_?request|enable_?pull_?request_?auto_?merge", w) for w in words[1:]):
                why = True
        if why:
            return why
    return False


def main():
    mode = sys.argv[1]
    call = json.load(sys.stdin)
    tool, why = call.get("tool_name") or "", False
    if re.search(r"(?i)^mcp__.*__(merge_?pull_?request|enable_?pull_?request_?auto_?merge)$", tool):
        why = True
    elif re.match(r"(?i)^mcp__.*__slack_", tool):
        if not SLACK_READ.match(tool.rsplit("__", 1)[1]) and os.environ.get("LO_SLACK_POST") != "1":
            why = "SLACK"
    elif tool == "Bash":
        text = (call.get("tool_input") or {}).get("command") or ""
        try:
            why = refused(text, call.get("cwd") or os.getcwd(), mode)
        except Unreadable:
            why = bool(re.search(r"merge", text)) and "this command cannot be read, and it holds \"merge\""
    if not why:
        return 0
    if why == "SLACK":
        print("Posting in Slack is off: LO_SLACK_POST is not 1. Put the text in the report for the user of the session.", file=sys.stderr)
    elif mode == "loop":
        print("The watchloop merges only with lo-merge.sh: record the order, then `lo-merge.sh run <PR#>`." + ("" if why is True else f" ({why})"), file=sys.stderr)
    else:
        print("No agent merges, or pushes to the base branch or the default branch. Push your own branch and open a pull request." + ("" if why is True else f" ({why})"), file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
