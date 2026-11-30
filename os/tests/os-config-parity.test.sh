#!/usr/bin/env bash
# os/config/os.env and the built-in defaults inside ops/lib/os-config.sh must define identical values for every OS_* key.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/home" "$TMP/lonely"; cp "$ROOT/os/ops/lib/os-config.sh" "$TMP/lonely/"
dump() { env -i HOME="$TMP/home" PATH="$PATH" bash -c ". '$1' && os_config_load && env | grep '^OS_' | LC_ALL=C sort"; }
a="$(dump "$ROOT/os/ops/lib/os-config.sh")"       # finds os/config/os.env
b="$(dump "$TMP/lonely/os-config.sh")"             # built-ins only
keys_env="$(grep -oE '^OS_[A-Z_]+=' "$ROOT/os/config/os.env" | sort -u | tr -d '=' | tr '\n' ' ')"
keys_lib="$(printf '%s\n' "$a" | cut -d= -f1 | grep -vE '^OS_(ORG|VM|BILLED_ORGS)$' | sort -u | tr '\n' ' ')"
rc=0
if [ "$a" = "$b" ]; then echo "PASS: os.env and the built-in defaults agree ($(printf '%s\n' "$a" | wc -l | tr -d ' ') keys)"; else echo "FAIL: os.env vs built-ins differ:"; diff <(printf '%s\n' "$a") <(printf '%s\n' "$b"); rc=1; fi
if [ "$keys_env" = "$keys_lib" ]; then echo "PASS: every key in os.env is exported by os_config_load"; else echo "FAIL: key sets differ: env=[$keys_env] lib=[$keys_lib]"; rc=1; fi

# D01-008 copy parity. ops/merge-gate.sh is the SOURCE (it is what gets vendored into the product repos); os/ops/merge-gate.sh is the OS install copy.
# The two differ in feature set (os/ops adds --hands, --defer-heavy-to-merge-group, --method; ops/ adds PR state handling and latest-run-per-check), so the
# whole file is only REPORTED, but the canon guard block between the `canon-gate-checks` markers must be byte-identical: a guard fixed in one copy
# and not the other is the drift this check exists for. Installed copies under ~/.claude/scripts are reported too (informational: absent on CI).
blk() { awk '/# >>> canon-gate-checks/{p=1} p{print} /# <<< canon-gate-checks/{p=0}' "$1"; }
src="$ROOT/ops/merge-gate.sh"; os="$ROOT/os/ops/merge-gate.sh"
bs="$(blk "$src")"; bo="$(blk "$os")"
if [ -n "$bs" ] && [ "$bs" = "$bo" ]; then echo "PASS: canon-gate-checks block identical in ops/merge-gate.sh and os/ops/merge-gate.sh"
else echo "FAIL: canon-gate-checks block missing or different between ops/merge-gate.sh (source) and os/ops/merge-gate.sh"; diff <(printf '%s\n' "$bs") <(printf '%s\n' "$bo") | head -20; rc=1; fi
md5() { if command -v md5sum >/dev/null 2>&1; then md5sum "$1" | cut -c1-8; else md5 -q "$1" | cut -c1-8; fi; }
echo "INFO copy-parity (report only): merge-gate.sh whole-file ops=$(md5 "$src") os/ops=$(md5 "$os") (known divergent feature sets; source = ops/)"
for f in merge-gate.sh drain.sh; do
  inst="$HOME/.claude/scripts/$f"; [ -f "$inst" ] || continue
  repo="$ROOT/os/ops/$f"
  if cmp -s "$inst" "$repo"; then echo "INFO copy-parity: installed $f matches os/ops/$f"; else echo "INFO copy-parity: installed $inst DIFFERS from os/ops/$f (re-run os/install.sh)"; fi
done
exit "$rc"
