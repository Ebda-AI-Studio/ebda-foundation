#!/usr/bin/env bash
# The guards that read files OUTSIDE os/. ci.yml runs this in the unfiltered `test` job on every PR (Ruling REPO-WIDE-GUARDS-1): the `os` job skips a PR
# that leaves os/ alone, so a docs-only PR once passed its checks and turned main red. test/repo-wide-guards.test.ts fails when such a guard is missing here.
# Usage: bash os/tests/repo-wide.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
rc=0
for t in no-force-strings no-pipe-grep-q os-config-parity merge-gate-canon merge-gate-queue; do
  echo "== $t =="
  bash "$HERE/$t.test.sh" || rc=1
done
[ "$rc" -eq 0 ] && echo "repo-wide guards: PASS" || echo "repo-wide guards: FAIL"
exit "$rc"
