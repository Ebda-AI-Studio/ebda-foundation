#!/usr/bin/env python3
"""lib/rules-source.py - who may change the ONE rule source, in one place (ONE-TRUTH-1222).

Two callers, one test ("the changed lines carry a decision id that DECISIONS.md defines"):
  hook                 PreToolUse payload on stdin (hooks/protect-global-rules.sh). Exit 0 allow, 2 deny + reason on stderr.
  record <ID>          store hash + id + a copy of ~/.claude/CLAUDE.md after an approved change (agents-sync-check.sh --record).
  check                compare the file with the record. Exit 0 same, 1 changed outside the record, 3 no record yet,
                       2 cannot tell (record gone or damaged, file unreadable, crash).
Shared by the renderers (sync-agents-md.sh, render-rules-block.sh), so that no agent ever gets an empty or half rule file:
  complete <FILE>      exit 2 + the reason when FILE is not a whole rule source (size, sections 1 to 4, final newline). A cut at a
                       line end inside the last section is not seen here; `check` reports it as a change.
  put <NEW> <TARGET>   replace TARGET in one step (temp file beside it, then rename); on any error TARGET stays as it was.
                       Refused (2) when TARGET is ~/.claude/CLAUDE.md itself, also through a symlink or hard link.

The id test proves that a decision with that id EXISTS, not that it approves this exact text: an agent that quotes an unrelated
id passes. The reader of DECISIONS.md is still the owner. Env: HOME, OS_DECISIONS_FILE (private path, from the per-machine env file).
"""
import datetime
import hashlib
import json
import os
import re
import sys
import tempfile
from collections import Counter

HOME = os.path.expanduser("~")
SOURCE = os.path.join(HOME, ".claude", "CLAUDE.md")
SOUL = os.path.join(HOME, ".hermes", "SOUL.md")
COPIES = [os.path.join(HOME, "AGENTS.md"), os.path.join(HOME, ".codex", "AGENTS.md")]
STORE = os.path.join(HOME, ".claude", "rules-source")
ID = re.compile(r"\b[A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*-[A-Z]*\d+[A-Z0-9]*\b")


class Closed(Exception):
    """Something needed for the decision cannot be read: refuse."""


def read(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def defined_ids():
    """Ids that DECISIONS.md DEFINES: the head of a bullet or heading, before its first '(' or ':'. A mention in prose is not one."""
    path = os.environ.get("OS_DECISIONS_FILE", "")
    if not path:
        raise Closed("OS_DECISIONS_FILE is not set (per-machine env file)")
    try:
        text = read(path)
    except (OSError, UnicodeDecodeError) as e:
        raise Closed("the decisions log cannot be read (%s)" % (getattr(e, "strerror", None) or e))
    out = set()
    for line in text.splitlines():
        m = re.match(r"\s*(?:[-*]|#+)\s+(.*)", line)
        if m:
            out.update(ID.findall(re.split(r"[(:]", m.group(1), maxsplit=1)[0]))
    if not out:
        raise Closed("the decisions log defines no id")
    return out


def changed_ids(old, new):
    """Ids on lines that are in the new text and not in the old one."""
    added = Counter(new.splitlines()) - Counter(old.splitlines())
    return {i for line in added for i in ID.findall(line)}


def approved_ids(old, new):
    return changed_ids(old, new) & defined_ids()


def same(a, b):
    try:
        if os.path.samefile(a, b):
            return True
    except OSError:
        pass
    return os.path.realpath(a).casefold() == os.path.realpath(b).casefold()  # the Mac disk ignores case


def after(tool, ti, old):
    """The file's text once the tool has run."""
    if tool == "Write":
        return str(ti.get("content", ""))
    edits = ti.get("edits") if tool == "MultiEdit" else [ti]
    if not isinstance(edits, list) or not edits:
        raise Closed("the edit has no readable old/new text")
    text = old
    for e in edits:
        a, b = str(e.get("old_string", "")), str(e.get("new_string", ""))
        if a and a not in text:
            raise Closed("old_string is not in the file, so the result is unknown (read the file again)")
        text = (text.replace(a, b) if e.get("replace_all") else text.replace(a, b, 1)) if a else b + text
    return text


def soul_block(text):
    m = re.search(r"<!-- ONE-WAY:BEGIN.*?(?:<!-- ONE-WAY:END -->|\Z)", text, re.S)
    return m.group(0) if m else ""


def decide(d):
    """-> None to allow, or the reason to deny."""
    tool, ti = d.get("tool_name"), d.get("tool_input") or {}
    if tool not in ("Edit", "Write", "MultiEdit"):
        return None
    path = os.path.expanduser(str(ti.get("file_path") or ""))
    if not path:
        return None
    path = os.path.join(str(d.get("cwd") or os.getcwd()), path)
    if any(same(path, c) for c in COPIES):
        return ("%s is GENERATED from ~/.claude/CLAUDE.md; an edit here is lost at the next render.\n"
                "  Change the source (on the owner's recorded word), then run: agents-sync-check.sh --apply" % path)
    is_soul, is_source = same(path, SOUL), same(path, SOURCE)
    if not is_soul and not is_source:
        return None
    try:
        old = read(path) if os.path.exists(path) else ""
    except (OSError, UnicodeDecodeError) as e:
        raise Closed("%s cannot be read (%s)" % (path, e))
    new = after(tool, ti, old)
    if new == old:
        return None
    if is_soul:
        if soul_block(old) == soul_block(new):
            return None
        return ("the ONE-WAY block in %s is GENERATED from ~/.claude/CLAUDE.md (the persona text around it may be edited).\n"
                "  Change the source (on the owner's recorded word), then run: agents-sync-check.sh --apply" % path)
    if approved_ids(old, new):
        return None
    found = ", ".join(sorted(changed_ids(old, new))) or "none"
    return ("~/.claude/CLAUDE.md is the one source of truth and changes only on the owner's recorded word.\n"
            "  The changed lines must carry a decision id that DECISIONS.md defines (ids on them now: %s).\n"
            "  Record the decision first, cite its id in the new text, then: agents-sync-check.sh --record <ID> --apply" % found)


def hook():
    raw = sys.stdin.read()
    try:
        d = json.loads(raw)
        if not isinstance(d, dict):
            raise ValueError("not an object")
    except ValueError:
        if re.search(r"(?:CLAUDE|AGENTS|SOUL)\.md", raw, re.I):
            print("[protect-global-rules] Denied: unreadable payload that names a rule file.", file=sys.stderr)
            return 2
        return 0
    try:
        reason = decide(d)
    except Closed as e:
        reason = "%s. Failing closed." % e
    if reason:
        print("[protect-global-rules] Denied: " + reason, file=sys.stderr)
        return 2
    return 0


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def problems(text):
    """Why this text is not a complete rule source; [] = complete. An empty or cut-off source must never reach another agent."""
    out = []
    size, least = len(text.encode("utf-8")), int(os.environ.get("RULES_SOURCE_MIN", "4000"))
    if size < least:
        out.append("only %d bytes (at least %d expected)" % (size, least))
    if [n for n in re.findall(r"^## (\d+)\. ", text, re.M)][:4] != ["1", "2", "3", "4"]:
        out.append("the sections ## 1. to ## 4. are not all there, in order")
    if not text.endswith("\n"):
        out.append("no newline at the end (cut off?)")
    return out


def put(text, target):
    """Replace target in one step: a reader sees the old file or the new one, and any error leaves the old one."""
    if same(target, SOURCE):  # its own name, a symlink or a hard link: the generated text must never land in the source
        raise Closed("%s is the source itself (%s); nothing written" % (target, SOURCE))
    target = os.path.realpath(target)
    os.makedirs(os.path.dirname(target), exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".rules-", dir=os.path.dirname(target))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, os.stat(target).st_mode & 0o777 if os.path.exists(target) else 0o644)
        os.replace(tmp, target)
    except BaseException:
        os.unlink(tmp)
        raise


def record(want):
    new = read(SOURCE)
    bad = problems(new)
    if bad:
        print("rules-source: the source is not complete: %s; nothing recorded" % "; ".join(bad), file=sys.stderr)
        return 1
    copy = os.path.join(STORE, "source.recorded")
    first = not os.path.exists(copy)
    old = "" if first else read(copy)
    if want not in defined_ids():
        print("rules-source: %s is not defined in DECISIONS.md; nothing recorded" % want, file=sys.stderr)
        return 1
    if new != old and want not in changed_ids(old, new):
        print("rules-source: %s is on none of the lines that changed since the last record; nothing recorded" % want, file=sys.stderr)
        return 1
    for name, text in (("source.recorded", new), ("record", "%s\t%s\t%s\n" % (digest(new), want, datetime.date.today().isoformat()))):
        put(text, os.path.join(STORE, name))
    print("rules-source: recorded %s under %s%s" % (digest(new)[:12], want, " (first record)" if first else ""))
    return 0


def check():
    rec = os.path.join(STORE, "record")
    if not os.path.exists(rec):
        if os.path.exists(os.path.join(STORE, "source.recorded")):
            raise Closed("the record is gone although its saved copy is there (%s): compare the source with that copy, then "
                         "agents-sync-check.sh --record <ID> on the owner's word" % STORE)
        print("no record yet: the owner's session runs agents-sync-check.sh --record <ID> once")
        return 3
    try:
        want, rid, day = read(rec).strip().split("\t")
    except ValueError:
        raise Closed("the record is damaged: %s" % rec)
    if digest(read(SOURCE)) == want:
        print("unchanged since %s (%s)" % (day, rid))
        return 0
    print("CHANGED since the record of %s (%s) and not recorded. On the owner's word: agents-sync-check.sh --record <ID>; "
          "otherwise compare with ~/.claude/rules-source/source.recorded" % (day, rid))
    return 1


def main(argv):
    try:
        if argv == ["hook"]:
            return hook()
        if argv == ["check"]:
            return check()
        if len(argv) == 2 and argv[0] == "record":
            return record(argv[1])
        if len(argv) == 2 and argv[0] == "complete":
            bad = problems(read(argv[1]))
            if bad:
                print("the rule source is not complete: " + "; ".join(bad), file=sys.stderr)
            return 2 if bad else 0
        if len(argv) == 3 and argv[0] == "put":
            text = read(argv[1])
            if not text.strip():
                raise Closed("refusing to write an empty file to %s" % argv[2])
            put(text, argv[2])
            return 0
    except (Closed, OSError, UnicodeDecodeError) as e:
        print("rules-source: %s" % e, file=sys.stderr)
        return 2
    except Exception as e:  # python's own exit code for a crash is 1, which means "changed" / "refused" here
        print("rules-source: unexpected %s: %s" % (type(e).__name__, e), file=sys.stderr)
        return 2
    print("usage: rules-source.py hook | check | record <ID> | complete <FILE> | put <NEW> <TARGET>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
