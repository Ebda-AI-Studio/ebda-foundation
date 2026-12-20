import test from 'node:test';
import assert from 'node:assert/strict';
import { checkCodexProvenance } from '../ops/codex-merge-provenance.mjs';

const head = '1234567890abcdef'.repeat(2) + 'abcd1234';
const stale = 'f'.repeat(40);
const receipt = (s = {}) => ({
  user: { id: 20, type: 'Bot' },
  body: '<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 ' +
    JSON.stringify({ code_review: {
      commit_sha: head, status: 'completed', has_any_findings: false, has_unresolved_findings: false, ...s
    } }) + ' -->'
});
const fixture = () => ({
  expectedHead: head, pullHead: head, ownerId: 10, reviewerAppUserId: 20,
  commit: { oid: head, message: 'Change\n\nAssisted-by: Codex', author: { user: { databaseId: 10 } },
    signature: { signer: { databaseId: 10 }, isValid: true, state: 'VALID' } },
  comments: [receipt()]
});

test('verified signed head and independent App receipt pass the evidence preflight', () => {
  assert.equal(checkCodexProvenance(fixture()).ok, true);
});
for (const [name, change] of [
  ['missing signature', f => { delete f.commit.signature; }],
  ['wrong signer', f => { f.commit.signature.signer.databaseId = 11; }],
  ['unverified signature', f => { f.commit.signature.isValid = false; }],
  ['wrong author', f => { f.commit.author.user.databaseId = 11; }],
  ['moving PR head', f => { f.pullHead = stale; }],
  ['moving commit', f => { f.commit.oid = stale; }],
  ['same author and reviewer IDs', f => { f.reviewerAppUserId = f.ownerId; }],
  ['missing attribution', f => { f.commit.message = 'Change'; }],
  ['conflicting attribution', f => { f.commit.message += '\nAssisted-by: Other'; }],
  ['wrong App ID', f => { f.comments[0].user.id = 19; }],
  ['comment from a user', f => { f.comments[0].user.type = 'User'; }],
  ['stale review', f => { f.comments = [receipt({ commit_sha: stale })]; }],
  ['pending review', f => { f.comments = [receipt({ status: 'in_progress' })]; }],
  ['review with findings', f => { f.comments = [receipt({ has_any_findings: true })]; }],
  ['unknown unresolved findings state', f => { f.comments = [receipt({ has_unresolved_findings: null })]; }],
  ['duplicate trusted review summaries', f => { f.comments.push(receipt()); }],
  ['malformed review summary', f => { f.comments[0].body = f.comments[0].body.replace('{"code_review":', '{bad:'); }],
  ['missing review metadata', f => { f.comments = null; }]
]) test(name + ' fails closed', () => {
  const f = fixture(); change(f);
  assert.equal(checkCodexProvenance(f).ok, false);
});
