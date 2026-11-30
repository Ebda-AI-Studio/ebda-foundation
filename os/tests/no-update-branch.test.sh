#!/usr/bin/env bash
# Canon M03 + M04, Ruling NO-UPDATE-BRANCH-1: nothing under os/ops (the tree install.sh copies to ~/.claude/scripts) may call `update-branch`,
# and `gh pr merge` may appear only in the allowlisted files. Merging is ops/merge-gate.sh; pr-shepherd.sh used to merge and update-branch around it.
# Comment lines are ignored. Negative controls below prove the scan can fail. Usage: bash os/tests/no-update-branch.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }
no() { echo "FAIL: $1"; f=$((f+1)); }
# files that may run `gh pr merge`: the gate itself, and the remediation gate (--auto only: GitHub queues it behind required checks)
ALLOW_MERGE='os/ops/(merge-gate\.sh|remediation/gate\.sh):'

# scan <pattern> <file...>: prints file:line for each NON-comment line matching the pattern; test dirs and *.test.sh are skipped
scan() {
  local pat="$1"; shift
  local file
  for file in "$@"; do
    case "$file" in */tests/*|*/__tests__/*|*.test.sh|*.test.mjs) continue ;; esac
    awk -v pat="$pat" -v f="$file" '{ l=$0; sub(/^[ \t]+/,"",l); if (substr(l,1,1)=="#") next; if (l ~ pat) print f ":" NR ": " $0 }' "$file"
  done
}
files() { (cd "$ROOT" && git ls-files 'os/ops/*.sh' 'os/ops/**/*.sh' 'os/ops/*.mjs' 'os/ops/**/*.mjs' | sort -u); }

cd "$ROOT" || exit 1
ALL=(); while IFS= read -r l; do ALL+=("$l"); done < <(files)
[ "${#ALL[@]}" -gt 20 ] && ok "scanned ${#ALL[@]} tracked os/ops files" || no "file list too small (${#ALL[@]})"

hits="$(scan 'update-branch' "${ALL[@]}")"
[ -z "$hits" ] && ok "no code line calls update-branch" || { no "update-branch call found:"; echo "$hits"; }

mhits="$(scan 'gh pr merge' "${ALL[@]}" | grep -Ev "^($ALLOW_MERGE)" || true)"
[ -z "$mhits" ] && ok "gh pr merge only in allowlisted files" || { no "gh pr merge outside allowlist:"; echo "$mhits"; }

# negative controls: the same scan must catch the exact lines pr-shepherd.sh used to carry
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
printf '%s\n' '    _ut 5 gh api -X PUT "repos/o/r/pulls/1/update-branch" >/dev/null' > "$T/a.sh"
printf '%s\n' '    if gh pr merge "$num" -R o/r --squash --delete-branch; then' > "$T/b.sh"
printf '%s\n' '# gh pr merge and update-branch are mentioned in a comment only' > "$T/c.sh"
[ -n "$(scan 'update-branch' "$T/a.sh")" ] && ok "control: update-branch line is detected" || no "control: update-branch NOT detected"
[ -n "$(scan 'gh pr merge' "$T/b.sh")" ] && ok "control: gh pr merge line is detected" || no "control: gh pr merge NOT detected"
[ -z "$(scan 'gh pr merge|update-branch' "$T/c.sh")" ] && ok "control: comment is ignored" || no "control: comment flagged"

echo "no-update-branch: $p passed, $f failed"
[ "$f" -eq 0 ]
