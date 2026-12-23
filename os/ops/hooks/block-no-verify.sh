#!/usr/bin/env bash
# --------------------------------------------------------------------
# claude-hook declaration — read by ops/dead-gate-detect.sh, which fails the
# OS self-check if a declared hook is not actually registered in
# ~/.claude/settings.json. A shipped-but-unwired hook never fires and reads
# as coverage; ops/self-eval-gate.sh sat that way until 2026-09-04.
# claude-hook: PreToolUse
# --------------------------------------------------------------------
# block-no-verify.sh — PreToolUse guard. Deny git invocations that route around
# the commit/push hooks.
#
# WHY: CLAUDE.md has said "never --no-verify" for a long time and nothing enforced
# it. A stated rule with no enforcing code is a preference, not a gate — and the
# session most likely to bypass a hook is an unattended one, where there is nobody
# to notice. Four of the five harnesses reviewed on 2026-09-04 shipped a guard like
# this; this OS shipped the sentence.
#
# The design constraint that matters is FALSE POSITIVES. A guard that trips on
# `git commit -m "don't use --no-verify"` gets switched off within a day, and a
# switched-off guard is worse than none. So the command is tokenised with shlex
# (quote-aware) and tokens are compared for EQUALITY, never substring-matched.
#
# stdin: Claude Code PreToolUse payload. exit 0 = allow, exit 2 = deny (stderr shown).
set -uo pipefail
payload="$(cat 2>/dev/null || true)"
printf '%s' "$payload" | python3 -I -c '
import json, re, shlex, sys

try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)  # not our payload shape — never block on something we cannot read

if d.get("tool_name") != "Bash":
    sys.exit(0)
cmd = (d.get("tool_input") or {}).get("command") or ""
try:
    tokens = shlex.split(cmd)
except ValueError:
    sys.exit(0)  # unbalanced quotes: the shell will reject it anyway

# --- WHOSE -n IS IT? ---------------------------------------------------------------
# shlex.split does not end a command at a glued `;` or at a new line, so in
# `git commit -m x; grep -n foo file` the -n of grep looked like an option of git commit.
# read() splits the line the way a shell does. It returns None for anything it is not sure
# about (substitutions, comments, continuations, subshells ...); the older check then decides alone.
WORD = re.compile(r"(?:\\[^\n]|[^\s;&|<>()`\\#\x22\x27]|(?<=[^\s;&|<>()])#|\x22(?:\\.|[^\x22\\])*\x22|\x27[^\x27]*\x27)+", re.S)
HERE = re.compile(r"<<(-?)[ \t]*(?:\x27([\w.-]+)\x27|\x22([\w.-]+)\x22|([\w.-]+))(?=[\s;&|<>])")
REDIR = re.compile(r"\d*(?:&>>?|>>|>\||>|<)(&(?:\d+|-))?")
SEP = re.compile(r"&&|\|\||\|&|[;|&\n]")
PIECE = re.compile(r"\x27([^\x27]*)\x27|\x22((?:\\.|[^\x22\\])*)\x22|\\(.)|([^\\\x22\x27]+)", re.S)

class Word(str):
    bare = ""    # the part outside all quotes
    quoted = ""  # the part inside double quotes, where $ is still live

def word(raw):
    out, bare, quoted = "", "", ""
    for m in PIECE.finditer(raw):
        single, double, escaped, plain = m.groups()
        if single is not None:
            out += single
        elif double is not None:
            quoted += re.sub(r"\\.", "", double, flags=re.S)
            out += re.sub(r"\\([\\\x22$`])", r"\1", double)
        elif escaped is not None:
            out += escaped
        else:
            out += plain
            bare += plain
    if "`" in quoted or "$(" in quoted or "$" in bare and re.search(r"\$[\x22\x27]", raw):
        return None
    w = Word(out)
    w.bare, w.quoted = bare, quoted
    return w

def read(cmd):
    """[(words, here-document body or None)] for each simple command, or None"""
    segs, words, here, target, i = [], [], None, False, 0
    while i < len(cmd):
        if cmd[i] in " \t":
            i += 1
            continue
        if cmd.startswith("<<", i):
            m = HERE.match(cmd, i)
            if not m or here or target:
                return None
            here = (m.group(1), m.group(2) or m.group(3) or m.group(4), m.group(4) is None, len(segs))
            i = m.end()
            continue
        m = REDIR.match(cmd, i)
        if m:
            if target or not m.group(1) and cmd[m.end():m.end() + 1] in ("&", ">", "<", "!"):
                return None
            target, i = not m.group(1), m.end()
            continue
        m = SEP.match(cmd, i)
        if m:
            if target or cmd.startswith(";;", i):
                return None
            segs.append([words, None])
            words, i = [], m.end()
            if m.group(0) == "\n" and here:
                dash, name, literal, owner = here
                e = re.compile(r"^%s%s$" % ("\t*" if dash else "", re.escape(name)), re.M).search(cmd, i)
                if not e or not literal and re.search(r"[$`\\]", cmd[i:e.start()]):
                    return None
                segs[owner][1], here, i = cmd[i:e.start()], None, e.end()
            continue
        m = WORD.match(cmd, i)
        w = word(m.group(0)) if m else None
        if w is None or "\\\n" in m.group(0) or here and "\n" in w:
            return None
        i = m.end()
        if target:
            target = False
        else:
            words.append(w)
    if here or target:
        return None
    segs.append([words, None])
    return [(w, b) for w, b in segs if w]

LEAD = {"then", "do", "else", "if", "elif", "while", "until", "!", "{", "time"}
REDEFINES = {"alias", "function", "eval", "hash", "enable"}
SHELLS = {"sh", "bash", "zsh", "dash", "ksh"}
REDIRECTS_GIT = re.compile(r"(PATH|path|ENV|BASH_ENV|GIT_\w+)\+?=")
UNKNOWN = re.compile(r"[$*?\[{]")  # the shell fills this in, so the text here is not what runs
# programs and git commands with a harmless -n of their own; git merge, rebase, cherry-pick and revert -n skip no hook
N_PROGS = {"grep", "egrep", "fgrep", "rg", "sed", "head", "tail", "cat", "nl", "sort", "echo", "printf", "ls", "wc", "cut", "uniq", "jq", "test", "[", "[["}
N_GIT = {"grep", "log", "show", "diff", "ls-files", "rev-list", "shortlog", "tag", "branch", "add", "clean", "fetch", "merge", "rebase", "cherry-pick", "revert"}
MENTIONS = re.compile(r"\bcommit\b|git\b[^\n]*\bam\b")
WITH_N = re.compile(r"\b(?:commit|am)\b[^\n]*(?:\s-[a-zA-Z]*n|--no-v)")
VALUED = {"commit": "mFCct", "am": "pC"}   # options that take a value
ATTACHED = {"commit": "Su", "am": "S"}     # options whose value, if any, is glued on
LONG_VALUED = {"--message", "--file", "--reuse-message", "--reedit-message", "--template", "--author", "--date", "--trailer", "--fixup", "--squash", "--cleanup", "--pathspec-from-file"}

# every git command that knows --no-verify
KNOWS_FLAG = {"commit", "am", "push", "merge", "rebase", "pull"}
# a line that names a way to skip the hooks anywhere never gets a refusal lifted
SKIPS = re.compile(r"--no-v(?!erb)|core\.hookspath", re.I)
HOOKS_PATH = re.compile(r"(?:-c|--config-env=)?core\.hookspath=", re.I)

def long_flag(t):
    name = t.split("=")[0]  # git takes a shortened option too
    return len(name) > 5 and "--no-verify".startswith(name)

def has_n(t, sub):
    if t.startswith("--"):
        return long_flag(t)
    m = re.match(r"-(\w*)", t)
    return bool(m) and "n" in re.split("[%s]" % (VALUED[sub] + ATTACHED[sub]), m.group(1))[0]

def takes_value(t, sub):
    if t.startswith("--"):
        return t in LONG_VALUED
    # -m "x" or -qm "x"; in -mx the x is the value already
    return re.fullmatch(r"-[^-%s%s]*[%s]" % (VALUED[sub], ATTACHED[sub], VALUED[sub]), t) is not None

def whose_n(cmd):
    """(a git command surely skips its hooks, every -n in the line surely belongs to something harmless)"""
    segs = read(cmd)
    if segs is None:
        return False, False
    mine, clear = False, not SKIPS.search(cmd)
    for words, body in segs:
        if any(REDIRECTS_GIT.match(w) or "alias." in w or SKIPS.search(w) for w in words):
            clear = False
        while words and (words[0] in LEAD or re.match(r"\w+\+?=", words[0])):
            if MENTIONS.search(words[0]):
                clear = False
            words = words[1:]
        if not words:
            continue
        prog = words[0].rsplit("/", 1)[-1]
        n_like = any(re.match(r"-\w*n", w) for w in words[1:])
        if prog in REDEFINES or prog[:1] == "-" or "$" in words[0].quoted or words[0] not in ("[", "[[") and UNKNOWN.search(words[0].bare):
            clear = False
        if body is not None and (WITH_N if prog in ("git", "cat", "tee") else MENTIONS).search(body.replace("\\\n", "")):
            clear = False
        if prog != "git":
            if n_like and words[0] not in N_PROGS or prog in SHELLS and not any(w[:1] not in ("-", "+") for w in words[1:]):
                clear = False  # a shell without a script file runs what it is fed
            if any((WITH_N if prog in N_PROGS - {"sed"} else MENTIONS).search(w) or w.rsplit("/", 1)[-1] == "git" for w in words):
                clear = False
            continue
        k = 1
        while k < len(words) and words[k].startswith("-"):
            k += 2 if words[k] in ("-c", "-C", "--git-dir", "--work-tree", "--namespace", "--config-env") else 1
        if k >= len(words):
            continue
        sub, rest = words[k], words[k + 1:]
        if any(WITH_N.search(w) for w in words[1:k]) or UNKNOWN.search(sub.bare) or "$" in sub.quoted:
            clear = False
        if any(HOOKS_PATH.match(w) for w in words[1:k]):
            mine = True
        if sub not in ("commit", "am"):
            if n_like and sub not in N_GIT or any(MENTIONS.search(w) for w in rest):
                clear = False
            if sub in KNOWS_FLAG:
                if any(long_flag(w) for w in (rest[:rest.index("--")] if "--" in rest else rest)):
                    mine = True
                if any(UNKNOWN.search(w.bare) or "$" in w.quoted and w[:1] in ("$", "-") for w in rest):
                    clear = False
            continue
        value, ended = False, False
        for t in rest:
            if has_n(t, sub):
                clear = False
                mine = mine or not value and not ended
            if UNKNOWN.search(t.bare) or "$" in t.quoted and t[:1] in ("$", "-") and not value:
                clear = False
            ended = ended or t == "--" and not value
            value = not value and not ended and takes_value(t, sub)
    return mine, clear

SKIPS_HOOKS, N_IS_ELSEWHERE = whose_n(cmd)
if SKIPS_HOOKS:
    print(f"[block-no-verify] Denied: `{cmd.strip()[:160]}`\n"
          "  This skips the git hooks (--no-verify, which is -n for `git commit` and `git am`, or\n"
          "  another core.hooksPath). Fix what the hook is reporting, or ask Ahmad.", file=sys.stderr)
    sys.exit(2)

SEPS = {";", "&&", "||", "|", "&"}
# Subcommands where -n means --no-verify. `git log -n 5` must stay legal.
NO_VERIFY_SUBCMDS = {"commit", "push", "merge", "rebase", "am", "cherry-pick", "revert"}
# Of these, -n is --no-verify only for commit and am. For merge and rebase it is --no-stat, for cherry-pick and
# revert --no-commit. A glued `;` can hide a second git command in the same segment, so -n is accepted there only
# when the line names neither commit nor am as a word of its own (--no-commit is not such a word).
N_IS_HARMLESS = {"merge", "rebase", "cherry-pick", "revert"}
NAMES_COMMIT = re.compile(r"(?<![\w-])(?:commit|am)(?![\w-])|alias|eval", re.I)

def segments(toks):
    cur = []
    for t in toks:
        if t in SEPS:
            if cur:
                yield cur
            cur = []
        else:
            cur.append(t)
    if cur:
        yield cur

for seg in segments(tokens):
    # skip leading VAR=value environment assignments
    i = 0
    while i < len(seg) and "=" in seg[i] and not seg[i].startswith("-"):
        i += 1
    if i >= len(seg):
        continue
    if seg[i].rsplit("/", 1)[-1] != "git":
        continue
    args = seg[i + 1:]

    subcmd = next((a for a in args if not a.startswith("-")), "")

    for j, a in enumerate(args):
        if a == "--no-verify" or a.startswith("--no-verify="):
            print(f"[block-no-verify] Denied: `{cmd.strip()[:160]}`\n"
                  "  --no-verify skips the pre-commit/pre-push hooks. Those hooks are the gate;\n"
                  "  bypassing them makes the next green run meaningless. Fix what the hook is\n"
                  "  reporting. If the bypass is genuinely necessary, ask Ahmad — do not route\n"
                  "  around it silently. (standard/agent-containment.md)", file=sys.stderr)
            sys.exit(2)
        if a == "-n" and subcmd in NO_VERIFY_SUBCMDS and not N_IS_ELSEWHERE and not (subcmd in N_IS_HARMLESS and not NAMES_COMMIT.search(cmd)):
            print(f"[block-no-verify] Denied: `{cmd.strip()[:160]}`\n"
                  f"  -n is --no-verify for `git {subcmd}`. Same rule as above.", file=sys.stderr)
            sys.exit(2)
        if a.startswith("core.hooksPath=") or (a == "-c" and j + 1 < len(args) and args[j + 1].startswith("core.hooksPath=")):
            print(f"[block-no-verify] Denied: `{cmd.strip()[:160]}`\n"
                  "  Repointing core.hooksPath disables every git hook for this invocation.\n"
                  "  That is the same bypass as --no-verify wearing a different hat.", file=sys.stderr)
            sys.exit(2)
sys.exit(0)
'
