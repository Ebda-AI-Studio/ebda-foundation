#!/usr/bin/env bash
# action-table.sh - PreToolUse guard for the action table (canon D02-015, constitution rule 9): act alone on reversible/informational work,
# WAIT for Ahmad on money out, refunds, disputes, legal promises, irreversible sends, and merging around the gate.
# A Bash command or MCP tool call that matches a `queued` rule in os/config/action-table.json is DENIED (exit 2) and parked in the approvals-queue
# file (decision / default taken / cost if wrong) so the session keeps working through the rest of its plan. `auto` rules are explicit carve-outs
# for ONE simple command (they never hide a following command); an unmatched call is allowed.
#
# FAILS CLOSED: a missing/invalid config (for Bash and MCP calls), an unparsable payload, an unbalanced quote, a missing python3 or an internal
# error all DENY (exit 2). Parsing is shell-aware: ; && || | newlines, (cmd), $(cmd), backticks, bash -c, eval, find -exec, wrappers (sudo -u x,
# env -i, timeout, nohup, xargs ...), VAR=value; $VAR, heredoc bodies fed to a shell/python/node.
#
# APPROVAL (unforgeable by text): an approval is a line in $ACTION_TABLE_DIR/approved.tsv (default ~/.claude/action-table/) carrying an HMAC-SHA256
# over the action id and the quote, keyed by a 600-mode key in that directory. Only os/ops/action-table-approve.sh writes it, and it refuses without
# a TTY, so it is run from Ahmad's own terminal. This hook denies any tool call that reads, writes or runs those (Bash text, Read/Write/Edit/Grep/Glob
# paths). A hand-written `- status: approved` in the queue file is ignored. Honest limit: this stops accidental edits, prompt injection and a
# restricted agent; a same-user process with unrestricted shell outside this hook could still read the key.
#
# NOT REGISTERED (no `claude-hook:` marker on purpose: dead-gate-detect would flag a declared hook wired to nothing). Installing = one line in
# os/ops/install-hooks.sh (PreToolUse<TAB>hooks/action-table.sh), done only when Ahmad says so.
# Env: ACTION_TABLE_CONFIG, ACTION_TABLE_QUEUE (default ~/.claude/handoff/approvals-queue.md), ACTION_TABLE_DIR, CLAUDE_SESSION_ID.
# stdin: Claude Code PreToolUse payload. exit 0 = allow, exit 2 = deny. Secrets are masked in the queue entry; values are never printed.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export AT_HERE="$HERE"
command -v python3 > /dev/null 2>&1 || { echo "action-table: python3 not found - denying (the gate cannot run)" >&2; exit 2; }
payload="$(cat 2> /dev/null || true)"
printf '%s' "$payload" | python3 -I -c '
import base64, glob, hashlib, hmac, json, os, re, shlex, sys, time

def deny(msg):
    sys.stderr.write("BLOCKED by the action table: %s\n" % msg)
    sys.exit(2)

def main():
    here = os.environ.get("AT_HERE", "")
    cands = [os.path.join(here, "..", "..", "config", "action-table.json"), os.path.join(here, "..", "config", "action-table.json"),
             os.path.expanduser("~/.claude/config/action-table.json")]
    if os.environ.get("ACTION_TABLE_CONFIG"):
        cands = [os.environ["ACTION_TABLE_CONFIG"]]  # an explicit path is the only candidate: a typo must not fall back
    cfg_path = next((c for c in cands if c and os.path.isfile(c)), "")
    try:
        d = json.load(sys.stdin)
        assert isinstance(d, dict)
    except Exception:
        deny("unparsable tool payload (failing closed)")
    name, inp = d.get("tool_name") or "", d.get("tool_input") or {}
    if not isinstance(inp, dict):
        deny("tool_input is not an object (failing closed)")
    gated = name == "Bash" or name.startswith("mcp__")
    cfg = None
    try:
        if cfg_path:
            cfg = json.load(open(cfg_path))
            assert isinstance(cfg.get("queued"), list) and isinstance(cfg.get("auto"), list)
    except Exception:
        cfg = None
    guard_dir = os.path.expanduser(os.environ.get("ACTION_TABLE_DIR") or "~/.claude/action-table")

    # --- the approval store is off limits to tool calls: resolved (realpath, globs, cd, ~, $HOME) not just substring
    guard_strs = {guard_dir, ".claude/action-table/", ".claude/action-table\"", "~/.claude/action-table", "action-table.key", "approved.tsv"}
    GR = os.path.realpath(guard_dir)
    RECURSIVE = {"find", "grep", "egrep", "fgrep", "rg", "ag", "tree", "du", "tar", "zip", "rsync", "cp", "scp", "ls -R"}
    def touches(path_str, cwd, recursive):
        t = os.path.expandvars(os.path.expanduser(path_str))
        cands = glob.glob(os.path.join(cwd, t)) or [os.path.join(cwd, t)]
        for c in cands:
            rc = os.path.realpath(c)
            if rc == GR or rc.startswith(GR + os.sep):
                return True
            if recursive and GR.startswith(rc + os.sep):
                return True
        return False
    if not name == "Bash" and not name.startswith("mcp__"):
        recursive = name in ("Grep", "Glob")
        for k in ("file_path", "path", "notebook_path"):
            v = inp.get(k)
            if isinstance(v, str) and touches(v, os.getcwd(), recursive):
                deny("the approval store (%s) is not reachable by tool calls; approvals are made from Ahmad terminal with action-table-approve.sh" % guard_dir)
        for k in ("pattern", "glob"):
            v = inp.get(k)
            if isinstance(v, str) and (name == "Glob" or k == "glob") and re.search(r"action-t|approved\.tsv", v):
                deny("the approval store is not reachable by tool calls")
    if not gated:
        sys.exit(0)
    if cfg is None:
        deny("config missing or invalid (%s): the gate cannot decide, so it denies (failing closed). Fix os/config/action-table.json" % (cfg_path or "not found"))

    def ref(v):
        return cfg.get(v[1:], []) if isinstance(v, str) and v.startswith("$") else v
    def search(p, s):
        return re.search(p, s) is not None if p else True
    SHELLOUT = re.compile(r"subprocess|\bsystem\b|popen|\bexec|spawn|check_output|%x|`|\bshell\b|smtplib|nodemailer|sendmail", re.I)
    INLINE_ARG = re.compile(r"^(-c|-e|-p|--eval|--print)\s")
    # inline code is DATA (a string, a markdown edit) unless it can run a program or open a connection: only then is a queued name or a payment
    # host inside it judged. Anything that executes, spawns, evals or talks to the network (python, node, perl, ruby, php, awk) counts.
    EXEC = re.compile(r"subprocess|os\.(system|exec\w*|popen|spawn\w*)|popen|\bpty\b|child_process|worker_threads|\bexec(?!ut)|\beval\b|spawn|check_output|\bfetch\b|urllib|requests|httpx|aiohttp|http\.client|httplib|socket|smtplib|nodemailer|sendmail|ftplib|telnetlib|xmlrpc|websocket|Net::|LWP|HTTP::|IO::|readpipe|\bopen\b[^;\n]*\||\b(read|readlines|foreach|binread|new|load)\s*\(?\s*[\x22\x27]\s*\||open-uri|\bssl\b|\bconnect\s*\(|\bsystem\s*[(\x22\x27]|\bqx[\s{(/]|%x|passthru|proc_open|Open3|file_get_contents|fopen\s*\(|curl|wget|axios|undici|node-fetch|XMLHttp|__import__|importlib|\x60|\|\s*getline|\|&|print[^;\n]*\|\s*[\x22\x27]|\b(import|require|from)\b[^;\n]{0,40}\b(https?|net|tls|ssl|dgram|http2|child_process|open-uri)\b", re.I)
    PIPE_STR = re.compile(r"[\x22\x27]\s*\|")
    def can_exec(prog, argv):
        # Ruby, Perl and PHP can run a command from too many string shapes (a leading pipe, %q(), a variable) to list: their inline text is always judged, as on main.
        # Only python, node and awk (the register-edit false positive) are data unless the EXEC pattern shows they can run or connect.
        return prog in ("ruby", "perl", "php") or EXEC.search(argv) is not None
    def bash_match(spec, prog, argv, ind=False):
        progs = ref(spec.get("prog"))
        if progs is not None and prog not in progs:
            return False
        # a rule that only applies when the program was reached indirectly (variable command word, xargs, find -exec, named inside inline code)
        if spec.get("indirect_only") and not ind:
            return False
        # a name inside inline code text (python -c, a heredoc body) is DATA unless the code can shell out or send mail itself
        if spec.get("inline_needs_shellout") and INLINE_ARG.match(argv) and not SHELLOUT.search(argv):
            return False
        if spec.get("inline_needs_exec") and not can_exec(prog, argv):
            return False
        if not search(spec.get("argv_re", ""), argv):
            return False
        for p in spec.get("argv_all", []):
            if not search(cfg.get(p[1:], "") if p.startswith("$") else p, argv):
                return False
        for p in spec.get("argv_unless", []):  # a carve-out inside ONE rule: a match means "this is the known-safe shape", the rule does not apply
            if re.search(p, argv):
                return False
        return True

    WRAP_ARG = {"sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U", "-r", "-t"}, "doas": {"-u", "-C"},
                "env": {"-u", "-C", "--unset", "--chdir"}, "timeout": {"-s", "-k", "--signal", "--kill-after"},
                "nice": {"-n"}, "ionice": {"-c", "-n", "-p"}, "xargs": {"-I", "-n", "-P", "-L", "-s", "-d", "-E", "-a"}, "stdbuf": {"-i", "-o", "-e"}}
    KEYWORDS = {"then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "command", "builtin", "exec", "nohup", "setsid", "caffeinate", "coproc"}
    SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "fish"}
    INTERP = {"python", "python3", "node", "deno", "bun", "tsx", "ruby", "perl", "awk", "gawk", "php", "lua"}
    PUNCT = set(";&|()<>\n")
    PURE = {"stripe", "sendmail", "mail", "mutt", "msmtp", "swaks", "wacli"}  # programs whose every use is a queued class: data-driven args are denied
    DATA_ONLY = {"git", "echo", "printf", "grep", "egrep", "fgrep", "rg", "ag", "cat", "ls", "head", "tail", "wc", "sed", "diff", "cp", "mv", "rm", "mkdir",
                 "touch", "jq", "gh", "sort", "uniq", "tee", "test", "[", "[[", "true", "false", "cd", "pwd", "open", "say", "tr", "cut", "brain-send",
                 "brain-send.sh", "notify.sh", "vitest", "tsc", "prettier", "shellcheck",
                 # read-only measuring tools: a name or a $VAR / $(cat file) / glob among their arguments is data, not a command. NOT awk: its program can system() a queued
                 # program, so awk text keeps being judged. find -exec / -execdir / -ok are still unwrapped below and judged as commands.
                 "find", "du", "df", "cut", "comm", "stat", "date", "basename", "dirname", "realpath", "readlink", "column", "paste", "seq", "file", "nl", "rev", "tac"}
    # programs whose single-quoted arguments may hold a literal backtick as plain text (a regex, a markdown snippet): the shell does NOT run it there.
    # perl / ruby / php / shells / eval are excluded: they run backticks in their own code text, so those keep the old split-on-backtick reading.
    MASK_OK = DATA_ONLY | {"awk", "gawk", "python", "python3", "node", "deno", "bun", "tsx", "lua"}
    class Seg(list):
        ind = False  # reached indirectly: variable command word, xargs, find -exec, a program named inside inline code
    QPROGS = set()
    for _r in cfg["queued"]:
        _p = ref(_r.get("bash", {}).get("prog"))
        if isinstance(_p, list):
            QPROGS |= set(_p)
    QPROGS -= (SHELLS | INTERP | {"npx", "npm", "pnpm", "yarn", "bun", "bunx"})
    CURL_ARG = set("XdFTHouAbemwKcDCQ")
    def expand_clusters(seg):
        """curl/wget short-flag clusters: -sXPOST -> -s -X POST, -sd -> -s -d (the rest of a cluster after an argument flag is its argument)."""
        out = [seg[0]]
        for t in seg[1:]:
            if re.match(r"^-[A-Za-z]{2,}", t):
                cl = t[1:]
                for i, ch in enumerate(cl):
                    out.append("-" + ch)
                    if ch in CURL_ARG:
                        if cl[i + 1:]:
                            out.append(cl[i + 1:])
                        break
            else:
                out.append(t)
        return out
    ASSIGN = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
    HEREDOC = re.compile(r"<<-?[ \t]*([\x27\"]?)(\w+)\1([^\n]*)\n(.*?)\n[ \t]*\2(?=\n|$)", re.S)

    def lex(cmd):
        lx = shlex.shlex(cmd.replace("`", " ; "), posix=True, punctuation_chars=";&|()<>\n")
        lx.whitespace = " \t\r"
        lx.whitespace_split = True
        return list(lx)  # ValueError = unbalanced quote -> caller denies

    def substs(tok):
        out, i = [], 0
        while True:
            i = tok.find("$(", i)
            if i < 0:
                return out
            depth, j = 1, i + 2
            while j < len(tok) and depth:
                depth += (tok[j] == "(") - (tok[j] == ")")
                j += 1
            out.append(tok[i + 2:j - 1 if depth == 0 else j])
            i += 2

    def expand(tok, env):
        return re.sub(r"\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?", lambda m: env.get(m.group(1), m.group(0)), tok)

    def unmask(t):
        return t.replace("\x01", "`")

    def mask_bt(s):
        """replace a backtick that sits inside single quotes with \x01 (the shell never runs it there); everything else is untouched."""
        SQ, DQ = chr(39), chr(34)
        out, q, i = [], "", 0
        while i < len(s):
            c = s[i]
            if q == SQ:
                out.append("\x01" if c == "`" else c)
                if c == SQ:
                    q = ""
            elif c == "\\" and i + 1 < len(s):
                out.append(c + s[i + 1])
                i += 2
                continue
            else:
                if c == SQ and q == "":
                    q = SQ
                elif c == DQ:
                    q = "" if q == DQ else (DQ if q == "" else q)
                out.append(c)
            i += 1
        return "".join(out)

    def first_word(s):
        for t in s:
            b = t.rsplit("/", 1)[-1]
            if ASSIGN.match(t) or b in KEYWORDS or b in WRAP_ARG or t.startswith("-"):
                continue
            return b
        return ""

    SCRIPT_EXT = re.compile(r"\.(py|js|mjs|cjs|ts|tsx|rb|pl|php|lua|awk|sh|bash|zsh|ksh)$")
    CODEOPT = re.compile(r"^(--(file|require|import|include|load|eval|exec|loader|print)\b|-[A-Za-z]*[cmefrpilsxE][A-Za-z]*$)")  # -c -m -e -f -r ...: code or a module, so a file named later may be RUN

    def script_args(prog, seg):
        """the arguments of an interpreter or shell that can name a file it RUNS. Names after the script file (or an awk program) are data it reads."""
        a = seg[1:]
        if any(CODEOPT.match(t) for t in a):
            return a
        if prog in ("awk", "gawk"):
            return []  # without -f the program is the first argument as text; later names are data files
        for i, t in enumerate(a):
            if SCRIPT_EXT.search(t):
                return a[:i + 1]
        return a  # no script file with a known extension: an option may take a value, so which argument is the run file is a guess - every name counts

    FILE_READERS = {"cat", "ls", "wc", "head", "tail", "stat", "file", "chmod", "test", "[", "[[", "diff", "grep", "cmp"}

    def only_written_and_run(base, segs):
        """a heredoc-written file may be judged by its text only when every other mention of its name is a plain run (a shell or interpreter with the name as an
        argument) or a plain read; `sed -i`, `python -c open(..).write`, `mv`, `dd` ... over it would change what runs after the text was judged."""
        for s in segs:
            for t in s:
                if base in t:
                    fw = first_word(s)
                    if not (t.rsplit("/", 1)[-1] == base and (fw in SHELLS or fw in INTERP or fw in FILE_READERS)):
                        return False
        return True

    DYN_CH = re.compile(r"[$\x22\x27*?\[{\\`~]")

    def dynamic_write(hk, cmd):
        """true when the script name itself is not plain text, or ANY write in the command (redirect, tee, cp, mv, ln, install, dd ...) has a target whose file
        name part is built at run time ($X, quotes, glob, brace, backslash): it could be the same file spelled another way, so the heredoc text cannot be trusted."""
        if DYN_CH.search(hk.rsplit("/", 1)[-1]):
            return True
        targets = re.findall(r">>?\|?[ \t]*([^\s;&|<>]+)", cmd)
        for m in re.finditer(r"\b(?:tee|cp|mv|ln|install|rsync|ditto|dd)\b([^\n;&|]*)", cmd):
            targets += [t for t in m.group(1).split() if not t.startswith("-")]
        return any(DYN_CH.search(t.rsplit("/", 1)[-1]) for t in targets)

    def simple_commands(cmd, env, depth=0, mask=True, ind=False):
        """yield (prog, argv_string, tokens) for every simple command, recursively; raises ValueError on an unbalanced quote."""
        if depth > 6:
            raise ValueError("nesting too deep")
        cmd0 = cmd
        extra, hd_interps, hd_files = [], set(), {}
        for m in HEREDOC.finditer(cmd):
            line_start = cmd.rfind("\n", 0, m.start()) + 1
            head = cmd[line_start:m.start()]
            # `cat > FILE <<'EOF' ... EOF` then `python3 FILE`: the body is known text (quoted delimiter = no expansion), so it is judged as inline code
            # below instead of denied as an unjudgeable "file this command wrote"
            if m.group(1) and re.match(r"^\s*(?:cat|tee)\b", head):
                tm = re.search(r"(?:>\s*|\btee\s+)([^\s;&|<>]+)", head + " " + m.group(3))
                if tm:
                    hd_files[tm.group(1)] = m.group(4)
            for w in re.findall(r"[A-Za-z0-9_./-]+", head):
                b = w.rsplit("/", 1)[-1]
                if b in SHELLS or b in INTERP:
                    hd_interps.add(b)
                if b in SHELLS:
                    extra.append(("sh", m.group(4)))
                elif b in INTERP:
                    extra.append(("code", b, m.group(4)))
        for m in HEREDOC.finditer(cmd):
            if not m.group(1):  # an UNQUOTED delimiter: the shell expands $(...) and backticks in the body, so those commands run
                for inner in substs(m.group(4)) + re.findall(r"`([^`]*)`", m.group(4)):
                    extra.append(("sh", inner))
        has_heredoc = bool(HEREDOC.search(cmd))
        cmd = HEREDOC.sub(lambda m: m.group(3), cmd)
        # a backtick inside SINGLE quotes is plain text for the shell (a grep regex, a markdown snippet); it is read as a command substitution only when the
        # command word of that segment could run it itself (perl, ruby, php, a shell, eval) - see MASK_OK
        # (not when the command has a `#` comment or a $'..' string: a quote inside those would desync the quote tracking and hide a live backtick)
        mcmd = mask_bt(cmd) if (mask and "`" in cmd and not re.search(r"#|\$" + chr(39) + r"|\$\(|\$\{|[<>]\(", cmd)) else cmd
        if "`" in mcmd and mcmd != cmd:
            mcmd = cmd  # a backtick left OUTSIDE the single quotes means the quote tracking cannot be trusted (a real substitution can open a quote): strict reading of the raw text
        toks, segs, cur = lex(mcmd), [], []
        created, pending, pend_in = set(), False, False  # names this command writes (> >> tee cp mv ln install): running one in the same command is denied
        redir_at, redir_segs = {}, set()  # `< file` targets are data read by the command before them, never a command word of their own: judged right after that command
        for t in toks:
            if t and set(t) <= PUNCT:
                if cur:
                    segs.append(cur)
                    if t == "<":
                        redir_segs.add(len(segs) - 1)
                cur = []
                pending = t in (">", ">>", ">|")
                pend_in = t == "<"
            elif pending:
                created.add(unmask(t))
                created.add(unmask(t).rsplit("/", 1)[-1])
                pending = False
            elif pend_in:
                redir_at.setdefault(len(segs) - 1, []).append(unmask(t))
                pend_in = False
            else:
                cur.append(t)
        if cur: segs.append(cur)
        if mcmd != cmd and any(any("\x01" in t for t in s) and first_word(s) not in MASK_OK for s in segs):
            yield from simple_commands(cmd0, env, depth, False, ind)  # a segment that may run its own backticks: the old, strict reading of the WHOLE command
            return
        segs = [[unmask(t) for t in s] for s in segs]
        for bt in re.findall(r"`([^`]*)`", mcmd):
            yield from simple_commands(bt, env, depth + 1)
        def emit_redir(idx):
            for t in redir_at.get(idx, []):
                for inner in substs(t):
                    yield from simple_commands(inner, env, depth + 1)
                if re.search(r"[*?\[{]", t):
                    yield ("$dyn", "input redirect target contains a glob or brace expansion", Seg(["<", t]))  # which file(s) it reads is decided at run time
                    continue
                yield ("<redir", t, Seg(["<redir", t]))  # still visible to the approval-store guard (every word of every command is checked there)
        for e in extra:
            if e[0] == "sh":
                yield from simple_commands(e[1], env, depth + 1)
            else:
                yield (e[1], "-c " + e[2], [e[1], "-c", e[2]])
        for si, seg in enumerate(segs):
            yield from emit_redir(si - 1)
            for t in seg:
                for inner in substs(t):
                    yield from simple_commands(inner, env, depth + 1)
            assigns, via_xargs = {}, False
            while seg:
                t0 = seg[0]
                base = t0.rsplit("/", 1)[-1]
                if ASSIGN.match(t0):
                    k, _, v = t0.partition("=")
                    if v:  # an empty value (e.g. from a backtick we cannot run) must not make the variable "resolve" to nothing
                        assigns[k] = expand(v, env)
                    seg = seg[1:]
                elif base in WRAP_ARG or base in KEYWORDS:
                    via_xargs = via_xargs or base == "xargs"
                    seg = seg[1:]
                    if base in WRAP_ARG:
                        while seg and seg[0].startswith("-") and seg[0] != "--":
                            opt = seg[0]
                            seg = seg[1:]
                            if base == "env" and opt in ("-S", "--split-string") and seg:
                                seg = shlex.split(seg[0]) + seg[1:]  # env -S "A=1 prog args": the string is a command line
                                continue
                            if opt in WRAP_ARG[base] and seg:
                                seg = seg[1:]
                        if seg and seg[0] == "--":
                            seg = seg[1:]
                        if base == "timeout" and seg and re.match(r"^[0-9.]+[smhd]?$", seg[0]):
                            seg = seg[1:]
                else:
                    break
            if not seg:
                env.update(assigns)  # `VAR=stripe;` alone sets a shell variable for later commands
                continue
            raw_seg = seg  # as typed, before $VAR expansion: the heredoc file below is keyed by what the command wrote
            seg_ind = ind or via_xargs or bool(re.search(r"\$|`", raw_seg[0]))  # a variable command word or xargs: the program is reached indirectly
            seg = [expand(t, env) for t in seg]
            if re.search(r"\s", seg[0]):  # e.g. `env -S "stripe refunds create"`: the command word is a whole command string
                yield from simple_commands(" ".join(seg), dict(env), depth + 1, True, True)
                continue
            prog = seg[0].rsplit("/", 1)[-1]
            hk = next((k for k in hd_files if k == raw_seg[1] or expand(k, env) == seg[1]), None) if len(seg) > 1 else None
            WR = r"(?:>\s*|\btee\s+(?:-a\s+)?|\b(?:cp|mv|ln|install|rsync|ditto|dd)\b[^\n;&|]*?\s)[^\s;&|<>]*"
            if (prog in INTERP or prog in SHELLS) and hk is not None and only_written_and_run(hk.rsplit("/", 1)[-1], segs) and not dynamic_write(hk, cmd) and len(re.findall(WR + re.escape(hk.rsplit("/", 1)[-1]) + r"(?![\w./-])", cmd)) == 1 and not re.search(r">>\s*[^\s;&|<>]*" + re.escape(hk.rsplit("/", 1)[-1]), cmd):
                # the file is written exactly once (matched by name, so a second write through another spelling of the path counts), by the quoted heredoc (never appended, copied or linked over),
                # and may be run any number of times: judge its text like the heredoc itself - as inline code of this interpreter, or as a shell script
                if prog in SHELLS:
                    yield from simple_commands(hd_files[hk], dict(env), depth + 1, True, ind)
                else:
                    yield (prog, "-c " + hd_files[hk], Seg([prog, "-c", hd_files[hk]]))
                continue
            if prog in created or seg[0] in created or (prog in SHELLS | INTERP and any(t in created or t.rsplit("/", 1)[-1] in created for t in script_args(prog, seg))):
                yield ("$dyn", "runs a file this same command wrote, copied or linked", seg)
                continue
            if prog in ("cp", "ln", "mv", "install", "rsync", "ditto", "tee"):
                args = [t for t in seg[1:] if not t.startswith("-")]
                if prog != "tee" and any(t.rsplit("/", 1)[-1] in PURE or t == "$" or re.search(r"\$\(|`", t) for t in args):
                    yield ("$dyn", "copying or linking a queued program (or a substituted path) can rename it past the gate", seg)
                    continue
                for t in (args if prog == "tee" else args[-1:]):
                    created.add(t)
                    created.add(t.rsplit("/", 1)[-1])
            if prog in ("which", "whereis") and any(t.rsplit("/", 1)[-1] in PURE for t in seg[1:]):
                yield ("$dyn", "locating a queued program to alias or copy it", seg)
                continue
            if prog in cfg.get("http_progs", []):
                seg = expand_clusters(seg)
            if (re.search(r"\$|`", seg[0]) and not re.match(r"^\$\{?HOME\}?/", seg[0])) or not seg[0]:
                yield ("$dyn", "command word is a variable or substitution", seg)  # the program is chosen at run time: cannot be judged
                continue
            if prog == "alias":
                yield ("$dyn", "alias", seg)
                continue
            if re.search(r"[*?\[{]", seg[0]) and seg[0] not in ("[", "[["):
                yield ("$dyn", "command word contains a glob or brace expansion", seg)
                continue
            opts_args = [t for t in seg[1:] if not t.startswith("-")]
            scan = seg[1:]
            if prog in INTERP:
                # a bare dash AFTER the script file is an argument of that script (a status text like "a - b"), not "read code from stdin". NB: no apostrophes here, this block sits inside a single-quoted python -c
                cut = next((i for i, t in enumerate(scan) if re.search(r"(^|/)[\w.-]+\.(py|js|mjs|cjs|ts|rb|pl|php|lua|awk)$", t)), None)
                if cut is not None:
                    scan = scan[:cut + 1]
            stdin_flag = any(t in ("-", "-s") or t.startswith("/dev/") for t in scan)
            if prog in SHELLS | INTERP and si in redir_segs and prog not in hd_interps and not any(SCRIPT_EXT.search(t) or CODEOPT.match(t) for t in seg[1:]):
                stdin_flag = True  # `python3 < file` / `bash -o x < file`: the code comes from the redirect, which is not judged (a script FILE argument makes it plain data)
            if prog in ("source", ".") and (not seg[1:] or any(t.startswith("/dev/") for t in seg[1:])):
                yield ("$dyn", "source from stdin or process substitution", seg)
                continue
            if prog in SHELLS:
                cflag = next((i for i, t in enumerate(seg[1:], 1) if t.startswith("-") and not t.startswith("--") and t.endswith("c")), 0)
                if cflag:
                    code = seg[cflag + 1] if cflag + 1 < len(seg) else ""
                    if not re.search(r"[A-Za-z]", re.sub(r"\$[0-9@*#?]|\{\}", "", code)):
                        yield ("$dyn", "shell -c with code taken from elsewhere", seg)
                        continue
                elif stdin_flag or (not opts_args and prog not in hd_interps):
                    yield ("$dyn", "shell reading code from stdin, a pipe or a process substitution", seg)
                    continue
            if prog in INTERP and prog not in hd_interps and (stdin_flag or not seg[1:]):
                yield ("$dyn", "interpreter reading code from stdin or a pipe", seg)
                continue
            if prog == "eval" and re.search(r"\$|`", " ".join(seg[1:])):
                yield ("$dyn", "eval of dynamic text", seg)
                continue
            if prog == "ssh":
                SSH_ARG = {"-p", "-i", "-l", "-o", "-F", "-J", "-b", "-c", "-D", "-E", "-e", "-L", "-R", "-S", "-W", "-w", "-B", "-m", "-O", "-Q"}
                words, host = [], False
                j = 1
                while j < len(seg):
                    t = seg[j]
                    if t in SSH_ARG:
                        j += 2
                        continue
                    if t.startswith("-"):
                        j += 1
                        continue
                    if not host:
                        host = True
                        j += 1
                        continue
                    words = seg[j:]
                    break
                if words:
                    yield from simple_commands(" ".join(words), dict(env), depth + 1)
            if prog in SHELLS and len(seg) > 2:
                for i, t in enumerate(seg[1:-1], 1):
                    if t.startswith("-") and not t.startswith("--") and t.endswith("c"):
                        yield from simple_commands(seg[i + 1], dict(env), depth + 1)
                        break
            if prog == "eval":
                yield from simple_commands(" ".join(seg[1:]), dict(env), depth + 1)
            if prog == "find" and any(t in ("-exec", "-execdir", "-ok", "-okdir") for t in seg):
                i = next(i for i, t in enumerate(seg) if t in ("-exec", "-execdir", "-ok", "-okdir"))
                sub = []
                for t in seg[i + 1:]:
                    if t in (";", "+"): break
                    sub.append(t)
                yield from simple_commands(" ".join(shlex.quote(x) for x in sub), dict(env), depth + 1, True, True)
            # generic fallback: a program that wraps another (watch, flock, su -c, tmux, script -c, env -S, command -p, exec -a ...) is judged by the queued
            # programs its arguments name; data-only programs (git, echo, grep, ...) are skipped so a commit message that mentions a command is not a command
            flat = list(seg)
            for t in seg[1:]:
                if re.search(r"\s", t):
                    try:
                        flat += shlex.split(t)
                    except ValueError:
                        flat.append(t)
            for i, t in enumerate(flat):
                p = t.rsplit("/", 1)[-1]
                p = re.sub(r"^(npm|jsr):", "", p)       # deno run npm:stripe
                p = re.split(r"[:@]", p, maxsplit=1)[0] or p  # image/package tags and digests: stripe/stripe-cli:latest, stripe@1.2.3
                if p == "stripe-cli":  # docker run ... stripe/stripe-cli refunds create
                    p = "stripe"
                rest = flat[i + 1:]
                if p in PURE and (i == 0 or prog not in DATA_ONLY) and (via_xargs and i == 0 or any(re.search(r"\$|`|\{\}|[*?\[]", x) for x in rest)):
                    yield ("$dyn", "queued program with data-driven arguments (xargs, substitution, glob)", seg)
                    break
                if i > 0 and prog not in DATA_ONLY and p in QPROGS:
                    wrapped = Seg([p] + rest)
                    wrapped.ind = True
                    yield (p, " ".join(rest), wrapped)
            final = Seg(seg)
            final.ind = seg_ind
            yield (prog, " ".join(seg[1:]), final)
        yield from emit_redir(len(segs) - 1)

    def redact_tokens(seg):
        out, prev = [], ""
        SECRET_KEY = r"(?i)(password|passwd|pin|secret|token|cookie|key|otp|auth|signature|hmac)"
        for t in seg:
            if prev in ("-u", "--user", "-b", "--cookie", "--oauth2-bearer", "--proxy-user", "-U", "--netrc-file", "--password", "--pass", "--key") and not t.startswith("-"):
                t = "***"
            elif prev in ("-H", "--header") and re.search(SECRET_KEY, t):
                t = re.sub(r":.*$", ": ***", t)
            elif re.search(SECRET_KEY + r"\w*=", t):
                t = re.sub(r"(=).*$", r"\1***", t)
            out.append(t)
            prev = t if t != "***" else prev
        s = " ".join(out)
        s = re.sub(SECRET_KEY + r"\w*[\x22\x27]?\s*[:=]\s*[\x22\x27]?[^\s,}\x22\x27]+", lambda m: re.sub(r"([:=]\s*[\x22\x27]?).*$", r"\1***", m.group(0)), s)
        s = re.sub(r"(?i)(authorization[\x22\x27=: ]+)(bearer\s+|basic\s+|token\s+)?\S+", r"\1***", s)
        s = re.sub(r"(?i)\bbearer\s+\S+", "bearer ***", s)
        s = re.sub(r"\b(sk_live|sk_test|rk_live|whsec|EAA|ghp|gho|ghs|xox[bap]|AKIA)[A-Za-z0-9_-]{6,}", r"\1***", s)
        s = re.sub(r"\b[A-Za-z0-9_-]{32,}\b", "***", s)
        return s

    # --- LOCAL-ONLY (HOOK-NARROW-1215): a command whose only effect is local is allowed whatever words it contains. Local = reading/editing files, running tests,
    # or running code the hook can READ and prove has no network, no secrets, no provider: inline python (parsed with ast, an import allow-list, literal-only
    # subprocess), inline node (regex), a script FILE on disk under cfg.local.roots (same checks), a shell script (every command local). Anything it cannot
    # prove falls through to the unchanged rules below, so this only ever turns a deny into an allow for code that provably stays on this machine.
    LOC = cfg.get("local") if isinstance(cfg.get("local"), dict) else None
    PY_NAME_BAD = {"eval", "exec", "compile", "__import__", "globals", "locals", "vars", "breakpoint", "input", "getattr", "setattr", "delattr"}
    PY_ATTR_BAD = {"environ", "environb", "getenv", "putenv", "unsetenv", "system", "popen", "execv", "execve", "execl", "execle", "execlp", "execlpe", "execvp", "execvpe",
                   "spawnl", "spawnle", "spawnlp", "spawnlpe", "spawnv", "spawnve", "spawnvp", "spawnvpe", "posix_spawn", "fork", "forkpty", "startfile", "kill", "killpg",
                   "__import__", "__builtins__", "__dict__", "__class__", "__globals__", "__subclasses__", "__getattribute__", "__code__", "__loader__", "import_module",
                   "load_module", "Popen", "run", "call", "check_call", "check_output", "getoutput", "getstatusoutput"}
    JS_BAD = re.compile(r"\bimport\b|\bexport\b|\bfetch\s*\(|XMLHttpRequest|WebSocket|EventSource|process\.(env|binding|dlopen|mainModule)|\beval\s*\(|new\s+Function|\bFunction\s*\(|\b(Bun|Deno)\b|globalThis|child_process|\bexecSync|\bspawn|worker_threads|node:(net|http|https|tls|dns|dgram|vm)|module\.require|createRequire", re.I)
    JS_REQ_OK = re.compile(r"\brequire\s*\(\s*[\x22\x27](?:node:)?(?:fs|path|os|util|assert|crypto|url|readline)[\x22\x27]\s*\)")
    PROVIDER_ID = re.compile(r"(?i)^(stripe|paymob|kashier|fawry|paypal|twilio|sendgrid|mailgun|nodemailer|smtplib|wacli|whatsapp)\w*$")
    PROVIDER_CALL = re.compile(r"(?i)\b(stripe|paymob|kashier|fawry|paypal|twilio|sendgrid|mailgun|nodemailer|wacli)\w*\s*[.(\[]")
    NETCALL = re.compile(r"urllib|requests|httpx|aiohttp|http\.client|\bsocket\b|\bfetch\s*\(|axios|urlopen|https?\.request|XMLHttpRequest|\bcurl\b|\bwget\b|node-fetch|undici|WebSocket", re.I)
    def local_roots():
        rs = list(LOC.get("roots", [])) + [x for x in os.environ.get("ACTION_TABLE_LOCAL_ROOTS", "").split(":") if x]
        return [os.path.realpath(os.path.expanduser(x)) for x in rs]
    def under_roots(p):
        rp = os.path.realpath(p)
        if rp == GR or rp.startswith(GR + os.sep):
            return False
        return any(rp == r or rp.startswith(r + os.sep) for r in local_roots())
    def py_local(code, depth=0):
        import ast
        if depth > 3:
            return False
        try:
            tree = ast.parse(code)
        except Exception:
            return False
        mods = set(LOC.get("py_modules", []))
        handled, based = set(), set()
        for n in ast.walk(tree):
            if isinstance(n, ast.Attribute) and isinstance(n.value, ast.Name):
                based.add(id(n.value))
        for n in ast.walk(tree):
            if isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and isinstance(n.func.value, ast.Name):
                mod, fn = n.func.value.id, n.func.attr
                if (mod == "subprocess" and fn in ("run", "call", "check_call", "check_output", "Popen")) or (mod == "os" and fn in ("system", "popen")):
                    if len(n.args) != 1 or any(k.arg is None or k.arg in ("executable", "env", "preexec_fn", "creationflags") for k in n.keywords):
                        return False
                    a = n.args[0]
                    if isinstance(a, ast.Constant) and isinstance(a.value, str):
                        line = a.value
                    elif isinstance(a, (ast.List, ast.Tuple)) and a.elts and all(isinstance(e, ast.Constant) and isinstance(e.value, str) for e in a.elts):
                        line = " ".join(shlex.quote(e.value) for e in a.elts)
                    else:
                        return False
                    if not cmds_local(line, os.getcwd(), depth + 1):
                        return False
                    handled.add(id(n.func))
        for n in ast.walk(tree):
            if isinstance(n, ast.Import):
                for a in n.names:
                    top = a.name.split(".")[0]
                    if (a.asname and top in ("os", "subprocess")) or (a.name not in mods and top not in mods):
                        return False
            elif isinstance(n, ast.ImportFrom):
                m = n.module or ""
                if n.level or m in ("os", "subprocess") or (m not in mods and m.split(".")[0] not in mods):
                    return False
            elif isinstance(n, ast.Name):
                if n.id in PY_NAME_BAD or PROVIDER_ID.match(n.id) or (n.id in ("os", "subprocess") and id(n) not in based):
                    return False
            elif isinstance(n, ast.Attribute):
                if n.attr in PY_ATTR_BAD and id(n) not in handled:
                    return False
        # `import subprocess` whose calls the hook cannot read (none, or not a literal run) stays unjudged
        if any(isinstance(n, ast.Import) and any(a.name == "subprocess" for a in n.names) for n in ast.walk(tree)) and not any(
                isinstance(n, ast.Call) and id(n.func) in handled and getattr(n.func.value, "id", "") == "subprocess" for n in ast.walk(tree)):
            return False
        return True
    def js_local(code):
        # every `require` must be a call of a small allow-list of stdlib names: an alias (const r = require), a computed name or any other module falls through
        if len(re.findall(r"\brequire\b", code)) != len(JS_REQ_OK.findall(code)):
            return False
        return JS_BAD.search(code) is None and PROVIDER_CALL.search(code) is None
    def file_local(tok, cwd, kind, depth):
        if re.search(r"[$*?\[{]", tok):
            return False
        p = os.path.join(cwd, os.path.expanduser(tok))
        try:
            if not (os.path.isfile(p) and under_roots(p)) or os.path.getsize(p) > int(LOC.get("max_bytes", 400000)):
                return False
            txt = open(p, encoding="utf-8", errors="replace").read()
        except OSError:
            return False
        if any(g in txt for g in guard_strs):
            return False
        if kind == "py":
            return py_local(txt, depth + 1)
        if kind == "js":
            return js_local(txt)
        return cmds_local(txt, os.path.dirname(p), depth + 1)
    def cmds_local(line, cwd, depth):
        try:
            items = list(simple_commands(line, {}))
        except ValueError:
            return False
        return all(seg_local(p, a, s, cwd, depth) for p, a, s in items)
    def seg_local(prog, argv, seg, cwd, depth):
        if LOC is None or depth > 3 or prog == "$dyn":
            return False
        a = list(seg[1:])
        if prog == "<redir":
            return True
        # Inline code counts only when -c / -e / -p is the interpreter FIRST argument (nothing before it); what follows is an argument TO that code. A script
        # counts only when it is the first positional argument (python may be preceded by flags that take no value). Anything else falls through unchanged.
        if prog in ("python", "python3"):
            if a[:1] == ["-c"]:
                return len(a) >= 2 and py_local(a[1], depth)
            i = 0
            while i < len(a) and a[i] in ("-I", "-u", "-B", "-E", "-s", "-S", "-O"):
                i += 1
            return i < len(a) and a[i].endswith(".py") and file_local(a[i], cwd, "py", depth)
        if prog in ("node", "tsx"):
            if prog == "node" and a[:1] and a[0] in ("-e", "-p", "--eval", "--print"):
                return len(a) >= 2 and js_local(a[1])
            return bool(a) and re.search(r"\.(m?js|cjs|ts)$", a[0]) is not None and file_local(a[0], cwd, "js", depth)
        if prog in SHELLS:
            if a[:1] == ["-c"]:
                return len(a) >= 2 and cmds_local(a[1], cwd, depth + 1)
            return bool(a) and re.search(r"\.(sh|bash|zsh)$", a[0]) is not None and file_local(a[0], cwd, "sh", depth)
        if "/" in seg[0] and not seg[0].startswith("-"):
            m = re.search(r"\.(py|m?js|cjs|ts|sh|bash)$", seg[0])
            kind = {"py": "py", "mjs": "js", "js": "js", "cjs": "js", "ts": "js"}.get(m.group(1), "sh") if m else "sh"
            if prog in set(LOC.get("progs", [])) and not m:
                return True
            return file_local(seg[0], cwd, kind, depth)
        if prog == "git":
            i = 0
            while i < len(a) and a[i].startswith("-"):
                i += 2 if a[i] in ("-C", "-c") else 1
            sub = a[i] if i < len(a) else ""
            return sub not in set(LOC.get("git_network", []))
        if prog in ("npx", "bunx"):
            t = next((x for x in a if not x.startswith("-")), "")
            return t in set(LOC.get("npx_tools", []))
        if prog in ("npm", "pnpm", "yarn", "bun"):
            t = next((x for x in a if not x.startswith("-")), "")
            return t in set(LOC.get("npm_scripts", [])) or re.match(r"^(test|lint|typecheck|vitest)(:[\w-]+)?$", t) is not None
        return prog in set(LOC.get("progs", []))
    def script_reaches_provider(prog, seg, cwd):
        """a script FILE under the local roots that both names a payment/production host and can open a connection: not local, and a money-out class of its own.
        Test files are exempt (their fixtures name hosts as data); they fall through to the rules below exactly as before."""
        if LOC is None or prog not in (SHELLS | {"python", "python3", "node", "tsx"}):
            return False
        f = next((t for t in seg[1:] if re.search(r"\.(py|m?js|cjs|ts|sh|bash|zsh)$", t)), None)
        if f is None or re.search(r"\$|\*|\?|\[|\{", f):
            return False
        p = os.path.join(cwd, os.path.expanduser(f))
        try:
            if not (os.path.isfile(p) and under_roots(p)) or os.path.getsize(p) > int(LOC.get("max_bytes", 400000)):
                return False
            txt = open(p, encoding="utf-8", errors="replace").read()
        except OSError:
            return False
        if re.search(r"(^|/)(tests?|__tests__|fixtures)/|\.(test|spec)\.|[-_.]test\.", p):
            return False
        return re.search(cfg.get("payment_hosts", "$^") + r"|api\.ebda\.app", txt) is not None and NETCALL.search(txt) is not None

    hit, action = None, ""
    if name == "Bash":
        cmd = inp.get("command") or ""
        if not isinstance(cmd, str):
            deny("Bash command is not a string (failing closed)")
        if any(g in cmd for g in guard_strs):
            deny("the approval store (%s) is not reachable by tool calls" % guard_dir)
        try:
            cmds = list(simple_commands(cmd, {}))
        except ValueError as e:
            deny("could not parse the command (%s); simplify it (failing closed)" % e)
        cwd = os.getcwd()
        for prog, argv, seg in cmds:
            if prog == "cd" and (len(seg) < 2 or seg[1] != "-"):  # a bare `cd` goes to $HOME
                cwd = os.path.realpath(os.path.join(cwd, os.path.expandvars(os.path.expanduser(seg[1] if len(seg) > 1 else "~"))))
            for t in seg:
                # HOOK-NARROW-1215: the word claude alone (a path like /private/tmp/claude-501/..., ~/.claude/projects/...) is not a reach for the store; "action", or a
                # glob / variable / .. right after .claude/ (a way to spell the store at run time) still is
                if re.search(r"\$\(|\$\{|`", t) and (re.search(r"action", t, re.I) or re.search(r"\.claude/?(\$|`|\.\.|[*?\[])", t)):
                    deny("a substitution that mentions claude/action could reach the approval store (%s)" % guard_dir)
            for t in seg:  # a path under the Claude dir that spells part of itself at run time ($ * ? [ ..) could build the approval store name: deny (HOOK-NARROW-1215)
                for pth in re.findall(r"[^\s\x22\x27=:;,()<>|&]*\.claude[^\s\x22\x27=:;,()<>|&]*", t):
                    rest = pth.split(".claude", 1)[1]
                    if re.search(r"[$*?\[]|\.\.", rest) and not (re.match(r"^/(projects|handoff|scripts|config|plans|skills|agents|todos|logs)/", rest) and ".." not in rest):
                        deny("a path that spells part of itself at run time ($ * ? [ ..) under the Claude dir could reach the approval store (%s)" % guard_dir)
            for t in seg:  # every word, the command word and redirect / process-substitution targets included
                for cand in {t, t.split("=", 1)[-1]}:
                    if cand and not cand.startswith("-") and touches(cand, cwd, prog in RECURSIVE):
                        deny("the approval store (%s) is not reachable by tool calls" % guard_dir)
                    if cand and re.search(r"[*?\[]", cand) and touches(cand, cwd, True) and re.search(r"\$\(|\$[A-Za-z_{]|`", cmd):
                        deny("a glob that reaches the approval store directory, in a command that also builds words by substitution or variable, is denied")
            if prog == "action-table-approve.sh" or (prog in SHELLS and len(seg) > 1 and seg[1].rsplit("/", 1)[-1] == "action-table-approve.sh"):
                deny("approvals are made from Ahmad own terminal, not by a tool call")
            if prog == "$dyn":
                hit, action = {"id": "dynamic-code", "class": "unresolved-command"}, "%s: %s" % (argv, redact_tokens(seg))
                break
            if any("bash" in a and bash_match(a["bash"], prog, argv) for a in cfg["auto"]):
                continue
            if LOC is not None and script_reaches_provider(prog, seg, cwd):
                hit, action = {"id": "script-reaches-provider", "class": "money-out"}, "%s (a script that names a payment or production host and can connect) %s" % (prog, redact_tokens(seg))
                break
            if LOC is not None and seg_local(prog, argv, seg, cwd, 0):
                continue
            seg_ind =bool(getattr(seg, "ind", False))
            for r in cfg["queued"]:
                if "bash" in r and bash_match(r["bash"], prog, argv, seg_ind):
                    hit, action = r, redact_tokens(seg)
                    break
            if not hit and prog in INTERP and can_exec(prog, argv):
                # inline code (perl -e / ruby -e / awk system() / python -c / node -e) that CAN run a program or open a connection: judge the code text as if it were the argv of
                # each named program it mentions. Code that cannot (a string edit, a markdown rewrite that says refund or gh) is data and is not judged here.
                for r in cfg["queued"]:
                    progs = ref(r.get("bash", {}).get("prog"))
                    if not isinstance(progs, list) or set(progs) & (SHELLS | INTERP):
                        continue
                    for p in progs:
                        for m in re.finditer(r"(?<![\w-])" + re.escape(p) + r"(?![\w-])", argv):
                            # the text from the name onward, quotes / commas / brackets blanked: subprocess.run(["gh","pr","merge"]) and system("gh pr merge --admin") read as `gh pr merge ...`
                            tail = re.sub(r"[\x22\x27,\[\]()]", " ", argv[m.end():]).strip()
                            if bash_match(r["bash"], p, argv, True) or bash_match(r["bash"], p, tail, True):
                                hit, action = r, "%s (inline code) %s" % (prog, redact_tokens(seg))
                                break
                        if hit:
                            break
                    if hit:
                        break
            if hit:
                break
    else:
        if not any("mcp" in a and re.search(a["mcp"]["tool_re"], name) for a in cfg["auto"]):
            for r in cfg["queued"]:
                if "mcp" in r and re.search(r["mcp"]["tool_re"], name):
                    hit, action = r, "%s %s" % (name, redact_tokens([json.dumps(inp, sort_keys=True)[:200]]))
                    break
    if not hit:
        sys.exit(0)

    cls = cfg.get("classes", {}).get(hit["class"], {})
    action = action[:300]
    ident = hashlib.sha1(("%s|%s|%s" % (hit["class"], hit["id"], action)).encode()).hexdigest()[:12]
    q = cfg.get("queue_file", {})
    qpath = os.path.expanduser(os.environ.get(q.get("env", "ACTION_TABLE_QUEUE"), "") or q.get("default", "~/.claude/handoff/approvals-queue.md"))

    # approved? an HMAC line for this id whose quote is non-empty and whose MAC verifies with the key in the guarded directory
    try:
        key = open(os.path.join(guard_dir, "action-table.key"), "rb").read().strip()
        for line in open(os.path.join(guard_dir, "approved.tsv"), encoding="utf-8"):
            parts = line.rstrip("\n").split("\t")
            if len(parts) == 3 and parts[0] == ident:
                quote = base64.b64decode(parts[1]).decode("utf-8", "replace")
                good = hmac.new(key, ("%s\n%s" % (ident, quote)).encode(), hashlib.sha256).hexdigest()
                if quote.strip() and key and hmac.compare_digest(good, parts[2]):
                    sys.exit(0)
    except (OSError, ValueError):
        pass

    marker = "<!-- id:%s -->" % ident
    try:
        body = open(qpath, encoding="utf-8").read()
    except OSError:
        body = ""
    if marker not in body:
        entry = "\n".join([
            marker,
            "### %s - %s - %s" % (time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), hit["class"], hit["id"]),
            "- status: queued (a hand-written status is ignored: only an HMAC from action-table-approve.sh counts)",
            "- decision: %s" % cls.get("decision", hit["class"]),
            "- default taken: %s" % cls.get("default_taken", "denied"),
            "- cost if wrong: %s" % cls.get("cost_if_wrong", "unknown"),
            "- action: `%s`" % action.replace("`", "\x27"),
            "- session: %s" % (os.environ.get("CLAUDE_SESSION_ID") or "unknown"),
            "- to approve (Ahmad, own terminal): os/ops/action-table-approve.sh %s \x27<his words>\x27" % ident,
            "", ""])
        try:
            os.makedirs(os.path.dirname(qpath) or ".", exist_ok=True)
            with open(qpath, "a", encoding="utf-8") as f:
                f.write(entry)
        except OSError as e:
            sys.stderr.write("action-table: could not write the queue file %s (%s); the action is still denied\n" % (qpath, type(e).__name__))
    deny("(%s, %s) needs Ahmad. Queued as %s in %s; continue with the rest of the plan, do not retry or work around it." % (hit["class"], hit["id"], ident, qpath))

try:
    main()
except SystemExit:
    raise
except BaseException as e:
    sys.stderr.write("action-table: internal error (%s) - denying\n" % type(e).__name__)
    sys.exit(2)
'
rc=$?
case "$rc" in 0 | 2) exit "$rc" ;; *) echo "action-table: gate exited $rc - denying" >&2; exit 2 ;; esac
