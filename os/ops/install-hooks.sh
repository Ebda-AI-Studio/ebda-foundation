#!/usr/bin/env bash
# install-hooks.sh — register the OS's Claude Code hooks in ~/.claude/settings.json.
#
# WHY THIS IS A SEPARATE SCRIPT: ops/install.sh copies scripts into
# ~/.claude/scripts but has never touched settings.json, so a hook could be
# shipped and never wired. That is not hypothetical — on 2026-09-04
# ops/self-eval-gate.sh had been in the repo, documented as a Stop hook, and
# registered nowhere. It had never fired. Registration is now a step with a test.
#
# Rules this obeys:
#   • MERGE, never replace. Hooks and settings the user added by hand survive.
#   • REFUSE a settings file that does not parse. Overwriting a hand-edited
#     config to "fix" it is a destructive action nobody asked for.
#   • REFUSE to register a hook whose script is missing. A registration pointing
#     at nothing is the dead-gate class this script exists to close.
#   • Idempotent: re-running adds nothing.
#
# Run AFTER ops/install.sh (which puts the scripts in place).
#
# OPT-IN hooks: `install-hooks.sh --with <name>` registers ONLY that hook (and copies it plus its helper into place). They are
# not in the table below, so a routine install never switches them on: that is the owner's decision (ONE-TRUTH-1222).
#   --with protect-global-rules   deny edits to the generated rule copies, and to the rule source without a decision id
set -uo pipefail

DEST="$HOME/.claude/scripts"
SETTINGS="$HOME/.claude/settings.json"
WITH=""
case "${1:-}" in
  "") ;;
  --with) WITH="${2:-}"; [ "$WITH" = protect-global-rules ] || { echo "install-hooks: unknown opt-in hook '$WITH' (known: protect-global-rules)" >&2; exit 2; } ;;
  *) echo "install-hooks: unknown argument $1" >&2; exit 2 ;;
esac
mkdir -p "$(dirname "$SETTINGS")"

# event<TAB>relative-script-path — the registration table.
DESIRED="$(cat <<'TBL'
PreToolUse	hooks/block-no-verify.sh
PreToolUse	hooks/protect-config.sh
PreToolUse	hooks/block-git-add-all.sh
PreToolUse	hooks/block-root-checkout-commit.sh
PreToolUse	hooks/warn-agent-no-model.sh
PreToolUse	hooks/deny-agent-on-usage-stop.sh
PreToolUse	hooks/block-worktree-install.sh
PreToolUse	hooks/block-handoff-clobber.sh
PreToolUse	hooks/block-stash-pop.sh
PreToolUse	hooks/block-pkill-pattern.sh
PostToolUse	hooks/post-merge-auto-cleanup.sh
PostToolUse	hooks/post-worktree-deps.sh	900
Stop	self-eval-gate.sh
TBL
)"
if [ -n "$WITH" ]; then
  # event, script, timeout, matcher (the hook only judges the edit tools, so it does not start on every other call)
  DESIRED="$(printf 'PreToolUse\thooks/%s.sh\t10\tEdit|Write|MultiEdit' "$WITH")"
  SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  mkdir -p "$DEST/hooks" "$DEST/lib"
  for f in "hooks/$WITH.sh" lib/rules-source.py lib/os-config.sh; do
    [ "$SRC_DIR/$f" -ef "$DEST/$f" ] || cp "$SRC_DIR/$f" "$DEST/$f" || { echo "install-hooks: could not install $f; nothing registered" >&2; exit 1; }
  done
  chmod +x "$DEST/hooks/$WITH.sh"   # a signed bot commit drops the mode, and a hook that cannot start does not block
fi

DEST="$DEST" SETTINGS="$SETTINGS" DESIRED="$DESIRED" python3 <<'PY'
import json, os, sys

dest = os.environ["DEST"]
settings_path = os.environ["SETTINGS"]
# columns: event, script, [timeout seconds], [tool matcher] - only hooks that may legitimately run long carry a timeout
desired = []
for ln in os.environ["DESIRED"].strip().split("\n"):
    if ln.strip():
        c = ln.split("\t"); desired.append((c[0], c[1], int(c[2]) if len(c) > 2 else None, c[3] if len(c) > 3 else None))

# 1. every target must exist before anything is written
missing = [rel for _, rel, _t, _m in desired if not os.path.isfile(os.path.join(dest, rel))]
if missing:
    print("install-hooks: REFUSING — these hook scripts are not installed:", file=sys.stderr)
    for m in missing:
        print(f"  {os.path.join(dest, m)}", file=sys.stderr)
    print("  Run ops/install.sh first. Registering a hook that points at nothing\n"
          "  creates exactly the dead gate this script exists to prevent.", file=sys.stderr)
    sys.exit(1)

# 2. load, refusing to clobber anything unparseable
if os.path.exists(settings_path):
    try:
        with open(settings_path, encoding="utf-8") as fh:
            data = json.load(fh)
    except Exception as e:
        print(f"install-hooks: REFUSING — {settings_path} does not parse as JSON ({e}).\n"
              "  Left untouched. Fix it by hand; this script will not overwrite a config\n"
              "  it cannot read.", file=sys.stderr)
        sys.exit(1)
    if not isinstance(data, dict):
        print(f"install-hooks: REFUSING — {settings_path} is not a JSON object.", file=sys.stderr)
        sys.exit(1)
else:
    data = {}

hooks = data.setdefault("hooks", {})
added, already = [], []

for event, rel, tmo, matcher in desired:
    command = os.path.join(dest, rel)
    entries = hooks.setdefault(event, [])
    present = any(
        os.path.basename(str(h.get("command", ""))) == os.path.basename(command)
        for m in entries for h in (m.get("hooks") or [])
    )
    if present:
        already.append(f"{event}:{rel}")
        continue
    hook = {"type": "command", "command": command}
    if tmo: hook["timeout"] = tmo
    entries.append({"matcher": matcher, "hooks": [hook]} if matcher else {"hooks": [hook]})
    added.append(f"{event}:{rel}")

# 3. atomic write — a half-written settings.json bricks every future session
tmp = settings_path + ".install-hooks.tmp"
with open(tmp, "w", encoding="utf-8") as fh:
    json.dump(data, fh, indent=2)
    fh.write("\n")
os.replace(tmp, settings_path)

print(f"install-hooks: added {len(added)} ({', '.join(added) or 'none'}); "
      f"already present {len(already)} ({', '.join(already) or 'none'})")
PY
