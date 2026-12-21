import test from 'node:test';
import assert from 'node:assert/strict';
import { loadProtectedProvenancePolicy } from '../ops/protected-provenance-policy.mjs';

const repository = 'Ebda-AI-Studio/ebda-store';
const target = { repository, pr: 1567, head: 'a'.repeat(40) };
const tip = 'b'.repeat(40);

function fixture() {
  const repo = { full_name: repository, node_id: 'R_TEST', default_branch: 'main' };
  const pull = { number: 1567, state: 'open', draft: false,
    base: { ref: 'main', repo }, head: { sha: target.head, repo } };
  const policy = { repository, repositoryId: repo.node_id, nativeReviewerIds: ['U_REVIEWER'] };
  const github = { repository: async () => repo, pullRequest: async () => pull,
    branchTip: async () => tip, fileAtCommit: async () => JSON.stringify(policy) };
  return { github, repo, pull, policy };
}

test('loads only the fixed policy file at the API-observed immutable default branch tip', async () => {
  const { github, policy } = fixture();
  const calls = [];
  github.fileAtCommit = async (...args) => { calls.push(args); return JSON.stringify(policy); };
  const loaded = await loadProtectedProvenancePolicy(github, target);
  assert.deepEqual(calls, [[repository, '.github/protected-review-provenance.json', tip]]);
  assert.deepEqual(loaded, { ok: true, policy, baseCommit: tip });
});
for (const [name, mutate] of [
  ['missing opt-in', f => { f.github.fileAtCommit = async () => null; }],
  ['malformed policy', f => { f.github.fileAtCommit = async () => 'xxx'; }],
  ['incorrect repository ID', f => { f.policy.repositoryId = 'R_MISMATCH'; }],
  ['unknown App config key', f => { f.policy.app = { id: 123 }; }],
  ['numeric-string bot ID', f => { f.policy.codexReviewerBotId = '123'; }],
  ['null bot ID', f => { f.policy.codexReviewerBotId = null; }],
  ['unsafe bot ID', f => { f.policy.codexReviewerBotId = Number.MAX_SAFE_INTEGER + 1; }],
  ['zero bot ID', f => { f.policy.codexReviewerBotId = 0; }],
  ['decimal bot ID', f => { f.policy.codexReviewerBotId = 1.5; }],
  ['no reviewer types configured', f => { f.policy.nativeReviewerIds = []; }],
  ['duplicate native reviewer ID', f => { f.policy.nativeReviewerIds.push('U_REVIEWER'); }],
  ['duplicate bot keys in JSON', f => { f.github.fileAtCommit = async () =>
    `{"codexReviewerBotId":1,"codexReviewerBotId":2,${JSON.stringify(f.policy).slice(1)}`; }],
  ['duplicate escaped key alias', f => { f.github.fileAtCommit = async () =>
    `{"repositoryI\\u0064":"wrong",${JSON.stringify(f.policy).slice(1)}`; }],
  ['reviewer names instead of immutable IDs', f => { f.policy.nativeReviewerIds = ['review-user']; }],
  ['fork head', f => { f.pull.head.repo = { node_id: 'R_FORK' }; }],
  ['non-default base', f => { f.pull.base.ref = 'feature'; }],
  ['wrong head', f => { f.pull.head.sha = 'd'.repeat(40); }],
  ['moving head', f => { let read = 0; f.github.pullRequest = async () =>
    read++ ? { ...f.pull, head: { ...f.pull.head, sha: 'd'.repeat(40) } } : f.pull; }],
  ['moving default branch tip', f => { let read = 0; f.github.branchTip = async () => read++ ? 'd'.repeat(40) : tip; }],
  ['unavailable policy API', f => { f.github.fileAtCommit = async () => { throw Error('unavailable'); }; }],
  ['empty builder bot list', f => { f.policy.builderBotIds = []; }],
  ['builder bot login instead of numeric ID', f => { f.policy.builderBotIds = ['ebda-builder']; }],
  ['numeric-string builder bot ID', f => { f.policy.builderBotIds = ['371848857']; }],
  ['zero builder bot ID', f => { f.policy.builderBotIds = [0]; }],
  ['duplicate builder bot ID', f => { f.policy.builderBotIds = [7, 7]; }],
  ['more than four builder bots', f => { f.policy.builderBotIds = [1, 2, 3, 4, 5]; }],
  ['builder bot is also the review bot', f => { f.policy.codexReviewerBotId = 7; f.policy.builderBotIds = [7]; }],
  ['builder bots with no native human reviewer', f => {
    f.policy.nativeReviewerIds = []; f.policy.codexReviewerBotId = 9; f.policy.builderBotIds = [7]; }],
  ['builder bots as an object', f => { f.policy.builderBotIds = { id: 7 }; }]
]) test(name + ' fails closed', async () => {
  const f = fixture();
  mutate(f);
  assert.equal((await loadProtectedProvenancePolicy(f.github, target)).ok, false);
});

test('accepts pinned numeric builder bots beside a native human reviewer (NO-AI-MERGE-1221)', async () => {
  const { github, policy } = fixture();
  policy.builderBotIds = [371848857];
  policy.codexReviewerBotId = 123;
  assert.deepEqual(await loadProtectedProvenancePolicy(github, target), { ok: true, policy, baseCommit: tip });
});

for (const ids of [[], ['U_REVIEWER']]) test('accepts optional bot with ' + ids.length + ' native reviewers', async () => {
  const { github, policy } = fixture();
  policy.nativeReviewerIds = ids;
  policy.codexReviewerBotId = 123;
  assert.deepEqual(await loadProtectedProvenancePolicy(github, target), {
    ok: true, policy, baseCommit: tip
  });
});
