#!/usr/bin/env python3
"""rules-contradiction-check.py - no lower file may set a different value for a rule of the ONE source (ONE-TRUTH-1222).

Source of truth: ~/.claude/CLAUDE.md. The values are READ from it on every run (the POLICY block plus three prose lines), never
typed here: when the owner changes a value, this check follows. Scanned, read-only:
  - CLAUDE.md / AGENTS.md under $OS_PROJECTS_DIR (worktrees, dependencies, build output and fixtures are pruned)
  - memory feedback*.md and MEMORY*.md, skills */SKILL.md, agents, commands
  - the cap defaults that scripts use: ~/.claude/os.env and its installed readers, and the same files plus rules.yaml in $OS_HOME
  - ~/.hermes/SOUL.md outside its generated ONE-WAY block, and the source file itself (it must agree with its own POLICY block)

Rules (key in the source -> what counts as a conflict):
  builder-cap   team.builders     a limit on builders/agents with another value
  verifier-cap  team.verifiers    a fixed number of verifiers with another value
  pr-cap        pr.softcap        a cap on open PRs with another value
  merge-route   "merge ONLY via"  an instruction to merge with `gh pr merge` / an admin merge
  runners       "CI runs on ..."  a blanket statement for the other kind of runner (primary org and user-level files only)
  ask           ask.<class>       "without asking" for a class that asks; "ask before every ..." when ask.other=default
  stamp-carry   "stamp carrying"  a stamp that carries to a new head while the source says it does not (or the reverse)

Tuned for FEW FALSE POSITIVES: only normative wording next to the noun counts. Counts in a story ("21 PRs merged"), other caps
(bytes, a daemon's daily cap), negated or superseded text and lines that cite the deciding id are not hits. It therefore MISSES
rules stated in other words; a clean run is not proof that no conflict exists.

A true repo-specific override carries a marker on the same line or the line above, with a reason:
  <!-- rules-allow merge-route: owner asked for it on this repo, DEC-ID -->
A marker without a reason (under 10 characters) does not count. Allowed lines are still listed.

Usage: rules-contradiction-check.py [--files F ...]   (--files scans only those, for tests and one-off checks)
Exit: 0 clean, 1 contradiction found, 2 cannot check (source missing, or a value it must read is gone from the source).
Env: RCC_HOME (default $HOME), OS_PROJECTS_DIR, OS_ORG, OS_HOME (the foundation checkout)
"""
import hashlib
import os
import re
import stat
import sys

I = re.IGNORECASE
WORDS = {"one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10}
NUM = r"(\d+|" + "|".join(WORDS) + r")\b(?!\.\d)"
LIMIT = (r"(?:\bup to|\bmax(?:imum)?(?: of)?|\bat most|\b(?:no|never|not) more than|\bnever >|≤|<=|"
         r"\bcap(?:ped)?(?: at| of| is|:)?|\blimit(?:ed)?(?: to| of| is|:)?)\s*~?")
ADJ = r"(?:(?:concurrent|parallel|simultaneous|background|sonnet|opus|haiku|browser|evidence|active|running)[ -]+)*"
AGENT = r"(?:sub-?agents?|agents?|builders?|fixers?)\b"
HISTORY = re.compile(r"supersed|no longer|lifted|used to |retired|~~|old rule", I)
NEGATED = re.compile(r"\b(?:never|not|don.t|doesn.t|cannot|can.t|no|instead of|refus\w*|den(?:y|ies)|block\w*|without)\b[^.;]*$", I)
ID = re.compile(r"\b[A-Z][A-Z0-9]*(?:-[A-Z0-9]+)*-[A-Z]*\d+[A-Z0-9]*\b")
MARK = re.compile(r"rules-allow\s+([a-z-]+)\s*:\s*(.*?)\s*(?:-->|$)")
PRUNE = {"node_modules", ".git", "_worktrees", "worktrees", "graphify-out", ".open-next", ".next", "dist", "build", "out", "vendor",
         "fixtures", "__fixtures__", "_bootstrap", "_scoped", ".handoff", ".venv", "venv", "coverage", ".wrangler", ".turbo", "history"}
CLASS_WORDS = {"money": r"money|refunds?|payments?|payouts?", "design": r"designs?|visual", "legal": r"legal|contracts?",
               "irreversible": r"irreversible|destructive|deletes?|deletions?"}


def num(s):
    return WORDS.get(s.lower()) or int(s)


def read(path):
    with open(path, encoding="utf-8", errors="replace") as fh:
        return fh.read().splitlines()


def clean(line):
    """The line without ids, dates, PR numbers, link targets and emphasis, so their digits never look like a value."""
    s = re.sub(r"\]\([^)]*\)", "]", line)
    s = re.sub(r"\[\[[^\]]*\]\]", "", s)
    s = ID.sub("", s)
    s = re.sub(r"\b\d{4}-\d\d-\d\d\b|\b\d\d-\d\d\b|#\d+", "", s)
    s = re.sub(r"[*`]", "", s)
    s = re.sub(r"\(\s*\)", "", s)
    return re.sub(r"\s+", " ", s)


class Source:
    """The values the source file states now, each with the line that states it."""

    def __init__(self, path):
        self.lines = read(path)
        self.policy, self.at, self.lost = {}, {}, []
        on = False
        for n, l in enumerate(self.lines, 1):
            if "POLICY:BEGIN" in l:
                on = True
            elif "POLICY:END" in l:
                on = False
            elif on:
                m = re.match(r"\s*([A-Za-z0-9_.-]+)=([^#\s]*)", l)
                if m:
                    self.policy[m.group(1)] = m.group(2)
                    self.at[m.group(1)] = n
        self.builders = self.cap("team.builders")
        self.verifiers = self.cap("team.verifiers")
        self.prs = self.cap("pr.softcap")
        if "ask.other" not in self.policy:
            self.lost.append("ask.other")
        self.merge = self.prose("merge-route", [(r"merge ONLY via", "gate")])
        self.runners = self.prose("runners", [(r"CI runs on GitHub-hosted", "hosted"), (r"CI runs on (?:the )?(?:self-hosted|Mac)", "self")])
        self.stamp = self.prose("stamp-carry", [(r"stamp carrying is OFF", "off"), (r"stamp carrying is ON|stamp carries over", "on")])

    def cap(self, key):
        """None = no cap, an int = the cap, False = the source no longer states it (the rule cannot be checked)."""
        v = self.policy.get(key, "")
        if v == "nocap":
            return None
        if v.isdigit():
            return int(v)
        self.lost.append(key)
        return False

    def prose(self, rule, anchors):
        for n, l in enumerate(self.lines, 1):
            for rx, val in anchors:
                if re.search(rx, l, I):
                    self.at[rule] = n
                    return val
        self.lost.append(rule)
        return False

    def ids(self, *keys):
        """Decision ids behind a value: a line that cites one already knows the current rule."""
        return {i for k in keys if k in self.at for i in ID.findall(self.lines[self.at[k] - 1])}


def differs(value, cap):
    if cap is False:
        return False
    if cap is None:
        return value < 1000  # OS_OPEN_PR_CAP=1000 is how scripts spell "no cap"
    return value != cap


def capped(text, patterns, cap):
    for rx in patterns:
        for m in re.finditer(rx, text, I):
            if differs(num(m.group(1)), cap):
                yield m


def builder_hits(t, src):
    pats = [LIMIT + NUM + r"(?:-\d+)?\s+" + ADJ + AGENT,
            r"\bbuilders?\b[^.;|]{0,25}?(?:\bup to|\bmax|≤|\bat most)\s*" + NUM + r"(?!\s*(?:min|h\b|s\b|%|lines|files|PRs?|rounds|days|[KM]B|(?:\w+ ){0,2}runs))",
            NUM + r"\s+" + ADJ + r"builders?\s*\+\s*" + NUM.replace("(", "(?:", 1) + r"\s+" + ADJ + r"verifiers?"]
    for m in capped(t, pats, src.builders):
        near = t[max(0, m.start() - 40):m.end() + 40]
        if num(m.group(1)) == 1 and re.search(r"chrome|browser|same file|\bper\b|on a repo", near, I):
            continue  # one agent at a time in the signed-in browser / per piece of work is the source's own rule
        if "claude -p" in near:
            continue  # a separate, real limit in the source
        yield m


def verifier_hits(t, src):
    v = ADJ + r"verifiers?\b"
    pats = [LIMIT + NUM + r"\s+" + v, r"\brun " + NUM + r"\s+" + v, r"\bbuilders?\s*\+\s*" + NUM + r"\s+" + v,
            r", " + NUM + r"\s+verifiers?(?=,)", r"\b(1|one) browser verifier \(the only"]
    return capped(t, pats, src.verifiers)


def pr_hits(t, src):
    pats = [r"\bopen[- ]PR caps?\b[^\d]{0,14}?(\d+)\b(?!\s*%)", LIMIT + NUM + r"\s+(?:(?:open|non-draft|draft)\s+)+PRs?\b",
            r"OS_OPEN_PR_CAP(?::[-=]|=)[\"']?(\d+)"]
    if re.search(r"\bPRs?\b", t):
        pats.append(r"\bsoft cap(?: of| is|:)?\s*(\d+)\b(?!\.\d|\s*(?:[KM]?B\b|bytes|lines|%))")
    for m in capped(t, pats, src.prs):
        yield m
    if src.prs is None:
        for m in re.finditer(r"\bcap (?:the )?open PRs? (?:to|at)\b|\bopen PRs? (?:are|is) capped\b", t, I):
            yield m


def merge_hits(t, src):
    if src.merge != "gate":
        return
    pats = [r"^\s*(?:[-*>$]\s+|\d+\.\s+)*gh pr merge(?:\s+(?:-|\d|<|\$|\")\S*)*\s*(?:$|[#&|;\\])", r"\b(?:use|run|with|via|then)\s+gh pr merge\b",
            r"\badmin[- ]merg(?:e|es|ing)\b(?! is\b)[^.;]{0,30}gh pr merge\b", r"\b(?:may|can|should)\b(?: \w+){0,2} admin-merged?\b"]
    for rx in pats:
        for m in re.finditer(rx, t, I):
            if not NEGATED.search(t[max(0, m.start() - 60):m.start()]):
                yield m


def runner_hits(t, src):
    if re.search(r"\bprivate\b", t, I):
        return  # the source keeps private repos on their own runners
    if src.runners == "hosted":
        rx = (r"\bnever (?:use |run (?:CI |jobs )?on )?(?:the )?GitHub[- ]hosted runners?\b|\ball (?:CI|jobs) (?:runs? |goes |go )?(?:on|to) (?:the )?(?:\w+ )?(?:self-hosted|Mac runners?)\b|"
              r"\bCI = native Mac runners\b|\bEbda CI (?:runs|=)[^.;]{0,20}\b(?:Mac|self-hosted)\b")
    elif src.runners == "self":
        rx = r"\bCI runs on (?:free )?GitHub[- ]hosted\b"
    else:
        return
    for m in re.finditer(rx, t, I):
        yield m


def ask_hits(t, src):
    for cls, words in CLASS_WORDS.items():
        if src.policy.get("ask." + cls) != "ahmad":
            continue
        # the empty group named after the class tells scan() which line of the source is broken
        rx = (r"(?:(?:\bno need to ask|\b(?:don.t|do not|never) ask)\b[^.;]{0,40}\b(?:" + words + r")\b(?!\s+questions)|"
              r"\b(?:" + words + r")\b[^.;]{0,30}\b(?:without asking|no need to ask)\b)(?P<" + cls + ">)")
        for m in re.finditer(rx, t, I):
            if re.search(r"\btest\b", m.group(0), I):
                continue  # a refund or delete of test data is not the owner's money
            if not NEGATED.search(t[max(0, m.start() - 60):m.start()]):
                yield m
    if src.policy.get("ask.other") == "default":
        special = "|".join(CLASS_WORDS.values())
        for m in re.finditer(r"\bask Ahmad (?:first )?(?:for approval )?(?:before|about) (?:every|each|any|all)\w*\b(?! (?:" + special + r"))", t, I):
            if not NEGATED.search(t[max(0, m.start() - 60):m.start()]):
                yield m


def stamp_hits(t, src):
    if src.stamp == "off":
        for m in re.finditer(r"\bstamps? (?:also )?(?:carr(?:y|ies)|survives?)\b(?!-)|\bcarry (?:the |a |its )?stamps?\b(?!-)", t, I):
            if not NEGATED.search(t[max(0, m.start() - 60):m.start()]) and not re.search(r"\boff\b", t[m.end():m.end() + 60], I):
                yield m
    elif src.stamp == "on":
        for m in re.finditer(r"\bstamp carrying is OFF\b|\bstamps? (?:never|do(?:es)? not) carr(?:y|ies)\b", t, I):
            yield m


# rule -> (finder, keys in the source whose line and ids explain the value)
RULES = {
    "builder-cap": (builder_hits, ("team.builders",)),
    "verifier-cap": (verifier_hits, ("team.verifiers",)),
    "pr-cap": (pr_hits, ("pr.softcap", "ask.pr-cap")),
    "merge-route": (merge_hits, ("merge-route",)),
    "runners": (runner_hits, ("runners",)),
    "ask": (ask_hits, ("ask.other",)),
    "stamp-carry": (stamp_hits, ("stamp-carry",)),
}


def scan(lines, src, skip=(), cited_ok=True):
    """-> [(line number, rule, allow reason or None, note, the words around the match, line of the source it breaks)]"""
    out = []
    for n, raw in enumerate(lines, 1):
        if len(raw) < 8:
            continue
        t = clean(raw)
        for rule, (find, keys) in RULES.items():
            if rule in skip:
                continue
            hit = next((m for m in find(t, src) if not HISTORY.search(t[max(0, m.start() - 80):m.end() + 80])), None)
            if hit is None:
                continue
            if cited_ok and keys[0] not in ("merge-route", "runners", "stamp-carry") and src.ids(*keys) & set(ID.findall(raw)):
                continue
            note, reason = "", None
            for cand in (raw, lines[n - 2] if n > 1 else ""):
                for mk in MARK.finditer(cand):
                    if mk.group(1) != rule:
                        continue
                    if len(mk.group(2)) >= 10:
                        reason = mk.group(2)
                    else:
                        note = " (its rules-allow marker has no reason)"
            lo = max(0, hit.start() - 60)
            quote = ("..." if lo else "") + t[lo:hit.end() + 60].strip() + ("..." if hit.end() + 60 < len(t) else "")
            key = "ask." + hit.lastgroup if hit.lastgroup else next(k for k in keys if k in src.at)
            out.append((n, rule, reason, note, quote, src.at[key]))
    return out


def soul_outside_block(lines):
    out, inside = [], False
    for l in lines:
        if "<!-- ONE-WAY:BEGIN" in l:
            inside = True
        out.append("" if inside else l)
        if "<!-- ONE-WAY:END" in l:
            inside = False
    return out


def walk(top, want, maxdepth=6, onerror=None):
    base = top.rstrip("/").count("/")
    for d, dirs, files in os.walk(top, onerror=onerror):
        dirs[:] = [] if d.count("/") - base >= maxdepth else sorted(x for x in dirs if x not in PRUNE and not x.startswith("_retired"))
        for f in sorted(files):
            if want(f):
                yield os.path.join(d, f)


def listing(folder, onerror=None):
    """The folder's names, sorted. A folder that is not there has none; one that cannot be listed is reported."""
    try:
        return sorted(os.listdir(folder))
    except (FileNotFoundError, NotADirectoryError):
        return []
    except OSError as e:
        if onerror is None:
            raise
        onerror(e)
        return []


def targets(home, projects, fdn, onerror=None):
    """onerror(OSError) hears of every folder that could not be listed: what is under it was not checked."""
    c = os.path.join(home, ".claude")
    yield os.path.join(c, "CLAUDE.md"), "source"
    yield os.path.join(home, ".hermes", "SOUL.md"), "soul"
    if projects:  # set but missing or not a folder: os.walk tells onerror, so it counts as unread
        for p in walk(projects, lambda f: f in ("CLAUDE.md", "AGENTS.md"), onerror=onerror):
            yield p, "project"
    pdir = os.path.join(c, "projects")
    mem = [os.path.join(pdir, d, "memory") for d in listing(pdir, onerror)]
    for m in sorted(mem, key=lambda p: (len(p), p)):  # shortest first: the user-level memory before its per-project copies
        for f in listing(m, onerror):
            if f.endswith(".md") and f.startswith(("feedback", "MEMORY")):
                yield os.path.join(m, f), "user"
    sk = os.path.join(c, "skills")
    for d in listing(sk, onerror):
        yield os.path.join(sk, d, "SKILL.md"), "user"
    for sub in ("agents", "commands"):
        if os.path.isdir(os.path.join(c, sub)):
            for p in walk(os.path.join(c, sub), lambda f: f.endswith(".md"), 3, onerror):
                yield p, "user"
    # defaults that scripts really use: a cap left in one of these holds although every text file is right
    conf = [os.path.join(c, "os.env"), os.path.join(c, "scripts", "lib", "os-config.sh"), os.path.join(c, "scripts", "new-task-worktree.sh")]
    if fdn:
        conf += [os.path.join(fdn, p) for p in ("os/config/os.env", "os/ops/lib/os-config.sh", "os/ops/new-task-worktree.sh", "rules.yaml")]
    for p in conf:
        yield p, "config"


def main(argv):
    if argv and argv[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    if argv and argv[0] != "--files":
        print("rules-contradiction-check: unknown argument %s" % argv[0], file=sys.stderr)
        return 2
    home = os.environ.get("RCC_HOME") or os.path.expanduser("~")
    org = os.environ.get("OS_ORG", "")
    source = os.path.join(home, ".claude", "CLAUDE.md")
    try:
        src = Source(source)
    except OSError as e:
        print("rules-contradiction-check: cannot read the source %s (%s)" % (source, e.strerror), file=sys.stderr)
        return 2
    short = lambda p: "~" + p[len(home):] if p.startswith(home + "/") else p
    closed = []  # folders that could not be listed: counted as unread, never silently left out
    projects = os.environ.get("OS_PROJECTS_DIR", "")
    todo = [(p, "user") for p in argv[1:]] if argv else targets(home, projects, os.environ.get("OS_HOME", ""), closed.append)
    seen, n_files, hits, allowed, unread = set(), 0, 0, 0, 0
    for path, kind in todo:
        real = os.path.realpath(path)
        try:
            if not stat.S_ISREG(os.stat(real).st_mode):
                raise FileNotFoundError(real)
        except (FileNotFoundError, NotADirectoryError):
            if argv:
                print("UNREAD   %s: no such file" % path)
                unread += 1
            continue
        except OSError as e:  # it is there and cannot be reached, e.g. a folder that lists but cannot be entered
            print("UNREAD   %s: %s" % (short(path), e.strerror))
            unread += 1
            continue
        try:
            lines = read(real)
        except OSError as e:
            print("UNREAD   %s: %s" % (short(path), e.strerror))
            unread += 1
            continue
        digest = hashlib.sha256("\n".join(lines).encode("utf-8", "replace")).hexdigest()
        if real in seen or digest in seen:
            continue  # the same file through a link, or a byte-equal copy: report it once
        seen.update((real, digest))
        if lines and "GENERATED by" in lines[0] and "sync-agents-md" in lines[0]:
            continue  # a render of the source; agents-sync-check.sh compares it byte for byte
        n_files += 1
        if kind == "soul":
            lines = soul_outside_block(lines)
        skip = ("runners",) if kind == "project" and (not org or "/%s/" % org not in path) else ()
        if kind == "config":  # caps only, and a comment with the deciding id does not excuse the number next to it
            skip = tuple(r for r in RULES if not r.endswith("-cap"))
        for n, rule, reason, note, text, at in scan(lines, src, skip, kind != "config"):
            if reason:
                allowed += 1
                print("ALLOWED  [%s] %s:%d: %s" % (rule, short(path), n, reason[:120]))
            else:
                hits += 1
                print("CONFLICT [%s] %s:%d: \"%s\"%s -- breaks %s:%d: \"%s\""
                      % (rule, short(path), n, text, note, short(source), at, src.lines[at - 1].strip()[:90]))
    for e in closed:  # filled while the loop above walked the folders
        print("UNREAD   %s: %s" % (short(e.filename or "?"), e.strerror))
        unread += 1
    for key in src.lost:
        print("LOST     %s: the source no longer states this in a form the check can read; update the reader in this script" % key)
    print("rules-contradiction-check: %d files, %d conflict(s), %d allowed, %d value(s) lost, %d unread" % (n_files, hits, allowed, len(src.lost), unread))
    return 2 if src.lost or unread else 1 if hits else 0  # an incomplete check says so, also when it found something


if __name__ == "__main__":
    try:
        code = main(sys.argv[1:])
    except Exception as e:  # python's own exit code for a crash is 1, which means "conflicts found" here
        print("rules-contradiction-check: crashed: %s: %s" % (type(e).__name__, e), file=sys.stderr)
        code = 2
    sys.exit(code)
