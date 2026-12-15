#!/usr/bin/env bash
# no-force-strings.test.sh must skip a lock file's integrity hash lines (random base64 holds a guarded word by chance) and nothing else.
# Runs the real guard against a throwaway git repo: guarded words are built from pieces so this file itself stays clean.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; G="${NFS_GUARD:-$ROOT/os/tests/no-force-strings.test.sh}"  # NFS_GUARD: point at another copy of the guard (proof that this test fails on the old one)
fail=0; ok() { echo "PASS: $1"; }; no() { echo "FAIL: $1"; fail=1; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
CUR="K""W""D"; NEO="ne""on"
mk() { rm -rf "$T/r"; mkdir -p "$T/r/os/tests" "$T/r/os/cloud/brain"; cp "$G" "$T/r/os/tests/no-force-strings.test.sh"; git init -q "$T/r"; }
run() { out="$(bash "$T/r/os/tests/no-force-strings.test.sh" 2>&1)"; rc=$?; }
lock() { printf '{\n  "packages": {\n    "node_modules/x": {\n      "version": "1.0.0",\n%s\n    }\n  }\n}\n' "$1"; }

mk; lock "      \"integrity\": \"sha512-ab/${CUR}+cd==\"," > "$T/r/package-lock.json"; run
[ "$rc" = 0 ] && ok "root lock: guarded word inside an integrity hash is skipped" || { no "root lock hash flagged"; echo "$out"; }
mk; lock "      \"integrity\": \"sha512-ab/${CUR}+cd==\"," > "$T/r/os/cloud/brain/package-lock.json"; run
[ "$rc" = 0 ] && ok "nested lock: guarded word inside an integrity hash is skipped" || { no "nested lock hash flagged"; echo "$out"; }
mk; lock "      \"integrity\": \"sha512-ab${NEO}cd==\"" > "$T/r/os/cloud/brain/package-lock.json"; run
[ "$rc" = 0 ] && ok "nested lock: the database-vendor rule skips the hash too" || { no "vendor word in a hash flagged"; echo "$out"; }
mk; lock "      \"resolved\": \"https://registry.example/${CUR}/x.tgz\"," > "$T/r/os/cloud/brain/package-lock.json"; run
{ [ "$rc" = 1 ] && grep -q "os/cloud/brain/package-lock.json:5:" <<<"$out"; } && ok "nested lock: a guarded word in any other line is still flagged, with its line" || { no "real use in a lock file missed"; echo "$out"; }
mk; lock "      \"integrity\": \"sha512-abcd==\", \"note\": \"${CUR}\"" > "$T/r/package-lock.json"; run
[ "$rc" = 1 ] && ok "root lock: an integrity line that carries more than the hash is still flagged" || { no "mixed integrity line skipped"; echo "$out"; }
mk; printf '  "integrity": "sha512-ab/%s+cd==",\n' "$CUR" > "$T/r/notes.json"; run
[ "$rc" = 1 ] && ok "integrity-shaped line in a file that is not a lock file is still flagged" || { no "non-lock file exempted"; echo "$out"; }
mk; printf '  "integrity": "sha512-ab/%s+cd==",\n' "$CUR" > "$T/r/package-lock.json.bak"; run
[ "$rc" = 1 ] && ok "a file that only looks like a lock file is still flagged" || { no "lookalike exempted"; echo "$out"; }
[ "$fail" = 0 ] && echo "no-force-strings-lockfile: PASS" || echo "no-force-strings-lockfile: FAIL"; exit "$fail"
