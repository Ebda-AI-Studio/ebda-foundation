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
# Also refused: fuser -k, killall5, skill, tmux kill-server; a $VAR command word on a line that names or assembles a kill word; inline interpreters
# (python -c / node -e / perl -e / ruby -e / awk / osascript -e / php -r ..) and shells fed by pipe or here-string whose code names a kill form; and the same words
# inside ssh / docker exec / su -c / env -S / busybox / parallel / watch / nsenter carriers.
# Seen through: command chains (; && || | & newline, ( ) { } do/then/else/! keywords), env assignments, sudo/doas/env/command/nohup/time/exec/nice/timeout/setsid wrappers, sh|bash|zsh -c|-lc|-ec "..",
# eval "..", and $(..) / backtick substitutions anywhere in the line. An unparseable line is NOT waved through: a raw scan for the same words still denies.
# Also denies `lockf/flock .. git push` (the 2026-10-25 deadlock: a pre-push hook that takes the same lock waits on its own parent for 3600 s).
# SCRIPT FILES (FIX-KILL-GUARD-2): a segment that RUNS a file (sh|bash|zsh f.sh, ./f.sh, source f.sh, . f.sh, python3 f.py, node f.js ..) has the file
# scanned with the same rules when it exists and is <= 256 KB (one level deep plus whatever it sources or runs, depth-capped); a file written by the SAME command
# (printf/echo/heredoc/tee > f.sh; bash f.sh) is judged from the command text. The deny message names the file.
# Tokenised with shlex and compared segment by segment, so `git commit -m "pkill -f x"` stays legal.
# stdin: Claude Code PreToolUse payload. exit 0 = allow (also for non-Bash tools and unparseable non-kill input), exit 2 = deny.
set -uo pipefail
payload="$(cat 2>/dev/null || true)"
printf '%s' "$payload" | python3 -I -c '
import glob, json, os, re, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
if d.get("tool_name") != "Bash":
    sys.exit(0)
cmd = (d.get("tool_input") or {}).get("command") or ""
RAW = cmd
CWD = d.get("cwd") or os.getcwd()
CURRENT_FILE = [None]
FILE_MODE = [False]
# inside a SCRIPT FILE only the by-pattern / kill-all forms are refused: a script that kills a pid variable it started is the policy-compliant way to stop its own child
FILE_SOFT = {"kill-nonliteral", "kill-no-pid", "unparseable-kill", "dollar-command"}
FILES_SEEN = set()
MAX_FILE = 4 * 1024 * 1024
CWDS = [CWD]
WRITES = {}   # abs path -> [(kind, value)] this command wrote / copied / appended: (src, path) | (text, str) | (raw, None)

def deny(rule, msg):
    if FILE_MODE[0] and rule in FILE_SOFT:
        return
    where = " (in script %s)" % CURRENT_FILE[0] if CURRENT_FILE[0] else ""
    sys.stderr.write("BLOCKED [%s]%s: %s\n" % (rule, where, msg))
    sys.exit(2)

KILL_NAMES = ("pkill", "killall", "killall5", "skill")
KILLERS = KILL_NAMES + ("kill",)
SEPS = {";", "&&", "||", "|", "&", "|&", "(", ")"}
WRAPPERS = {
    "sudo": {"-u", "-g", "-h", "-p", "-C", "-T", "-D"}, "doas": {"-u", "-C"}, "env": {"-u", "-C"}, "command": set(), "nohup": set(), "time": {"-f", "-o"},
    "exec": {"-a"}, "builtin": set(), "nice": {"-n"}, "ionice": {"-c", "-n", "-p"}, "setsid": set(), "stdbuf": {"-i", "-o", "-e"}, "timeout": {"-s", "-k"},
    "caffeinate": {"-t", "-w"}, "chrt": set(), "unbuffer": set(), "xcrun": set(), "gtimeout": {"-s", "-k"},
}
KEYWORDS = {"do", "then", "else", "elif", "if", "while", "until", "!", "{", "coproc", "}", "done", "fi", "esac"}
SHELLS = ("sh", "bash", "zsh", "dash", "ksh", "fish", "ash", "mksh", "tcsh", "csh", "rbash")
# programs that run a COMMAND STRING / code given as arguments: a raw scan of those arguments for kill words
CARRIERS = ("ssh", "docker", "podman", "kubectl", "su", "busybox", "parallel", "nsenter", "chroot", "watch", "script", "screen", "tmux", "at", "batch", "lima", "limactl", "orb", "multipass")
INLINE_FLAG = re.compile(r"-[A-Za-z]*[ceEpr][A-Za-z]*$|--eval$|--exec$")
INTERP = ("python", "python2", "python3", "node", "nodejs", "perl", "ruby", "php", "lua", "osascript", "deno", "bun", "tclsh", "pwsh")
ALWAYS_INLINE = ("awk", "gawk", "mawk", "gsed", "sed")
FRAGS = set()
for w_ in ("pkill", "killall", "kill"):
    for a in range(len(w_)):
        for b in range(a + 2, len(w_) + 1):
            FRAGS.add(w_[a:b])

def base(t):
    return t.rsplit("/", 1)[-1]

def decode_escapes(t):
    """what printf / echo -e would write: \\n \\t \\r, \\xHH, \\NNN octal, \\uHHHH (a literal backslash-n glued to a word hides it from a word-boundary scan)"""
    t = t.replace("\\n", "\n").replace("\\t", "\t").replace("\\r", "\r")
    t = re.sub(r"\\x([0-9A-Fa-f]{2})", lambda m: chr(int(m.group(1), 16)), t)
    t = re.sub(r"\\u([0-9A-Fa-f]{4})", lambda m: chr(int(m.group(1), 16)), t)
    t = re.sub(r"\\0?([0-7]{3})", lambda m: chr(int(m.group(1), 8)), t)
    return t

def danger_text(t):
    for v in (t, decode_escapes(t)):
        if raw_danger(v):
            return True
    return False

def raw_danger(t):
    """words that name a kill-by-pattern / kill-all form inside code or a command string"""
    if re.search(r"(?<![\w-])(pkill|killall5?)(?![\w-])", t): return True
    if re.search(r"(?<![\w-])fuser\b[^;|&\n]*\s-[A-Za-z]*k", t): return True
    if re.search(r"tmux\s+kill-server", t): return True
    if re.search(r"(?<![\w-])kill\b[^;\n|&]{0,60}?(pgrep|(?<![\w.])-1(?![\w.])|(?<![\w.-])0(?![\w.]))", t): return True
    return False

def interp_file_danger(t):
    """a script file in python/node/perl/..: a kill-by-pattern word counts only where code runs it (a call, backticks) or os.kill(-1|0), not in a comment, regex or message"""
    call = r"(system|exec\w*|spawn\w*|popen|run|call|check_output|check_call|shell_exec|passthru|qx|`)"
    if re.search(call + r"[^\n]{0,160}?(?<![\w-])(pkill|killall5?)(?![\w-])", t): return True
    if re.search(call + r"[^\n]{0,160}?(fuser\s+-[A-Za-z]*k|tmux\s+kill-server)", t): return True
    if re.search(r"kill\s*\(\s*(-1|0)\s*,", t): return True
    return False

def strip_heredocs(c):
    """data heredocs of a script file are not commands (a heredoc fed to a shell is kept)"""
    out, skip = [], None
    for line in c.split("\n"):
        if skip is not None:
            if line.strip() == skip:
                skip = None
            continue
        out.append(line)
        m = re.search(r"<<-?\s*[\x27\"]?([A-Za-z_][A-Za-z0-9_]*)[\x27\"]?", line)
        if m and not re.match(r"\s*(sudo\s+)?(ba|z|da)?sh\b", line):
            skip = m.group(1)
    return "\n".join(out)

def tokenize(s):
    """shell-ish tokens: quotes honoured; ; && || | & ( ) and newline are their own tokens outside quotes (a quoted | stays inside its word); redirect words stay attached"""
    toks, cur, q, has = [], [], None, False
    i, n = 0, len(s)
    def flush():
        nonlocal cur, has
        if has or cur:
            toks.append("".join(cur))
        cur, has = [], False
    while i < n:
        c = s[i]
        if q:
            if c == q:
                q = None
            elif q == "\"" and c == "\\" and i + 1 < n and s[i + 1] in "\"\\$`":
                cur.append(s[i + 1]); i += 1
            elif q == "\"" and c == "$" and i + 1 < n and s[i + 1] == "(":
                # a $( .. ) inside double quotes is one opaque piece of the word (its own quotes must not close ours); substitutions() analyses its body separately
                depth, j, iq = 1, i + 2, None
                while j < n and depth:
                    ch = s[j]
                    if iq:
                        if ch == iq: iq = None
                    elif ch in ("\x27", "\""): iq = ch
                    elif ch == "(": depth += 1
                    elif ch == ")": depth -= 1
                    j += 1
                cur.append(s[i:j]); i = j - 1
            else:
                cur.append(c)
        elif c == "\\" and i + 1 < n:
            cur.append(s[i + 1]); has = True; i += 1
        elif c == "$" and i + 1 < n and s[i + 1] == "\x27":
            # ANSI-C quoting $x27..x27: the $ is not part of the word and the escapes are decoded (echo $x27pkill x27 writes the word)
            j = i + 2
            while j < n and not (s[j] == "\x27" and s[j - 1] != "\\"):
                j += 1
            cur.append(decode_escapes(s[i + 2:j])); has = True; i = j
        elif c in ("\x27", "\""):
            q = c; has = True
        elif c in " \t\r":
            flush()
        elif c == "\n":
            flush(); toks.append(";")
        elif c in ";()":
            flush(); toks.append(c)
        elif c == "|":
            flush()
            if i + 1 < n and s[i + 1] in "|&":
                toks.append("|" + s[i + 1]); i += 1
            else:
                toks.append("|")
        elif c == "&":
            if (i > 0 and s[i - 1] in "<>") or (i + 1 < n and s[i + 1] == ">"):
                cur.append(c); has = True
            else:
                flush()
                if i + 1 < n and s[i + 1] == "&":
                    toks.append("&&"); i += 1
                else:
                    toks.append("&")
        else:
            cur.append(c); has = True
        i += 1
    if q:
        return None
    flush()
    return toks

def substitutions(s):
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

REDIR = re.compile(r"^[0-9]*[<>]{1,3}&?[^\s]*$|^&>[^\s]*$")

def drop_redirects(args):
    out, skip = [], False
    for a in args:
        if skip:
            skip = False; continue
        if REDIR.match(a):
            if re.fullmatch(r"&>>?|[0-9]*[<>]{1,3}&?", a):
                skip = True
            continue
        out.append(a)
    return out

def check_kill(args):
    args = drop_redirects(args)
    if args in (["-l"], ["-L"]):
        return
    rest = list(args)
    if rest and rest[0] in ("-s", "-n", "--signal"):
        rest = rest[2:]
    elif rest and rest[0] != "--" and re.fullmatch(r"-[A-Za-z0-9]+", rest[0]):
        rest = rest[1:]
    if rest and rest[0] == "--":
        rest = rest[1:]
    if not rest:
        deny("kill-no-pid", "kill with no literal pid (kill -1 / kill -9 style calls hit every process). Use: kill <numeric pid>.")
    for p in rest:
        if p.startswith("-"):
            deny("kill-negative", "kill with a negative pid or group (%s) ends a whole process group or every process. Use: kill <numeric pid>." % p)
        if p == "0":
            deny("kill-zero", "kill 0 signals the whole process group. Use: kill <numeric pid>.")
        if not re.fullmatch(r"[1-9][0-9]*", p):
            deny("kill-nonliteral", "kill needs a literal numeric pid you started, not %r (a variable or substitution may hold pids you do not own). Use: kill <numeric pid>." % p[:30])

def strip_wrappers(seg, depth):
    seg = list(seg)
    while seg:
        t = seg[0]
        if re.match(r"[A-Za-z_][A-Za-z0-9_]*=", t):
            seg = seg[1:]; continue
        if t in KEYWORDS:
            seg = seg[1:]; continue
        w = base(t)
        if w in WRAPPERS:
            seg = seg[1:]
            takes = WRAPPERS[w]
            while seg and seg[0].startswith("-") and seg[0] != "--":
                o = seg[0]; seg = seg[1:]
                if w == "env" and o in ("-S", "--split-string") and seg:
                    words = [x for x in (tokenize(seg[0]) or []) if x not in SEPS]
                    seg = words + seg[1:]
                    continue
                if o in takes and seg:
                    seg = seg[1:]
            if seg and seg[0] == "--":
                seg = seg[1:]
            if w in ("timeout", "gtimeout") and seg and re.fullmatch(r"[0-9.]+[smhd]?", seg[0]):
                seg = seg[1:]
            continue
        break
    return seg

def shell_code(args):
    """the argument after a short-option cluster that contains c (-c, -lc, -ec, -xc ..)"""
    for i, a in enumerate(args):
        if re.fullmatch(r"-[A-Za-z]*c[A-Za-z]*", a) and i + 1 < len(args):
            return args[i + 1]
    return None

def check_segment(seg, depth, prev):
    seg = strip_wrappers(seg, depth)
    if not seg:
        return
    prog = base(seg[0])
    args = drop_redirects(seg[1:])
    if prog == "busybox" and args and base(args[0]) in SHELLS:
        # busybox sh f.sh: the applet is a shell
        seg = seg[1:]
        prog = base(seg[0])
        args = drop_redirects(seg[1:])
    if seg[0].startswith("$"):
        frag = any(v.strip("\x27\"") in FRAGS for v in re.findall(r"=([^\s;&|]*)", RAW))
        if danger_text(RAW) or frag:
            deny("dollar-command", "a variable as the command word on a line that names or assembles a kill word (P=pkill; $P x): refused. Write the real command.")
    if prog in KILL_NAMES:
        deny("pkill-killall", "%s kills by name or pattern and can end other sessions processes (CI runners, MCP servers, shells). Kill only PIDs you started: kill <numeric pid>." % prog)
    if prog == "kill":
        check_kill(args)
    if prog == "fuser" and any(re.fullmatch(r"-[A-Za-z]*k[A-Za-z]*", a) for a in args):
        deny("fuser-kill", "fuser -k kills whatever holds a file or port, not a pid you started. Look the owner up with fuser/lsof, then kill <numeric pid> of YOUR process.")
    if prog == "tmux" and "kill-server" in args:
        deny("tmux-kill-server", "tmux kill-server ends every agent session on the host.")
    if prog == "xargs":
        rest = args
        takes = {"-n", "-I", "-P", "-L", "-d", "-E", "-s", "-a", "-J"}
        while rest and rest[0].startswith("-"):
            o = rest[0]; rest = rest[1:]
            if o in takes and rest:
                rest = rest[1:]
        inner = strip_wrappers(rest, depth)
        if inner and base(inner[0]) in KILLERS:
            deny("xargs-kill", "xargs %s kills pids nobody checked (pgrep ... | xargs kill ends other agents processes). Kill only PIDs you started: kill <numeric pid>." % base(inner[0]))
        if inner and base(inner[0]) in SHELLS + INTERP and depth < 6:
            for f in redirect_sources(seg)[:20]:
                for g in expand_paths(f):
                    scan_script(g, "shell", depth)
        if inner:
            check_segment(inner, depth + 1, None)
    if prog == "find" and any(a in ("-exec", "-execdir", "-ok", "-okdir") for a in args):
        for i, a in enumerate(args):
            if a in ("-exec", "-execdir", "-ok", "-okdir") and i + 1 < len(args) and base(args[i + 1]) in KILLERS:
                deny("find-exec-kill", "find -exec %s kills by match. Kill only PIDs you started: kill <numeric pid>." % base(args[i + 1]))
    if prog in SHELLS and depth < 6:
        code = shell_code(args)
        if code is not None:
            analyse(code, depth + 1)
        if "<<<" in seg:
            j = seg.index("<<<")
            if j + 1 < len(seg): analyse(seg[j + 1], depth + 1)
        if code is None and prev and all(a.startswith("-") for a in args) and danger_text(" ".join(prev)):
            deny("pipe-to-shell", "a shell fed by a pipe whose text names a kill-by-pattern form: refused.")
    if prog == "eval" and depth < 6:
        analyse(" ".join(args), depth + 1)
    inline = (prog in INTERP and any(INLINE_FLAG.match(a) for a in args)) or prog in ALWAYS_INLINE or (prog == "deno" and "eval" in args)
    if prog in INTERP and not inline and depth < 6:
        fa0 = [a for a in args if not a.startswith("-")]
        if not fa0:
            bodies = []
            for i, t in enumerate(seg):
                m = re.fullmatch(r"<<-?(\w+)", t)
                if m:
                    bodies.append(heredoc_body(m.group(1)))
                elif t == "<<<" and i + 1 < len(seg):
                    bodies.append(seg[i + 1])
            if any(danger_text(b_) for b_ in bodies):
                deny("inline-interpreter", "%s reads code from a heredoc / here-string that names a kill-by-pattern / kill-all form: refused. Kill only PIDs you started: kill <numeric pid>." % prog)
    if inline and danger_text(" ".join(args)):
        deny("inline-interpreter", "inline %s code that names a kill-by-pattern / kill-all form: refused. Kill only PIDs you started: kill <numeric pid>." % prog)
    if prog in CARRIERS and danger_text(" ".join(args)):
        deny("remote-kill", "%s carries a command that names a kill-by-pattern / kill-all form: refused. Kill only PIDs you started: kill <numeric pid>." % prog)
    # a segment that runs a FILE (or reads script text from stdin)
    if depth < 6:
        if prog in SHELLS:
            syntax_only = any(re.fullmatch(r"-[A-Za-z]*n[A-Za-z]*", a) for a in args)
            fa = shell_file_arg(args)
            for k, a in enumerate(args):
                if a in ("--rcfile", "--init-file") and k + 1 < len(args):
                    for f in expand_paths(args[k + 1]): scan_script(f, "shell", depth)
                elif a.startswith("--rcfile=") or a.startswith("--init-file="):
                    for f in expand_paths(a.split("=", 1)[1]): scan_script(f, "shell", depth)
            if shell_code(args) is not None or "<<<" in seg or syntax_only:
                pass
            elif fa is not None and fa not in ("-s", "-", "/dev/stdin"):
                for f in expand_paths(fa): scan_script(f, "shell", depth)
            else:
                stdin_scripts(seg, prev, depth)
        elif prog in ("source", "."):
            if args:
                for f in expand_paths(args[0]): scan_script(f, "shell", depth)
            else:
                stdin_scripts(seg, prev, depth)
        elif (prog in INTERP or prog in ("awk",)) and not inline:
            fa = [a for a in args if not a.startswith("-")]
            if fa and prog != "awk":
                for f in expand_paths(fa[0]): scan_script(f, "interp", depth)
        elif "/" in seg[0] and prog not in KILLERS:
            for f in expand_paths(seg[0]): scan_script(f, "auto", depth)
    if prog in ("lockf", "flock") and "git" in seg and "push" in seg[seg.index("git"):]:
        deny("lock-git-push", "wrapping git push in a lock deadlocks when the pre-push hook takes the same lock (3600 s). Run a plain git push.")

def resolve(path):
    return os.path.normpath(os.path.join(CWDS[-1], os.path.expanduser(path)))

def brace_expand(w):
    m = re.search(r"\{([^{}]*,[^{}]*)\}", w)
    if not m:
        return [w]
    out = []
    for alt in m.group(1).split(","):
        out.extend(brace_expand(w[:m.start()] + alt + w[m.end():]))
    return out[:200]

def expand_paths(arg):
    """a script argument with * ? [ or {a,b}: every match (capped). An argument built by a substitution or variable cannot be expanded: not scanned (residual)."""
    if "$" in arg or "`" in arg:
        return []
    if not re.search(r"[*?\[{]", arg):
        return [arg]
    out = []
    for w in brace_expand(arg):
        if re.search(r"[*?\[]", w):
            out.extend(sorted(glob.glob(resolve(w)))[:200])
        else:
            out.append(w)
    return out[:200]

def shell_file_arg(args):
    """the script a shell runs: skip options, including those that take a value (-o NAME, -eo pipefail, +o, -O shopt)"""
    i = 0
    while i < len(args):
        a = args[i]
        if a == "--":
            return args[i + 1] if i + 1 < len(args) else None
        if a in ("--rcfile", "--init-file"):
            i += 2
            continue
        if a in ("-o", "+o", "-O", "+O") or re.fullmatch(r"[-+][A-Za-z]*[oO]", a):
            i += 2
            continue
        if a.startswith("-") or a.startswith("+"):
            i += 1
            continue
        return a
    return None

def redirect_sources(seg):
    out = []
    for i, t in enumerate(seg):
        m = re.fullmatch(r"[0-9]*<([^<&(].*)", t)
        if m:
            out.append(m.group(1))
        elif re.fullmatch(r"[0-9]*<", t) and i + 1 < len(seg):
            out.append(seg[i + 1])
    return out

def redirect_write_targets(seg):
    out = []
    for i, t in enumerate(seg):
        m = re.fullmatch(r"[0-9]*(>>?)([^>&].*)", t)
        if m:
            out.append((resolve(m.group(2)), m.group(1) == ">>"))
        elif re.fullmatch(r"[0-9]*>>?", t) and i + 1 < len(seg):
            out.append((resolve(seg[i + 1]), t.endswith(">>")))
    return [(p, a) for p, a in out if not p.startswith("/dev/")]

def heredoc_body(delim):
    lines = RAW.split("\n")
    pat = re.compile(r"(?<!<)<<-?\s*[\x27\"]?" + re.escape(delim) + r"[\x27\"]?(\s|$|;|\))")
    for i, ln in enumerate(lines):
        if pat.search(ln):
            body = []
            for nxt in lines[i + 1:]:
                if nxt.strip() == delim:
                    break
                body.append(nxt)
            return "\n".join(body)
    return ""

def printf_text(args):
    if not args:
        return ""
    fmt, rest = args[0], iter(args[1:])
    out = re.sub(r"%[-0-9.]*[sbdixXfcu]", lambda m: next(rest, ""), fmt)
    left = " ".join(rest)
    return out + ((" " + left) if left else "")

def prog_text(w):
    """what a printf / echo segment writes"""
    prog = base(w[0])
    args = drop_redirects(w[1:])
    if prog == "printf":
        return decode_escapes(printf_text(args))
    return decode_escapes(" ".join(a for a in args if not re.fullmatch(r"-[neE]+", a)))

def payload_text(w, seg, prev):
    """the text a segment hands to a file: printf / echo arguments (escapes decoded), a heredoc body, a here-string, or what a previous printf / echo piped in"""
    parts = []
    for i, t in enumerate(seg):
        m = re.fullmatch(r"<<-?(\w+)", t)
        if m:
            parts.append(heredoc_body(m.group(1)))
        elif t == "<<<" and i + 1 < len(seg):
            parts.append(seg[i + 1])
    if w and base(w[0]) in ("printf", "echo"):
        parts.append(prog_text(w))
    if not parts and prev:
        pw = strip_wrappers(prev, 99)
        if pw and base(pw[0]) in ("printf", "echo"):
            parts.append(prog_text(pw))
    return "\n".join(parts)

def operands(args, valued=()):
    out, i = [], 0
    while i < len(args):
        a = args[i]
        if a in valued:
            i += 2
            continue
        if a.startswith("-") and a != "-":
            i += 1
            continue
        out.append(a)
        i += 1
    return out

def add_write(path, items, append):
    if append:
        WRITES.setdefault(path, []).extend(items)
    else:
        WRITES[path] = list(items)

def judge(text, path, kind, depth):
    """one set of rules for the text of a script, whether the file exists or this command is writing it: comments are prose, data heredocs skipped, by-pattern forms only"""
    if kind in ("auto", "autox"):
        first = text.split("\n", 1)[0]
        kind = "interp" if re.match(r"#!.*\b(python[0-9.]*|node|nodejs|perl|ruby|php|lua|deno|bun)\b", first) else "shell"
    prev_file = CURRENT_FILE[0]
    prev_mode = FILE_MODE[0]
    prev_cwds = list(CWDS)
    CURRENT_FILE[0] = path
    try:
        FILE_MODE[0] = True
        if kind == "interp":
            if interp_file_danger(text):
                deny("script-file", "the script %s names a kill-by-pattern / kill-all form: refused. Kill only PIDs you started: kill <numeric pid>." % path)
        else:
            analyse(strip_heredocs(text), depth + 1)
    finally:
        CURRENT_FILE[0] = prev_file
        FILE_MODE[0] = prev_mode
        CWDS[:] = prev_cwds

def stdin_scripts(seg, prev, depth):
    """bash < f, bash -s < f, bash /dev/stdin < f, cat f | bash, bash <(cat f): the text arrives on stdin, so read its source"""
    srcs = list(redirect_sources(seg))
    if prev and base(prev[0]) == "cat":
        srcs += [a for a in prev[1:] if not a.startswith("-")]
    for m in re.finditer(r"<\(\s*cat\s+([^\s)]+)", RAW):
        srcs.append(m.group(1))
    for f in srcs[:20]:
        for g in expand_paths(f):
            scan_script(g, "shell", depth)

def scan_script(path, kind, depth):
    """kind: shell | interp | auto (shebang decides). Existing small text file: scan its content with the same rules. Missing file: judged from the text of this command."""
    p = resolve(path)
    if depth >= 6 or p in FILES_SEEN:
        return
    FILES_SEEN.add(p)
    if not os.path.isfile(p):
        items = WRITES.get(p)
        if not items:
            return
        texts = [v for k, v in items if k == "text"]
        for k, v in items:
            if k == "src":
                FILES_SEEN.discard(v)
                scan_script(v, "autox" if kind == "auto" else kind, depth + 1)
            elif k == "raw" and danger_text(RAW):
                deny("script-file", "this command writes %s from a source it cannot read and runs it, and its text names a kill-by-pattern / kill-all form: refused." % path)
        if texts:
            judge("\n".join(texts), path, "autox" if kind == "auto" else kind, depth)
        return
    try:
        size = os.path.getsize(p)
        with open(p, "rb") as fh:
            raw = fh.read(MAX_FILE + 1)
    except OSError:
        return
    if kind == "auto" and not os.access(p, os.X_OK):
        return
    if b"\x00" in raw[:2048]:
        return
    if size > MAX_FILE:
        deny("script-file", "the script %s is larger than %d MB and cannot be scanned for kill forms: refused (fail closed). Split it or run a smaller file." % (path, MAX_FILE // (1024 * 1024)))
    judge(raw.decode("utf-8", "ignore"), path, kind, depth)

def track_effects(seg, prev=None):
    """cd / pushd change where later relative script paths resolve; every write, append, copy, tee, dd and install records what a file will hold, so a file that does not exist yet is judged from it"""
    wts = redirect_write_targets(seg)
    w = strip_wrappers(seg, 99)
    cmdw = drop_redirects(w) if w else []
    prog = base(cmdw[0]) if cmdw else None
    args = cmdw[1:]
    if prog in ("cd", "pushd"):
        tgt = [a for a in args if not a.startswith("-")]
        if tgt and "$" not in tgt[0] and "`" not in tgt[0] and tgt[0] != "-":
            CWDS[-1] = resolve(tgt[0])
    elif prog in ("cp", "mv", "ln", "install"):
        ops = operands(args, ("-m", "-o", "-g", "-S", "-t", "-T", "--mode", "--owner", "--group"))
        if len(ops) == 2:
            add_write(resolve(ops[1]), [("src", resolve(ops[0]))], False)
    elif prog == "cat":
        items = [("src", resolve(a)) for a in args if not a.startswith("-")]
        pay = payload_text(cmdw, seg, None)
        if pay.strip():
            items.append(("text", pay))
        for t, ap in wts:
            add_write(t, items, ap)
    elif prog == "tee":
        srcs = [("src", resolve(x)) for x in redirect_sources(seg)]
        if not srcs and prev and base(prev[0]) == "cat":
            srcs = [("src", resolve(x)) for x in prev[1:] if not x.startswith("-")]
        items = srcs
        if not items:
            pay = payload_text(cmdw, seg, prev)
            if pay.strip():
                items = [("text", pay)]
        for x in args:
            if not x.startswith("-"):
                add_write(resolve(x), items, "-a" in args)
    elif prog == "dd":
        kv = dict(x.split("=", 1) for x in args if "=" in x)
        if "of" in kv:
            if "if" in kv:
                add_write(resolve(kv["of"]), [("src", resolve(kv["if"]))], False)
            else:
                pay = payload_text(cmdw, seg, prev)
                add_write(resolve(kv["of"]), [("text", pay)] if pay.strip() else [("raw", None)], False)
    elif prog in ("printf", "echo"):
        pay = payload_text(cmdw, seg, None)
        for t, ap in wts:
            add_write(t, [("text", pay)], ap)
    elif wts:
        for t, ap in wts:
            add_write(t, [("raw", None)] if prog else [], ap)

def strip_comments(c):
    """a # that starts a word (outside quotes) is a comment to end of line: its words and backticks are prose, not commands"""
    out = []
    for line in c.split("\n"):
        q, i, cut = None, 0, None
        while i < len(line):
            ch = line[i]
            if q:
                if ch == q:
                    q = None
                elif ch == "\\" and q == "\"":
                    i += 1
            elif ch == "\\":
                i += 1
            elif ch in ("\x27", "\""):
                q = ch
            elif ch == "#" and (i == 0 or line[i - 1] in " \t;&|("):
                cut = i
                break
            i += 1
        out.append(line if cut is None else line[:cut])
    return "\n".join(out)

def analyse(c, depth=0):
    c = strip_comments(c)
    for sub in substitutions(c):
        analyse(sub, depth + 1)
    tokens = tokenize(c)
    if tokens is None:
        if danger_text(c):
            deny("unparseable-kill", "unparseable command that names pkill/killall/kill-by-pattern: denied (fail closed for kills).")
        return
    segs, cur = [], []
    for t in tokens:
        if t in SEPS:
            if cur: segs.append(cur)
            cur = []
            if t in ("(", ")"):
                segs.append([t])
        else:
            cur.append(t)
    if cur: segs.append(cur)
    prev = None
    scope = []
    groups = []      # payload texts of the echo / printf segments inside each open { .. } or ( .. ) group
    pending = None   # a just-closed subshell group waiting for a redirect on the next segment
    for seg in segs:
        if pending is not None:
            gp, pending = pending, None
            if seg and re.match(r"[0-9]*>", seg[0]):
                for t, ap in redirect_write_targets(seg):
                    add_write(t, [("text", "\n".join(gp))], ap)
                continue
        if seg == ["("]:
            scope.append(CWDS[-1]); groups.append([]); continue
        if seg == [")"]:
            if scope: CWDS[-1] = scope.pop()
            if groups: pending = groups.pop()
            continue
        if seg[0] == "{":
            groups.append([])
        if seg[0] == "}":
            gp = groups.pop() if groups else []
            for t, ap in redirect_write_targets(seg):
                add_write(t, [("text", "\n".join(gp))], ap)
            prev = seg
            continue
        check_segment(seg, depth, prev)
        track_effects(seg, prev)
        if groups:
            gw = strip_wrappers(seg, 99)
            if gw and base(gw[0]) in ("printf", "echo"):
                groups[-1].append(prog_text(gw))
        prev = seg

analyse(cmd)
sys.exit(0)
'
