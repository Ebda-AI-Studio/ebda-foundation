// OS-FALLBACK-2: the hands on an API key run WITHOUT a dollar cap (Ahmad's ruling). The spend is still recorded and reported (`run-batch.mjs --status`,
// the brain), and these guards stop WASTE instead, never the whole day:
//   1. the live PR must pass the shared triage (lib/pr-triage.mjs) right before the money is spent: approved at its head, not held, queued or a draft,
//      broken in a way an edit can repair. GitHub's reviewDecision is NOT used: the owner account cannot approve its own PRs
//   2. every label the repo requires
//   3. at most 2 attempts per head sha, 4 per PR over all heads (each repair makes a new head, so a per-head cap alone never ends), $10 per PR
//   4. no-progress stop: when the checks failing now are the same ones the previous attempt started from, the PR is left alone
//   5. a lookup that fails or returns something unreadable refuses (fail closed)
// (One job at a time is run.mjs's sequential loop; the per-job time and spend ceiling is cfg.jobCapMin + --max-budget-usd, enforced in job.mjs.)
// State: <dir>/attempts.json, { "<repo>#<pr>": [{ head, sig, at, usd, result }] }. An attempt is written BEFORE Claude starts, charged the whole per-job
// budget, and corrected when the job ends: a Mac that dies mid-job has still used up the attempt. The decision core is pure (`decide`).
import { mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { readPr } from './pr-read.mjs';
import { triagePr } from './pr-triage.mjs';

export const MAX_ATTEMPTS_PER_HEAD = 2;
export const MAX_ATTEMPTS_PER_PR = 4;
export const MAX_USD_PER_PR = 10;

const usdOf = (history) => (history ?? []).reduce((a, x) => a + (Number.isFinite(x.usd) ? x.usd : 0), 0);

/** Pure. pr: { number, headSha, labels:[name] }; sig: the failing repairable checks ('' for a conflict); history: earlier attempts on this PR. */
export function decide(pr, sig, history = [], { requireLabels = [], maxAttempts = MAX_ATTEMPTS_PER_HEAD, maxPerPr = MAX_ATTEMPTS_PER_PR, maxUsd = MAX_USD_PER_PR } = {}) {
  const no = (reason) => ({ ok: false, kind: 'refuse', reason: `PR #${pr.number} ${reason}` });
  const missing = requireLabels.filter((l) => !(pr.labels ?? []).includes(l));
  if (missing.length) return no(`lacks required label(s): ${missing.join(', ')}`);
  const mine = history.filter((a) => a.head === pr.headSha);
  if (mine.length >= maxAttempts) return no(`head ${pr.headSha.slice(0, 7)} already had ${mine.length} attempts (max ${maxAttempts})`);
  if (history.length >= maxPerPr) return no(`already had ${history.length} attempts over all heads (max ${maxPerPr})`);
  if (usdOf(history) >= maxUsd) return no(`already cost $${usdOf(history).toFixed(2)} (max $${maxUsd})`);
  const last = history.at(-1);
  if (last?.sig && last.sig === sig) return no(`made no progress: the same check(s) still fail after the last attempt (${sig})`);
  return { ok: true, head: pr.headSha, sig };
}

export class WasteGuard {
  constructor({ dir, maxAttempts = MAX_ATTEMPTS_PER_HEAD, now = () => Date.now(), approvalLogins = [] }) {
    this.dir = dir;
    this.approvalLogins = approvalLogins;
    this.maxAttempts = maxAttempts;
    this.now = now;
    this.pending = new Map(); // job id -> { key, head, sig, row? }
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
  /** exec: the hands exec leaf; o: its options (env with the gh token). On ok: { ok, head, sig, pr, triage }; the attempt is pending until record(). */
  async gate(jobId, slug, ref, exec, o, requireLabels = []) {
    const refuse = (reason) => ({ ok: false, kind: 'refuse', reason });
    const { pr, error } = await readPr(exec, slug, ref, o);
    if (error) return refuse(error);
    const triage = triagePr(pr, { logins: this.approvalLogins });
    if (!triage.job) return { ok: false, kind: triage.wait ? 'requeue' : 'refuse', reason: `PR #${pr.number}: ${triage.why}` };
    const all = this.load();
    if (all === null) return refuse('attempt ledger unreadable (fail closed)');
    const key = `${slug}#${pr.number}`;
    const d = decide(pr, triage.failed.join('|'), all[key], { requireLabels, maxAttempts: this.maxAttempts });
    if (!d.ok) return d;
    this.pending.set(jobId, { key, head: d.head, sig: d.sig });
    return { ...d, pr, triage };
  }
  /**
   * The last look before a push (constitution rule 6, M04: never push to a PR that is in the merge queue). The gate above ran before a clone, an install and a
   * Claude run of up to 45 minutes; in that time the PR may have been queued at the very head that was approved (the head does not move, so a plain
   * fast-forward push would still succeed and eject it). Reads the PR again: refuses unless it is readable, `inQueue === false` (unknown = queued) and the
   * head is still exactly `expectedHead`. -> { ok: true } | { ok: false, reason }
   */
  async recheck(slug, ref, exec, o, expectedHead) {
    const { pr, error } = await readPr(exec, slug, ref, o);
    if (error) return { ok: false, reason: `PR re-read before the push failed (${error})` };
    if (pr.inQueue !== false) return { ok: false, reason: `PR #${pr.number} is in the merge queue (or the queue could not be read) at the push` };
    if (pr.headSha !== expectedHead) return { ok: false, reason: `PR #${pr.number} head moved to ${String(pr.headSha).slice(0, 12)} before the push` };
    return { ok: true };
  }
  write(p, fields) {
    const all = this.load();
    if (all === null) throw new Error('attempt ledger unreadable');
    const list = (all[p.key] ??= []);
    if (p.row === undefined) p.row = list.push({ head: p.head, sig: p.sig, at: this.now() }) - 1;
    Object.assign(list[p.row], fields);
    mkdirSync(this.dir, { recursive: true });
    writeFileSync(`${this.file()}.tmp`, JSON.stringify(all));
    renameSync(`${this.file()}.tmp`, this.file());
  }
  /** Right before Claude starts. Throws when the ledger cannot be written: an attempt nobody can count must not be paid for. */
  begin(jobId, budgetUsd) {
    const p = this.pending.get(jobId);
    if (p) this.write(p, { usd: budgetUsd ?? 0, result: 'started, not finished' });
  }
  /** The attempt counts the moment the job ends, whatever its outcome. */
  record(jobId, fields = {}) {
    const p = this.pending.get(jobId);
    if (!p) return;
    this.pending.delete(jobId);
    this.write(p, fields);
  }
}

/** `run-batch.mjs --status`: the spend in total and per PR, newest first. days: [[yyyy-mm-dd, usd, jobs]] from the spend ledger. */
export function statusLines(attempts, days, today = new Date().toISOString().slice(0, 10)) {
  if (attempts === null) return ['hands spend: the attempt ledger is unreadable, so the hands refuse every PR until it is repaired'];
  const total = days.reduce((a, d) => a + d[1], 0);
  const jobs = days.reduce((a, d) => a + d[2], 0);
  const prs = Object.entries(attempts).filter(([, h]) => h.length).map(([k, h]) => ({ k, n: h.length, usd: usdOf(h), last: h.at(-1) })).sort((a, b) => b.last.at - a.last.at);
  return [
    `hands spend: $${total.toFixed(2)} in total over ${jobs} job(s), $${(days.find((d) => d[0] === today)?.[1] ?? 0).toFixed(2)} today (UTC)`,
    ...prs.slice(0, 10).map((p) => `  ${p.k}: $${p.usd.toFixed(2)}, ${p.n} of ${MAX_ATTEMPTS_PER_PR} attempts, last: ${p.last.result ?? 'unknown'}`),
    ...(prs.length > 10 ? [`  and ${prs.length - 10} more PR(s)`] : []),
  ];
}
