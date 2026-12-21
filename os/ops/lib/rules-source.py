#!/usr/bin/env python3
"""lib/rules-source.py - who may change the ONE rule source, in one place (ONE-TRUTH-1222).

Two callers, one test ("the changed lines carry a decision id that DECISIONS.md defines"):
  hook                 PreToolUse payload on stdin (hooks/protect-global-rules.sh). Exit 0 allow, 2 deny + reason on stderr.
  record <ID>          store hash + id + a copy of ~/.claude/CLAUDE.md after an approved change (agents-sync-check.sh --record).
  check                compare the file with the record. Exit 0 same, 1 changed outside the record, 3 no record yet.

The id test proves that a decision with that id EXISTS, not that it approves this exact text: an agent that quotes an unrelated
id passes. The reader of DECISIONS.md is still the owner. Env: HOME, OS_DECISIONS_FILE (private path, from the per-machine env file).
"""
import datetime
import hashlib
import json
import os
import re
import sys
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


def record(want):
    new = read(SOURCE)
    copy = os.path.join(STORE, "source.recorded")
    first = not os.path.exists(copy)
    old = "" if first else read(copy)
    if want not in defined_ids():
        print("rules-source: %s is not defined in DECISIONS.md; nothing recorded" % want, file=sys.stderr)
        return 1
    if new != old and want not in changed_ids(old, new):
        print("rules-source: %s is on none of the lines that changed since the last record; nothing recorded" % want, file=sys.stderr)
        return 1
    os.makedirs(STORE, exist_ok=True)
    for name, text in (("source.recorded", new), ("record", "%s\t%s\t%s\n" % (digest(new), want, datetime.date.today().isoformat()))):
        tmp = os.path.join(STORE, name + ".tmp")
        with open(tmp, "w", encoding="utf-8") as fh:
            fh.write(text)
        os.replace(tmp, os.path.join(STORE, name))
    print("rules-source: recorded %s under %s%s" % (digest(new)[:12], want, " (first record)" if first else ""))
    return 0


def check():
    rec = os.path.join(STORE, "record")
    if not os.path.exists(rec):
        print("no record yet: the owner's session runs agents-sync-check.sh --record <ID> once")
        return 3
    try:
        want, rid, day = read(rec).strip().split("\t")
    except ValueError:
        print("the record is damaged: %s" % rec)
        return 1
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
    except (Closed, OSError, UnicodeDecodeError) as e:
        print("rules-source: %s" % e, file=sys.stderr)
        return 2
    print("usage: rules-source.py hook | check | record <ID>", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
