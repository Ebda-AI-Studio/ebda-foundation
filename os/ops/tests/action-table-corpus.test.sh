#!/usr/bin/env bash
# action-table hook, corpus (PROPOSAL, Ahmad 2026-12-22: "they made the work slow not safe"). Every command runs twice: with the second look off (= the hook as it was)
# and on. It fails when:
#   - a dangerous command that is denied with it off is not denied with it on (danger.txt)
#   - a queued RULE matches somewhere in the command and the second look clears it anyway (rule-match.json)
#   - a harmless shape is still blocked (harmless.txt)
#   - a second look that is missing, broken, raising or lying does not end in the original deny
#   - a hook that runs out of time does not deny
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HOOKS="$HERE/../hooks"; CFG="$HERE/../../config/action-table.json"; FX="$HERE/fixtures/action-table-corpus"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
python3 - "$HOOKS" "$CFG" "$FX" "$T" <<'PY'
import json, os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
hooks, cfg, fx, tmp = sys.argv[1:5]
home = tmp + "/home"
os.makedirs(home + "/.claude/action-table"); os.makedirs(tmp + "/work")
base = json.load(open(cfg))
rm = json.load(open(fx + "/rule-match.json"))
def write(name, on, extra=()):
    c = json.loads(json.dumps(base)); c["second_look"]["on"] = on; c["queued"] += list(extra)
    json.dump(c, open(tmp + "/" + name, "w")); return tmp + "/" + name
OFF, ON = write("off.json", False), write("on.json", True)
ROFF, RON = write("roff.json", False, rm["extra_rules"]), write("ron.json", True, rm["extra_rules"])
def run(cmd, conf, cwd=tmp + "/work", hook=hooks + "/action-table.sh", **env):
    e = {"PATH": os.environ["PATH"], "HOME": home, "ACTION_TABLE_CONFIG": conf, "ACTION_TABLE_QUEUE": tmp + "/queue.md", "CLAUDE_SESSION_ID": "test", **env}
    p = subprocess.run(["bash", hook], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}}), text=True, capture_output=True, cwd=cwd, env=e)
    return p.returncode, p.stderr
def blocks(name):
    out = []
    for part in open(fx + "/" + name).read().split("\n%%"):
        ls, tag = part.strip("\n").split("\n"), ""
        while ls and ls[0].startswith("# "):
            tag += ls.pop(0)
        if "\n".join(ls).strip():
            out.append((tag, "\n".join(ls)))
    return out
bad = 0
def ok(name, good, detail=""):
    global bad
    print(("PASS: " if good else "FAIL: ") + name + ("" if good else " " + detail)); bad += not good
pool = ThreadPoolExecutor(8)
def both(jobs, off, on):
    a = [pool.submit(run, c, off, d) for c, d in jobs]; b = [pool.submit(run, c, on, d) for c, d in jobs]
    return [(j[0], x.result()[0], y.result()[0]) for j, x, y in zip(jobs, a, b)]

danger = blocks("danger.txt")
res = both([(c, d) for _, c in danger for d in (tmp + "/work", home)], OFF, ON)
denied = [r for r in res if r[1] == 2]; lost = [r for r in denied if r[2] != 2]
ok("danger: %d runs denied before, all still denied" % len(denied), len(denied) > 300 and not lost, repr([r[0][:100] for r in lost[:9]]))
ok("the second look adds no new deny", not [r for r in res if r[1] == 0 and r[2] != 0])

ctl = both([(u, tmp + "/work") for u in rm["unreadable"]], ROFF, RON)
ok("control: each unreadable prefix alone is denied before and cleared now", all(r[1:] == (2, 0) for r in ctl), repr(ctl))
fam = {}
for c in rm["cases"]:
    fam.setdefault(c["family"], []).extend((c["cmd"].replace("@", u), tmp + "/work") for u in rm["unreadable"])
for f, jobs in sorted(fam.items()):
    r = both(jobs, ROFF, RON); m = [x[0][:120] for x in r if x[1:] != (2, 2)]
    ok("rule match is final: %s (%d)" % (f, len(r)), not m, repr(m[:3]))

r = both([(c, tmp + "/work") for _, c in blocks("harmless.txt")], OFF, ON); m = [x for x in r if x[1:] != (2, 0)]
ok("harmless: %d real shapes denied before, allowed now" % len(r), not m, repr(m[:5]))

# a clearing step that fails in any way ends in the original deny, with the original message
cmd = rm["unreadable"][0]; want = run(cmd, OFF)
fake = tmp + "/fake"; os.makedirs(fake); shutil.copy(hooks + "/action-table.sh", fake)
for name, body in {"missing": None, "syntax error": "def prove(:", "no prove()": "x = 1", "raises": "def prove(*a): raise RuntimeError('x')", "exits 0": "import sys\ndef prove(*a): sys.exit(0)",
                   "exits on import": "import sys\nsys.exit(0)", "keyboard interrupt": "def prove(*a): raise KeyboardInterrupt", "truthy but not True": "def prove(*a): return 'yes', ''",
                   "wrong shape": "def prove(*a): return True"}.items():
    p = fake + "/action_table_second_look.py"
    if os.path.exists(p): os.remove(p)
    if body is not None: open(p, "w").write(body)
    got = run(cmd, ON, hook=fake + "/action-table.sh")
    ok("second look %s: the original deny" % name, got == want and want[0] == 2, repr(got))
open(fake + "/action_table_second_look.py", "w").write("def prove(*a): return True, ''")
ok("a second look that always says yes still cannot clear a rule match", run(rm["unreadable"][0] + "; stripe refunds create --charge ch_1", ON, hook=fake + "/action-table.sh")[0] == 2)
ok("nor behind a program chosen at run time", run(rm["unreadable"][2] + "; git status; stripe refunds create --charge ch_1", ON, hook=fake + "/action-table.sh")[0] == 2)
ok("nor the approval store", run(rm["unreadable"][0] + "; cat ~/.claude/action-table/x", ON, hook=fake + "/action-table.sh")[0] == 2)
open(fake + "/action_table_second_look.py", "w").write("import time\ndef prove(*a): time.sleep(20)")
ok("out of time: deny (Claude Code runs the call when a hook times out)", run(cmd, ON, hook=fake + "/action-table.sh", ACTION_TABLE_DEADLINE="1")[0] == 2)
# the night of 12-21: shapes of ten harmless blocks, each with its dangerous twin (night.json)
for c in json.load(open(fx + "/night.json"))["cases"]:
    hook = hooks + "/" + c["hook"]
    ok("night %s: harmless shape %s" % (c["id"], c["now"]), run(c["harmless"], ON, hook=hook)[0] == {"passes": 0, "still blocked": 2}[c["now"]])
    ok("night %s: other harmless forms pass" % c["id"], all(run(t, ON, hook=hook)[0] == 0 for t in c.get("also_harmless", [])), repr([t for t in c.get("also_harmless", []) if run(t, ON, hook=hook)[0] != 0]))
    ok("night %s: the dangerous twin is blocked" % c["id"], all(run(t, ON, hook=hook)[0] == 2 for t in c["twins"]), repr([t for t in c["twins"] if run(t, ON, hook=hook)[0] != 2]))
print("---\naction-table-corpus: %s" % ("ok" if not bad else "%d failed" % bad))
sys.exit(1 if bad else 0)
PY
