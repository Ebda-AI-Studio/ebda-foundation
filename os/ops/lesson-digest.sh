#!/usr/bin/env bash
# lesson-digest.sh - weekly lesson PROPOSALS for Ahmad / the controller (ONE-WAY-ALL-AGENTS-1222).
#
# The instinct loop (instinct-extract.sh) mines tool-call traces only, so it learns
# "run git status before commit" and never what Ahmad actually corrected. This script
# mines the signals that carry real lessons, dedups + ranks them, and writes ONE
# proposals file. Nothing is applied: an approved proposal is written by a human (or
# the controller, quoting Ahmad) into the ONE canonical source, ~/.claude/CLAUDE.md
# (or an on-demand memory file), and agents-sync-check.sh renders/checks the copies.
#
# Deterministic: no LLM call, no network, no launchd job (scheduling = approval item).
#
# Sources (last $LD_DAYS days, default 7):
#   1. session transcripts  ~/.claude/projects/*/*.jsonl  -> Ahmad's corrections + new always/never rules
#   2. DECISIONS.md         entries dated in the window    -> general rules not yet in CLAUDE.md / SOUL.md
#   3. reviewer verdicts    ~/.claude/handoff/*verdicts.tsv -> BLOCK / REQUEST_CHANGES counts per repo
#   4. memory               feedback-*.md changed in window -> lessons not indexed in MEMORY.md
#   5. instinct store       store.jsonl                     -> instincts that recurred (count>=3 or 2+ projects)
#   (CI red classes need gh/network: phase 2, listed in the plan, not mined here.)
#
# Usage: lesson-digest.sh [--stdout]
#   default: write $LD_OUT/<YYYY>-W<ww>.md (proposals already decided [x] in an older digest are skipped)
#   --stdout: print, write nothing
# Env overrides (tests): LD_HOME LD_DECISIONS LD_SOUL LD_DAYS LD_OUT LD_NOW (epoch)
# Output is LOCAL ONLY: it quotes private session text. Never commit it to a repo.
# OS_DECISIONS_FILE comes from the per-machine ~/.ebda-os.local.env (never in git)
# shellcheck source=lib/os-config.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/os-config.sh" 2>/dev/null || . "$HOME/.claude/scripts/lib/os-config.sh" 2>/dev/null || true
command -v os_config_load >/dev/null 2>&1 && os_config_load
set -uo pipefail
H="${LD_HOME:-$HOME}"
export LD_HOME="$H"
# the decisions log lives in the company's private files: its path comes from the environment
# (launchd job / caller), never from this script, which is public in ebda-foundation
export LD_DECISIONS="${LD_DECISIONS:-${OS_DECISIONS_FILE:-}}"
export LD_SOUL="${LD_SOUL:-$H/.hermes/SOUL.md}"
export LD_DAYS="${LD_DAYS:-7}"
export LD_OUT="${LD_OUT:-$H/.claude/instincts/proposals}"
export LD_NOW="${LD_NOW:-$(date +%s)}"
export LD_STDOUT=0
for a in "$@"; do
  case "$a" in
    --stdout) LD_STDOUT=1 ;;
    -h|--help) sed -n 2,27p "$0"; exit 0 ;;
    *) echo "lesson-digest: unknown argument $a" >&2; exit 2 ;;
  esac
done

exec python3 -I - <<'PY'
import glob, hashlib, json, os, re, sys, time
from datetime import datetime, timedelta

H = os.environ["LD_HOME"]
NOW = int(os.environ["LD_NOW"]); DAYS = int(os.environ["LD_DAYS"])
SINCE = NOW - DAYS * 86400
OUT = os.environ["LD_OUT"]; STDOUT = os.environ["LD_STDOUT"] == "1"
CLAUDE = os.path.join(H, ".claude", "CLAUDE.md")
MEMDIR = os.path.join(H, ".claude", "projects", H.replace("/", "-"), "memory")

def read(p):
    try:
        return open(p, encoding="utf-8", errors="replace").read()
    except OSError:
        return ""

claude_md = read(CLAUDE); soul = read(os.environ["LD_SOUL"])
def pid(*parts): return "P-" + hashlib.sha1("|".join(parts).encode()).hexdigest()[:8]
props = []  # dicts: id, score, title, source, evidence, target, enforcer

# ---- 1. corrections in session transcripts ------------------------------------
CORR = re.compile(r"(^|\b)(no[,.!]|don'?t|do not|stop\b|why did you|why are you|i told you|i said|again\b|wrong|not what i|instead\b|never\b|always\b|every time|from now on|must\b)", re.I)
# strong "you repeated a mistake" markers only; a bare "again" ("check chrome again") is not one
REPEAT = re.compile(r"(i told you|i already said|i said\b|every time|how many times|still not|you keep|same mistake)", re.I)
STOP = set("the a an to of and or in on for is it this that be with you i we me my your are was not do don't dont no so but if at as by from all any can just it's its they them then there here have has will would should what why how".split())

def user_texts(path):
    try:
        fh = open(path, encoding="utf-8", errors="replace")
    except OSError:
        return
    for line in fh:
        if '"type":"user"' not in line and '"type": "user"' not in line:
            continue
        try:
            o = json.loads(line)
        except Exception:
            continue
        if o.get("type") != "user" or o.get("isMeta") or o.get("isSidechain"):
            continue
        # only what a HUMAN typed: headless `claude -p` briefs (promptSource/turnOrigin
        # "sdk", entrypoint "sdk-cli") are agent prompts, not Ahmad's corrections
        origin = o.get("turnOrigin") or o.get("promptSource")
        if origin and origin not in ("human", "typed"):
            continue
        if not origin and str(o.get("entrypoint", "")).startswith("sdk"):
            continue
        c = (o.get("message") or {}).get("content")
        if isinstance(c, list):
            if any(isinstance(x, dict) and x.get("type") == "tool_result" for x in c):
                continue
            c = " ".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text")
        if not isinstance(c, str):
            continue
        t = c.strip()
        # skip harness/system injections and big pastes (pasted logs are not corrections)
        if not t or t.startswith("<") or t.startswith("[Request interrupted") or len(t) > 1500:
            continue
        yield t

hits = []  # (session, text)
for f in glob.glob(os.path.join(H, ".claude", "projects", "*", "*.jsonl")):
    try:
        if os.path.getmtime(f) < SINCE:
            continue
    except OSError:
        continue
    sess = os.path.basename(f)[:8]
    for t in user_texts(f):
        if CORR.search(t):
            hits.append((sess, t))

def words(t):
    return {w for w in re.findall(r"[a-z][a-z0-9'-]{2,}", t.lower()) if w not in STOP}

clusters = []  # [wordset, [(sess, text)]]
for sess, t in hits:
    ws = words(t)
    if len(ws) < 3:
        continue
    for c in clusters:
        inter = len(ws & c[0]); uni = len(ws | c[0]) or 1
        if inter / uni >= 0.35:
            c[1].append((sess, t)); c[0] |= ws
            break
    else:
        clusters.append([set(ws), [(sess, t)]])

for ws, items in clusters:
    sessions = sorted({s for s, _ in items})
    repeats = sum(1 for _, t in items if REPEAT.search(t))
    score = len(sessions) * 2 + len(items) + repeats * 3
    if len(sessions) < 2 and repeats == 0:
        continue  # a one-session remark is not a lesson yet, unless Ahmad flags it as a repeat
    first = items[0][1].replace("\n", " ")
    key = " ".join(sorted(ws)[:12])
    props.append(dict(
        id=pid("corr", key), score=score,
        title="Ahmad correction x%d in %d session(s)%s" % (len(items), len(sessions), " - repeated" if repeats else ""),
        source="session transcripts",
        evidence="sessions " + ", ".join(sessions[:6]) + '; e.g. "' + first[:220] + '"',
        target="on-demand memory feedback-*.md (always-loaded only if it applies to every agent every session)",
        enforcer="stated-only -> name a hook/test/script before approving",
    ))

# ---- 2. DECISIONS.md entries in the window ------------------------------------
# scope phrases only: "never"/"always" alone also match product rulings (COD-VOID, DOUBLE-REDEEM)
GENERAL = re.compile(r"(every repo|all repos|inside and outside ebda|all agents|all ai agents|every agent|every session|all sessions|every builder|standing rule|from now on|team way|way of working)", re.I)
dec = read(os.environ["LD_DECISIONS"])
for m in re.finditer(r"^- \*\*([A-Z0-9][A-Z0-9-]+-(\d{4}))\*\*(.*?)(?=^- \*\*|\Z)", dec, re.M | re.S):
    did, mmdd, body = m.group(1), m.group(2), m.group(3)
    dm = re.search(r"\((\d{4})-(\d{2})-(\d{2})", body)
    try:
        when = datetime(int(dm.group(1)), int(dm.group(2)), int(dm.group(3))).timestamp() if dm else None
    except Exception:
        when = None
    if when is None or when < SINCE - 86400:
        continue
    in_claude, in_soul = did in claude_md, did in soul
    general = bool(GENERAL.search(body))
    if in_claude and in_soul:
        continue
    if not general:
        continue  # product/PR-scoped rulings stay in DECISIONS.md only
    missing = [n for n, ok in (("CLAUDE.md", in_claude), ("SOUL.md", in_soul)) if not ok]
    props.append(dict(
        id=pid("dec", did), score=8 if not in_claude else 4,
        title="%s is a general rule but missing from %s" % (did, " + ".join(missing)),
        source="DECISIONS.md",
        evidence=re.sub(r"\s+", " ", body.strip())[:260],
        target="default on-demand (DECISIONS.md already holds it); ~/.claude/CLAUDE.md only if every agent needs it every session (name what it displaces)",
        enforcer="agents-sync-check.sh (IDs in CLAUDE.md vs SOUL.md)",
    ))

# ---- 3. reviewer verdicts ------------------------------------------------------
_w = datetime.fromtimestamp(NOW).isocalendar()
wkey = "%d-W%02d" % (_w[0], _w[1])  # BLOCK proposals are per repo per week: stable within the week
blocks = {}
for f in glob.glob(os.path.join(H, ".claude", "handoff", "*verdicts.tsv")):
    try:
        if os.path.getmtime(f) < SINCE:
            continue
        for row in open(f, encoding="utf-8", errors="replace"):
            c = row.rstrip("\n").split("\t")
            # schema (ebda-auto-stamp.sh): repo, pr, fullsha, APPROVE|BLOCK|PENDING, section, money:yes|no
            if len(c) >= 4 and c[3].upper() == "BLOCK":
                blocks.setdefault(c[0], []).append(c[1])
    except OSError:
        pass
for repo, prs in blocks.items():
    if len(prs) < 2:
        continue
    props.append(dict(
        id=pid("block", repo, wkey), score=len(prs) * 2,
        title="%d reviewer BLOCKs on %s this week" % (len(prs), repo),
        source="verdicts TSV",
        evidence="PRs " + ", ".join("#" + p for p in sorted(set(prs))[:10]) + " (TSV has no reason column: read the PR reviews to name the class)",
        target="builder checklist in CLAUDE.md TEAM-WAY or ebda-foundation standard",
        enforcer="a preflight check that fails on the class",
    ))

# ---- 4. new feedback memory not indexed ---------------------------------------
index = read(os.path.join(MEMDIR, "MEMORY.md"))
for sub in glob.glob(os.path.join(MEMDIR, "MEMORY-*.md")):
    index += read(sub)
for f in glob.glob(os.path.join(MEMDIR, "feedback-*.md")):
    try:
        if os.path.getmtime(f) < SINCE:
            continue
    except OSError:
        continue
    name = os.path.basename(f)
    if name in index or name[:-3] in index:
        continue
    head = read(f)[:400]
    desc = re.search(r"^description:\s*(.+)$", head, re.M)
    props.append(dict(
        id=pid("mem", name), score=3,
        title="memory lesson %s is not indexed (no agent will find it)" % name,
        source="memory",
        evidence=(desc.group(1) if desc else head.replace("\n", " "))[:220],
        target="MEMORY.md / topic sub-index line",
        enforcer="update-memory-pipeline.sh index step",
    ))

# ---- 5. recurring instincts ----------------------------------------------------
for line in read(os.path.join(H, ".claude", "instincts", "store.jsonl")).splitlines():
    try:
        o = json.loads(line)
    except Exception:
        continue
    n, np_ = int(o.get("count", 1)), len(o.get("projects") or [])
    if np_ < 2:
        continue  # tool-level habits from one repo are not rules (the store had max 1 project on 2026-12-22)
    props.append(dict(
        id=pid("inst", o.get("id", "")), score=n + 4 * np_,
        title="instinct seen x%d in %d project(s)" % (n, np_),
        source="instinct store",
        evidence="when %s -> %s" % (o.get("trigger", "")[:120], o.get("action", "")[:140]),
        target="on-demand memory (tool-level habits rarely earn always-loaded bytes)",
        enforcer="stated-only",
    ))

# ---- skip anything already decided in an older digest -------------------------
decided = set()
for f in glob.glob(os.path.join(OUT, "*.md")):
    cur = None
    for line in read(f).splitlines():
        m = re.match(r"^### (P-[0-9a-f]{8})\b", line)
        if m:
            cur = m.group(1)
        elif cur and line.startswith("Decision:"):
            if "[x]" in line.lower():
                decided.add(cur)
            cur = None
props = [p for p in props if p["id"] not in decided]
seen = set(); uniq = []
for p in sorted(props, key=lambda p: -p["score"]):
    if p["id"] not in seen:
        seen.add(p["id"]); uniq.append(p)

wk = datetime.fromtimestamp(NOW).isocalendar()
name = "%d-W%02d" % (wk[0], wk[1])
out = ["# Lesson proposals %s" % name, "",
       "Generated %s by ~/.claude/scripts/lesson-digest.sh (window %d days). LOCAL ONLY: quotes private sessions." % (datetime.fromtimestamp(NOW).strftime("%Y-%m-%d %H:%M"), DAYS),
       "Approve = tick `[x] approve`; the controller then writes the rule into ~/.claude/CLAUDE.md (or memory), records the DEC id, and runs agents-sync-check.sh --apply.",
       "Byte budget: CLAUDE.md %d / 16384 bytes. Any always-loaded addition must name what it displaces." % len(claude_md.encode()),
       "", "%d proposal(s); mined: %d correction hit(s), %d cluster(s)." % (len(uniq), len(hits), len(clusters)), ""]
for p in uniq:
    out += ["### %s [score %d] %s" % (p["id"], p["score"], p["title"]),
            "- source: " + p["source"], "- evidence: " + p["evidence"],
            "- target layer: " + p["target"], "- enforcer: " + p["enforcer"],
            "Decision: [ ] approve  [ ] reject  [ ] defer", ""]
text = "\n".join(out) + "\n"
if STDOUT:
    sys.stdout.write(text)
else:
    os.makedirs(OUT, exist_ok=True)
    dest = os.path.join(OUT, name + ".md")
    if os.path.exists(dest) and re.search(r"^Decision:.*\[x\]", read(dest), re.M | re.I):
        dest = os.path.join(OUT, name + ".refresh.md")  # never clobber ticked decisions
    tmp = dest + ".tmp"
    open(tmp, "w", encoding="utf-8").write(text)
    os.replace(tmp, dest)
    print("lesson-digest: %d proposal(s) -> %s" % (len(uniq), dest))
PY
