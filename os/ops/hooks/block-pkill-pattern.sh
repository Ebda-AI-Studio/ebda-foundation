#!/usr/bin/env bash
# --------------------------------------------------------------------
# claude-hook declaration - read by ops/dead-gate-detect.sh (see block-no-verify.sh).
# claude-hook: PreToolUse
# --------------------------------------------------------------------
# block-pkill-pattern.sh - PreToolUse guard (register OS-F1, worktree-process-hygiene.md). Refuses every way of killing by NAME / PATTERN / GROUP / ALL, because
# one session ending other agents' processes took down CI runner services, MCP servers and shells (2026-10-24, again 2026-11-30 18:09Z with `pkill -f "x"`):
#   pkill, killall                          kill by name or pattern
#   kill $(pgrep ..) / `pgrep ..`           pids not known to the caller (any kill argument that is not a literal number)
#   pgrep .. | xargs kill, xargs -r kill    pids come from stdin
#   find .. -exec kill|pkill ..             same
#   kill -9 -1, kill -1, kill 0, kill -- -N every process / the whole process group / a group
# The ONLY kill allowed is  kill [-SIGNAL | -s SIGNAL | -n N] <positive numeric pid> [...]  (also /bin/kill, /usr/bin/kill) and `kill -l`.
# Seen through: command chains (; && || | & newline), env assignments, sudo/doas/env/command/nohup/time/exec/nice/timeout/setsid wrappers, sh|bash|zsh -c "..",
# eval "..", and $(..) / backtick substitutions anywhere in the line. An unparseable line is NOT waved through: a raw scan for the same words still denies.
# Also denies `lockf/flock .. git push` (the 2026-10-25 deadlock: a pre-push hook that takes the same lock waits on its own parent for 3600 s).
# Tokenised with shlex and compared segment by segment, so `git commit -m "pkill -f x"` stays legal.
# stdin: Claude Code PreToolUse payload. exit 0 = allow (also for non-Bash tools and unparseable non-kill input), exit 2 = deny.
set -uo pipefail
payload="$(cat 2>/dev/null || true)"
printf '%s' "$payload" | python3 -I -c '
import json, re, shlex, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if d.get("tool_name") != "Bash":
    sys.exit(0)
cmd = (d.get("tool_input") or {}).get("command") or ""

def deny(rule, msg):
    sys.stderr.write("BLOCKED [%s]: %s\n" % (rule, msg))
    sys.exit(2)

KILL_NAMES = ("pkill", "killall")
KILLERS = KILL_NAMES + ("kill",)
SEPS = {";", "&&", "||", "|", "&", "|&"}
# wrapper -> options that take a value (the value token is skipped too)
WRAPPERS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-T", "-D"}, "doas": {"-u", "-C"}, "env": {"-u", "-C", "-S"}, "command": set(), "nohup": set(), "time": {"-f", "-o"},
    "exec": {"-a"}, "builtin": set(), "nice": {"-n"}, "ionice": {"-c", "-n", "-p"}, "setsid": set(), "stdbuf": {"-i", "-o", "-e"}, "timeout": {"-s", "-k"},
    "caffeinate": {"-t", "-w"}, "chrt": set(), "unbuffer": set(), "xcrun": set(),
}
SHELLS = ("sh", "bash", "zsh", "dash", "ksh", "fish")

def base(t):
    return t.rsplit("/", 1)[-1]

def split_lines(s):
    """newlines outside quotes act like ;"""
    out, q = [], None
    for i, c in enumerate(s):
        if q:
            if c == q and (q == "\x27" or s[i - 1] != "\\"):
                q = None
            out.append(c)
        elif c in ("\x27", "\""):
            q = c; out.append(c)
        elif c == "\n":
            out.append(" ; ")
        else:
            out.append(c)
    return "".join(out)

def substitutions(s):
    """$(...) and `...` bodies (expansion happens inside double quotes and bare, never inside single quotes: over-reading single quotes only over-blocks)"""
    found = []
    i = 0
    while i < len(s):
        if s.startswith("$(", i) and not s.startswith("$((", i):
            depth, j = 1, i + 2
            while j < len(s) and depth:
                depth += (s[j] == "(") - (s[j] == ")")
                j += 1
            found.append(s[i + 2:j - 1]); i = j; continue
        if s[i] == "`":
            j = s.find("`", i + 1)
            if j > 0:
                found.append(s[i + 1:j]); i = j + 1; continue
        i += 1
    return found

def check_kill(args):
    """args = tokens after `kill`. Only literal positive pids (optionally after ONE signal spec) pass."""
    if args in (["-l"], ["-L"], ["-l", ] ):
        return
    rest = list(args)
    if rest and rest[0] in ("-s", "-n", "--signal"):
        rest = rest[2:]
    elif rest and rest[0].startswith("-") and rest[0] != "--" and re.fullmatch(r"-[A-Za-z0-9]+", rest[0]):
        rest = rest[1:]
    if rest and rest[0] == "--":
        rest = rest[1:]
    if not rest:
        deny("kill-no-pid", "kill with no literal pid (kill -1 / kill -9 style calls hit every process). Use: kill <numeric pid>.")
    for p in rest:
        if re.fullmatch(r"-[0-9]+", p) or p.startswith("-"):
            deny("kill-negative", "kill with a negative pid or group (%s) ends a whole process group or every process. Use: kill <numeric pid>." % p)
        if p == "0":
            deny("kill-zero", "kill 0 signals the whole process group. Use: kill <numeric pid>.")
        if not re.fullmatch(r"[1-9][0-9]*", p):
            deny("kill-nonliteral", "kill needs a literal numeric pid you started, not %r (a variable or substitution may hold pids you do not own). Use: kill <numeric pid>." % p[:30])

def strip_wrappers(seg):
    seg = list(seg)
    while seg:
        t = seg[0]
        if "=" in t and not t.startswith("-") and re.match(r"[A-Za-z_][A-Za-z0-9_]*=", t):
            seg = seg[1:]; continue
        w = base(t)
        if w in WRAPPERS:
            seg = seg[1:]
            takes = WRAPPERS[w]
            while seg and seg[0].startswith("-") and seg[0] != "--":
                o = seg[0]; seg = seg[1:]
                if o in takes and seg:
                    seg = seg[1:]
            if seg and seg[0] == "--":
                seg = seg[1:]
            if w == "timeout" and seg and re.fullmatch(r"[0-9.]+[smhd]?", seg[0]):
                seg = seg[1:]
            continue
        break
    return seg

def check_segment(seg, depth):
    seg = strip_wrappers(seg)
    if not seg:
        return
    prog = base(seg[0])
    args = seg[1:]
    if prog in KILL_NAMES:
        deny("pkill-killall", "%s kills by name or pattern and can end other sessions processes (CI runners, MCP servers, shells). Kill only PIDs you started: kill <numeric pid>." % prog)
    if prog == "kill":
        check_kill(args)
    if prog == "xargs":
        # xargs [opts] cmd ..: the pids arrive on stdin and are unknown to the caller
        rest = args
        takes = {"-n", "-I", "-P", "-L", "-d", "-E", "-s", "-a", "-J"}
        while rest and rest[0].startswith("-"):
            o = rest[0]; rest = rest[1:]
            if o in takes and rest:
                rest = rest[1:]
        inner = strip_wrappers(rest)
        if inner and base(inner[0]) in KILLERS:
            deny("xargs-kill", "xargs %s kills pids nobody checked (pgrep ... | xargs kill ends other agents processes). Kill only PIDs you started: kill <numeric pid>." % base(inner[0]))
        if inner:
            check_segment(inner, depth + 1)
    if prog == "find" and any(a in ("-exec", "-execdir", "-ok", "-okdir") for a in args):
        for i, a in enumerate(args):
            if a in ("-exec", "-execdir", "-ok", "-okdir") and i + 1 < len(args) and base(args[i + 1]) in KILLERS:
                deny("find-exec-kill", "find -exec %s kills by match. Kill only PIDs you started: kill <numeric pid>." % base(args[i + 1]))
    if prog in SHELLS and "-c" in args and depth < 6:
        i = args.index("-c")
        if i + 1 < len(args):
            analyse(args[i + 1], depth + 1)
    if prog == "eval" and depth < 6:
        analyse(" ".join(args), depth + 1)
    if prog in ("lockf", "flock") and "git" in seg and "push" in seg[seg.index("git"):]:
        deny("lock-git-push", "wrapping git push in a lock deadlocks when the pre-push hook takes the same lock (3600 s). Run a plain git push.")

RAW_KILL = re.compile(r"(^|[\s;&|(`$])(pkill|killall)(\s|$)|(^|[\s;&|(`$])kill\s+(-[A-Za-z0-9]+\s+)?(-1|0|\$\(|`)")

def analyse(c, depth=0):
    c = split_lines(c)
    for sub in substitutions(c):
        analyse(sub, depth + 1)
    try:
        tokens = shlex.split(c, comments=False)
    except ValueError:
        if RAW_KILL.search(c):
            deny("unparseable-kill", "unparseable command that names pkill/killall/kill-by-pattern: denied (fail closed for kills).")
        return
    segs, cur = [], []
    for t in tokens:
        # shlex does not split `a;b` or `a&&b` written without spaces: split attached separators on tokens that are not quoted words
        parts = re.split(r"(;|&&|\|\||\|&|\||&)", t) if re.search(r"[;&|]", t) and not re.search(r"\s", t) else [t]
        for p in parts:
            if p == "":
                continue
            if p in SEPS:
                if cur: segs.append(cur)
                cur = []
            else:
                cur.append(p)
    if cur: segs.append(cur)
    for seg in segs:
        check_segment(seg, depth)

analyse(cmd)
sys.exit(0)
'
