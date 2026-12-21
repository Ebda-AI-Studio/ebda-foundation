// What the real gh accepts, so a test cannot pass on a field that does not exist. `gh pr view --help`, gh 2.102.0 (2026-09-30), the version on the Mac.
export const GH_PR_FIELDS = new Set('additions assignees author autoMergeRequest baseRefName baseRefOid body changedFiles closed closedAt closingIssuesReferences comments commits createdAt deletions files fullDatabaseId headRefName headRefOid headRepository headRepositoryOwner id isCrossRepository isDraft labels latestReviews maintainerCanModify mergeCommit mergeStateStatus mergeable mergedAt mergedBy milestone number potentialMergeCommit projectCards projectItems reactionGroups reviewDecision reviewRequests reviews state statusCheckRollup title updatedAt url'.split(' '));

export const HEAD = 'a'.repeat(40);
const ok = (stdout) => ({ code: 0, stdout, stderr: '', timedOut: false });
const bad = (stderr) => ({ code: 1, stdout: '', stderr, timedOut: false });

/** A `controller/review` commit status as the gate counts it: success, by a human approval login, with a reviewer session. */
export function reviewStatus(x = {}) {
  return { context: 'controller/review', state: 'success', description: 'Opus review ok session=reviewer-1', createdAt: '2026-12-08T10:00:00Z', creator: { login: 'owner', type: 'User' }, ...x };
}

/** What `gh pr view --json` answers for an approved, red, ordinary PR. */
export function ghPr(x = {}) {
  const head = x.headRefOid ?? HEAD;
  return {
    number: 7, url: 'https://github.com/o/r/pull/7', headRefName: 'feat/x', headRefOid: head, isCrossRepository: false, isDraft: false, mergeable: 'MERGEABLE', author: { login: 'owner', is_bot: false }, labels: [],
    commits: [{ oid: head, messageHeadline: 'feat: x', messageBody: '' }], files: [{ path: 'src/a.ts' }], changedFiles: 1, updatedAt: '2026-12-08T10:00:00Z',
    statusCheckRollup: [{ name: 'unit', conclusion: 'FAILURE', startedAt: '2026-12-08T09:00:00Z', detailsUrl: 'https://github.com/o/r/actions/runs/1/job/2' }],
    ...x,
  };
}

/** A gh that behaves like gh: unknown --json field = exit 1. o: { pr, inQueue, statuses, log, openPrs } */
export function fakeGh(o = {}) {
  const calls = [];
  const exec = async (cmd, args) => {
    calls.push([cmd, ...args]);
    const json = args.includes('--json') ? args[args.indexOf('--json') + 1].split(',') : [];
    const unknown = args[0] === 'pr' ? json.find((f) => !GH_PR_FIELDS.has(f)) : undefined;
    if (unknown) return bad(`Unknown JSON field: "${unknown}"`);
    if (args[0] === 'pr' && args[1] === 'view') return o.pr === null ? bad('boom') : typeof o.pr === 'string' ? ok(o.pr) : ok(JSON.stringify(o.pr ?? ghPr()));
    if (args[0] === 'pr' && args[1] === 'list') return ok(JSON.stringify(o.openPrs ?? []));
    if (args[0] === 'api' && args[1] === 'graphql') {
      const q = typeof o.inQueue === 'function' ? o.inQueue() : o.inQueue; // a function answers one reading at a time (queued only AFTER the first)
      return q === 'error' ? bad('502') : ok(`${q ?? false}\n`);
    }
    if (args[0] === 'api') return o.statuses === 'error' ? bad('502') : ok(JSON.stringify(o.statuses ?? [reviewStatus()]));
    if (args[0] === 'run') return o.log === null ? bad('log not found') : ok(o.log ?? 'unit\tRun tests\t2026-12-08T09:01:00Z AssertionError: expected 1 to be 2\n');
    return bad(`unexpected gh ${args.join(' ')}`);
  };
  return { exec, calls };
}
