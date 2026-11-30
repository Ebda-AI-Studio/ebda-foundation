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
import base64, hashlib, hmac, json, os, re, shlex, sys, time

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

    # --- the approval store is off limits to tool calls (Read/Write/Edit/Grep/Glob paths and Bash text)
    guard_strs = {guard_dir, ".claude/action-table/", ".claude/action-table\"", "~/.claude/action-table"}
    if name not in ("Bash",) and not name.startswith("mcp__"):
        for k in ("file_path", "path", "notebook_path", "pattern", "glob"):
            v = inp.get(k)
            if isinstance(v, str) and any(g in os.path.expanduser(v) or g in v for g in guard_strs):
                deny("the approval store (%s) is not reachable by tool calls; approvals are made from Ahmad terminal with action-table-approve.sh" % guard_dir)
    if not gated:
        sys.exit(0)
    if cfg is None:
        deny("config missing or invalid (%s): the gate cannot decide, so it denies (failing closed). Fix os/config/action-table.json" % (cfg_path or "not found"))

    def ref(v):
        return cfg.get(v[1:], []) if isinstance(v, str) and v.startswith("$") else v
    def search(p, s):
        return re.search(p, s) is not None if p else True
    def bash_match(spec, prog, argv):
        progs = ref(spec.get("prog"))
        if progs is not None and prog not in progs:
            return False
        if not search(spec.get("argv_re", ""), argv):
            return False
        for p in spec.get("argv_all", []):
            if not search(cfg.get(p[1:], "") if p.startswith("$") else p, argv):
                return False
        return True

    WRAP_ARG = {"sudo": {"-u", "-g", "-h", "-p", "-C", "-D", "-R", "-T", "-U", "-r", "-t"}, "doas": {"-u", "-C"},
                "env": {"-u", "-C", "-S", "--unset", "--chdir"}, "timeout": {"-s", "-k", "--signal", "--kill-after"},
                "nice": {"-n"}, "ionice": {"-c", "-n", "-p"}, "xargs": {"-I", "-n", "-P", "-L", "-s", "-d", "-E", "-a"}, "stdbuf": {"-i", "-o", "-e"}}
    KEYWORDS = {"then", "do", "else", "elif", "if", "while", "until", "!", "{", "}", "time", "command", "builtin", "exec", "nohup", "setsid", "caffeinate", "coproc"}
    SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "fish"}
    INTERP = {"python", "python3", "node", "deno", "bun", "tsx", "ruby", "perl"}
    PUNCT = set(";&|()<>\n")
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

    def simple_commands(cmd, env, depth=0):
        """yield (prog, argv_string, tokens) for every simple command, recursively; raises ValueError on an unbalanced quote."""
        if depth > 6:
            raise ValueError("nesting too deep")
        extra = []
        for m in HEREDOC.finditer(cmd):
            line_start = cmd.rfind("\n", 0, m.start()) + 1
            head = cmd[line_start:m.start()]
            for w in re.findall(r"[A-Za-z0-9_./-]+", head):
                b = w.rsplit("/", 1)[-1]
                if b in SHELLS:
                    extra.append(("sh", m.group(4)))
                elif b in INTERP:
                    extra.append(("code", b, m.group(4)))
        cmd = HEREDOC.sub(lambda m: m.group(3), cmd)
        for bt in re.findall(r"`([^`]*)`", cmd):
            yield from simple_commands(bt, env, depth + 1)
        toks, segs, cur = lex(cmd), [], []
        for t in toks:
            if t and set(t) <= PUNCT:
                if cur: segs.append(cur)
                cur = []
            else:
                cur.append(t)
        if cur: segs.append(cur)
        for e in extra:
            if e[0] == "sh":
                yield from simple_commands(e[1], env, depth + 1)
            else:
                yield (e[1], e[2], [e[1], e[2]])
        for seg in segs:
            for t in seg:
                for inner in substs(t):
                    yield from simple_commands(inner, env, depth + 1)
            assigns = {}
            while seg:
                t0 = seg[0]
                base = t0.rsplit("/", 1)[-1]
                if ASSIGN.match(t0):
                    k, _, v = t0.partition("=")
                    assigns[k] = expand(v, env)
                    seg = seg[1:]
                elif base in WRAP_ARG or base in KEYWORDS:
                    seg = seg[1:]
                    if base in WRAP_ARG:
                        while seg and seg[0].startswith("-") and seg[0] != "--":
                            opt = seg[0]
                            seg = seg[1:]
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
            seg = [expand(t, env) for t in seg]
            prog = seg[0].rsplit("/", 1)[-1]
            if re.match(r"^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?$", seg[0]):
                yield ("$unresolved", seg[0], seg)  # a program chosen by a variable we cannot resolve
                continue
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
                yield from simple_commands(" ".join(shlex.quote(x) for x in sub), dict(env), depth + 1)
            yield (prog, " ".join(seg[1:]), seg)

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
        for prog, argv, seg in cmds:
            if prog == "action-table-approve.sh" or (prog in SHELLS and len(seg) > 1 and seg[1].rsplit("/", 1)[-1] == "action-table-approve.sh"):
                deny("approvals are made from Ahmad own terminal, not by a tool call")
            if prog == "$unresolved":
                hit, action = {"id": "unresolved-command", "class": "unresolved-command"}, redact_tokens(seg)
                break
            if any("bash" in a and bash_match(a["bash"], prog, argv) for a in cfg["auto"]):
                continue
            for r in cfg["queued"]:
                if "bash" in r and bash_match(r["bash"], prog, argv):
                    hit, action = r, redact_tokens(seg)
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
