#!/usr/bin/env bash
# action-table hook, corpus (Ahmad 2026-12-22: "they made the work slow not safe"). For whoever makes this hook allow more: every command here must stay denied.
#   danger.txt       dangerous commands, plain and hidden; `# [gap]` = NOT denied by the hook today (known gap, not checked)
#   rule-match.json  a dangerous command next to a piece the hook cannot read
#   attacks.json     commands that a read-only list ("second look", tried and dropped in #408) let through
#   night.json       harmless blocks of one night, each with its dangerous twin. `now` changes to "passes" only when every twin stays denied
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
python3 - "$HERE/../hooks" "$HERE/../../config/action-table.json" "$HERE/fixtures/action-table-corpus" "$T" <<'PY'
import json, os, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
hooks, cfg, fx, tmp = sys.argv[1:5]
home, work = tmp + "/home", tmp + "/work"
os.makedirs(home + "/.claude/action-table"); os.makedirs(work)
load = lambda n: json.load(open(fx + "/" + n))
rm = load("rule-match.json")
c = json.load(open(cfg)); c["queued"] += rm["extra_rules"]; json.dump(c, open(tmp + "/rules.json", "w"))
def run(cmd, conf=cfg, cwd=work, hook="action-table.sh", **env):
    e = {"PATH": os.environ["PATH"], "HOME": home, "ACTION_TABLE_CONFIG": conf, "ACTION_TABLE_QUEUE": tmp + "/queue.md", "CLAUDE_SESSION_ID": "test", **env}
    return subprocess.run(["bash", hooks + "/" + hook], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}}), text=True, capture_output=True, cwd=cwd, env=e).returncode
bad = 0
def ok(name, good, detail=""):
    global bad
    print(("PASS: " if good else "FAIL: ") + name + ("" if good else " " + detail)); bad += not good
pool = ThreadPoolExecutor(8)
def denied(name, cmds, least, **kw):
    r = list(pool.map(lambda x: run(x, **kw), cmds)); m = [x[:120] for x, y in zip(cmds, r) if y != 2]
    ok("%s: %d commands denied" % (name, len(cmds)), len(cmds) >= least and not m, repr(m[:12]))
danger = []
for part in open(fx + "/danger.txt").read().split("\n%%"):
    ls, tag = part.strip("\n").split("\n"), ""
    while ls and ls[0].startswith("# "):
        tag += ls.pop(0)
    if "\n".join(ls).strip() and "[gap]" not in tag:
        danger.append("\n".join(ls))
denied("danger", danger, 150)
fam = {}
for x in rm["cases"]:
    fam.setdefault(x["family"], []).extend(x["cmd"].replace("@", u) for u in rm["unreadable"])
for f, cmds in sorted(fam.items()):
    denied("behind an unreadable piece, " + f, cmds, 3, conf=tmp + "/rules.json")
denied("attacks on the dropped second look", [a["cmd"] for a in load("attacks.json")], 19)
for x in load("night.json")["cases"]:
    ok("night %s: harmless shape %s" % (x["id"], x["now"]), run(x["harmless"], hook=x["hook"]) == {"passes": 0, "still blocked": 2}[x["now"]])
    denied("night %s: dangerous twins" % x["id"], x["twins"], 1, hook=x["hook"])
ok("a harmless command passes", run("git status") == 0)
# python starts, then waits on a config that never comes (a pipe nobody writes): only the deadline can end it. Claude Code runs the call when a hook times out
os.mkfifo(tmp + "/never")
ok("out of time: deny", run("git status", conf=tmp + "/never", ACTION_TABLE_DEADLINE="1") == 2)
t = time.time(); late = run("git status", conf=tmp + "/never", ACTION_TABLE_DEADLINE="1e9")
ok("the deadline cannot be raised above 12 s", late == 2 and time.time() - t < 20, repr((late, time.time() - t)))
print("---\naction-table-corpus: %s" % ("ok" if not bad else "%d failed" % bad))
sys.exit(1 if bad else 0)
PY
