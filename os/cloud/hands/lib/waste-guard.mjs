// OS-FALLBACK-2: the hands on an API key run WITHOUT a dollar cap (Ahmad's ruling). The spend is still recorded and reported (status, brain), and
// these guards stop WASTE instead, never the whole day:
//   1. a job that works on an existing PR only touches one that carries the SAME approval the canon merge gate accepts, pinned to the CURRENT head
//      (an `APPROVE @<head sha>` PR comment, or a success controller/review | controller/money-review commit status on the head, either one from an
//      approval login), and every label the repo requires; never unreviewed work. GitHub's reviewDecision is NOT used: every PR here is authored by
//      the owner account, which cannot approve its own PR, so reviewDecision can never be APPROVED (found in the 2026-12-01 rehearsal)
//   2. never a PR in the merge queue, never a draft
//   3. at most `maxAttempts` (2) attempts per PR head sha
//   4. no-progress stop: when the checks failing now are the same ones that failed after our previous attempt, the PR is left alone
//   5. a lookup that fails or returns something unreadable refuses (fail closed)
// (One job at a time is run.mjs's sequential loop; the per-job time and spend ceiling is cfg.jobCapMin + --max-budget-usd, enforced in job.mjs.)
// State: <dir>/attempts.json, { "<repo>#<pr>": [{ head, sig, at }] }. The decision core is pure (`decide`); `WasteGuard` adds the gh lookup and the file.
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

export const MAX_ATTEMPTS_PER_HEAD = 2;

/** The failing-check signature of a statusCheckRollup: sorted names of every check that is not green. '' = none failing. */
export function failingSignature(rollup) {
  const bad = new Set(['FAILURE', 'ERROR', 'TIMED_OUT', 'CANCELLED', 'ACTION_REQUIRED', 'STARTUP_FAILURE']);
  const names = (Array.isArray(rollup) ? rollup : [])
    .filter((c) => bad.has(String(c.conclusion ?? c.state ?? '').toUpperCase()))
    .map((c) => String(c.name ?? c.context ?? '?'));
  return [...new Set(names)].sort().join('|');
}

export const APPROVAL_STATUS_CONTEXTS = ['controller/review', 'controller/money-review'];

/**
 * Pure: is the PR approved at its CURRENT head the way the canon gate counts it? `comments`: [{ author:{login}, body }]; `statuses`: [{ context, state,
 * creator:{login} }] of the head sha; `logins`: the allowed approval logins (empty = nobody, fail closed). A comment names the head by its first 7+ hex
 * characters, so a later push needs a fresh approval; a status is per sha by construction.
 */
export function approvedAtHead(head, comments, statuses, logins) {
  const ok = new Set((logins ?? []).map((l) => String(l).toLowerCase()).filter(Boolean));
  if (ok.size === 0 || !/^[0-9a-f]{40}$/.test(String(head ?? ''))) return false;
  const byComment = (Array.isArray(comments) ? comments : []).some((c) => {
    if (!ok.has(String(c?.author?.login ?? '').toLowerCase())) return false;
    return String(c?.body ?? '').split(/\r?\n/).some((line) => {
      const m = /^APPROVE @([0-9a-f]{7,40})\s*$/i.exec(line.trim());
      return m && head.startsWith(m[1].toLowerCase());
    });
  });
  if (byComment) return true;
  // GitHub lists statuses newest first and a context can carry several: only the NEWEST of each context counts (the canon gate reads `[...][0]`), so an
  // old success never outlives a newer failure or pending on the same head.
  const list = Array.isArray(statuses) ? statuses : [];
  return APPROVAL_STATUS_CONTEXTS.some((ctx) => {
    const newest = list.find((st) => st?.context === ctx);
    return newest?.state === 'success' && ok.has(String(newest?.creator?.login ?? '').toLowerCase());
  });
}

/** Pure decision. pr: { number, headRefOid, isDraft, canonApproved, labels:[{name}], isInMergeQueue, statusCheckRollup }; history: attempts for this PR. */
export function decide(pr, history, { requireLabels = [], maxAttempts = MAX_ATTEMPTS_PER_HEAD } = {}) {
  if (!pr || typeof pr !== 'object' || !Number.isInteger(pr.number) || !/^[0-9a-f]{7,64}$/.test(String(pr.headRefOid ?? ''))) return { ok: false, kind: 'refuse', reason: 'PR state unreadable (fail closed)' };
  if (pr.isInMergeQueue !== false) return { ok: false, kind: 'requeue', reason: `PR #${pr.number} is in the merge queue (or its queue state is unknown): never touched` };
  if (pr.isDraft !== false) return { ok: false, kind: 'refuse', reason: `PR #${pr.number} is a draft (or its draft state is unknown)` };
  if (pr.canonApproved !== true) return { ok: false, kind: 'refuse', reason: `PR #${pr.number} has no approval at its current head (an 'APPROVE @<head sha>' comment or a success controller/review status from an approval login): never unreviewed work` };
  const have = new Set((pr.labels ?? []).map((l) => String(l.name ?? l)));
  const missing = requireLabels.filter((l) => !have.has(l));
  if (missing.length) return { ok: false, kind: 'refuse', reason: `PR #${pr.number} lacks required label(s): ${missing.join(', ')}` };
  const sig = failingSignature(pr.statusCheckRollup);
  const mine = (history ?? []).filter((a) => a.head === pr.headRefOid);
  if (mine.length >= maxAttempts) return { ok: false, kind: 'refuse', reason: `PR #${pr.number} head ${pr.headRefOid.slice(0, 7)} already had ${mine.length} attempts (max ${maxAttempts})` };
  const last = (history ?? []).at(-1);
  if (last && last.sig && last.sig === sig) return { ok: false, kind: 'refuse', reason: `PR #${pr.number}: no progress, the same check(s) still fail after the last attempt (${sig})` };
  return { ok: true, head: pr.headRefOid, sig };
}

export class WasteGuard {
  constructor({ dir, maxAttempts = MAX_ATTEMPTS_PER_HEAD, now = () => Date.now(), approvalLogins = [] }) {
    this.dir = dir;
    this.approvalLogins = approvalLogins;
    this.maxAttempts = maxAttempts;
    this.now = now;
    this.pending = new Map(); // job id -> { key, head, sig }
  }
  file() {
    return join(this.dir, 'attempts.json');
  }
  load() {
    try {
      return JSON.parse(readFileSync(this.file(), 'utf8'));
    } catch (e) {
      if (e?.code === 'ENOENT') return {};
      return null; // unreadable ledger: unknown attempts are never zero
    }
  }
  /** exec: the hands exec leaf; o: its options (env with the gh token). Returns decide()'s result; on ok the attempt is pending until record(). */
  async gate(jobId, slug, branch, exec, o, requireLabels = []) {
    const r = await exec('gh', ['pr', 'view', branch, '--repo', slug, '--json', 'number,headRefOid,isDraft,comments,labels,isInMergeQueue,statusCheckRollup'], o);
    if (r.code !== 0) return { ok: false, kind: 'refuse', reason: `cannot read the PR (${String(r.stderr || r.stdout).replace(/\s+/g, ' ').slice(0, 120)})` };
    let pr;
    try {
      pr = JSON.parse(r.stdout);
    } catch {
      return { ok: false, kind: 'refuse', reason: 'PR state is not JSON (fail closed)' };
    }
    // the head's commit statuses (a review/money-review status is per sha); a lookup that fails counts as no status, never as approval
    let statuses = [];
    if (/^[0-9a-f]{40}$/.test(String(pr?.headRefOid ?? ''))) {
      const sr = await exec('gh', ['api', `repos/${slug}/commits/${pr.headRefOid}/statuses`], o);
      if (sr.code === 0) {
        try { statuses = JSON.parse(sr.stdout); } catch { statuses = []; }
      }
    }
    pr.canonApproved = approvedAtHead(pr.headRefOid, pr.comments, statuses, this.approvalLogins);
    const all = this.load();
    if (all === null) return { ok: false, kind: 'refuse', reason: 'attempt ledger unreadable (fail closed)' };
    const key = `${slug}#${pr.number}`;
    const d = decide(pr, all[key] ?? [], { requireLabels, maxAttempts: this.maxAttempts });
    if (d.ok) this.pending.set(jobId, { key, head: d.head, sig: d.sig });
    return d;
  }
  /** The attempt counts the moment the job ends, whatever its outcome. The signature stored is the failing set we STARTED from; the next gate compares it with what still fails. */
  record(jobId) {
    const p = this.pending.get(jobId);
    if (!p) return;
    this.pending.delete(jobId);
    const all = this.load() ?? {};
    (all[p.key] ??= []).push({ head: p.head, sig: p.sig, at: this.now() });
    mkdirSync(this.dir, { recursive: true });
    writeFileSync(this.file(), JSON.stringify(all));
  }
}
