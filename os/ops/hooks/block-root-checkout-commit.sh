#!/usr/bin/env bash
# claude-hook: PreToolUse
# block-root-checkout-commit.sh — PreToolUse guard. Deny `git commit` whose TARGET is a checkout that is on main/master (or the repo's default branch):
# the repo's root checkout stays on main read-only, and no worktree may commit straight to main either.
#
# WHY: "root checkouts stay on main, read-only; every task gets a worktree" is a standing rule. Parallel sessions committing in the root checkout is how work
# lands on the wrong branch. Allowed: a linked worktree on any other branch, and any checkout that is not on main/master/default.
#
# The target is NOT the session cwd. A subagent's cwd is reset to the root checkout on every Bash call, so `cd <worktree> && git commit` is a commit in the
# worktree. The target directory is resolved the way git would: the payload cwd, then every `cd X` that precedes the commit (in any earlier statement of
# the command, however it is separated: `;` `&&` `||` `|` newline `(` `)`), then GIT_WORK_TREE / GIT_DIR in the leading assignments, then `git --work-tree`/`--git-dir`,
# then `git -C X` (last wins). Heredoc bodies are removed before parsing (their text is data, and an apostrophe in it must not make the command unparsable).
# A command that still cannot be parsed or a target that is not a repo is never blocked: the guard acts only on what it can see.
# stdin: PreToolUse payload. exit 0 = allow, exit 2 = deny.
set -uo pipefail
payload="$(cat 2>/dev/null || true)"
out="$(printf '%s' "$payload" | python3 -I -c '
import json, os, re, shlex, subprocess, sys

try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if d.get("tool_name") != "Bash":
    sys.exit(0)
cmd = (d.get("tool_input") or {}).get("command") or ""
cwd = d.get("cwd") or os.getcwd()

# heredoc bodies are data: drop them (a quote inside one used to make the whole command unparsable, which fails open)
text = re.sub(r"<<-?\s*([\x27\x22]?)(\w+)\1[^\n]*\n.*?\n[ \t]*\2[ \t]*(?:\n|$)", "\n", cmd, flags=re.S)
try:
    lex = shlex.shlex(text, posix=True, punctuation_chars=";&|()<>\n")
    lex.whitespace_split = True
    lex.commenters = ""
    lex.whitespace = " \t\r"
    tokens = list(lex)
except ValueError:
    sys.exit(0)

SEPCH = set(";&|()<>\n")
GLOBAL_VAL = {"-c", "--git-dir", "--work-tree", "--namespace"}

def is_sep(t):
    return bool(t) and all(ch in SEPCH for ch in t)

def segments(toks):
    cur = []
    for t in toks:
        if is_sep(t):
            if cur:
                yield cur
            cur = []
        else:
            cur.append(t)
    if cur:
        yield cur

def git(args, where):
    try:
        r = subprocess.run(["git", "-C", where] + args, capture_output=True, text=True, timeout=10)
    except Exception:
        return None
    return r.stdout.strip() if r.returncode == 0 else None

def resolve(base, p):
    p = os.path.expanduser(p)
    return p if os.path.isabs(p) else os.path.join(base, p)

def default_branch(where):
    ref = git(["symbolic-ref", "--short", "refs/remotes/origin/HEAD"], where)
    return ref.split("/", 1)[1] if ref and "/" in ref else None

for seg in segments(tokens):
    if seg[0] == "cd" and len(seg) > 1:
        cwd = resolve(cwd, seg[1])
        continue
    i = 0
    env_dir = env_tree = None
    while i < len(seg) and "=" in seg[i] and not seg[i].startswith("-") and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", seg[i]):
        k, v = seg[i].split("=", 1)
        if k == "GIT_WORK_TREE":
            env_tree = v
        elif k == "GIT_DIR":
            env_dir = v
        i += 1
    if i >= len(seg) or seg[i].rsplit("/", 1)[-1] != "git":
        continue
    args = seg[i + 1:]
    where = cwd
    if env_dir:
        where = resolve(cwd, env_dir)
    if env_tree:
        where = resolve(cwd, env_tree)
    j = 0
    while j < len(args) and args[j].startswith("-"):
        a = args[j]
        if a == "-C" and j + 1 < len(args):
            where = resolve(where, args[j + 1])
            j += 2
        elif a in ("--git-dir", "--work-tree") and j + 1 < len(args):
            where = resolve(cwd, args[j + 1])
            j += 2
        elif a.startswith("--git-dir=") or a.startswith("--work-tree="):
            where = resolve(cwd, a.split("=", 1)[1])
            j += 1
        elif a in GLOBAL_VAL:
            j += 2
        else:
            j += 1
    if j >= len(args) or args[j] != "commit":
        continue
    gd = git(["rev-parse", "--path-format=absolute", "--git-dir"], where)
    cd = git(["rev-parse", "--path-format=absolute", "--git-common-dir"], where)
    br = git(["rev-parse", "--abbrev-ref", "HEAD"], where)
    if not gd or not cd or not br:
        continue  # not a repo / unreadable: never block on what we cannot see
    root = os.path.realpath(gd) == os.path.realpath(cd)
    dflt = default_branch(where)
    if br in ("main", "master") or (dflt and br == dflt):
        what = "a main checkout" if root else "a worktree"
        print("[block-root-checkout-commit] Denied: `" + cmd.strip()[:160] + "`\n"
              "  root checkouts stay on main read-only — use ~/.claude/scripts/new-task-worktree.sh\n"
              "  (" + where + " is " + what + " on " + br + ")")
        sys.exit(2)
sys.exit(0)
')"
rc=$?
[ -n "$out" ] && printf '%s\n' "$out" >&2
exit $rc
