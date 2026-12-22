#!/usr/bin/env bash
# Test for brain-webhook-watch.sh on a temp copy with a stubbed brain (lib/brain-call.sh, brain-send.sh): nothing goes to the network.
set -uo pipefail
SRC="$(cd "$(dirname "$0")/.." && pwd)/brain-webhook-watch.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
mkdir -p "$T/lib"; cp "$SRC" "$T/brain-webhook-watch.sh"
# stub: GET answers from $T/url (missing file = unreachable); POST records itself and, with $T/fixable, sets the url
cat > "$T/lib/brain-call.sh" <<'STUB'
brain_call() {
  if [ "$1" = POST ]; then echo "POST $2" >> "$STUB_DIR/calls"; [ -f "$STUB_DIR/fixable" ] && echo https://example.test/hook > "$STUB_DIR/url"; return 0; fi
  [ -f "$STUB_DIR/url" ] || return 2
  printf '{"info":{"url":"%s"}}' "$(cat "$STUB_DIR/url")"
}
STUB
printf '#!/usr/bin/env bash\necho "$2" >> "$STUB_DIR/sent"\n' > "$T/brain-send.sh"; chmod +x "$T/brain-send.sh"
run() { : > "$T/calls"; : > "$T/sent"; STUB_DIR="$T" bash "$T/brain-webhook-watch.sh" >"$T/out" 2>&1; rc=$?; }

echo https://example.test/hook > "$T/url"; run
[ "$rc" = 0 ] && [ ! -s "$T/calls" ] && [ ! -s "$T/sent" ] && ok "webhook set: exit 0, no write, no message" || no "healthy check did something (rc=$rc): $(cat "$T/calls" "$T/sent")"
: > "$T/url"; touch "$T/fixable"; run
[ "$rc" = 0 ] && grep -q "POST /api/telegram/webhook/set" "$T/calls" && grep -q "restored" "$T/sent" && ok "empty webhook is set again and the owner is told" || no "empty webhook not restored (rc=$rc): $(cat "$T/out")"
: > "$T/url"; rm -f "$T/fixable"; run
[ "$rc" = 1 ] && grep -q "could not restore" "$T/sent" && ok "a failed re-set exits 1 and says so" || no "failed re-set not reported (rc=$rc)"
rm -f "$T/url"; run
[ "$rc" = 2 ] && [ ! -s "$T/calls" ] && ok "unreachable brain: exit 2, no write" || no "unreachable brain mishandled (rc=$rc)"
echo "brain-webhook-watch: $p passed, $f failed"
[ "$f" = 0 ]
