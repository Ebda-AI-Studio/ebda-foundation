#!/usr/bin/env python3
"""drain_eligible.py - ONE definition of "a PR the drain can merge", shared by drain.sh and loop-watchdog.sh (G15).

WHY (2026-11-15). loop-watchdog counted every PR labelled ai-review-passed (not hold, not draft) as "approved and waiting", so the
stall alert on ebda-store said "64 approved PRs" while the drain could merge almost none of them (red or pending checks, conflicts,
risky-path PRs without ai-review-passed). Two copies of the rule drifted; now there is one.

classify(pr, strict) -> "ok" | "no"   a PR that is not a draft, not labelled `hold`, with checks that have not failed.
    strict=True  (drain): mergeable == MERGEABLE, at least one check, every check COMPLETED and not failing (zero checks = CI has not
                 started, never green).
    strict=False: no failed check and not CONFLICTING (pending counts). The stall alert uses strict=True: pending = still working, not a stall.
eligible(pr, hold_risky, strict, require_passed) -> bool
    classify == ok, and a `risky-path` PR needs `ai-review-passed` when hold_risky (the review gate; money PRs ride this label too),
    `risky` needs `money-review-passed` (per label, any repo),
    and with require_passed (stall alert: "approved") every PR needs `ai-review-passed`.

    states: prints "<pr> <sha> <state>" for EVERY PR (after --only): draft | hold | conflict | unknown | unreadable | nochecks | pending | red (failed checks) | rejected | ready. `ready` = classify() ok
           (the drain's own verdict); drain.sh logs one line per PR so a loop that considered nothing is visible (2026-11-12).
    --only N,N,...  (modes drain, states) restrict to an explicit PR list.

CLI: python3 drain_eligible.py --mode drain|stall [--hold-risky]   (gh pr list --json number,mergeable,statusCheckRollup,isDraft,labels,headRefOid on stdin)
    drain: prints "<pr> <sha> <risky 0|1> <passed 0|1> <fixes-main-red 0|1> <money-gated 0|1> <ai-review 0|1>" for every PR whose classify is ok (drain.sh applies the hold itself)
    stall: prints the number of eligible PRs
    heal:  prints "<pr> <sha>" for every PR that would be drain-eligible except that some check ended CANCELLED/TIMED_OUT (G47: a run
           cancelled by main-first or a hung job is not a failure; a real FAILURE anywhere excludes the PR)
    main   (stdin: gh run list --json databaseId,headSha,status,conclusion,attempt, newest first; argv: --max-ahead N --ahead A)
           prints "<verdict> <sha9> <run-id> <attempt>": verdict is
             green | full (green but A >= N merges sit on top of the last green: wait for main CI to cover them) |
             red | pending (a main run is queued/in progress) | unverified (the newest main run was cancelled: needs a re-run, G74) | unknown
    runs   (stdin: gh run list --commit <sha> --json databaseId,workflowName,status,conclusion,attempt) prints "<id> <attempt>" for the latest
           run of every workflow on that head that ended cancelled/timed_out, provided every workflow on the head is completed
    freeze --keep B1,B2 [--default-branch main]  (stdin: gh run list --status queued --json databaseId,headBranch,headSha,workflowName,attempt)
           prints "id<TAB>branch<TAB>sha<TAB>workflow<TAB>attempt" for every queued run to cancel while main is red: not on the default branch,
           not a --keep branch (the fixes-main-red PR heads). MAIN-RED-FREEZE-1
    thaw --branches B1,B2,... --top N  (stdin: the frozen TSV above) prints the first N branches' lines in the given (priority) order, branches
           not listed after them; inside a branch the AI review runs come first
    starved --min N  (stdin: gh run list --commit <sha> --json databaseId,status,createdAt,attempt) prints "<id> <attempt>" for every run
           still queued after N minutes (DRAIN-STARVE-1: runners take the newest queued job first, so an old one can wait for hours)
    status-ok --context C --creators a,b --file F  (gh api repos/R/commits/<head sha>/statuses --paginate output) exit 0 ONLY when the newest status of that context on
           that exact head sha, created by an account in --creators, is `success` (Ruling MONEY-SHA-1; creators filtered first). Fail closed: an empty list, an error body (a dict with `message`), anything that is
           not a list of status objects, or a newest status that is not success, exits 1.
    review --creators a,b --file F  (same input) prints the verdict of `controller/review` on that exact head for --reviewed-only:
           ok | none | rejected | nosession | unreadable. Only `ok` may merge: the newest row by an allowed account is success AND names session=<id>.
    join --dir D  (stdin: the light PR list, no checks) adds D/<pr>.json (gh pr view --json headRefOid,statusCheckRollup) to each mergeable PR; a missing
           or broken file marks that PR `unreadable`, it is never dropped from the list
    summary --name N [--full]  (stdin: the drain's report, "code<TAB>pr<TAB>text" lines, the last line of a PR wins) prints it in plain words
"""
import json
import os
import re
import sys

REVIEW_CONTEXTS = ("controller/review", "controller/money-review")
BAD = ("FAILURE", "CANCELLED", "TIMED_OUT", "STARTUP_FAILURE", "ACTION_REQUIRED", "ERROR")


def _labels(pr):
    return {l.get("name") for l in pr.get("labels") or []}


def _check(c):
    st = c.get("status") or ("COMPLETED" if c.get("state") in ("SUCCESS", "FAILURE", "ERROR") else "PENDING")
    co = c.get("conclusion") or {"SUCCESS": "SUCCESS", "FAILURE": "FAILURE", "ERROR": "FAILURE"}.get(c.get("state"), "")
    return st, co


def _checks(pr):
    """The LATEST run of every check name, the merge gate's own rule (evaluate() in merge-gate.sh). The rollup keeps superseded runs of the same name on
    the same head, so a label check that failed and then passed made a PR red for the drain for good while the gate accepted it."""
    best = {}
    for i, c in enumerate(pr.get("statusCheckRollup") or []):
        name = c.get("name") or c.get("context") or i   # no name: never grouped
        t = next((c[k] for k in ("startedAt", "createdAt", "completedAt") if c.get(k) and not c[k].startswith("0001-")), None)
        key = (t if t is not None else ("" if _check(c)[0] == "COMPLETED" else "~"), i)
        if name not in best or key > best[name][0]:
            best[name] = (key, c)
    return [c for _, c in sorted(best.values(), key=lambda v: v[0][1])]


def classify(pr, strict=True):
    if pr.get("isDraft") or "hold" in _labels(pr):
        return "no"
    cs = _checks(pr)
    if strict:
        if pr.get("mergeable") != "MERGEABLE" or not cs:
            return "no"
        for c in cs:
            st, co = _check(c)
            if st != "COMPLETED" or co in BAD:
                return "no"
        return "ok"
    if pr.get("mergeable") == "CONFLICTING":
        return "no"
    for c in cs:
        st, co = _check(c)
        if co in BAD:
            return "no"
    return "ok"


def needs_review(names):
    return "risky-path" in names or "risky" in names


def money_ok(names):
    """The money gate is unconditional (no flag, no repo): a `risky` PR never passes without `money-review-passed`."""
    return "risky" not in names or "money-review-passed" in names


def review_ok(names):
    """Required reviews AND together: risky-path needs ai-review-passed, risky needs money-review-passed, both labels need both."""
    return ("risky-path" not in names or "ai-review-passed" in names) and ("risky" not in names or "money-review-passed" in names)


def eligible(pr, hold_risky=True, strict=True, require_passed=False):
    if classify(pr, strict) != "ok":
        return False
    names = _labels(pr)
    if require_passed and "ai-review-passed" not in names:
        return False
    if not money_ok(names):
        return False
    if hold_risky and not review_ok(names):
        return False
    return True


def state(pr):
    """Why a PR is or is not ready for the drain (strict): consistent with classify(pr, True) == "ok" <=> "ready"."""
    if pr.get("isDraft"):
        return "draft"
    if "hold" in _labels(pr):
        return "hold"
    if pr.get("mergeable") == "CONFLICTING":
        return "conflict"
    if pr.get("mergeable") != "MERGEABLE":
        return "unknown"   # GitHub has not worked it out yet (after every merge): not a conflict
    if pr.get("unreadable"):
        return "unreadable"
    cs = _checks(pr)
    if not cs:
        return "nochecks"
    bad = [c.get("context") for c in cs if _check(c)[0] == "COMPLETED" and _check(c)[1] in BAD]
    if bad:
        return "rejected" if all(b in REVIEW_CONTEXTS for b in bad) else "red"
    return "pending" if any(_check(c)[0] != "COMPLETED" for c in cs) else "ready"


def failed_names(pr):
    return ", ".join(sorted({str(c.get("name") or c.get("context") or "a check") for c in _checks(pr) if _check(c)[0] == "COMPLETED" and _check(c)[1] in BAD}))


def classify_heal(pr):
    """CANCELLED/TIMED_OUT-only red: all checks completed, none a real failure, at least one cancelled/timed out."""
    if pr.get("isDraft") or "hold" in _labels(pr) or pr.get("mergeable") == "CONFLICTING":
        return False
    cancelled = False
    for c in _checks(pr):
        st, co = _check(c)
        if st != "COMPLETED":
            return False
        if co in ("CANCELLED", "TIMED_OUT"):
            cancelled = True
        elif co in BAD:
            return False
    return cancelled


def main_verdict(runs, max_ahead, ahead):
    if not runs:
        return "unknown", "-", 0, 0
    first = runs[0]
    sha = (first.get("headSha") or "-")[:9]
    rid, att = first.get("databaseId") or 0, first.get("attempt") or 1
    if any(r.get("status") != "completed" for r in runs[:3]):
        return "pending", sha, rid, att
    if first.get("conclusion") == "cancelled":
        return "unverified", sha, rid, att
    if first.get("conclusion") != "success":
        return "red", sha, rid, att
    return ("full" if ahead >= max_ahead else "green"), sha, rid, att


def heal_runs(runs):
    by = {}
    for r in runs:
        by.setdefault(r.get("workflowName"), []).append(r)
    if any(x.get("status") != "completed" for rs in by.values() for x in rs):
        return []
    out = []
    for rs in by.values():
        last = max(rs, key=lambda x: x.get("databaseId") or 0)
        if last.get("conclusion") in ("cancelled", "timed_out"):
            out.append((last["databaseId"], last.get("attempt") or 1))
    return out


def _load_many(text):
    dec, i, out = json.JSONDecoder(), 0, []
    text = text.strip()
    while i < len(text):
        v, j = dec.raw_decode(text, i)
        out.extend(v if isinstance(v, list) else [v])
        i = j
        while i < len(text) and text[i].isspace():
            i += 1
    return out


def status_ok(context, data, creators):
    """True only when the newest status of `context` CREATED BY AN ALLOWED ACCOUNT is success. `data` is the parsed `statuses` response (a list, or
    several pages concatenated). Rows are filtered by creator FIRST and the newest of what is left wins: a PR's own workflow can post any status with
    GITHUB_TOKEN (creator github-actions[bot]), so a row from another creator neither approves nor overrides. An empty allow-list refuses. Anything
    unreadable is False: a gate that cannot read its evidence refuses."""
    allowed = {c for c in (creators or []) if c}
    if not allowed or not isinstance(data, list) or not data:
        return False
    rows = [r for r in data if isinstance(r, dict) and r.get("context") == context and isinstance(r.get("created_at"), str)
            and isinstance(r.get("creator"), dict) and r["creator"].get("login") in allowed]
    if not rows:
        return False
    newest = max(rows, key=lambda r: r["created_at"])
    return newest.get("state") == "success"


def review_verdict(data, creators):
    """controller/review on one head sha, fail closed. Rows by other accounts neither approve nor reject; the newest allowed row decides, and when two
    carry the same second a non-success one wins."""
    allowed = {c for c in (creators or []) if c}
    if not allowed or not isinstance(data, list) or any(not isinstance(r, dict) or not isinstance(r.get("context"), str) for r in data):
        return "unreadable"
    rows = [r for r in data if r["context"] == "controller/review" and isinstance(r.get("creator"), dict) and r["creator"].get("login") in allowed]
    if not rows:
        return "none"
    if any(not isinstance(r.get("created_at"), str) for r in rows):
        return "unreadable"
    newest = max(rows, key=lambda r: (r["created_at"], r.get("state") != "success"))
    if newest.get("state") != "success":
        return "rejected" if newest.get("state") in ("failure", "error") else "none"
    return "ok" if re.search(r"(^|\s)session=[^\s]", newest.get("description") or "") else "nosession"


def premerge_verdict(pr, sha, base):
    """The last look before a merge (reviewed-merge.sh). `pr` is `gh pr view --json state,isDraft,baseRefName,headRefOid,labels`. Returns "ok" or
    "refuse: <why>". Anything that is not exactly the expected answer refuses: an empty, non-object or half-filled answer, a head that moved, another
    base, a draft, a closed PR, the label `hold`, or a review label that is gone. Eligibility stays in this file: the same label rules as the list."""
    if not isinstance(pr, dict) or not pr:
        return "refuse: the PR could not be read"
    lab = pr.get("labels")
    if pr.get("state") != "OPEN" or not isinstance(pr.get("isDraft"), bool) or not isinstance(lab, list) or not isinstance(pr.get("headRefOid"), str) or not pr.get("baseRefName"):
        return "refuse: the PR is not open or the answer is incomplete"
    if pr["isDraft"]:
        return "refuse: the PR is a draft"
    if pr["baseRefName"] != base:
        return "refuse: the PR no longer goes into %s" % base
    if pr["headRefOid"] != sha:
        return "refuse: the head moved on"
    names = {l.get("name") for l in lab if isinstance(l, dict)}
    if "hold" in names:
        return "refuse: the PR is on hold"
    if not money_ok(names) or not review_ok(names):
        return "refuse: a review label is missing"
    return "ok"


def join_checks(prs, d):
    for p in prs:
        if p.get("mergeable") != "MERGEABLE":
            continue
        try:
            with open(os.path.join(d, "%s.json" % p["number"])) as f:
                v = json.load(f)
            if not v["headRefOid"] or not isinstance(v["statusCheckRollup"], list):
                raise ValueError
            p["headRefOid"], p["statusCheckRollup"] = v["headRefOid"], v["statusCheckRollup"]   # head and checks from ONE read
        except (OSError, ValueError, KeyError, TypeError):
            p["statusCheckRollup"], p["unreadable"] = [], True
    return prs


# report code -> (plain words, show the PR numbers). Order = order in the text.
WORDS = (("ready", "ready to merge", True), ("queue", "in the merge queue", True), ("queue-unreviewed", "in the merge queue WITHOUT a valid review", True),
         ("review", "waits for a review", True), ("rejected", "review said no", True), ("ai", "waits for the automatic AI review", True),
         ("gate", "refused by the merge gate", True), ("dropped", "fell out of the merge queue", True),
         ("red", "red (a check failed)", True), ("pending", "checks still running", True), ("nochecks", "no checks yet", True),
         ("unreadable", "could not be read from GitHub", True), ("unknown", "GitHub is still working out conflicts", False),
         ("conflict", "in conflict with main", False), ("draft", "draft", False), ("hold", "on hold", False))


def summary(lines, name, full=False):
    main, last = "", {}
    for l in lines:
        f = l.rstrip("\n").split("\t")
        if f[0] == "main":
            main = f[1]
        elif len(f) >= 2 and f[1].isdigit():
            last[int(f[1])] = (f[0], f[2] if len(f) > 2 else "")
    by = {}
    for n, (code, _) in last.items():
        by.setdefault(code, []).append(n)
    parts = []
    for code, words, nums in WORDS:
        ns = sorted(by.pop(code, []), reverse=True)
        if ns:
            parts.append("%d %s%s" % (len(ns), words, ": " + ", ".join("#%d" % n for n in ns) if nums else ""))
    parts += ["%d %s" % (len(ns), code) for code, ns in by.items() if code != "merged"]
    out = ["%s: %d open PRs. %s." % (name, sum(1 for c, _ in last.values() if c != "merged"), "; ".join(parts) or "Nothing is open")]
    codes = [c for c, _ in last.values()]
    if main not in ("green", "off", ""):
        out.append({"red": "  main is RED: only a reviewed PR labelled fixes-main-red can merge.", "unknown": "  main's checks cannot be read: nothing merges until they can.",
                    "checkout": "  the local checkout is not on main: nothing merges until it is."}.get(main, "  main's own checks are still running: merging goes on when they are green."))
    if "queue-unreviewed" in codes:
        out.append("  A PR in the merge queue has no valid review: GitHub may still merge it. Take it out of the queue on GitHub to stop it.")
    elif "ready" not in codes and "queue" not in codes:
        out.append("  Nothing can merge now, for the reasons above.")
    if full:
        out += ["  #%d %s%s" % (n, last[n][0], ": " + last[n][1] if last[n][1] else "") for n in sorted(last, reverse=True) if last[n][0] not in ("conflict", "draft", "hold")]
    return out


def starved_runs(runs, min_minutes, now=None):
    import calendar, time
    now = now if now is not None else time.time()
    out = []
    for r in runs:
        if r.get("status") != "queued":
            continue
        try:
            t = calendar.timegm(time.strptime(r["createdAt"], "%Y-%m-%dT%H:%M:%SZ"))
        except (KeyError, ValueError):
            continue
        if now - t > min_minutes * 60:
            out.append((r["databaseId"], r.get("attempt") or 1))
    return out


def freeze_list(runs, keep, default_branch="main"):
    keep = set(keep)
    out = []
    for r in runs:
        b = r.get("headBranch") or ""
        if not b or b == default_branch or b in keep:
            continue
        out.append("\t".join(str(x) for x in (r["databaseId"], b, (r.get("headSha") or "")[:9], r.get("workflowName") or "", r.get("attempt") or 1)))
    return out


def thaw_order(lines, branches, top):
    rows = [l.split("\t") for l in lines if l.strip()]
    rank = {b: i for i, b in enumerate(branches)}
    seen = []
    for r in rows:
        if r[1] not in seen:
            seen.append(r[1])
    ordered = sorted(seen, key=lambda b: (rank.get(b, len(rank)), seen.index(b)))[:top]
    out = []
    for b in ordered:
        mine = [r for r in rows if r[1] == b]
        mine.sort(key=lambda r: (0 if r[3].startswith("AI review") else 1))
        out.extend("\t".join(r) for r in mine)
    return out


def main(argv):
    mode = argv[argv.index("--mode") + 1] if "--mode" in argv else ""
    hold = "--hold-risky" in argv
    if mode == "main":
        n = int(argv[argv.index("--max-ahead") + 1]); a = int(argv[argv.index("--ahead") + 1])
        print(*main_verdict(json.load(sys.stdin), n, a))
        return
    if mode == "freeze":
        keep = [b for b in (argv[argv.index("--keep") + 1] if "--keep" in argv else "").split(",") if b]
        db = argv[argv.index("--default-branch") + 1] if "--default-branch" in argv else "main"
        print(*freeze_list(json.load(sys.stdin), keep, db), sep="\n")
        return
    if mode == "thaw":
        br = [b for b in (argv[argv.index("--branches") + 1] if "--branches" in argv else "").split(",") if b]
        top = int(argv[argv.index("--top") + 1]) if "--top" in argv else 10
        print(*thaw_order(sys.stdin.read().split("\n"), br, top), sep="\n")
        return
    if mode == "starved":
        for rid, att in starved_runs(json.load(sys.stdin), float(argv[argv.index("--min") + 1])):
            print(rid, att)
        return
    if mode == "runs":
        for rid, att in heal_runs(json.load(sys.stdin)):
            print(rid, att)
        return
    if mode == "status-ok":
        arg = lambda k: argv[argv.index(k) + 1]
        try:
            data = _load_many(open(arg("--file")).read())
        except Exception:
            sys.exit(1)
        creators = [c.strip() for c in (arg("--creators") if "--creators" in argv else "").split(",")]
        sys.exit(0 if status_ok(arg("--context"), data, creators) else 1)
    if mode == "review":
        try:
            with open(argv[argv.index("--file") + 1]) as f:
                data = _load_many(f.read())
        except (OSError, ValueError):
            data = None
        print(review_verdict(data, [c.strip() for c in argv[argv.index("--creators") + 1].split(",")]))
        return
    if mode == "premerge":
        try:
            pr = json.load(sys.stdin)
        except ValueError:
            pr = None
        print(premerge_verdict(pr, argv[argv.index("--sha") + 1], argv[argv.index("--base") + 1]))
        return
    if mode == "summary":
        print(*summary(sys.stdin, argv[argv.index("--name") + 1], "--full" in argv), sep="\n")
        return
    prs = json.load(sys.stdin)
    if mode == "join":
        print(json.dumps(join_checks(prs, argv[argv.index("--dir") + 1])))
        return
    if "--only" in argv:
        only = {x for x in argv[argv.index("--only") + 1].split(",") if x}
        prs = [p for p in prs if str(p.get("number")) in only]
    if mode == "states":
        for p in prs:
            st = state(p)
            print(p["number"], p["headRefOid"], st, *(["(%s)" % failed_names(p)] if st == "red" else []))
    elif mode == "heal":
        for p in prs:
            if classify_heal(p):
                print(p["number"], p["headRefOid"])
    elif mode == "drain":
        for p in prs:
            if classify(p, True) == "ok":
                n = _labels(p)
                if not money_ok(n):
                    continue   # never offered to the drain, so it cannot merge even without --hold-risky
                # drain.sh holds (risky=1, passed=0) PRs; the verdict is review_ok(), the same function eligible() uses
                print(p["number"], p["headRefOid"], int(needs_review(n)), int(review_ok(n)), int("fixes-main-red" in n), int("risky" in n), int("risky-path" in n))
    elif mode == "stall":
        print(sum(1 for p in prs if eligible(p, hold_risky=True, strict=True, require_passed=True)))
    else:
        sys.exit(2)


if __name__ == "__main__":
    main(sys.argv[1:])
