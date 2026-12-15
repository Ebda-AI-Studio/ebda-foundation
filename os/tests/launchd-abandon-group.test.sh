#!/usr/bin/env bash
# launchd kills a job's leftover process group when the job's main process exits. A job whose script starts a long-lived child (nohup ... &) therefore
# loses it at once unless its plist says <key>AbandonProcessGroup</key><true/> (2026-12-01 rehearsal 3: `/fallback on` from the poll job started three drain
# loops and all three were gone within a second). Guard: every plist under os/ops/launchd whose script runs `nohup` (outside comments) has the key.
# Negative control: the same check on a plist copy without the key must fail. Usage: bash os/tests/launchd-abandon-group.test.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
LD="$ROOT/os/ops/launchd"; OPS="$ROOT/os/ops"
p=0; f=0
ok() { echo "PASS: $1"; p=$((p+1)); }; no() { echo "FAIL: $1"; f=$((f+1)); }
script_of() { grep -oE '[A-Za-z0-9._-]+\.sh' "$1" | head -1; }      # the first *.sh in ProgramArguments is the job's script
spawns() { local s="$OPS/$1" body; [ -f "$s" ] || return 1; body="$(grep -vE '^[[:space:]]*#' "$s")"; grep -qE '(^|[^A-Za-z0-9_])nohup($|[^A-Za-z0-9_])' <<<"$body"; }
abandons() { python3 -I -c 'import re,sys; t=re.sub(r"<!--.*?-->","",open(sys.argv[1]).read(),flags=re.S); sys.exit(0 if re.search(r"<key>AbandonProcessGroup</key>\s*<true/>",t) else 1)' "$1"; }

checked=0; spawners=0
for plist in "$LD"/*.plist; do
  s="$(script_of "$plist")"; [ -n "$s" ] || continue
  checked=$((checked+1))
  if spawns "$s"; then
    spawners=$((spawners+1))
    abandons "$plist" && ok "$(basename "$plist"): its script $s starts nohup children and the plist abandons the process group" || no "$(basename "$plist"): $s starts nohup children but the plist has no <key>AbandonProcessGroup</key><true/> (launchd would kill them when the job exits)"
  fi
done
[ "$checked" -gt 20 ] && ok "scanned $checked plists" || no "scanned only $checked plists (script_of broke?)"
[ "$spawners" -ge 1 ] && ok "at least one spawning job exists ($spawners): the guard has something to guard" || no "no spawning plist found: the scan is blind"
abandons "$LD/com.ebda.os.fallback-poll.plist" && ok "the fallback poll plist abandons its process group (the drain loops it starts must outlive it)" || no "fallback-poll plist lacks AbandonProcessGroup"

# negative controls
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
sed '/AbandonProcessGroup/,/<true\/>/d' "$LD/com.ebda.os.fallback-poll.plist" > "$t/a.plist"
abandons "$t/a.plist" && no "control: a plist without the key passed the check" || ok "control: a plist without the key is detected"
printf '<plist><dict><!-- <key>AbandonProcessGroup</key><true/> --></dict></plist>\n' > "$t/b.plist"
abandons "$t/b.plist" && no "control: the key inside an XML comment counted" || ok "control: the key inside an XML comment does not count"
printf '#!/usr/bin/env bash\n# nohup in a comment only\necho hi\n' > "$t/c.sh"
OPS="$t" spawns c.sh && no "control: a comment mentioning nohup counted as spawning" || ok "control: a comment mentioning nohup is not a spawn"

echo "launchd-abandon-group: $p passed, $f failed"
[ "$f" = 0 ]
