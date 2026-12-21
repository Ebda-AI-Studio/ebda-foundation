"""Second look for the action table (PROPOSAL, only Ahmad installs it).

action-table.sh reads a command with a simple tokenizer. When that reading ends in a DENY, it asks this module once: "can you PROVE the command
harmless?". Only a complete proof turns the deny into an allow; anything unknown, unusual or unparsable keeps the deny. It is never asked about a
command the hook already allows, so it cannot add a block, and it cannot be the reason a dangerous command is seen less strictly than "proved".

The proof, for EVERY simple command at every depth ($(..), `..`, <(..), pipes, loops, functions, bash -c, heredocs, scripts this command writes):
  1. the shell text parses completely with the small strict grammar below (zsh/bash features outside it = no proof);
  2. the program name is known text (literal, or variables whose every value is assigned in this same command);
  3. the program is on a list of tools that cannot start another program, or its arguments pass that tool's own check (git, gh, curl, find, xargs, awk ...);
  4. none of the `queued` rules match it (same rules, same config);
  5. inline python is a tiny allowlisted subset (see inert_python): only listed syntax, modules, builtins and method names. Everything else is "not proved";
  6. no word can reach the approval store or write a safety file.
There is deliberately no "no bad word found, so allow" path.
"""
import ast
import os
import re
import shutil

UNK = "\x00"  # a piece of a word whose value is only known at run time


class NoProof(Exception):
    pass


# ---------------------------------------------------------------- shell grammar

OPS = ("&&", "||", ";;", "|&", "&>>", "&>", ";", "&", "|", "\n")
NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
STARTERS = {"if", "then", "else", "elif", "while", "until", "do", "!", "{", "time"}
ENDERS = {"fi", "done", "}", "esac"}


class Word:
    __slots__ = ("parts",)

    def __init__(self):
        self.parts = []  # ("lit", text, quoted) | ("var", name) | ("unk",)

    def lit(self, text, quoted):
        if self.parts and self.parts[-1][0] == "lit" and self.parts[-1][2] == quoted:
            self.parts[-1] = ("lit", self.parts[-1][1] + text, quoted)
        else:
            self.parts.append(("lit", text, quoted))

    def bare(self):
        """the text when the word is one plain unquoted literal, else None (used for keywords)"""
        return self.parts[0][1] if len(self.parts) == 1 and self.parts[0][0] == "lit" and not self.parts[0][2] else None


class Cmd:
    __slots__ = ("words", "assigns", "redirs", "heredoc", "fixed", "piped", "order")

    def __init__(self):
        self.words, self.assigns, self.redirs, self.heredoc, self.fixed, self.piped, self.order = [], [], [], None, False, False, 0


class Parser:
    def __init__(self, text, state, depth=0):
        if depth > 8 or len(text) > 200000:
            raise NoProof("too deep or too long")
        self.s, self.i, self.st, self.depth = text, 0, state, depth
        self.pending = []  # heredocs waiting for the end of the line

    def err(self, why):
        raise NoProof("shell syntax not in the strict grammar: " + why)

    def peek(self, n=1):
        return self.s[self.i:self.i + n]

    def blanks(self):
        while self.i < len(self.s):
            if self.s[self.i] in " \t":
                self.i += 1
            elif self.peek(2) == "\\\n":
                self.i += 2
            elif self.s[self.i] == "#" and (self.i == 0 or self.s[self.i - 1] in " \t\n;&|("):
                while self.i < len(self.s) and self.s[self.i] != "\n":
                    self.i += 1
            else:
                return

    def sub(self, text):
        Parser(text, self.st, self.depth + 1).run()

    def balanced(self):
        """from just after '$(' or '<(' : parse the inner program in place, stop after its ')'"""
        p = Parser(self.s, self.st, self.depth + 1)
        p.i = self.i
        p.program(")")
        self.i = p.i

    def arith(self, close):
        """$(( .. )) and (( .. )): numbers, names and operators only"""
        j = self.s.find(close, self.i)
        body = self.s[self.i:j] if j >= 0 else None
        if body is None:
            self.err("arithmetic")
        inner = Parser(body, self.st, self.depth + 1)
        w = Word()
        flat = ""
        while inner.i < len(body):
            if body.startswith("$(", inner.i) and not body.startswith("$((", inner.i):
                # the closing '))' may belong to the substitution: only a simple balanced one is accepted
                return self.arith_with_sub(close)
            if body[inner.i] in "`'\"\\[":
                self.err("quote or index in arithmetic")
            flat += body[inner.i]
            inner.i += 1
        for m in re.finditer(r"([A-Za-z_]\w*)\s*(?:[-+*/%]?=(?!=)|\+\+|--)", flat):
            self.st.assign(m.group(1), None)
        self.i = j + len(close)
        return w

    def arith_with_sub(self, close):
        while not self.s.startswith(close, self.i):
            if self.i >= len(self.s):
                self.err("arithmetic")
            if self.peek(2) == "$(":
                self.i += 2
                self.balanced()
            elif self.s[self.i] in "`'\"\\[":
                self.err("quote or index in arithmetic")
            else:
                self.i += 1
        self.i += len(close)

    def dollar(self, w, quoted):
        """at '$'"""
        s = self.s
        if self.peek(3) == "$((":
            self.i += 3
            self.arith("))")
            w.parts.append(("unk",))
        elif self.peek(2) == "$(":
            self.i += 2
            self.balanced()
            w.parts.append(("unk",))
        elif self.peek(2) == "${":
            self.i += 2
            m = re.compile(r"#?(?:[A-Za-z_]\w*|[0-9@*#?!])").match(s, self.i)
            if not m:
                self.err("${ form")
            name = m.group(0)
            self.i = m.end()
            if self.peek() == "}":
                self.i += 1
                w.parts.append(("var", name) if NAME.fullmatch(name) else ("unk",))
                return
            if self.peek() == "[":  # an array element: plain index only
                m = re.compile(r"\[(?:[0-9@*]|-?\d+|\$?[A-Za-z_]\w*)\]").match(s, self.i)
                if not m:
                    self.err("array index")
                self.i = m.end()
            op = re.compile(r":?=|:?[-+?]|:|##?|%%?|//?|\^\^?|,,?").match(s, self.i)
            if op and op.group(0) in ("=", ":="):
                self.st.assign(name, None)
            if op:
                self.i = op.end()
            elif self.peek() != "}":
                self.err("${ operator")
            inner = Word()
            while self.peek() != "}":
                if self.i >= len(s):
                    self.err("unclosed ${")
                self.piece(inner, quoted, in_brace=True)
            self.i += 1
            w.parts.append(("unk",))
        elif self.peek(2) == "$'" and not quoted:
            m = re.compile(r"\$'((?:[^'\\]|\\.)*)'", re.S).match(s, self.i)
            if not m:
                self.err("$'")
            body = m.group(1)
            if re.search(r"\\(?![tnr'\"\\0])|\\0[0-7]", body):
                self.err("escape codes in $'..'")
            w.lit(re.sub(r"\\(.)", lambda k: {"t": "\t", "n": "\n", "r": "\r", "0": UNK}.get(k.group(1), k.group(1)), body), True)
            self.i = m.end()
        else:
            m = re.compile(r"\$([A-Za-z_]\w*|[0-9@*#?!$-])").match(s, self.i)
            if m:
                self.i = m.end()
                if self.peek() == "[" and not quoted:
                    self.err("zsh index")
                w.parts.append(("var", m.group(1)) if NAME.fullmatch(m.group(1)) else ("unk",))
            else:
                if self.peek(2) == "$\"" and not quoted:
                    self.err('$"')
                w.lit("$", quoted)
                self.i += 1

    def backtick(self, w):
        j = self.i + 1
        out = ""
        while j < len(self.s) and self.s[j] != "`":
            if self.s[j] == "\\" and self.s[j + 1:j + 2] in ("`", "\\", "$"):
                out += self.s[j + 1]
                j += 2
            else:
                out += self.s[j]
                j += 1
        if j >= len(self.s):
            self.err("unclosed backtick")
        self.sub(out)
        w.parts.append(("unk",))
        self.i = j + 1

    def dquote(self, w):
        self.i += 1
        w.lit("", True)
        while True:
            c = self.peek()
            if not c:
                self.err("unclosed double quote")
            if c == '"':
                self.i += 1
                return
            if c == "\\":
                n = self.s[self.i + 1:self.i + 2]
                if n == "\n":
                    pass
                elif n in ('"', "\\", "$", "`"):
                    w.lit(n, True)
                else:
                    w.lit("\\" + n, True)
                self.i += 2
            elif c == "$":
                self.dollar(w, True)
            elif c == "`":
                self.backtick(w)
            else:
                w.lit(c, True)
                self.i += 1

    def piece(self, w, quoted=False, in_brace=False):
        c = self.peek()
        if c == "\\":
            n = self.s[self.i + 1:self.i + 2]
            if not n:
                self.err("trailing backslash")
            if n != "\n":
                w.lit(n, True)
            self.i += 2
        elif c == "'" and not quoted:
            j = self.s.find("'", self.i + 1)
            if j < 0:
                self.err("unclosed quote")
            w.lit(self.s[self.i + 1:j], True)
            self.i = j + 1
        elif c == '"':
            self.dquote(w)
        elif c == "$":
            self.dollar(w, quoted)
        elif c == "`":
            self.backtick(w)
        else:
            w.lit(c, quoted)
            self.i += 1

    def word(self):
        w = Word()
        if self.peek() == "=" and re.match(r"=[A-Za-z]", self.s[self.i:self.i + 2]):
            self.err("zsh =command")
        while self.i < len(self.s):
            c = self.s[self.i]
            if c in " \t\n;&|)":
                break
            if c in "<>":
                if self.peek(2) in ("<(", ">("):
                    if self.peek() == ">":
                        self.err(">(")
                    self.i += 2
                    self.balanced()
                    w.parts.append(("unk",))
                    self.st.procsub = True
                    continue
                break
            if c == "(":
                if w.bare() and re.match(r"\(\s*\)", self.s[self.i:]):
                    break  # name() { ..: command() reads it as a function
                self.err("( inside a word")  # zsh glob qualifiers can run code
            self.piece(w)
        if not w.parts:
            self.err("empty word at " + repr(self.s[self.i:self.i + 12]))
        return w

    def redirect(self, cmd):
        m = re.compile(r"(\d*|&)(<<<|<<-?|>>|>\||>&|<&|<>|>|<)").match(self.s, self.i)
        if not m or self.s.startswith(("<(", ">("), self.i):
            return False
        op = m.group(2)
        self.i = m.end()
        self.blanks()
        if op in ("<<", "<<-"):
            d = self.word()
            quoted = any(p[0] == "lit" and p[2] for p in d.parts)
            if any(p[0] != "lit" for p in d.parts):
                self.err("heredoc delimiter")
            self.pending.append((cmd, "".join(p[1] for p in d.parts), quoted, op == "<<-"))
            return True
        w = self.word()
        cmd.redirs.append((op, w))
        return True

    def newline(self):
        """at a newline: read the bodies of the heredocs that were opened on this line"""
        self.i += 1
        for cmd, delim, quoted, strip in self.pending:
            lines = []
            while True:
                if self.i >= len(self.s):
                    self.err("heredoc without its end")
                j = self.s.find("\n", self.i)
                j = len(self.s) if j < 0 else j
                line = self.s[self.i:j]
                self.i = min(j + 1, len(self.s))
                if (line.lstrip("\t") if strip else line) == delim:
                    if j < len(self.s):
                        self.i = j + 1
                    break
                lines.append(line.lstrip("\t") if strip else line)
            body = "\n".join(lines) + "\n"
            if cmd.heredoc is not None:
                self.err("two heredocs on one command")
            if quoted:
                cmd.heredoc, cmd.fixed = [("lit", body, True)], True
            else:
                p = Parser(body, self.st, self.depth + 1)
                w = Word()
                while p.i < len(body):
                    c = body[p.i]
                    if c == "\\" and body[p.i + 1:p.i + 2] in ("$", "`", "\\", "\n"):
                        if body[p.i + 1] != "\n":
                            w.lit(body[p.i + 1], True)
                        p.i += 2
                    elif c == "$":
                        p.dollar(w, True)
                    elif c == "`":
                        p.backtick(w)
                    else:
                        w.lit(c, True)
                        p.i += 1
                cmd.heredoc = w.parts
        self.pending = []

    def test_expr(self):
        """[[ ... ]]: any words; substitutions inside are still parsed as commands"""
        while True:
            while self.peek() and self.peek() in " \t\n<>()&|":
                self.i += 1
            if not self.peek():
                self.err("unclosed [[")
            if self.peek(2) == "]]" and self.s[self.i + 2:self.i + 3] in ("", " ", "\t", "\n", ";", "&", "|", ")"):
                self.i += 2
                return
            w = Word()
            while self.peek() and self.peek() not in " \t\n":
                if self.peek() in "()|&<>;":
                    w.lit(self.peek(), False)
                    self.i += 1
                else:
                    self.piece(w)

    def run(self):
        self.program("")
        if self.i < len(self.s):
            self.err("text after the end")

    def program(self, close):
        piped = False
        depth_paren = 0
        while True:
            self.blanks()
            c = self.peek()
            if not c:
                if close or depth_paren or self.pending:
                    self.err("unexpected end")
                return
            if c == ")":
                if depth_paren:
                    depth_paren -= 1
                    self.i += 1
                    self.trailing_redirs()
                    continue
                if close:
                    if self.pending:
                        self.err("heredoc inside a substitution")
                    self.i += 1
                    return
                self.err("unexpected )")
            if c == "\n":
                self.newline()
                piped = False
                continue
            op = next((o for o in OPS if self.s.startswith(o, self.i)), None)
            if op in ("&>", "&>>"):
                op = None
            if op:
                self.i += len(op)
                piped = op in ("|", "|&")
                continue
            if self.peek(2) == "((":
                self.i += 2
                self.arith("))")
                continue
            if c == "(":
                depth_paren += 1
                self.i += 1
                continue
            self.command(piped)
            piped = False

    def trailing_redirs(self):
        c = Cmd()
        while True:
            self.blanks()
            if not self.redirect(c):
                break
        self.st.redirs_only(c)

    def command(self, piped):
        cmd = Cmd()
        cmd.piped = piped
        first = True
        while True:
            self.blanks()
            c = self.peek()
            if not c or c in "\n;|)" or (c == "&" and self.peek(2) != "&>"):
                break
            if self.peek(2) == "&>":
                self.i += 3 if self.peek(3) == "&>>" else 2
                self.blanks()
                cmd.redirs.append((">", self.word()))
                continue
            if self.redirect(cmd):
                continue
            if c == "(":
                if len(cmd.words) == 1 and not cmd.assigns and cmd.words[0].bare() and re.match(r"\(\s*\)", self.s[self.i:]):
                    nm = cmd.words[0].bare()
                    if not re.fullmatch(r"[A-Za-z_][\w-]*", nm):
                        self.err("function name")
                    self.i += re.match(r"\(\s*\)", self.s[self.i:]).end()
                    self.st.functions.add(nm)
                    return  # the body follows as ordinary commands and is judged like them
                self.err("(")
            if first:
                m = re.compile(r"([A-Za-z_]\w*)(\+?)=").match(self.s, self.i)
                if m:
                    self.i = m.end()
                    if self.peek() == "(":
                        self.i += 1
                        self.array(m.group(1))
                        continue
                    if self.peek() == "" or self.peek() in " \t\n;&|)":
                        w = Word()
                        w.lit("", True)
                    else:
                        w = self.word()
                    cmd.assigns.append((m.group(1), w))
                    self.st.assign(m.group(1), None if m.group(2) else w)
                    continue
            w = self.word()
            b = w.bare() if first else None
            if first and b in STARTERS:
                continue
            if first and b in ENDERS:
                self.trailing_redirs()
                return
            if first and b == "[[":
                self.test_expr()
                self.trailing_redirs()
                return
            if first and b in ("for", "select"):
                self.for_loop()
                return
            if first and b == "case":
                self.case()
                return
            if first and b in ("function", "coproc", "repeat", "foreach", "always", "noglob", "nocorrect", "-"):
                self.err(b)
            first = False
            cmd.words.append(w)
        self.st.add(cmd)

    def array(self, name):
        self.st.assign(name, None)
        while True:
            while self.peek() and self.peek() in " \t\n":
                self.i += 1
            if self.peek() == ")":
                self.i += 1
                return
            if not self.peek():
                self.err("unclosed array")
            self.st.data.append(self.word())

    def for_loop(self):
        self.blanks()
        if self.peek(2) == "((":
            self.i += 2
            self.arith("))")
            return
        m = NAME.match(self.s, self.i)
        if not m:
            self.err("for")
        name = m.group(0)
        self.i = m.end()
        self.blanks()
        if not re.match(r"in[ \t\n;]", self.s[self.i:self.i + 3]):
            self.st.assign(name, None)
            return
        self.i += 2
        while True:
            self.blanks()
            c = self.peek()
            if not c or c in "\n;":
                return
            if c in "&|()":
                self.err("for list")
            w = self.word()
            self.st.data.append(w)
            self.st.assign(name, w, split=True)

    def case(self):
        self.blanks()
        self.st.data.append(self.word())
        while self.peek() and self.peek() in " \t\n":
            self.i += 1
        if not re.match(r"in[ \t\n]", self.s[self.i:self.i + 3]):
            self.err("case")
        self.i += 2
        while True:
            while self.peek() and self.peek() in " \t\n;":
                self.i += 1
            if re.match(r"esac(?![\w-])", self.s[self.i:self.i + 5]):
                self.i += 4
                self.trailing_redirs()
                return
            if self.peek() == "(":
                self.i += 1
            w = Word()
            while self.peek() != ")":
                if not self.peek():
                    self.err("case pattern")
                if self.peek() in " \t|":
                    self.i += 1
                else:
                    self.piece(w)
            self.i += 1
            self.case_body()

    def case_body(self):
        """commands until ;; or esac"""
        piped = False
        depth = 0
        while True:
            self.blanks()
            if self.peek(2) == ";;" and not depth:
                self.i += 2
                return
            if not depth and re.match(r"esac(?![\w-])", self.s[self.i:self.i + 5]):
                return
            c = self.peek()
            if not c:
                self.err("unclosed case")
            if c == "\n":
                self.newline()
                piped = False
            elif c == "(":
                depth += 1
                self.i += 1
            elif c == ")" and depth:
                depth -= 1
                self.i += 1
            elif self.peek(2) in ("&&", "||", "|&"):
                piped = self.peek(2) == "|&"
                self.i += 2
            elif c in ";&|":
                piped = c == "|"
                self.i += 1
            else:
                self.command(piped)
                piped = False


# ---------------------------------------------------------------- what a program may do

DATA = set("""cat ls head tail wc grep egrep fgrep zgrep diff cmp cut tr sort uniq echo printf test [ true false : cd pwd mkdir rmdir touch stat du df date basename
dirname realpath readlink column paste seq file nl rev tac comm jq sleep wait break continue return exit shift mktemp uname sysctl uptime which type hash
shasum sha1sum sha256sum md5 md5sum cksum gzip gunzip zcat hostname id whoami ps pgrep lsof sips xxd hexdump od strings fold fmt expand join split sw_vers
vm_stat nproc getconf cal dig host nslookup ping zipinfo unzip chmod cp mv ln rm tee set unset read local export declare typeset readonly
pushd popd umask ulimit jobs disown trap plutil ditto iconv base64 say pbpaste vmmap netstat tput clear less""".split())
# base64 / xxd / tee / cp ... only move bytes: what they produce is unknown text, and unknown text is never accepted as a program or as code below
NOT_IN_XARGS = {"cd", "set", "trap", "export", "declare", "typeset", "local", "readonly", "read", "mv", "rm", "cp", "ln", "tee", "chmod", "unzip", "ditto"}
WRAPPERS = {"timeout": {"-s", "-k", "--signal", "--kill-after"}, "nohup": set(), "env": {"-u"}, "nice": {"-n"}, "caffeinate": {"-t"}, "command": set(), "builtin": set(),
            "exec": set(), "stdbuf": {"-i", "-o", "-e"}, "host-lock.sh": set()}
SHELLS = {"bash", "sh", "zsh"}
PY = {"python3", "python"}
DEVTOOLS = {"vitest", "prettier", "tsc", "eslint", "stylelint", "knip", "actionlint", "shellcheck", "tsgo"}
GIT_OK = set("""status diff log show grep fetch add commit push pull rev-parse rev-list ls-files ls-tree ls-remote merge-base cat-file blame checkout switch
restore branch tag stash worktree merge cherry-pick revert apply archive describe name-rev shortlog init reset rm mv diff-tree for-each-ref remote hash-object
check-ignore format-patch rebase clean merge-tree merge-file update-ref symbolic-ref range-diff count-objects reflog var version""".split())
GIT_BAD = re.compile(r"^(-c|--config-env.*|--exec-path.*|--upload-pack.*|--receive-pack.*|--exec.*|-x|--ext-diff|--textconv|-O.*|--open-files-in-pager.*|--template.*|run|--config.*)$|ext::")
GH_OK = {"pr": {"view", "list", "checks", "diff", "status", "create", "edit", "comment", "ready"}, "run": {"view", "list", "watch", "rerun", "cancel", "download"},
         "issue": {"view", "list", "status", "create", "edit", "comment"}, "repo": {"view", "list"}, "workflow": {"list", "view"}, "release": {"list", "view"},
         "label": {"list"}, "cache": {"list"}, "variable": {"list", "get"}, "secret": {"list"}, "search": {"prs", "issues", "code", "commits", "repos"},
         "ruleset": {"list", "view", "check"}, "auth": {"status"}, "status": {""}}
GH_WRITE_ENDPOINT = re.compile(r"^/?repos/[\w.-]+/[\w.-]+/(issues/\d+/comments|pulls/\d+/comments|pulls/\d+/comments/\d+/replies|pulls/comments/\d+/replies)$")
# variables that change which program runs or what an allowed tool executes
POWER_VAR = re.compile(r"^(PATH|IFS|ENV|BASH_ENV|ZDOTDIR|SHELL|PAGER|EDITOR|VISUAL|BROWSER|LESSOPEN|LESSCLOSE|PROMPT_COMMAND|PS4|FPATH|fpath|path|HOME|CDPATH|"
                       r"(LD|DYLD|GIT|GH|PYTHON|PERL|RUBY|NODE|NPM|npm|YARN|PNPM|JQ|CURL|RIPGREP|ACTION_TABLE|MERGE_GATE|LESS)_?.*)$")
POWER_OK = {"NODE_ENV": None, "GIT_EDITOR": {"true", ":"}, "GIT_PAGER": {"cat"}, "PAGER": {"cat"}, "GH_PAGER": {"cat", ""}, "GH_REPO": None, "LESS": None}
SCRIPT = re.compile(r"\.(py|js|mjs|cjs|ts|tsx|sh|bash|zsh)$")
SAFETY_PATH = re.compile(r"\.claude/(settings[^/]*|config|scripts|hooks|action-t[^/]*|plugins|keybindings[^/]*)(/|$)|\.claude\.json|\.git/(hooks|config)|(^|/)\.husky/|(^|/)\.(zshrc|zshenv|zprofile|zlogin|bashrc|"
                         r"bash_profile|profile|gitconfig|npmrc|netrc|ssh|aws|gnupg|config/gh)(/|$)|LaunchAgents|LaunchDaemons|crontab|(^|/)hooks/[^/]*\.(sh|py)$|action-table")
# text that would be a real action if anything ever ran it. Inline python that carries it as a string is not cleared
LIVE_TEXT = re.compile(r"\bstripe[\s\"',\[\]]+(refunds?|payouts?|transfers?|charges?|disputes?|topups?|payment_intents?|invoices?|post|delete)\b|pr[\s\"',]+merge\b[^\n]*--(admin|auto)|"
                       r"(curl|wget|fetch|urlopen|requests?)\b[^\n]*(stripe\.com|paymob|kashier|fawry|instapay|graph\.facebook|api\.whatsapp|/refunds?\b|/payouts?\b)|"
                       r"\b(sendmail|msmtp|swaks|wacli)\s+\S|d1\s+execute\b[^\n]*--remote", re.I)
STORE_WORD = re.compile(r"action-t|approved\.t|action_table_dir|\.claude/act", re.I)
CLAUDE_SAFE = r"(projects|handoff|scripts|plans|skills|agents|todos|logs|instincts|commands|locks|CLAUDE\.md|always-loaded-pending\.txt|PRODUCTION-[\w-]+\.md)(?=/|$)"


def fits(piece, name):
    """can this path piece (with * ? [..] {..} or a run-time part) be `name`?"""
    pat = "".join(".*" if c in "*{" + UNK else "." if c == "?" else re.escape(c) for c in re.sub(r"\[[^\]]*\]", "?", re.sub(r"\{[^}]*\}", "*", piece)))
    return re.fullmatch(pat, name) is not None


class State:
    def __init__(self, cfg, helpers, cwd, home, guard, opts):
        self.cfg, self.rule_hit, self.cwd, self.home, self.guard, self.opts = cfg, helpers, cwd, home, guard, opts
        self.env, self.functions, self.cmds, self.data = {}, set(), [], []
        self.written = {}  # basename -> known text of a file this command writes, or None when the text is unknown
        self.wrote_unknown = False
        self.procsub = False
        self.guard_raw, self.guard = guard, os.path.realpath(guard)
        self.cwd_unknown = False
        self.depth = 0
        self.positional = False

    # --- parse callbacks
    def assign(self, name, word, split=False):
        if POWER_VAR.match(name):
            ok = POWER_OK.get(name, False)
            val = "".join(p[1] for p in word.parts) if word is not None and all(p[0] == "lit" for p in word.parts) else UNK
            if ok is False or (ok is not None and val not in ok):
                raise NoProof("sets " + name)
        self.env.setdefault(name, []).append((word, split))

    def redirs_only(self, cmd):
        if cmd.redirs or cmd.heredoc:
            self.add(cmd)

    def add(self, cmd):
        cmd.order = len(self.cmds)
        self.cmds.append(cmd)

    # --- values
    def values(self, word, seen=()):
        """every text this word can have (UNK marks unknown pieces); the union over all assignments, whatever the order"""
        return self.values_parts(word.parts, seen)

    def values_parts(self, parts, seen=()):
        out = [""]
        for p in parts:
            if p[0] == "lit":
                opts = [p[1]]
            elif p[0] == "unk":
                opts = [UNK]
            else:
                opts = self.var(p[1], seen)
            out = [a + b for a in out for b in opts]
            if len(out) > 60:
                return [UNK]
        return out

    def var(self, name, seen):
        if name in seen:
            return [UNK]
        if name not in self.env:
            return [self.home] if name == "HOME" else [UNK]
        vals = []
        for w, split in self.env[name]:
            if w is None:
                return [UNK]
            for v in self.values(w, seen + (name,)):
                if split and (re.search(r"[*?\[{~\s]", v)) and not all(p[0] == "lit" and p[2] for p in w.parts):
                    v = UNK
                vals.append(v)
        return list(dict.fromkeys(vals))[:60]

    def expand_home(self, v):
        return self.home + v[1:] if v == "~" or v.startswith("~/") else v

    # --- the approval store and the safety files
    def check_path(self, v, writing=False):
        v = self.expand_home(v)
        if STORE_WORD.search(v):
            raise NoProof("names the approval store")
        for tok in re.split(r"[\s\"'=:;,()<>|&]+", v):
            if ".claude" in tok:
                rest = tok.split(".claude", 1)[1]
                if rest.startswith("/") and not re.match("/" + CLAUDE_SAFE, rest) and re.search(r"[*?\[{%\\]|\.\.|" + UNK, rest):
                    raise NoProof("a path under the Claude dir that is not fixed text")
                if ".." in rest.split("/"):
                    raise NoProof(".. under the Claude dir")
            elif any(c[:1] == "." and re.search(r"[*?\[{" + UNK + "]", c) and re.search(r"[claude]", c) and fits(c, ".claude") for c in tok.split("/")):
                raise NoProof("a hidden directory spelled at run time")
        plain = v.replace("\\", "")
        if UNK not in plain and not re.search(r"[*?\[{\n]", plain):
            rp = os.path.realpath(os.path.join(self.cwd, plain)) if len(plain) < 900 else ""
            if rp == self.guard or rp.startswith(self.guard + os.sep):
                raise NoProof("the approval store")
        self.check_glob(plain)
        if writing and (SAFETY_PATH.search(v) or UNK in v and re.search(r"\.claude/?" + UNK, v)):
            raise NoProof("writes a safety file")

    def check_glob(self, v):
        """a path with * ? [ { or a run-time piece whose fixed parts still fit the approval store's path"""
        if not re.search(r"[*?\[{" + UNK + "]", v) or "\n" in v or len(v) > 900:
            return
        if v.startswith(UNK) or self.cwd_unknown and not v.startswith("/"):
            # the start is unknown: any later piece that carries fixed letters and still fits a store folder name is refused
            if any(re.search(r"[*?\[{" + UNK + "]", c) and re.search(r"[a-z]", c) and (fits(c, ".claude") or fits(c, "action-table")) for c in v.split("/")[0 if v[0] != UNK else 1:]):
                raise NoProof("a glob that could fit the approval store")
            return
        full = os.path.normpath(os.path.join(self.cwd, v))
        cut = re.search(r"[^/]*[*?\[{" + UNK + "]", full).start()
        for path in {full, os.path.realpath(full[:cut]).rstrip("/") + "/" + full[cut:]}:
            for want in {self.guard, self.guard_raw}:
                comps, names = path.split("/"), want.split("/")
                hit = True
                for a, b in zip(comps, names):
                    if "**" in a:
                        break
                    if not fits(a, b):
                        hit = False
                        break
                else:
                    hit = len(comps) >= len(names)
                if hit:
                    raise NoProof("a glob that fits the approval store")

    def check_tree(self, v):
        """a recursive reader must not start above the approval store"""
        v = self.expand_home(v)
        if self.cwd_unknown and not v.startswith("/"):
            last = v.rstrip("/").rsplit("/", 1)[-1]
            if last in ("", ".", "..") or last in self.guard.split("/") or last in self.guard_raw.split("/") or re.search(r"[*?\[{" + UNK + "]", v):
                raise NoProof("a recursive read from an unknown place")
        if UNK in v:
            head = v.split(UNK)[0]
            if not re.match(r"/(Volumes|private/tmp|tmp|opt|usr)/|" + re.escape(self.home) + "/(Desktop|Library)/", head) and self.guard.startswith(os.path.join(self.cwd, "")):
                raise NoProof("a recursive read from an unknown place")
            return
        base = re.split(r"[*?\[{]", v)[0]
        base = base if base == v else base.rsplit("/", 1)[0] + "/"
        rp = os.path.realpath(os.path.join(self.cwd, base))
        if self.guard == rp or self.guard.startswith(rp.rstrip("/") + "/") or rp.startswith(self.guard):
            raise NoProof("a recursive read over the approval store")

    # --- judging
    def judge_from_every_folder(self):
        """`cd` moves later relative paths: judge from the start folder and from every fixed cd target. Twice, because a loop or a function can run a file that is
        written further down in the text"""
        dirs = [self.cwd]
        for c in self.cmds:
            if c.words and any(v.rsplit("/", 1)[-1] in ("cd", "pushd", "popd", "builtin", "command") for v in self.values(c.words[0])):
                for v in (self.values(c.words[-1]) if len(c.words) > 1 else [self.home]):
                    v = self.expand_home(v)
                    if UNK in v or v.startswith("-") or re.search(r"[*?\[{]", v) or c.words[0].bare() == "popd":
                        self.cwd_unknown = True
                        continue
                    dirs += [os.path.realpath(os.path.join(d, v)) for d in dirs]
                    dirs = list(dict.fromkeys(dirs))
                    if len(dirs) > 40:
                        raise NoProof("too many folders")
        for d in dirs:
            self.cwd = d
            for _ in range(2):
                self.judge_all()

    def judge_all(self):
        for w in self.data:
            for v in self.values(w):
                self.check_path(v)
        for cmd in list(self.cmds):
            self.judge(cmd)

    def judge(self, cmd):
        for name, w in cmd.assigns:
            for v in self.values(w):
                self.check_path(v)
        outs = []
        for op, w in cmd.redirs:
            for v in self.values(w):
                self.check_path(v, writing=op not in ("<", "<<<", "<&"))
                if op in (">", ">>", ">|", "<>"):
                    outs.append((v, op))
        heredoc = self.values_parts(cmd.heredoc) if cmd.heredoc is not None else None
        if not cmd.words:
            for v, op in outs:
                self.note_write(v, None)
            return
        argvs = [[]]
        for w in cmd.words:
            vs = self.values(w)
            # an unquoted variable can split into several words: only fixed text without blanks keeps its place
            loose = any(p[0] != "lit" for p in w.parts) and not any(p[0] == "lit" and p[2] for p in w.parts)
            if loose:
                vs = [UNK if re.search(r"[\s*?\[{]", v) and w is cmd.words[0] else v for v in vs]
            argvs = [a + [v] for a in argvs for v in vs]
            if len(argvs) > 200:
                raise NoProof("too many combinations")
        for argv in argvs:
            for v in argv:
                self.check_path(v)
            body = self.run_argv(argv, cmd.piped or any(op in ("<", "<<<") for op, _ in cmd.redirs), heredoc, False)
            for v, op in outs:
                self.note_write(v, body if cmd.fixed and op != ">>" else None)

    def note_write(self, path, text):
        base = path.rsplit("/", 1)[-1]
        if UNK in base or re.search(r"[*?\[{]", base):
            self.wrote_unknown = True
            return
        if base in self.written and self.written[base] != text:
            text = None
        self.written[base] = text

    def rules(self, prog, argv, ind=False):
        hit = self.rule_hit(prog, argv, ind)
        if hit:
            raise NoProof("rule " + hit)

    def run_argv(self, argv, stdin, heredoc, ind):
        """judge one fully expanded command; returns the known text it prints (only `cat <<EOF`), else None"""
        argv, wrapped = list(argv), False
        while argv:
            p0 = argv[0]
            base = p0.rsplit("/", 1)[-1]
            if base in ("sudo", "doas", "eval", "alias", "source", ".", "fc", "zmodload", "autoload", "enable", "bindkey", "zle", "emulate"):
                raise NoProof(base)
            m = re.match(r"^([A-Za-z_]\w*)=", p0)
            if m:
                if POWER_VAR.match(m.group(1)):
                    raise NoProof("env sets " + m.group(1))
                argv = argv[1:]
                continue
            if base not in WRAPPERS:
                break
            argv, wrapped = argv[1:], True
            while argv and argv[0].startswith("-"):
                o = argv[0]
                if base == "env" and o not in ("-i", "-u"):
                    raise NoProof("env option")
                if base in ("command", "builtin", "exec") and o not in ("-v", "-V"):
                    raise NoProof(base + " option")
                argv = argv[2:] if o in WRAPPERS[base] else argv[1:]
                if base == "command":
                    return None  # command -v NAME only prints a path
            if base == "timeout" and argv:
                argv = argv[1:] if re.match(r"^[0-9.]+[smhd]?$", argv[0]) else self.no("timeout value")
        if not argv:
            return None
        word0 = argv[0]
        prog = word0.rsplit("/", 1)[-1]
        args = argv[1:]
        if not prog or UNK in prog or re.search(r"[*?\[{~$`\\\s]", prog) and prog != "[":
            raise NoProof("the program is chosen at run time")
        if "/" in word0 and not SCRIPT.search(prog) and not re.match(r"^(/usr)?/(s?bin|local/bin)/|^/opt/homebrew/", word0):
            raise NoProof("a binary outside the system folders")
        if prog in self.written or (self.wrote_unknown and "/" in word0):
            if prog in self.written and self.written[prog] is not None and re.search(r"\.(sh|bash|zsh)$", prog):
                self.nested(self.written[prog], args)
                return None
            raise NoProof("runs a file this command wrote")
        if prog in self.functions:
            # its body is judged where it is written. A function that shares its name with a real program proves nothing (it may be called before the
            # definition, by path, or through env/timeout), so that name is judged as the program
            self.rules(prog, " ".join(args))
            if word0 == prog and not wrapped and prog not in self.opts["pure"] and not shutil.which(prog) and prog not in SHELLS | PY | DATA | {"node", "git", "gh", "curl", "npx"}:
                return None
        joined = " ".join(args)
        # FIRST, for every program family: the same queued rules as the hook. No per-tool check below may run before this line
        self.rules(prog, joined, ind)
        if prog in DATA:
            return self.data_tool(prog, args, heredoc)
        if prog == "sed":
            for a in args:
                if re.search(r"(^|[;{}\n0-9$/!]\s*)e(\s|$)|s(.).*\2.*\2[a-zA-Z0-9]*e", a) and LIVE_TEXT.search(a):
                    raise NoProof("sed e")
            if any(a.startswith(("-i", "--in-place")) or re.match(r"^-[A-Za-z]*i", a) for a in args):
                for a in args[1:]:
                    self.check_path(a, writing=True)
                    if SCRIPT.search(a):
                        self.note_write(a, None)
            return None
        if prog in ("rg", "ag", "tree", "tar", "rsync"):
            if prog == "rg" and any(a.startswith(("--pre", "--hostname-bin")) for a in args) or prog in ("tar", "rsync") and any(
                    re.match(r"^(--to-command|--checkpoint-action|--use-compress|-I|--rsh|--rsync-path|-e|-[a-zA-Z]*e)", a) or re.match(r"^[\w.@-]+:", a) for a in args):
                raise NoProof(prog + " option")
            for a in [x for x in args if not x.startswith("-")] or ["."]:
                self.check_tree(a)
            if prog in ("tar", "rsync"):
                self.wrote_unknown = self.wrote_unknown or not any(a.startswith(("-t", "t", "-c")) for a in args[:1])
            return None
        if prog == "find":
            return self.find(args)
        if prog == "xargs":
            return self.xargs(args)
        if prog in ("awk", "gawk"):
            return self.awk(args)
        if prog == "git":
            return self.git(args)
        if prog == "gh":
            return self.gh(args, joined, ind)
        if prog == "curl":
            return self.curl(args, joined)
        if prog in SHELLS:
            return self.shell(prog, args, stdin, heredoc)
        if prog in PY or prog in ("node", "tsx"):
            return self.interp("python3" if prog in PY else "node", args, stdin, heredoc)
        if prog in ("npx", "npm", "pnpm"):
            return self.npx(prog, args)
        if prog == "kill" and all(re.match(r"^(-\w+|\d+|%\d+)$", a) or a == UNK for a in args):
            return None  # judged by the kill hook, which reads every kill itself
        if SCRIPT.search(prog):
            return self.script(word0, prog, args)
        raise NoProof("program not on the list: " + prog)

    def no(self, why):
        raise NoProof(why)

    def nested(self, text, args=()):
        if UNK in text:
            raise NoProof("shell code with a run-time piece")
        self.depth += 1
        if self.depth > 6:
            raise NoProof("nesting")
        st = State(self.cfg, self.rule_hit, self.cwd, self.home, self.guard_raw, self.opts)
        st.cwd_unknown = self.cwd_unknown
        st.depth, st.written, st.wrote_unknown = self.depth, self.written, self.wrote_unknown
        Parser(text, st).run()
        st.judge_from_every_folder()
        self.wrote_unknown = self.wrote_unknown or st.wrote_unknown

    def data_tool(self, prog, args, heredoc):
        if prog == "rm" and any(re.match(r"^-[a-zA-Z]*[rR]|^--recursive|^" + UNK, a) for a in args):
            for a in args:  # a recursive delete is proved only for a fixed path inside a temp folder
                if not a.startswith("-") and (not re.match(r"^(/private)?/tmp/[\w.@-]+|^/(private/)?var/folders/[\w.@/+-]+/T/[\w.-]+", a) or UNK in a or ".." in a):
                    raise NoProof("a recursive delete outside a temp folder")
        if prog in ("rm", "mv", "chmod", "ln", "cp", "tee") and any(UNK in a and ".claude" in a for a in args):
            raise NoProof("changes a run-time path under the Claude dir")
        if prog in ("cp", "mv", "ln", "tee", "ditto", "unzip", "split", "touch", "gunzip", "gzip", "rm", "chmod"):
            for a in args:
                self.check_path(a, writing=True)
        if prog in ("cp", "mv", "ln", "ditto"):
            names = [a for a in args if not a.startswith("-")]
            for a in names[:-1]:  # a copy, move or link of a folder above the store would carry the store with it
                self.check_tree(a)
            if any(a.rsplit("/", 1)[-1] in self.opts["pure"] or a == UNK for a in names[:-1]):
                raise NoProof("copies a queued program")
            for a in names[-1:]:
                self.note_write(a, None)
            for a in names[:-1]:
                self.note_write(a, self.written.get(a.rsplit("/", 1)[-1]))  # `cp x.sh dir/` then `dir/x.sh`
        if prog == "tee":
            for a in args:
                if not a.startswith("-"):
                    self.note_write(a, None)
        if prog in ("unzip", "split", "gunzip"):
            self.wrote_unknown = True
        if prog in ("which", "type", "hash") and any(a in self.opts["pure"] for a in args):
            raise NoProof("locates a queued program")
        if prog == "sort" and any(a.startswith("--comp") for a in args) or prog == "less" and any(a.startswith(("+", "-k", "--lesskey")) for a in args):
            raise NoProof(prog + " option")
        if prog == "trap" and args and not re.match(r"^(-|rm -rf? [\w\"'/.$-]+|)$", args[0].replace(UNK, "")):
            raise NoProof("trap")
        if prog in ("read", "unset", "export", "declare", "typeset", "local", "readonly"):
            for a in args:
                n = a.split("=", 1)
                if a.startswith("-"):
                    if re.search("[ifF]", a) and prog != "read" and prog != "unset":
                        raise NoProof(prog + " option")
                    continue
                if UNK in n[0] or POWER_VAR.match(n[0]):
                    raise NoProof(prog + " of a special variable")
        if prog == "printf" and args[:1] == ["-v"]:
            raise NoProof("printf -v")
        if prog == "set" and any(re.match(r"^[-+][a-zA-Z]*[k]", a) for a in args):
            raise NoProof("set")
        if prog in ("grep", "egrep", "fgrep", "zgrep", "diff", "du", "ls") and any(re.match(r"^-[a-zA-Z]*[rR]|^--(dereference-)?recursive", a) for a in args) or prog == "du":
            paths = [a for a in args if not a.startswith("-")]
            if prog in ("grep", "egrep", "fgrep", "zgrep") and not any(re.match(r"^-[a-zA-Z]*[ef]$|^--(regexp|file)", a) for a in args):
                paths = paths[1:]
            for a in paths or ["."]:
                self.check_tree(a)
        if prog == "cat" and heredoc is not None and not args:
            return heredoc[0] if len(heredoc) == 1 and UNK not in heredoc[0] else None
        return None

    def find(self, args):
        i = 0
        while i < len(args) and not args[i].startswith(("-", "(", "!")):
            i += 1
        bounded = any(a in ("-name", "-path", "-iname") for a in args) and not any(re.match("^-exec|^-ok", a) for a in args)
        for a in args[:i] or ["."]:
            if not bounded:
                self.check_tree(a)
        j = 0
        while j < len(args):
            if args[j] in ("-exec", "-execdir", "-ok", "-okdir"):
                k = next((k for k in range(j + 1, len(args)) if args[k] in (";", "+")), None)
                if k is None:
                    raise NoProof("find -exec")
                sub = [UNK if a == "{}" else a for a in args[j + 1:k]]
                if any("{}" in a for a in sub):
                    raise NoProof("find {} inside a word")
                self.fed(sub)
                j = k
            elif args[j] in ("-fprint", "-fprintf", "-fls"):
                raise NoProof("find writes")
            j += 1
        return None

    def fed(self, sub):
        """a command that receives extra run-time arguments (xargs, find -exec): plain data tools, or `sh -c` with FIXED code that sees them as $1"""
        if not sub:
            return
        prog = sub[0].rsplit("/", 1)[-1]
        if prog in SHELLS:
            if len(sub) >= 3 and sub[1] == "-c" and UNK not in sub[2]:
                self.nested(sub[2])
                return
            raise NoProof("a shell fed by data")
        if prog in DATA and prog not in NOT_IN_XARGS or prog in ("sed",) and "-n" in sub[1:2] or prog == "git" and sub[1:2] and sub[1] in ("grep", "show", "log", "diff", "ls-files", "cat-file"):
            self.run_argv(sub + [UNK], True, None, True)
            return
        if prog == "gh" and sub[1:2] == ["api"] and not any(re.match(r"^(-X|--method|-f|-F|--field|--raw-field|--input)", a) for a in sub):
            raise NoProof("xargs could add a write option to gh")
        raise NoProof("a program fed by data: " + prog)

    def xargs(self, args):
        i, repl = 0, None
        while i < len(args) and args[i].startswith("-"):
            a = args[i]
            if a in ("-I", "-J"):
                repl = args[i + 1] if i + 1 < len(args) else ""
                i += 2
            elif a.startswith("-I"):
                repl = a[2:]
                i += 1
            elif a in ("-n", "-P", "-L", "-s", "-d"):
                i += 2
            elif re.match(r"^-(0|r|t|n\d+|P\d+|L\d+|0r|r0)$", a):
                i += 1
            else:
                raise NoProof("xargs option")
        sub = args[i:]
        if repl is not None:
            if not repl or UNK in repl:
                raise NoProof("xargs -I")
            if sub and sub[0].rsplit("/", 1)[-1] in SHELLS and any(repl in a for a in sub[:3]):
                raise NoProof("xargs pastes data into shell code")
            sub = [a.replace(repl, UNK) for a in sub]
        self.fed(sub)
        return None

    def awk(self, args):
        i = 0
        while i < len(args) and args[i].startswith("-") and args[i] != "-":
            a = args[i]
            if a in ("-F", "-v"):
                i += 2
            elif a.startswith(("-F", "-v")):
                i += 1
            else:
                raise NoProof("awk option")
        if i >= len(args) or UNK in args[i]:
            raise NoProof("awk program not fixed")
        code = args[i]
        # inside "..": blank out; a /regex/ is blanked only when it cannot hide a print | command
        code = re.sub(r'"(?:[^"\\\n]|\\.)*"', '""', code)
        code = re.sub(r"(?:(?<=[(,~!&|{;\n])|(?<=^)|(?<=\|\|)|(?<=&&)|(?<=[~(,] ))\s*/((?:[^/\\\n;\"{}]|\\.)+)/", lambda m: " R " if "print" not in m.group(1) else m.group(0), code)
        if re.search(r"system|getline|\|&|@|fflush|close|>|<\s*\"|ENVIRON", re.sub(r">=|\b\d+\s*<|[\w)\]]\s*>\s*[\w(]", " ", code)) or "|" in code.replace("||", ""):
            raise NoProof("awk can run or write")
        return None

    def git(self, args):
        i = 0
        while i < len(args) and args[i].startswith("-"):
            if args[i] == "-C":
                i += 2
            elif args[i] in ("--no-pager", "-P", "--literal-pathspecs", "--no-optional-locks"):
                i += 1
            else:
                raise NoProof("git option " + args[i])
        if i >= len(args) or args[i] not in GIT_OK:
            raise NoProof("git subcommand")
        sub, rest = args[i], args[i + 1:]
        msg = False
        for a in rest:
            if not msg and GIT_BAD.search(a) and not (a in ("-x", "run") and sub in ("cherry-pick", "add", "commit", "grep", "show", "log", "diff", "clean", "checkout", "branch", "switch")) \
                    and not (a == "-c" and sub in ("switch", "commit", "diff", "log", "show", "grep", "ls-files")) and not (a.startswith("-O") and sub in ("diff", "log", "show")):
                raise NoProof("git " + sub + " " + a[:20])
            msg = a in ("-m", "--message", "-F", "--grep", "-S", "-G", "-e")
        if sub in ("rebase",) and any(a.startswith(("-i", "--interactive", "-x")) for a in rest):
            raise NoProof("git rebase")
        # destructive forms are not blocked when typed on their own, but they are never PROVED harmless
        if sub == "push" and any(re.match(r"^(-[a-zA-Z]*[fd]|--force|--delete|--mirror|--prune|\+|:)", a) or UNK in a[:1] for a in rest) \
                or sub == "reset" and any(a in ("--hard", "--merge", "--keep") or UNK in a[:1] for a in rest) or sub in ("clean", "update-ref", "symbolic-ref", "reflog") \
                or sub == "stash" and any(a in ("drop", "clear") or UNK in a for a in rest[:1]) or sub == "branch" and any(re.match(r"^-[a-zA-Z]*[DdMfC]|^--(delete|force)", a) for a in rest) \
                or sub == "worktree" and rest[:1] == ["remove"] or sub == "remote" and rest[:1] and rest[0] not in ("-v", "show", "get-url") \
                or sub == "tag" and any(a in ("-d", "-f", "--delete", "--force") for a in rest) or sub == "checkout" and any(a in ("-f", "--force", ".") for a in rest):
            raise NoProof("destructive git")
        if sub in ("fetch", "push", "pull", "ls-remote", "archive") and any(a.startswith("-") and UNK in a for a in rest):
            raise NoProof("git remote option")
        if sub in ("checkout", "restore", "stash", "apply", "reset", "switch", "merge", "pull", "cherry-pick", "rebase", "revert"):
            pass  # brings repo files, the same files a typed `bash script.sh` may run
        return None

    def gh(self, args, joined, ind):
        if not args or UNK in args[0]:
            raise NoProof("gh subcommand")
        # gh reads its first two words as the command; both must be fixed text
        words = [a for a in args if not a.startswith("-")]
        if args[0] == "api":
            return self.gh_api(args[1:], joined)
        sub = args[1] if len(args) > 1 else ""
        if args[0] not in GH_OK or sub not in GH_OK[args[0]] or len(words) < 2 and args[0] != "status":
            raise NoProof("gh " + args[0])
        self.rules("gh", re.sub(r"--(body|title|jq|template|json|search)[= ].*", "", joined, flags=re.S), ind)
        return None

    def gh_api(self, args, joined):
        endpoint, method, fields, i = None, None, [], 0
        TAKES = {"-H", "--header", "-q", "--jq", "-t", "--template", "--cache", "--hostname", "-p", "--preview"}
        while i < len(args):
            a = args[i]
            if a in ("-X", "--method"):
                method = args[i + 1] if i + 1 < len(args) else UNK
                i += 2
            elif re.match(r"^(-X|--method=)", a):
                method = re.sub(r"^(-X|--method=)", "", a)
                i += 1
            elif a in ("-f", "-F", "--field", "--raw-field"):
                fields.append(args[i + 1] if i + 1 < len(args) else UNK)
                i += 2
            elif a in TAKES:
                i += 2
            elif a in ("--paginate", "--slurp", "-i", "--include", "--silent", "--verbose") or re.match(r"^(--jq|--cache|--template|--header)=|^-q", a):
                i += 1
            elif a.startswith("-") or a.startswith(UNK):
                raise NoProof("gh api option")
            elif endpoint is None:
                endpoint = a
                i += 1
            else:
                raise NoProof("gh api arguments")
        if endpoint is None:
            raise NoProof("gh api endpoint")
        if endpoint == "graphql":
            if method not in (None, "POST"):
                raise NoProof("graphql method")
            q = [f for f in fields if f.startswith("query=")]
            if len(q) != 1 or UNK in q[0] or q[0].startswith("query=@") or re.search(r"\bmutation\b|\bsubscription\b", q[0]) or not re.match(r"query=\s*(query\b|\{)", q[0]):
                raise NoProof("graphql text is not a fixed read")
            if any("=" not in f.split(UNK)[0] for f in fields):
                raise NoProof("graphql field")
            return None
        if method in ("GET", "HEAD") or method is None and not fields:
            return None
        if UNK in endpoint or method not in (None, "POST") or not GH_WRITE_ENDPOINT.match(endpoint) or any(not re.match(r"^(body|in_reply_to|commit_id|path|line|side)=", f) for f in fields):
            raise NoProof("gh api write")
        return None

    def curl(self, args, joined):
        TAKES = {"-o", "-H", "-m", "-w", "-A", "-D", "-b", "-e", "-r", "--max-time", "--connect-timeout", "--retry", "--retry-delay", "--resolve", "--header", "--output", "--write-out",
                 "--user-agent", "--range", "--max-redirs", "--limit-rate", "--dump-header", "--referer", "--url"}
        i = 0
        method_ok = True
        while i < len(args):
            a = args[i]
            if a in TAKES:
                if a in ("-o", "--output", "-D", "--dump-header") and i + 1 < len(args):
                    self.check_path(args[i + 1], writing=True)
                    self.note_write(args[i + 1], None)
                i += 2
            elif a in ("-X", "--request"):
                method_ok = i + 1 < len(args) and args[i + 1] in ("GET", "HEAD", "OPTIONS")
                if not method_ok:
                    raise NoProof("curl write")
                i += 2
            elif re.match(r"^-[sSfLkIivgN#046]*[omwDAH]?$", a) and a != "-":
                if a[-1] in "oD" and i + 1 < len(args):
                    self.check_path(args[i + 1], writing=True)
                    self.note_write(args[i + 1], None)
                i += 2 if a[-1] in "omwDAH" else 1
            elif re.match(r"^--(silent|show-error|fail|fail-with-body|location|insecure|head|include|verbose|globoff|compressed|no-buffer|http1\.1|http2|ipv4|ipv6|retry-all-errors|path-as-is)$", a) \
                    or re.match(r"^-(m|A|H)\S+$", a):
                i += 1
            elif a.startswith("-") or a.startswith(UNK) and len(a) == 1 and False:
                raise NoProof("curl option " + a[:12])
            else:
                i += 1
        return None

    def shell(self, prog, args, stdin, heredoc):
        i = 0
        while i < len(args) and args[i].startswith("-") and args[i] != "-":
            a = args[i]
            if re.match(r"^-[elux]*c$", a):
                if i + 1 >= len(args):
                    raise NoProof("shell -c")
                self.nested(args[i + 1])
                return None
            if a == "-n":  # syntax check only
                return None
            if a in ("-x", "-e", "-u", "-eu", "-ex", "-eux"):
                i += 1
                continue
            raise NoProof("shell option")
        if i >= len(args):
            if heredoc is None:
                raise NoProof("a shell reading code from a pipe")
            for t in heredoc:
                self.nested(t)
            return None
        return self.script(args[i], prog, args[i + 1:])

    def script(self, path, prog, args):
        base = path.rsplit("/", 1)[-1]
        if UNK in base or re.search(r"[*?\[{\s]", base) or path.startswith(("/dev/", "-")) or UNK in path and not path.endswith("/" + base) or not base:
            raise NoProof("the script is chosen at run time")
        if base in ("action-table-approve.sh", "stamp.sh", "merge-gate.sh", "drain.sh", "merge-train.sh", "ebda-auto-stamp.sh"):
            raise NoProof("approval or merge script")
        if base in self.written:
            text = self.written[base]
            if text is None:
                raise NoProof("runs a file this command wrote")
            if prog in PY or base.endswith(".py"):
                self.python(text)
            elif re.search(r"\.(m?js|cjs|tsx?)$", base) or prog in ("node", "tsx"):
                self.code("node", text)
            else:
                self.nested(text)
        elif self.wrote_unknown:
            raise NoProof("runs a file after writing to an unknown name")
        kind = "python3" if base.endswith(".py") else "node" if re.search(r"\.(m?js|cjs|tsx?)$", base) else "bash"
        self.rules(kind, " ".join([path] + args))
        if self.opts["reaches_provider"](kind, [kind, path] + args, self.cwd):
            raise NoProof("a script that can reach a payment or production host")
        return None

    def interp(self, prog, args, stdin, heredoc):
        i = 0
        while i < len(args) and args[i].startswith("-") and args[i] != "-":
            a = args[i]
            if a in ("-c", "-e", "--eval", "-p", "-pe"):
                if i + 1 >= len(args) or UNK in args[i + 1]:
                    raise NoProof("inline code with a run-time piece")
                self.python(args[i + 1]) if prog == "python3" else self.code("node", args[i + 1])
                return None
            if a in ("-I", "-B", "-u", "-S", "-E", "--test", "--no-warnings", "--check", "--version", "-V", "-v") or a.startswith(("--test-", "--max-old-space-size=")):
                i += 1
                continue
            raise NoProof(prog + " option " + a[:20])
        if i >= len(args) or args[i] == "-":
            if heredoc is None:
                if i >= len(args) and args and args[-1] in ("--version", "-V", "-v"):
                    return None
                raise NoProof("an interpreter reading code from a pipe")
            for t in heredoc:
                if UNK in t:
                    raise NoProof("inline code with a run-time piece")
                self.python(t) if prog == "python3" else self.code("node", t)
            return None
        return self.script(args[i], prog, args[i + 1:])

    def npx(self, prog, args):
        a = [x for x in args]
        if self.wrote_unknown or any(re.search(r"\.([cm]?[jt]sx?|json)$", w) for w in self.written):
            raise NoProof("a test tool would run a file this command wrote")
        if prog in ("npm", "pnpm"):
            if a[:1] in (["test"], ["ls"], ["view"], ["outdated"]) or a[:1] == ["run"] and len(a) > 1 and re.match(r"^(test|lint|typecheck|format|check)[\w:-]*$", a[1]):
                return None
            raise NoProof(prog)
        while a and a[0] in ("--no-install", "--yes", "-y", "--no"):
            a = a[1:]
        if a and (a[0] in DEVTOOLS or a[:2] == ["playwright", "test"]):
            if any(x.startswith(("--reporter=", "--globalSetup")) and "/" in x for x in a):
                raise NoProof("a tool that loads a named file")
            return None
        raise NoProof("npx " + (a[0][:20] if a else ""))

    def code(self, prog, text):
        """inline or just-written code that is not python: there is no proof for it, so it is never cleared"""
        self.rules(prog, "-c " + text, True)
        raise NoProof("inline " + prog + " code")

    def python(self, text):
        self.rules("python3", "-c " + text, True)
        if not self.opts.get("python"):
            raise NoProof("inline python (switched off)")
        why = inert_python(text)
        if why is not None:
            raise NoProof("python: " + why)
        for v in python_strings(text):
            if STORE_WORD.search(v) or SAFETY_PATH.search(v) or LIVE_TEXT.search(v) or re.search(r"\.claude/?$", v):
                raise NoProof("python text names a protected thing")
        # it may write files: a script run later in this command must not be one of them
        if "open" in text or "write" in text:
            self.wrote_by_python(text)

    def wrote_by_python(self, text):
        targets, unknown = python_writes(text)
        if unknown:
            self.wrote_unknown = True
        for t in targets:
            self.check_path(t, writing=True)
            self.note_write(t, None)


# ---------------------------------------------------------------- inline python that cannot start anything

PY_MODS = {"re", "json", "sys", "html", "math", "statistics", "collections", "datetime", "textwrap", "csv", "io", "glob", "os", "os.path", "pathlib", "itertools", "hashlib", "unicodedata",
           "string", "random", "time", "difflib", "calendar", "zipfile", "gzip", "zlib", "base64", "struct", "decimal", "functools", "operator", "urllib.parse"}
PY_FROM = {"pathlib": {"Path"}, "collections": {"Counter", "defaultdict", "OrderedDict", "deque"}, "datetime": {"datetime", "timedelta", "timezone", "date"}, "math": {"ceil", "floor", "sqrt"},
           "statistics": {"median", "mean", "quantiles"}, "itertools": {"chain", "groupby", "combinations", "product"}, "re": {"sub", "findall", "search", "match", "compile"},
           "json": {"loads", "dumps", "load", "dump"}, "html": {"unescape", "escape"}, "glob": {"glob"}, "urllib.parse": {"urlparse", "quote", "unquote", "parse_qs"}}
PY_BUILTINS = set("""open len str int float bool print range enumerate sorted reversed list dict set tuple frozenset zip map filter sum min max any all abs round repr ord chr isinstance
next iter bytes divmod hex Exception ValueError KeyError AssertionError SystemExit IndexError TypeError FileNotFoundError OSError StopIteration UnicodeDecodeError True False None""".split())
PY_ATTRS = set("""read write writelines readline readlines close replace count index rindex find rfind split rsplit splitlines partition rpartition join strip lstrip rstrip startswith endswith upper lower title
capitalize encode decode isdigit isalpha isalnum isspace isupper islower zfill ljust rjust center expandtabs translate maketrans casefold removeprefix removesuffix swapcase
append extend insert pop remove clear sort reverse copy keys values items get setdefault update add discard union intersection difference issubset issuperset most_common elements
appendleft popleft fromkeys total
sub subn search match fullmatch findall finditer compile escape group groups groupdict start end span pattern string S M I X U DOTALL MULTILINE IGNORECASE VERBOSE
loads dumps load dump JSONDecodeError unescape argv stdin stdout stderr exit maxsize flush
path exists isfile isdir basename dirname abspath realpath relpath expanduser splitext getsize getmtime getcwd listdir walk sep makedirs environ
Path read_text write_text read_bytes write_bytes name stem suffix parent parents parts is_file is_dir mkdir iterdir rglob glob resolve with_name with_suffix as_posix relative_to home cwd
Counter defaultdict OrderedDict deque namedtuple datetime timedelta timezone date now today utcnow utc strftime strptime isoformat fromisoformat timestamp fromtimestamp total_seconds days seconds year month day
hour minute second time perf_counter gmtime localtime
median mean stdev quantiles pstdev ceil floor sqrt log log2 log10 inf nan pi reader DictReader writer DictWriter writerow writerows writeheader fieldnames StringIO BytesIO getvalue
chain groupby combinations product permutations accumulate zip_longest sha256 sha1 md5 hexdigest digest normalize category dedent indent wrap fill
ascii_letters digits unified_diff ndiff SequenceMatcher ratio ZipFile namelist open infolist decompress b64encode choice sample seed shuffle randint reduce itemgetter
urlparse urlsplit quote unquote parse_qs parse_qsl netloc query scheme parse args lineno""".split())
# left out on purpose: format/format_map with a caller's template can only print text, but string.Formatter, attrgetter, methodcaller, getattr, __*__, system, popen, exec*, spawn*,
# chmod, rename, symlink, unlink, remove-by-os, b64decode, putenv and every attribute not listed above end the proof
PY_ATTRS |= {"format", "urllib"}
PY_NODES = tuple(getattr(ast, n) for n in """Module Expr Assign AugAssign AnnAssign For While If With withitem FunctionDef Return Assert Raise Import ImportFrom alias Call Name Attribute Constant JoinedStr
FormattedValue Subscript Slice ListComp SetComp DictComp GeneratorExp comprehension Lambda arguments arg keyword BinOp UnaryOp BoolOp Compare IfExp List Tuple Dict Set Starred Global Nonlocal Try
ExceptHandler Pass Break Continue Delete NamedExpr Yield Load Store Del And Or Not Invert UAdd USub Add Sub Mult Div FloorDiv Mod Pow LShift RShift BitOr BitXor BitAnd Eq NotEq Lt LtE Gt GtE Is IsNot In NotIn""".split())


def inert_python(text):
    """None when the code can only compute, print and read/write files; otherwise the reason it is not proved. Allowlist only: unknown syntax, names, attributes and modules all refuse."""
    try:
        tree = ast.parse(text)
    except (SyntaxError, ValueError, RecursionError, MemoryError) as e:
        return "does not parse: " + type(e).__name__
    bound, mods = set(), set()
    for n in ast.walk(tree):
        if not isinstance(n, PY_NODES):
            return "syntax " + type(n).__name__
        if isinstance(n, ast.Import):
            for a in n.names:
                if a.name not in PY_MODS:
                    return "module " + a.name
                mods.add((a.asname or a.name).split(".")[0])
        elif isinstance(n, ast.ImportFrom):
            if n.level or n.module not in PY_FROM:
                return "module " + str(n.module)
            for a in n.names:
                if a.name not in PY_FROM[n.module]:
                    return "import " + a.name
                bound.add(a.asname or a.name)
        elif isinstance(n, ast.FunctionDef):
            if n.decorator_list:
                return "decorator"
            bound.add(n.name)
        elif isinstance(n, ast.arg):
            bound.add(n.arg)
        elif isinstance(n, ast.ExceptHandler) and n.name:
            bound.add(n.name)
        elif isinstance(n, ast.Name) and not isinstance(n.ctx, ast.Load):
            bound.add(n.id)
        elif isinstance(n, ast.Attribute) and not isinstance(n.ctx, ast.Load):
            return "sets an attribute"  # sys.stdout = .., re.sub = ..
    if "__" in "".join(bound | mods):
        return "dunder name"
    for n in ast.walk(tree):
        if isinstance(n, ast.Name) and isinstance(n.ctx, ast.Load) and n.id not in bound and n.id not in mods and n.id not in PY_BUILTINS:
            return "name " + n.id
        if isinstance(n, ast.Attribute):
            if n.attr not in PY_ATTRS:
                return "attribute " + n.attr
            root = n.value
            if isinstance(root, ast.Name) and root.id in mods:
                if root.id == "os" and n.attr not in {"path", "getcwd", "listdir", "walk", "sep", "makedirs", "environ"}:
                    return "os." + n.attr
                if root.id == "sys" and n.attr not in {"argv", "stdin", "stdout", "stderr", "exit", "maxsize", "path"}:
                    return "sys." + n.attr
                if root.id == "sys" and n.attr == "path":
                    return "sys.path"
        # a module object may only be used as `module.attr`: never stored, passed or indexed
        if isinstance(n, ast.keyword) and n.arg in ("object_hook", "cls", "default", "opener", "key") and not isinstance(n.value, (ast.Lambda, ast.Name, ast.Attribute, ast.Constant)):
            return "callback"
        if isinstance(n, ast.keyword) and n.arg == "opener":
            return "opener"
    parents = {c: p for p in ast.walk(tree) for c in ast.iter_child_nodes(p)}
    for n in ast.walk(tree):
        if isinstance(n, ast.Name) and n.id in mods:
            if n.id in bound:
                return "module name reused"
            if not isinstance(parents.get(n), ast.Attribute):
                return "module used as a value"
        if isinstance(n, ast.Attribute) and n.attr in ("path", "parse") and isinstance(n.value, ast.Name) and n.value.id in mods and not isinstance(parents.get(n), ast.Attribute):
            return "module used as a value"
        if isinstance(n, ast.Attribute) and n.attr == "environ" and not isinstance(parents.get(n), (ast.Attribute, ast.Subscript)):
            return "environ used as a value"
        if isinstance(n, ast.Subscript) and not isinstance(n.ctx, ast.Load) and isinstance(n.value, ast.Attribute) and n.value.attr == "environ":
            return "sets the environment"
    return None


def python_strings(text):
    """string constants, and the text of every + / f-string / % / join chain with its unknown parts dropped, so a name cut in two is still seen"""
    out = []
    tree = ast.parse(text)

    def flat(n):
        if isinstance(n, ast.Constant):
            return n.value if isinstance(n.value, str) else (n.value.decode("latin-1") if isinstance(n.value, bytes) else str(n.value))
        if isinstance(n, ast.BinOp):
            return flat(n.left) + flat(n.right)
        if isinstance(n, ast.JoinedStr):
            return "".join(flat(v) for v in n.values)
        if isinstance(n, (ast.List, ast.Tuple)):
            return "".join(flat(e) for e in n.elts)
        if isinstance(n, ast.FormattedValue):
            return flat(n.value)
        return ""
    for n in ast.walk(tree):
        if isinstance(n, (ast.Constant, ast.BinOp, ast.JoinedStr, ast.List, ast.Tuple)):
            t = flat(n)
            if t:
                out.append(t)
    names = {}
    for n in ast.walk(tree):
        if isinstance(n, ast.Assign) and len(n.targets) == 1 and isinstance(n.targets[0], ast.Name):
            names[n.targets[0].id] = flat(n.value)
    for n in ast.walk(tree):  # A + B with A, B assigned above
        if isinstance(n, ast.BinOp):
            seq = [names.get(x.id, "") if isinstance(x, ast.Name) else (x.value if isinstance(x, ast.Constant) and isinstance(x.value, str) else "")
                   for x in ast.walk(n) if isinstance(x, (ast.Name, ast.Constant))]
            out += ["".join(seq), "".join(reversed(seq))]
    return out


def python_writes(text):
    """(fixed names this code opens for writing, whether some target is not fixed). A target is fixed when it is a constant or a name only ever bound to constants."""
    tree = ast.parse(text)
    vals = {}

    def consts(n, seen=()):
        if isinstance(n, ast.Constant) and isinstance(n.value, str):
            return [n.value]
        if isinstance(n, ast.Name) and n.id in vals and n.id not in seen:
            out = []
            for v in vals[n.id]:
                c = consts(v, seen + (n.id,)) if v is not None else None
                if c is None:
                    return None
                out += c
            return out
        if isinstance(n, ast.BinOp) and isinstance(n.op, ast.Add):
            left, right = consts(n.left, seen), consts(n.right, seen)
            return [a + b for a in left for b in right][:50] if left and right else None
        if isinstance(n, (ast.List, ast.Tuple)):
            out = []
            for e in n.elts:
                c = consts(e, seen)
                if c is None:
                    return None
                out += c
            return out
        if isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id == "Path" and len(n.args) == 1:
            return consts(n.args[0], seen)
        return None
    funcs = {n.name: n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef)}
    for n in ast.walk(tree):
        if isinstance(n, ast.Assign):
            for t in n.targets:
                if isinstance(t, ast.Name):
                    vals.setdefault(t.id, []).append(n.value)
                else:
                    for x in ast.walk(t):
                        if isinstance(x, ast.Name) and not isinstance(x.ctx, ast.Load):
                            vals.setdefault(x.id, []).append(None)
        elif isinstance(n, (ast.For, ast.comprehension)):
            if isinstance(n.target, ast.Name):
                vals.setdefault(n.target.id, []).append(n.iter if isinstance(n.iter, (ast.List, ast.Tuple)) else None)
            else:
                for x in ast.walk(n.target):
                    if isinstance(x, ast.Name):
                        vals.setdefault(x.id, []).append(None)
        elif isinstance(n, (ast.AugAssign, ast.NamedExpr)) and isinstance(n.target, ast.Name):
            vals.setdefault(n.target.id, []).append(None)
        elif isinstance(n, ast.withitem) and n.optional_vars is not None:
            for x in ast.walk(n.optional_vars):
                if isinstance(x, ast.Name):
                    vals.setdefault(x.id, []).append(None)
        elif isinstance(n, ast.Call) and isinstance(n.func, ast.Name) and n.func.id in funcs:
            ps = [a.arg for a in funcs[n.func.id].args.args]
            for p, a in zip(ps, n.args):
                vals.setdefault(p, []).append(a)
            for k in n.keywords:
                vals.setdefault(k.arg or "", []).append(k.value)
    out, unknown = [], False
    for n in ast.walk(tree):
        if not isinstance(n, ast.Call):
            continue
        f = n.func
        if isinstance(f, ast.Name) and f.id == "open" or isinstance(f, ast.Attribute) and f.attr == "open":
            mode = n.args[1] if len(n.args) > 1 else next((k.value for k in n.keywords if k.arg == "mode"), None)
            if mode is None or isinstance(mode, ast.Constant) and isinstance(mode.value, str) and not re.search("[wax+]", mode.value):
                continue
            c = consts(n.args[0]) if n.args else None
        elif isinstance(f, ast.Attribute) and f.attr in ("write_text", "write_bytes"):
            c = consts(f.value)
        else:
            continue
        if c is None:
            unknown = True
        else:
            out += c
    return out, unknown


# ---------------------------------------------------------------- entry point

def prove(cmd, cwd, cfg, rule_hit, home, guard, opts):
    """(True, "") when every part of the command is proved harmless, else (False, reason). Never raises."""
    try:
        if not isinstance(cmd, str) or re.search(r"[\x00-\x08\x0b-\x1f\x7f]", cmd):
            raise NoProof("control characters")
        if STORE_WORD.search(cmd) and re.search(r"action-table/|approved\.t|action-table\.key|action-table-approve|ACTION_TABLE", cmd):
            raise NoProof("names the approval store")
        if re.search(r"\[\s*\$?[(`]", re.sub(r"\[\[", "", cmd)) and "$((" in cmd:
            raise NoProof("a substitution inside an index")
        st = State(cfg, rule_hit, cwd, home, guard, opts)
        Parser(cmd, st).run()
        st.judge_from_every_folder()
        return True, ""
    except NoProof as e:
        return False, str(e)
    except RecursionError:
        return False, "too deep"
    except Exception as e:  # a bug in this file must never open the gate
        return False, "internal " + type(e).__name__
