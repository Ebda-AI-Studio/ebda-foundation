#!/usr/bin/env bash
# pr-chain.sh (FLOW-OPT-1 parts 3-4): red CI stops BEFORE any review; one chain per PR; a moved head never gets a stamp.
# Stub gh + stub review/gate; nothing touches GitHub. Usage: bash os/tests/pr-chain.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; CH="$ROOT/os/ops/pr-chain.sh"
p=0; f=0; ok(){ echo "PASS: $1"; p=$((p+1)); }; no(){ echo "FAIL: $1"; f=$((f+1)); }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT; mkdir -p "$T/bin" "$T/repo" "$T/out"
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
case "$1 $2" in
  "pr view") case " $* " in *headRefOid*) cat "$T/head";; *state*) echo MERGED;; esac ;;
  "pr checks") case " $* " in *--watch*) exit 0;; esac; printf 'unit\t%s\t1m\turl\n' "$(cat "$T/ci")" ;;
esac
exit 0
STUB
chmod +x "$T/bin/gh"
printf '#!/bin/sh\necho reviewed >> "%s/review.calls"; echo "posted APPROVE"\n' "$T" > "$T/bin/rev"; chmod +x "$T/bin/rev"
printf '#!/bin/sh\necho "$@" >> "%s/gate.calls"\n' "$T" > "$T/bin/gate"; chmod +x "$T/bin/gate"
run(){ env T="$T" PATH="$T/bin:/usr/bin:/bin" HOME="$T" CHAIN_REPO=o/r CHAIN_DIR="$T/repo" CHAIN_OUT="$T/out" REVIEW_CMD="$T/bin/rev" GATE_CMD="$T/bin/gate" "$@" bash "$CH" 7 2>&1; }
echo aaa > "$T/head"; echo fail > "$T/ci"; : > "$T/review.calls"; : > "$T/gate.calls"
out="$(run)"; grep -q "STOP: checks not green" <<<"$out" && [ ! -s "$T/review.calls" ] && ok "red CI stops before any review" || no "red CI: $out"
echo pass > "$T/ci"; out="$(run)"; grep -q "final=MERGED" <<<"$out" && [ -s "$T/review.calls" ] && grep -q "7 aaa" "$T/gate.calls" && ok "green CI: review then gate at the same head" || no "green path: $out"
: > "$T/review.calls"; out="$(run)"; [ -s "$T/review.calls" ] && ok "without --reuse-review a new review runs" || no "review skipped"
: > "$T/review.calls"; out="$(T="$T" PATH="$T/bin:/usr/bin:/bin" HOME="$T" CHAIN_REPO=o/r CHAIN_DIR="$T/repo" CHAIN_OUT="$T/out" REVIEW_CMD="$T/bin/rev" GATE_CMD="$T/bin/gate" bash "$CH" 7 --reuse-review 2>&1)"
grep -q "reusing APPROVE" <<<"$out" && [ ! -s "$T/review.calls" ] && ok "--reuse-review reuses an APPROVE recorded for the same head" || no "reuse: $out"
echo bbb > "$T/head"; : > "$T/review.calls"; out="$(T="$T" PATH="$T/bin:/usr/bin:/bin" HOME="$T" CHAIN_REPO=o/r CHAIN_DIR="$T/repo" CHAIN_OUT="$T/out" REVIEW_CMD="$T/bin/rev" GATE_CMD="$T/bin/gate" bash "$CH" 7 --reuse-review 2>&1)"
[ -s "$T/review.calls" ] && ok "--reuse-review on a NEW head runs a fresh review" || no "stale approve reused: $out"
mkdir "$T/out/chain-7.lock"; out="$(run)"; grep -q "another chain is running" <<<"$out" && ok "one chain per PR (lock)" || no "second chain ran: $out"
echo "pr-chain: $p passed, $f failed"; [ "$f" -eq 0 ]
