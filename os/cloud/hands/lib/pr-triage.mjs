// Which open PRs may become a paid repair (Ruling HANDS-REPAIR-1), decided BEFORE anything is spent. One pure function, used by the brain (pr-shepherd
// raises the jobs), by the hands (waste-guard.mjs re-checks the live PR) and by `run-batch.mjs --dry-run --open-prs` (the read-only rehearsal), so the
// three can never disagree. Worker-compatible ESM: no node: imports.
//
// A PR becomes a job only when ALL hold: same-repo branch, opened by an approval login (never a bot, a fork or a stranger: the Mac runs as Ahmad, ruling
// 4b-5), not a draft, not on hold, not in the merge queue, approved by an approval login at its EXACT head (any later commit, the hands' own included,
// needs a new approval: who wrote a commit cannot be read from its message or author), and broken in a way an edit can repair: a conflict, or a
// check that really FAILED. A cancelled check needs a re-run and a label / verdict check needs a person: neither is ever worth a Claude run.
// Money, sign-in, deletion, deploy config and production data are named in `touches`: such a PR waits for Ahmad's own answer.

const REVIEW_CONTEXT = 'controller/review';
/** GitHub lists at most 100 files in one page of the query; a longer PR is not fully known and not a targeted repair. */
export const MAX_PR_FILES = 100;

/** Checks no code edit may turn green: a person's label, a review verdict, a ratchet the repair would have to loosen, or a summary of other checks. */
export const UNREPAIRABLE_CHECKS = /\blabel\b|^AI review|^controller\/|^Merge queue gate$|^PR body|baselines?$|baseline[- ]shrink|^Notify|^blast-radius$|^CodeQL$|leaked secrets|migrations? \(/i;

const FAILED = new Set(['FAILURE', 'ERROR', 'TIMED_OUT']);
const ENDED_WITHOUT_VERDICT = new Set(['CANCELLED', 'ACTION_REQUIRED', 'STARTUP_FAILURE', 'STALE']);

const WORDS = [
  ['money', /^(money|pay|payments?|paid|payouts?|paymob|kashier|fawry|instapay|stripe|checkout|carts?|refunds?|billing|bills?|invoices?|prices?|pricing|tax|taxes|vat|ledgers?|journals?|wallets?|coupons?|discounts?|loyalty|commissions?|affiliates?|subscriptions?|settlements?|orders?|books|cod|fees?|piasters?)$/],
  ['auth', /^(auth|oauth|oidc|login|logout|signin|signup|sso|sessions?|passwords?|passkeys?|otp|totp|mfa|2fa|jwt|tokens?|permissions?|roles?|rbac|rls|csrf|cors|csp|accounts?|impersonat\w*|lockout|middleware|tenant|tenancy)$/],
  ['data-deletion', /^(delet\w*|erasure|erase|purges?|wipe|truncate|destroy)$/],
  ['deploy-config', /^(wrangler|deploy\w*|github|dockerfile|dns|domains?|env|secrets?|credentials?|husky|npmrc)$/],
  ['prod-data', /^(migrations?|prisma|schema|backfills?|seeds?|backups?)$/],
];
const LABELS = { risky: 'money', 'money-review-passed': 'money', 'needs-ahmad': 'needs-ahmad', 'deploy-change': 'deploy-config', 'destructive-migration': 'data-deletion' };

const wordsOf = (path) => String(path).replace(/([a-z0-9])([A-Z])/g, '$1 $2').toLowerCase().split(/[^a-z0-9]+/).filter(Boolean);

/** The areas a PR touches, from its changed paths and labels. Whole words only ("author" is not "auth"); prose (.md) outside .github is not an area. */
export function touchesOf(paths = [], labels = []) {
  const out = new Set();
  for (const l of labels) if (Object.hasOwn(LABELS, l)) out.add(LABELS[l]);
  for (const p of paths) {
    if (/\.mdx?$/i.test(p) && !p.startsWith('.github/')) continue;
    for (const w of wordsOf(p)) for (const [area, re] of WORDS) if (re.test(w)) out.add(area);
  }
  return [...out].sort();
}

/**
 * Is the head reviewed the way the merge gate counts it (os/ops/lib/drain_eligible.py `review_verdict`, merge-gate.sh D05-002)? `statuses` are the commit
 * statuses of the PR's EXACT head sha: [{ context, state, description, createdAt, creator:{login,type} }]. Only `controller/review` counts, only rows by an
 * approval login (everyone else neither approves nor rejects), the newest row decides (two in the same second: a non-success wins), and it must be a
 * success whose description names `session=<id>` (reviewer != author is checked by the gate at merge) and whose creator is a human account (`type`
 * User, never a Bot). A comment never approves anything: the gate retired `APPROVE @<sha>`. Unset logins, an unreadable row or a missing timestamp = false.
 */
export function reviewedAtHead(statuses, logins) {
  const ok = new Set((logins ?? []).map((l) => String(l).toLowerCase()).filter(Boolean));
  if (ok.size === 0 || !Array.isArray(statuses)) return false;
  const rows = statuses.filter((s) => s?.context === REVIEW_CONTEXT && ok.has(String(s?.creator?.login ?? '').toLowerCase()));
  if (rows.length === 0) return false;
  const at = (s) => Date.parse(String(s?.createdAt ?? ''));
  if (rows.some((s) => !Number.isFinite(at(s)))) return false;
  const isOk = (s) => String(s?.state ?? '').toLowerCase() === 'success';
  const newest = rows.reduce((a, b) => (at(b) > at(a) || (at(b) === at(a) && !isOk(b)) ? b : a));
  return isOk(newest) && /(^|\s)session=[^\s]/.test(String(newest.description ?? '')) && newest.creator?.type === 'User';
}

/** checks: [{ name, status?, conclusion?, state?, at? }]. Only the newest run of a name counts (a re-run leaves its cancelled predecessor behind). */
export function checkState(checks = [], skip = UNREPAIRABLE_CHECKS) {
  const newest = new Map();
  for (const c of checks) {
    const name = String(c?.name ?? c?.context ?? '?');
    const at = Date.parse(c?.at ?? c?.startedAt ?? '') || 0;
    if (!newest.has(name) || at >= newest.get(name).at) newest.set(name, { at, v: String(c?.conclusion || c?.state || c?.status || '').toUpperCase() });
  }
  const s = { failed: [], unrepairable: [], noVerdict: [], pending: [] };
  for (const [name, { v }] of newest) {
    if (FAILED.has(v)) (skip.test(name) ? s.unrepairable : s.failed).push(name);
    else if (ENDED_WITHOUT_VERDICT.has(v)) s.noVerdict.push(name);
    else if (!['SUCCESS', 'NEUTRAL', 'SKIPPED'].includes(v)) s.pending.push(name);
  }
  for (const k of Object.keys(s)) s[k].sort();
  return s;
}

/**
 * pr: { number, head, headSha, sameRepo, isDraft, inQueue, author:{login,bot}, labels:[name], files:[path], filesTotal, mergeable, checks, statuses (of the head: context, state, description, createdAt, creator:{login,type}) }
 * -> { job: true, state, touches, ask, failed } | { job: false, why, wait? }   (wait: the answer is not known yet, keep whatever is open)
 */
export function triagePr(pr, { logins = [] } = {}) {
  const no = (why, wait = false) => ({ job: false, why, ...(wait ? { wait } : {}) });
  const head = String(pr?.head ?? '');
  if (!pr || !Number.isInteger(pr.number) || !/^[0-9a-f]{40}$/.test(String(pr.headSha ?? '')) || !/^[\w][\w./-]{0,200}$/.test(head)) return no('its state could not be read');
  if (pr.sameRepo !== true) return no('it comes from a fork');
  if (pr.author?.bot !== false || !logins.some((l) => l.toLowerCase() === String(pr.author?.login ?? '').toLowerCase())) return no(`opened by ${pr.author?.login ?? 'an unknown account'}, not by an approval login`);
  if (pr.isDraft !== false) return no('it is a draft');
  if ((pr.labels ?? []).includes('hold')) return no('it has the label hold');
  if (pr.inQueue !== false) return no('it is in the merge queue', true);
  const c = checkState(pr.checks);
  let state;
  if (pr.mergeable === 'CONFLICTING') state = 'conflicting';
  else if (pr.mergeable !== 'MERGEABLE') return no('GitHub has not worked out yet whether it conflicts', true);
  else if (c.pending.length) return no(`${c.pending.length} check(s) still running`, true);
  else if (c.failed.length) state = 'failed-checks';
  else if (c.unrepairable.length) return no(`only a person can turn this green: ${c.unrepairable.join(', ')}`);
  else if (c.noVerdict.length) return no(`cancelled check(s) need a re-run, not a repair: ${c.noVerdict.slice(0, 3).join(', ')}`);
  else return no('nothing to repair');
  if (!reviewedAtHead(pr.statuses, logins)) return no(`${state === 'conflicting' ? 'conflict' : 'red'}, but nobody approved it at its head`);
  if (!Array.isArray(pr.files) || !pr.files.length || !(pr.filesTotal <= pr.files.length)) return no(`it changes ${pr.filesTotal ?? 'an unknown number of'} files: too large for a targeted repair`);
  const touches = touchesOf(pr.files, pr.labels);
  return { job: true, state, touches, ask: touches.length > 0, failed: state === 'failed-checks' ? c.failed : [] };
}
