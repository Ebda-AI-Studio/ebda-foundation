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
  ['unproven App adapter', f => { f.policy.app = { id: 123 }; }],
  ['reviewer names instead of immutable IDs', f => { f.policy.nativeReviewerIds = ['review-user']; }],
  ['fork head', f => { f.pull.head.repo = { node_id: 'R_FORK' }; }],
  ['non-default base', f => { f.pull.base.ref = 'feature'; }],
  ['wrong head', f => { f.pull.head.sha = 'd'.repeat(40); }],
  ['moving head', f => { let read = 0; f.github.pullRequest = async () =>
    read++ ? { ...f.pull, head: { ...f.pull.head, sha: 'd'.repeat(40) } } : f.pull; }],
  ['moving default branch tip', f => { let read = 0; f.github.branchTip = async () => read++ ? 'd'.repeat(40) : tip; }],
  ['unavailable policy API', f => { f.github.fileAtCommit = async () => { throw Error('unavailable'); }; }]
]) test(name + ' fails closed', async () => {
  const f = fixture();
  mutate(f);
  assert.equal((await loadProtectedProvenancePolicy(f.github, target)).ok, false);
});
