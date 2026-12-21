"""Second look for the action table (PROPOSAL, only Ahmad installs it).

Asked by action-table.sh only when it could not READ a piece of a command and no rule and no guard matched anywhere else in it. It answers one question: is every
program, option and argument in this command on a short list that is known to be read-only? Only a full yes clears the command. Anything unknown keeps the deny.

  1. the shell text must parse completely with the small strict grammar below;
  2. every program (at every depth: $(..), pipes, loops, functions, bash -c, a script this command writes) must be on the list, with listed options only;
  3. the queued rules run first for every program;
  4. an argument whose value is only known at run time is refused wherever it could turn out to be an option;
  5. the only writes are to a fixed path in the system temp folder (links followed first); `git fetch origin` is the only other effect;
  6. python, node, perl .. are never cleared, and no path may reach the approval store.
Add to the list only what cannot write, run or send with ANY listed option.
"""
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
        self.parts = []  # ("lit", text, quoted) | ("var", name, quoted) | ("unk", quoted)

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
            w.parts.append(("unk", quoted))
        elif self.peek(2) == "$(":
            self.i += 2
            self.balanced()
            w.parts.append(("unk", quoted))
        elif self.peek(2) == "${":
            self.i += 2
            m = re.compile(r"#?(?:[A-Za-z_]\w*|[0-9@*#?!])").match(s, self.i)
            if not m:
                self.err("${ form")
            name = m.group(0)
            self.i = m.end()
            if self.peek() == "}":
                self.i += 1
                w.parts.append(("var", name, quoted) if NAME.fullmatch(name) else ("unk", quoted))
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
            w.parts.append(("unk", quoted))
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
                w.parts.append(("var", m.group(1), quoted) if NAME.fullmatch(m.group(1)) else ("unk", quoted))
            else:
                if self.peek(2) == "$\"" and not quoted:
                    self.err('$"')
                w.lit("$", quoted)
                self.i += 1

    def backtick(self, w, quoted):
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
        w.parts.append(("unk", quoted))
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
                self.backtick(w, True)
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
            self.backtick(w, quoted)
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
                    w.lit("/dev/fd/", True)
                    w.parts.append(("unk", True))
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
                        p.backtick(w, True)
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


# ---------------------------------------------------------------- the read-only list
# A program not named here, or an option not named here, is no proof. There is no list of bad things.

# every option and every argument of these only reads or prints, so run-time arguments are fine too
FREE = set("""cat head tail wc grep egrep fgrep ls stat cut tr nl rev tac paste comm cmp diff basename dirname realpath readlink seq jq true false : test [ sleep pwd whoami id uname
uptime shasum sha256sum md5 cksum du df ps pgrep which od fold expand echo""".split())
BUILTIN = {"shift", "return", "exit", "break", "continue", "wait"}
SHELLS = {"bash", "sh", "zsh"}
# git: subcommands that cannot write a file, and options of them; the diff family knows --output, so its run-time arguments are refused
GIT_PLAIN = {"rev-parse", "rev-list", "ls-files", "ls-tree", "merge-base", "cat-file", "blame", "status", "for-each-ref", "name-rev", "describe"}
GIT_DIFF = {"log", "show", "diff", "diff-tree", "shortlog", "grep"}
GIT_LONG = set("""oneline stat name-only name-status format pretty graph all since until after before author grep no-merges merges first-parent reverse decorate no-decorate abbrev-ref abbrev-commit abbrev
no-abbrev short verify show-toplevel show-prefix git-dir git-common-dir is-ancestor count numstat shortstat cached staged no-color color exit-code quiet diff-filter porcelain branch show-current list contains
merged no-merged sort left-right cherry-pick cherry heads tags symbolic-full-name others exclude-standard no-patch patch follow no-renames find-renames word-diff unified ignore-all-space date untracked-files
error-unmatch max-count fixed-strings line-number extended-regexp ignore-case files-with-matches root no-commit-id topo-order date-order full-index summary compact-summary dirstat remotes points-at
no-ext-diff no-textconv max-parents min-parents perl-regexp heading break and or not""".split())
GH_READ = {"pr": {"view", "list", "checks", "diff", "status"}, "run": {"view", "list", "watch"}, "issue": {"view", "list", "status"}, "repo": {"view", "list"}, "workflow": {"list", "view"},
           "release": {"list", "view"}, "label": {"list"}, "cache": {"list"}, "search": {"prs", "issues", "code", "commits", "repos"}, "ruleset": {"list", "view", "check"}}
# a variable that changes which program runs, how words split or what a listed tool does
POWER_VAR = re.compile(r"^(PATH|IFS|ENV|BASH_ENV|ZDOTDIR|SHELL|PAGER|EDITOR|VISUAL|BROWSER|PROMPT_COMMAND|PS4|FPATH|fpath|path|HOME|CDPATH|TMPDIR|POSIXLY_CORRECT|GREP_.*|"
                       r"(LD|DYLD|GIT|GH|JQ|CURL|LESS|BASH|ZSH|ACTION_TABLE|MERGE_GATE|HTTPS?|https?|ALL|all)_?.*)$")
STORE_WORD = re.compile(r"action-t|approved\.t|action_table_dir|\.claude/act", re.I)


def fits(piece, name):
    """can this path piece (with * ? [..] {..} or a run-time part) be `name`?"""
    pat = "".join(".*" if c in "*{" + UNK else "." if c == "?" else re.escape(c) for c in re.sub(r"\[[^\]]*\]", "?", re.sub(r"\{[^}]*\}", "*", piece)))
    return re.fullmatch(pat, name) is not None


class Tok(str):
    """one argument; loose = the shell may split or expand it into other words, options included"""
    loose = False

    def open(self):
        return self.loose or self.startswith(UNK)  # could turn out to be an option


def tok(v, loose):
    t = Tok(v)
    t.loose = loose
    return t


class State:
    def __init__(self, rule_hit, cwd, home, guard):
        self.rule_hit, self.cwd, self.home = rule_hit, cwd, home
        self.guard_raw, self.guard = guard, os.path.realpath(guard)
        self.env, self.functions, self.cmds, self.data = {}, set(), [], []
        self.written = {}  # real path -> fixed text this command writes there, or None when the text is not fixed
        self.cwd_unknown = False
        self.depth = 0

    # --- parse callbacks
    def assign(self, name, word, split=False):
        if POWER_VAR.match(name):
            raise NoProof("sets " + name)
        self.env.setdefault(name, []).append((word, split))

    def redirs_only(self, cmd):
        if cmd.redirs or cmd.heredoc:
            self.add(cmd)

    def add(self, cmd):
        self.cmds.append(cmd)

    # --- values: every text a word can have (UNK marks run-time pieces), the union over all assignments whatever their order
    def values(self, word, seen=()):
        return self.values_parts(word.parts, seen)

    def values_parts(self, parts, seen=()):
        out = [""]
        for p in parts:
            opts = [p[1]] if p[0] == "lit" else [UNK] if p[0] == "unk" else self.var(p[1], seen)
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
                if split and re.search(r"[*?\[{~\s]", v) and not all(p[0] == "lit" and p[2] for p in w.parts):
                    v = UNK
                vals.append(v)
        return list(dict.fromkeys(vals))[:60] if len(set(vals)) <= 60 else [UNK]

    def tokens(self, word):
        out = []
        for v in self.values(word):
            soft = any(p[0] != "lit" and not p[-1] for p in word.parts) and re.search(r"[\s*?\[{" + UNK + "]", v)  # an unquoted variable or substitution with an open value
            glob = any(p[0] == "lit" and not p[2] and re.search(r"[*?\[{]", p[1]) for p in word.parts)  # an unquoted glob or brace: file names can look like options
            out.append(tok(v, bool(soft or glob)))
        return out

    # --- the approval store
    def expand_home(self, v):
        return self.home + v[1:] if v == "~" or v.startswith("~/") else v

    def check_path(self, v):
        v = self.expand_home(v)
        if STORE_WORD.search(v):
            raise NoProof("names the approval store")
        for t in re.split(r"[\s\"'=:;,()<>|&]+", v):
            if ".claude" in t:
                rest = t.split(".claude", 1)[1]
                if re.search(r"[*?\[{%\\]|\.\.|" + UNK, rest):
                    raise NoProof("a path under the Claude dir that is not fixed text")
            elif any(c[:1] == "." and re.search(r"[*?\[{" + UNK + "]", c) and re.search(r"[claude]", c) and fits(c, ".claude") for c in t.split("/")):
                raise NoProof("a hidden directory spelled at run time")
        plain = v.replace("\\", "")
        if UNK not in plain and not re.search(r"[*?\[{\n]", plain) and len(plain) < 900:
            rp = os.path.realpath(os.path.join(self.cwd, plain))
            if rp == self.guard or rp.startswith(self.guard + os.sep):
                raise NoProof("the approval store")
        self.check_glob(plain)

    def check_glob(self, v):
        """a path with * ? [ { or a run-time piece whose fixed parts still fit the approval store's path"""
        if not re.search(r"[*?\[{" + UNK + "]", v) or "\n" in v or len(v) > 900:
            return
        if v.startswith(UNK) or self.cwd_unknown and not v.startswith("/"):
            if any(re.search(r"[*?\[{" + UNK + "]", c) and re.search(r"[a-z]", c) and (fits(c, ".claude") or fits(c, "action-table")) for c in v.split("/")[0 if v[0] != UNK else 1:]):
                raise NoProof("a glob that could fit the approval store")
            return
        full = os.path.normpath(os.path.join(self.cwd, v))
        m = re.search(r"[^/]*[*?\[{" + UNK + "]", full)
        if not m:
            raise NoProof("a path that cannot be resolved")
        for path in {full, os.path.realpath(full[:m.start()]).rstrip("/") + "/" + full[m.start():]}:
            for want in {self.guard, self.guard_raw}:
                comps, names = path.split("/"), want.split("/")
                hit = len(comps) >= len(names)
                for a, b in zip(comps, names):
                    if "**" in a:
                        hit = True
                        break
                    if not fits(a, b):
                        hit = False
                        break
                if hit:
                    raise NoProof("a glob that fits the approval store")

    def check_tree(self, v):
        """a recursive reader: only a fixed place that is not above (or in) the approval store"""
        v = self.expand_home(v)
        if UNK in v or self.cwd_unknown and not v.startswith("/"):
            raise NoProof("a recursive read from an unknown place")
        base = re.split(r"[*?\[{]", v)[0]
        base = base if base == v else base.rsplit("/", 1)[0] + "/" if "/" in base else "."
        rp = os.path.realpath(os.path.join(self.cwd, base))
        if self.guard == rp or self.guard.startswith(rp.rstrip("/") + "/") or rp.startswith(self.guard):
            raise NoProof("a recursive read over the approval store")

    def temp_file(self, t):
        """the ONLY place a cleared command may write: a fixed path inside the system temp folder. Links are followed first"""
        v = self.expand_home(t)
        if UNK in v or t.loose or re.search(r"[*?\[{\\\n]", v) or self.cwd_unknown and not v.startswith("/"):
            raise NoProof("writes to a place chosen at run time")
        rp = os.path.realpath(os.path.join(self.cwd, v))
        home = os.path.realpath(self.home)
        if not re.match(r"(/private)?/tmp/.|(/private)?/var/folders/[^/]+/[^/]+/T/.", rp) or rp.startswith((home + "/", self.home + "/")) or re.search(r"/\.(git|claude|ssh|config|husky)(/|$)", rp):
            raise NoProof("writes outside the temp folder")
        return rp

    # --- judging
    def judge_from_every_folder(self):
        """`cd` moves later relative paths: judge from the start folder and from every fixed cd target. Twice, because a loop or a function can run a file that is written further
        down in the text"""
        dirs = [self.cwd]
        for c in self.cmds:
            if c.words and "cd" in self.values(c.words[0]):
                for v in (self.values(c.words[1]) if len(c.words) == 2 else [self.home] if len(c.words) == 1 else [UNK]):
                    v = self.expand_home(v)
                    if UNK in v or v.startswith("-") or re.search(r"[*?\[{]", v):
                        self.cwd_unknown = True
                        continue
                    dirs = list(dict.fromkeys(dirs + [os.path.realpath(os.path.join(d, v)) for d in dirs]))
                    if len(dirs) > 40:
                        raise NoProof("too many folders")
        for d in dirs:
            self.cwd = d
            for _ in range(2):
                for w in self.data:
                    for v in self.values(w):
                        self.check_path(v)
                for cmd in self.cmds:
                    self.judge(cmd)

    def judge(self, cmd):
        for _, w in cmd.assigns:
            for v in self.values(w):
                self.check_path(v)
        outs = []
        for op, w in cmd.redirs:
            for t in self.tokens(w):
                self.check_path(t)
                if op in ("<", "<<<"):
                    continue
                if op in (">&", "<&"):
                    if not re.fullmatch(r"\d|-", t):
                        raise NoProof("redirect form")
                elif op not in (">", ">>", ">|"):
                    raise NoProof("redirect form")
                elif t not in ("/dev/null", "/dev/stderr", "/dev/stdout"):
                    outs.append((self.temp_file(t), op))
        fixed = None
        if cmd.words:
            argvs = [[]]
            for w in cmd.words:
                argvs = [a + [t] for a in argvs for t in self.tokens(w)]
                if len(argvs) > 200:
                    raise NoProof("too many combinations")
            for argv in argvs:
                for t in argv:
                    self.check_path(t)
                self.run_argv(argv, cmd)
            if cmd.fixed and all(a == ["cat"] for a in argvs):
                fixed = cmd.heredoc[0][1]
        for path, op in outs:
            text = fixed if op != ">>" else None
            self.written[path] = text if self.written.get(path, text) == text else None

    def run_argv(self, argv, cmd=None, ind=False):
        while len(argv) > 2 and argv[0] == "timeout" and re.fullmatch(r"[0-9.]+[smh]?", argv[1]):
            argv = argv[2:]
        word0 = argv[0]
        prog = re.sub(r"^(/usr)?/bin/", "", word0)
        if word0.loose or UNK in prog or not prog:
            raise NoProof("the program is chosen at run time")
        args = argv[1:]
        # FIRST, for every program: the same queued rules as the hook. No check below may run before this line
        hit = self.rule_hit(prog.rsplit("/", 1)[-1], " ".join(args), ind)
        if hit:
            raise NoProof("rule " + hit)
        if prog in self.functions:
            # the body is judged where it is written; a name that is also a real program proves nothing (it may be called before the definition)
            if shutil.which(prog) or prog in FREE | SHELLS | BUILTIN or hasattr(self, "p_" + prog):
                raise NoProof("a function named like a program")
            return
        if prog in FREE:
            if prog in ("grep", "egrep", "fgrep", "diff", "ls", "du"):
                self.recursive(prog, args)
            return
        if prog in BUILTIN and all(re.fullmatch(r"\d*|\$?\?|" + UNK, a) for a in args):
            return
        if prog in SHELLS:
            return self.shell(args, cmd)
        f = getattr(self, "p_" + prog, None) if re.fullmatch(r"[a-z]+", prog) else None
        if f is None:
            raise NoProof("not on the read-only list: " + prog)
        f(args)

    def recursive(self, prog, args):
        flags = [a for a in args if a.startswith("-")]
        if prog != "du" and not any(re.match(r"^-[a-zA-Z]*[rR]|^--(dereference-)?rec|^--dir|^-d", a) for a in flags) and not (prog != "ls" and any(a.open() for a in args)):
            return
        paths = [a for a in args if not a.startswith("-")]
        if "grep" in prog and not any(re.match(r"^-[a-zA-Z]*[ef]|^--(regexp|file)", a) for a in flags):
            paths = paths[1:]
        rec = prog == "du" or any(re.match(r"^-[a-zA-Z]*[rR]|^--(dereference-)?rec|^--dir|^-d", a) for a in flags)
        for a in paths or (["."] if rec else []):
            if rec:
                self.check_tree(a)

    def options(self, args, plain, valued="", long=()):
        """split into positionals; every option must be listed. An argument that could turn out to be an option is refused"""
        pos, i, only = [], 0, False
        while i < len(args):
            a = args[i]
            if a.open():
                raise NoProof("a run-time argument that could be an option")
            if only or a == "-" or not a.startswith("-"):
                pos.append(a)
            elif a == "--":
                only = True
            elif a.startswith("--"):
                if a[2:].split("=", 1)[0] not in long:
                    raise NoProof("option " + a[:24])
            else:
                j = 1
                while j < len(a):
                    if valued and a[j] in valued:
                        if j == len(a) - 1:
                            i += 1
                            if i >= len(args) or args[i].loose:
                                raise NoProof("option value")
                        break
                    if a[j] not in plain:
                        raise NoProof("option -" + a[j])
                    j += 1
            i += 1
        return pos

    def p_cd(self, args):
        if len(args) > 1 or any(a.startswith("-") for a in args):
            raise NoProof("cd form")

    def p_set(self, args):
        if not all(re.fullmatch(r"[-+][eux]+|[-+]e?u?o|pipefail", a) for a in args) and args[:1] != ["--"]:
            raise NoProof("set form")

    def names(self, args):
        for a in args:
            if not NAME.fullmatch(a.split("=", 1)[0]) or POWER_VAR.match(a.split("=", 1)[0]) or a.loose:
                raise NoProof("variable form")
            self.env.setdefault(a.split("=", 1)[0], []).append((None, False))

    p_local = p_export = names

    def p_read(self, args):
        self.names([a for a in args if a not in ("-r",)])

    def p_command(self, args):
        if args[:1] != ["-v"]:
            raise NoProof("command form")

    def p_printf(self, args):
        if not args or args[0].open() or args[0].startswith("-"):
            raise NoProof("printf form")

    def p_date(self, args):
        if not all(re.match(r"^(\+|-u$|-j$|-r$|\d+$|-v[-+]\d+[a-zA-Z]$)", a) for a in args) or any(re.fullmatch(r"\d{4,8}", a) for a in args):
            raise NoProof("date form")

    def p_mkdir(self, args):
        for a in args:
            if a != "-p":
                self.temp_file(a)

    def p_sort(self, args):
        self.options(args, "bdfghiMnrRsuVcCz", "kt")

    def p_uniq(self, args):
        if len(self.options(args, "cdiuD", "fsw")) > 1:
            raise NoProof("uniq writes its second file")

    SED = re.compile(r"\s*(?:(?:\d+|\$|/(?:[^/\\\n\[]|\\[^\n])*/)(?:,(?:\d+|\$|/(?:[^/\\\n\[]|\\[^\n])*/))?)?\s*!?\s*(?:[pdq=]|s([/#|,@])(?:(?!\1)[^\\\n]|\\[^\n])*\1(?:(?!\1)[^\\\n]|\\[^\n])*\1[gpI0-9]*)\s*(?:[;\n]|$)")

    def p_sed(self, args):
        scripts, files, i = [], [], 0
        while i < len(args):
            a = args[i]
            if a.open():
                raise NoProof("a run-time argument that could be an option")
            if re.fullmatch(r"-[nEru]*e", a) and i + 1 < len(args):
                scripts.append(args[i + 1])
                i += 1
            elif a.startswith("-"):
                if not re.fullmatch(r"-[nEru]+", a):
                    raise NoProof("sed option")
            else:
                files.append(a)
            i += 1
        for s in scripts or files[:1] or [UNK]:
            if UNK in s or re.search(r"\[[^\]]*[/#|,@]", s):  # a separator inside [..] is read differently by sed
                raise NoProof("sed script not fixed")
            j = 0
            while j < len(s):
                m = self.SED.match(s, j)
                if not m or m.end() == j:
                    raise NoProof("sed script is more than print, delete and s///")
                j = m.end()

    def p_awk(self, args):
        i = 0
        while i < len(args) and args[i].startswith("-"):
            if args[i] in ("-F", "-v"):
                i += 1
            elif not args[i].startswith(("-F", "-v")):
                raise NoProof("awk option")
            i += 1
        code = args[i] if i < len(args) else UNK
        # looked for in the whole text, strings included: > and | write or run, whatever the target
        if UNK in code or any(a.loose for a in args[:i + 1]) or re.search(r">|@|getline|system|close|fflush|include|load", code) or "|" in code.replace("||", ""):
            raise NoProof("awk can write or run")

    FIND = {"-name", "-iname", "-path", "-ipath", "-type", "-maxdepth", "-mindepth", "-mtime", "-mmin", "-newer", "-size", "-regex"}

    def p_find(self, args):
        i, paths = 0, []
        while i < len(args) and not args[i].startswith(("-", "(", "!")):
            paths.append(args[i])
            i += 1
        for a in paths or ["."]:
            self.check_tree(a)
        while i < len(args):
            if args[i].open():
                raise NoProof("find with a run-time test")
            if args[i] in self.FIND:
                i += 1
            elif args[i] not in ("-print", "-print0", "-prune", "-empty", "-not", "-o", "-a", "!", "(", ")"):
                raise NoProof("find " + args[i][:12])
            i += 1

    def p_xargs(self, args):
        i = 0
        while i < len(args) and args[i].startswith("-"):
            if args[i] in ("-n", "-P", "-L"):
                i += 1
            elif not re.fullmatch(r"-(0|r|[nPL]\d+)", args[i]):
                raise NoProof("xargs option")  # -I included: it pastes data into the command
            i += 1
        sub = args[i:]
        extra = tok(UNK, True)
        if not sub:
            return
        if sub[0] in SHELLS and len(sub) > 2 and sub[1] == "-c":
            self.rules_only(sub)
            self.nested(sub[2])  # fixed code; the data arrives as $0, $1 ..
        elif sub[0] in FREE and sub[0] not in ("ls", "diff", "du"):
            if "grep" in sub[0]:
                raise_if_recursive(sub[1:])
            self.run_argv(sub + [extra] if "grep" not in sub[0] else sub, None, True)
        elif sub[0] == "git" and len(sub) > 1 and sub[1] in GIT_PLAIN or sub[0] == "gh" and len(sub) > 2 and sub[2] in GH_READ.get(sub[1], ()):
            self.run_argv(sub + [extra], None, True)
        else:
            raise NoProof("xargs feeds a program that is not on the list")

    def rules_only(self, sub):
        hit = self.rule_hit(sub[0], " ".join(sub[1:]), True)
        if hit:
            raise NoProof("rule " + hit)

    def p_git(self, args):
        i = 0
        while i < len(args) and args[i] in ("-C", "--no-pager"):
            if args[i] == "-C":
                i += 1
                self.cwd_seen(args[i] if i < len(args) else UNK)
            i += 1
        sub, rest = (args[i], args[i + 1:]) if i < len(args) else ("", [])
        two = " ".join(rest[:1])
        if sub == "fetch":  # the one listed command that is not a pure read: it only adds remote-tracking refs of origin
            if [a for a in rest if a not in ("-q", "--quiet", "--no-tags")][:1] != ["origin"] or any(not re.fullmatch(r"-q|--quiet|--no-tags|[A-Za-z0-9][\w./-]*", a) for a in rest):
                raise NoProof("git fetch form")
            return
        if sub in ("worktree", "stash", "remote", "branch", "tag"):
            ok = {"worktree": two == "list" and len(rest) == 1, "stash": two == "list" and len(rest) == 1, "remote": rest in ([], ["-v"]), "branch": rest and all(
                a in ("--show-current", "-a", "-r", "-v", "-vv", "--list") for a in rest), "tag": rest in ([], ["-l"], ["--list"])}[sub]
            if not ok:
                raise NoProof("git " + sub)
            return
        if sub not in GIT_PLAIN | GIT_DIFF:
            raise NoProof("git subcommand")
        for n, a in enumerate(rest):
            if a == "--":
                break
            if a.open() and sub in GIT_DIFF:
                raise NoProof("git with a run-time argument that could be an option")
            if a.startswith("--") and a[2:].split("=", 1)[0] not in GIT_LONG or a.startswith("-") and not a.startswith("--") and not re.match(
                    r"^-(\d+|n\d*|[UM]\d*|[SGL].*|[npqszrtlwbiEFhcveWamu]+)$", a):
                raise NoProof("git option " + a[:20])

    def cwd_seen(self, v):
        if UNK in v:
            self.cwd_unknown = True

    def p_gh(self, args):
        if any(a.loose or UNK in a for a in args[:2]) or not args:
            raise NoProof("gh subcommand")
        if args[0] == "api":
            return self.gh_api(args[1:])
        if len(args) < 2 or args[1] not in GH_READ.get(args[0], ()):
            raise NoProof("gh " + " ".join(args[:2])[:30])

    def gh_api(self, args):
        endpoint, method, fields, i = None, None, [], 0
        while i < len(args):
            a = args[i]
            val = args[i + 1] if i + 1 < len(args) else tok(UNK, True)
            if a.open():
                raise NoProof("gh api with a run-time argument that could be an option")
            if a in ("-X", "--method"):
                method = val
                i += 1
            elif a in ("-f", "-F", "--field", "--raw-field"):
                fields.append(val)
                i += 1
            elif a in ("-q", "--jq", "--cache"):
                if val.loose:
                    raise NoProof("gh api option value")
                i += 1
            elif a in ("--paginate", "--slurp", "-i", "--include") or a.startswith("--jq="):
                pass
            elif a.startswith("-") or endpoint is not None:
                raise NoProof("gh api option")
            else:
                endpoint = a
            i += 1
        if endpoint is None or method not in (None, "GET"):
            raise NoProof("gh api write")
        if endpoint == "graphql":
            q = [f for f in fields if f.startswith("query=")]
            if method or len(q) != 1 or q[0].loose or UNK in q[0] or re.search(r"mutation|subscription", q[0]) or not re.match(r"query=\s*(query\b|\{)", q[0]) or any(
                    not re.match(r"\w+=(?!@)", f) or re.match(r"\w+=" + UNK, f) for f in fields):
                raise NoProof("graphql text is not a fixed read")
        elif fields and method != "GET" or any(re.search("=(@|" + UNK + ")", f) for f in fields):
            raise NoProof("gh api write")

    def p_curl(self, args):
        """GET of fixed addresses. Run-time text in an address or a header could carry a secret out, so it is no proof"""
        if any(a.loose or UNK in a for a in args):
            raise NoProof("curl with run-time text")
        i = 0
        while i < len(args):
            a = args[i]
            if a in ("-X", "--request"):
                i += 1
                if i >= len(args) or args[i] not in ("GET", "HEAD"):
                    raise NoProof("curl write")
            elif re.fullmatch(r"-[sSfLkIiv46]*[mwAHoD]|--(max-time|connect-timeout|retry|resolve|write-out|header|output|dump-header|user-agent)", a):
                i += 1
                if i >= len(args) or args[i].startswith("@"):
                    raise NoProof("curl option value")
                if a[-1] in "oD" and not a.startswith("--") or a in ("--output", "--dump-header"):
                    if args[i] not in ("-", "/dev/null"):
                        self.written[self.temp_file(args[i])] = None
                elif (a.endswith("w") and not a.startswith("--") or a == "--write-out") and "output{" in args[i]:
                    raise NoProof("curl -w writes a file")
            elif not re.fullmatch(r"-[sSfLkIiv46]+|--(silent|show-error|fail|location|head|include|compressed|insecure)", a) and not re.match(r"https?://", a):
                raise NoProof("curl " + a[:16])
            i += 1

    # --- shell code whose text is fixed: judged by the same list
    def shell(self, args, cmd):
        while args and args[0] in ("-e", "-u", "-x", "-eu", "-eux"):
            args = args[1:]
        if args and re.fullmatch(r"-[eux]*c", args[0]) and len(args) > 1:
            return self.nested(args[1])
        if not args:
            if cmd is None or not cmd.fixed:
                raise NoProof("a shell reading code that is not fixed")
            return self.nested(cmd.heredoc[0][1])
        a = args[0]
        if a.startswith("-") or a.open() or UNK in a or self.cwd_unknown and not a.startswith("/"):
            raise NoProof("shell form")
        text = self.written.get(os.path.realpath(os.path.join(self.cwd, self.expand_home(a))))
        if text is None:
            raise NoProof("a script whose text is not in this command")
        self.nested(text)

    def nested(self, text):
        if UNK in text:
            raise NoProof("shell code with a run-time piece")
        if self.depth > 4:
            raise NoProof("nesting")
        st = State(self.rule_hit, self.cwd, self.home, self.guard_raw)
        st.depth, st.cwd_unknown, st.written = self.depth + 1, self.cwd_unknown, self.written
        Parser(text, st).run()
        st.judge_from_every_folder()


def raise_if_recursive(args):
    if any(re.match(r"^-[a-zA-Z]*[rRdef]|^--", a) for a in args):
        raise NoProof("a recursive or file-driven grep fed by data")


# ---------------------------------------------------------------- entry point

def prove(cmd, cwd, rule_hit, home, guard):
    """(True, "") when every part of the command is on the read-only list, else (False, reason). Never raises."""
    try:
        if not isinstance(cmd, str) or re.search(r"[\x00-\x08\x0b-\x1f\x7f]", cmd):
            raise NoProof("control characters")
        if re.search(r"\[\s*\$?[(`]", re.sub(r"\[\[", "", cmd)) and "$((" in cmd:
            raise NoProof("a substitution inside an index")
        st = State(rule_hit, cwd, home, guard)
        Parser(cmd, st).run()
        st.judge_from_every_folder()
        return True, ""
    except NoProof as e:
        return False, str(e)
    except RecursionError:
        return False, "too deep"
    except Exception as e:  # a bug in this file must never open the gate
        return False, "internal " + type(e).__name__
