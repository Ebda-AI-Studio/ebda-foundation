#!/usr/bin/env bash
# block-no-verify: -n counts only as an option of the git command it was typed for, never of a neighbour on the same line.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
exec python3 -I - "$HERE/../hooks/block-no-verify.sh" "$HERE/fixtures/block-no-verify.json" <<'PY'
import json, subprocess, sys
hook, fixture = sys.argv[1:3]
cases = json.load(open(fixture, encoding="utf-8"))
assert len(cases["allow"]) >= 15 and len(cases["deny"]) >= 20, "the fixture lost cases"
bad = 0
for want, name in ((0, "allow"), (2, "deny")):
    for cmd in cases[name]:
        got = subprocess.run(["bash", hook], input=json.dumps({"tool_name": "Bash", "tool_input": {"command": cmd}}), text=True, capture_output=True)
        # an error of the hook itself is not an "allow"
        if got.returncode != want or want == 0 and got.stderr:
            bad += 1
            print("FAIL: want %s: %r - rc %s %s" % (name, cmd, got.returncode, got.stderr[:200]))
for label, payload in (("garbage stdin", "not json"), ("other tool", json.dumps({"tool_name": "Write", "tool_input": {"command": "git commit -n"}}))):
    if subprocess.run(["bash", hook], input=payload, text=True, capture_output=True).returncode:
        bad += 1
        print("FAIL: %s must pass" % label)
print("block-no-verify: %d passed, %d failed" % (len(cases["allow"]) + len(cases["deny"]) + 2 - bad, bad))
sys.exit(1 if bad else 0)
PY
