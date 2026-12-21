// ONE-WAY-ALL-AGENTS-1222: the hands get the same shared rules block as every other agent, from an operator file.
import { mkdtemp, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';
import { loadConfig } from '../lib/config.mjs';
import { buildPrompt, loadRules, RULES_MAX, rulesSection } from '../lib/prompt.mjs';

const job = { finding: { kind: 'docs', key: 'k', title: 't', repo: 'o/r' } };

describe('shared rules section', () => {
  it('no rules -> the prompt has no rules section (unchanged behaviour)', () => {
    const p = buildPrompt(job, { test: ['t'] }, 'o/r', 'n0nce');
    expect(p).not.toContain("owner's standing rules");
    expect(rulesSection('')).toEqual([]);
    expect(rulesSection('   \n')).toEqual([]);
    expect(rulesSection(undefined)).toEqual([]);
  });

  it('rules sit after the finding fence and BEFORE the hands rules, which win', () => {
    const p = buildPrompt(job, { test: ['t'] }, 'o/r', 'n0nce', null, 'RULE-A: verify before asserting');
    const fenceEnd = p.indexOf('</finding-n0nce>');
    const rules = p.indexOf('RULE-A: verify before asserting');
    const hands = p.indexOf('\nRules:\n');
    expect(fenceEnd).toBeGreaterThan(-1);
    expect(rules).toBeGreaterThan(fenceEnd);
    expect(hands).toBeGreaterThan(rules);
    expect(p).toContain("The hands' own rules below win on any conflict");
  });

  it('is capped and stripped of invisible characters', () => {
    const big = 'x'.repeat(RULES_MAX + 500) + 'TAIL';
    const s = rulesSection(big).join('\n');
    expect(s).not.toContain('TAIL');
    expect(rulesSection('a\u202Eb\u200Bc').join('\n')).toContain('abc');
  });

  it('a configured rules file that is missing or empty is warned about, a good one and no file are not', async () => {
    const d = await mkdtemp(join(tmpdir(), 'hands-rules-'));
    await writeFile(join(d, 'empty.md'), ' \n');
    await writeFile(join(d, 'good.md'), 'RULE-C');
    const load = async (file) => {
      const warnings = [];
      const text = await loadRules(file, (m) => warnings.push(m));
      return [text.trim(), warnings.length];
    };
    expect(await load(join(d, 'absent.md'))).toEqual(['', 1]);
    expect(await load(join(d, 'empty.md'))).toEqual(['', 1]);
    expect(await load(join(d, 'good.md'))).toEqual(['RULE-C', 0]);
    expect(await load('')).toEqual(['', 0]);
  });

  it('the rules file comes only from HANDS_RULES_FILE, never from the config JSON', async () => {
    const d = await mkdtemp(join(tmpdir(), 'hands-rules-'));
    const f = join(d, 'rules.md');
    await writeFile(f, 'RULE-B');
    const fromEnv = await loadConfig({ HANDS_CONFIG_JSON: '{}', HANDS_RULES_FILE: f });
    expect(fromEnv.rulesFile).toBe(f);
    const fromJson = await loadConfig({ HANDS_CONFIG_JSON: JSON.stringify({ rulesFile: '/etc/passwd' }) });
    expect(fromJson.rulesFile).toBe('');
  });
});
