#!/usr/bin/env bash
# action-table.sh - PreToolUse guard for the action table (canon D02-015, constitution rule 9): act alone on reversible/informational work,
# WAIT for Ahmad on money out, refunds, disputes, legal promises and irreversible sends.
# A Bash command or MCP tool call that matches a `queued` rule in os/config/action-table.json is DENIED (exit 2) and parked in the approvals-queue
# file (decision / default taken / cost if wrong) so the session keeps working through the rest of its plan; `auto` rules are explicit carve-outs
# (gh pr merge via the gate, tests, notifying Ahmad, read-only MCP verbs); an unmatched call is allowed. Ahmad's approval = the entry marked
# `- status: approved` plus a `- quote:` line with his words (M19): the same action then passes.
#
# NOT REGISTERED (no `claude-hook:` marker on purpose: dead-gate-detect would flag a declared hook that is wired to nothing). Installing it means one
# line in os/ops/install-hooks.sh (PreToolUse<TAB>hooks/action-table.sh), done only when Ahmad says so.
#
# Env: ACTION_TABLE_CONFIG (default: os/config/action-table.json next to this tree, else ~/.claude/config/action-table.json),
#      ACTION_TABLE_QUEUE (default ~/.claude/handoff/approvals-queue.md), CLAUDE_SESSION_ID (recorded in the entry).
# stdin: Claude Code PreToolUse payload. exit 0 = allow, exit 2 = deny. A missing/invalid config or unparseable payload allows but says so loudly on
# stderr ("gate NOT active"): a dead gate must be visible. Secrets are masked in the queue entry; values are never printed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export AT_HERE="$HERE"
payload="$(cat 2>/dev/null || true)"
printf '%s' "$payload" | python3 -I -c '
import hashlib, json, os, re, shlex, sys, time

def loud(msg):
    sys.stderr.write("action-table: %s - gate NOT active\n" % msg)
    sys.exit(0)

here = os.environ.get("AT_HERE", "")
cands = [os.path.join(here, "..", "..", "config", "action-table.json"), os.path.join(here, "..", "config", "action-table.json"),
         os.path.expanduser("~/.claude/config/action-table.json")]
if os.environ.get("ACTION_TABLE_CONFIG"):
    cands = [os.environ["ACTION_TABLE_CONFIG"]]  # an explicit path is the only candidate: a typo must not silently fall back
cfg_path = next((c for c in cands if c and os.path.isfile(c)), "")
if not cfg_path:
    loud("config not found")
try:
    cfg = json.load(open(cfg_path))
    assert isinstance(cfg.get("queued"), list) and isinstance(cfg.get("auto"), list)
except Exception as e:
    loud("config unreadable (%s)" % type(e).__name__)
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)

def ref(v):
    return cfg.get(v[1:], []) if isinstance(v, str) and v.startswith("$") else v
def search(p, s):
    return re.search(p, s) is not None if p else True

def bash_match(spec, prog, argv):
    progs = ref(spec.get("prog"))
    if progs is not None and prog not in progs:
        return False
    if not search(spec.get("argv_re", ""), argv):
        return False
    for p in spec.get("argv_all", []):
        if not search(cfg.get(p[1:], "") if p.startswith("$") else p, argv):
            return False
    return True

SEPS = {";", "&&", "||", "|", "&"}
PREFIX = ("sudo", "env", "command", "nohup", "time", "exec", "xargs")
def segments(cmd, depth=0):
    try:
        tokens = shlex.split(cmd)
    except ValueError:
        return []
    segs, cur = [], []
    for t in tokens:
        if t in SEPS:
            if cur: segs.append(cur)
            cur = []
        else:
            cur.append(t)
    if cur: segs.append(cur)
    out = []
    for seg in segs:
        while seg and (seg[0] in PREFIX or ("=" in seg[0] and not seg[0].startswith("-"))):
            seg = seg[1:]
        if not seg:
            continue
        prog = seg[0].rsplit("/", 1)[-1]
        if prog in ("bash", "sh", "zsh") and "-c" in seg and depth < 3 and seg.index("-c") + 1 < len(seg):
            out += segments(seg[seg.index("-c") + 1], depth + 1)
        out.append(seg)
    return out

def redact(s):
    s = re.sub(r"(?i)(authorization[\"\x27=: ]+)(bearer\s+|basic\s+|token\s+)?\S+", r"\1***", s)
    s = re.sub(r"(?i)\bbearer\s+\S+", "bearer ***", s)
    s = re.sub(r"(?i)(api[_-]?key|token|secret|password|passwd)([\"\x27=: ]+)[^\s\"\x27]+", r"\1\2***", s)
    s = re.sub(r"\b(sk_live|sk_test|rk_live|whsec|EAA|ghp|gho|ghs|xox[bap]|AKIA)[A-Za-z0-9_-]{6,}", r"\1***", s)
    return re.sub(r"\b[A-Za-z0-9_-]{32,}\b", "***", s)

name, inp = d.get("tool_name") or "", d.get("tool_input") or {}
hit, action = None, ""
if name == "Bash":
    cmd = inp.get("command") or ""
    for seg in segments(cmd):
        prog, argv = seg[0].rsplit("/", 1)[-1], " ".join(seg[1:])
        if any("bash" in a and bash_match(a["bash"], prog, argv) for a in cfg["auto"]):
            continue
        for r in cfg["queued"]:
            if "bash" in r and bash_match(r["bash"], prog, argv):
                hit, action = r, " ".join(seg)
                break
        if hit:
            break
elif name.startswith("mcp__"):
    if not any("mcp" in a and re.search(a["mcp"]["tool_re"], name) for a in cfg["auto"]):
        for r in cfg["queued"]:
            if "mcp" in r and re.search(r["mcp"]["tool_re"], name):
                hit, action = r, "%s %s" % (name, json.dumps(inp, sort_keys=True)[:200])
                break
if not hit:
    sys.exit(0)

cls = cfg.get("classes", {}).get(hit["class"], {})
action = redact(action)[:300]
ident = hashlib.sha1(("%s|%s|%s" % (hit["class"], hit["id"], action)).encode()).hexdigest()[:12]
q = cfg.get("queue_file", {})
qpath = os.path.expanduser(os.environ.get(q.get("env", "ACTION_TABLE_QUEUE"), "") or q.get("default", "~/.claude/handoff/approvals-queue.md"))
body = ""
try:
    body = open(qpath, encoding="utf-8").read()
except OSError:
    pass
marker = "<!-- id:%s -->" % ident
if marker in body:
    block = body.split(marker, 1)[1].split("<!-- id:", 1)[0]
    if re.search(r"^- status: approved\s*$", block, re.M) and re.search(r"^- quote: \S", block, re.M):
        sys.exit(0)
else:
    entry = "\n".join([
        marker,
        "### %s - %s - %s" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), hit["class"], hit["id"]),
        "- status: queued",
        "- decision: %s" % cls.get("decision", hit["class"]),
        "- default taken: %s" % cls.get("default_taken", "denied"),
        "- cost if wrong: %s" % cls.get("cost_if_wrong", "unknown"),
        "- action: `%s`" % action.replace("`", "\x27"),
        "- session: %s" % (os.environ.get("CLAUDE_SESSION_ID") or "unknown"),
        "- to approve: set `- status: approved` and add `- quote: <Ahmad\x27s words>`",
        "", ""])
    try:
        os.makedirs(os.path.dirname(qpath) or ".", exist_ok=True)
        with open(qpath, "a", encoding="utf-8") as f:
            f.write(entry)
    except OSError as e:
        sys.stderr.write("action-table: could not write the queue file %s (%s); the action is still denied\n" % (qpath, type(e).__name__))
sys.stderr.write("BLOCKED by the action table (%s, %s): needs Ahmad. Queued as %s in %s; continue with the rest of the plan, do not retry or work around it.\n" % (hit["class"], hit["id"], ident, qpath))
sys.exit(2)
'
