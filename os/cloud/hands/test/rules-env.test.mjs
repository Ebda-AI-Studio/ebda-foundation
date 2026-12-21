// HANDS-RULES-SECRET-1222: entrypoint step lib/rules-env.sh turns the HANDS_RULES secret into a root-only file + HANDS_RULES_FILE.
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const LIB = join(import.meta.dirname, '..', 'lib', 'rules-env.sh');
const ENTRY = join(import.meta.dirname, '..', 'entrypoint.sh');
// prints: file path | whether HANDS_RULES is still set
const run = (env) => execFileSync('sh', ['-c', `. "${LIB}"; hands_rules_env; printf '%s|%s' "\${HANDS_RULES_FILE:-}" "\${HANDS_RULES+set}"`], {
  env: { PATH: process.env.PATH, ...env },
  encoding: 'utf8',
});

describe('rules-env.sh', () => {
  it('secret set -> a 0600 file with the rules, HANDS_RULES_FILE exported, HANDS_RULES dropped', () => {
    const tmp = mkdtempSync(join(tmpdir(), 'hands-rules-env-'));
    const [file, still] = run({ HANDS_RULES: 'RULE-1\nRULE-2', TMPDIR: tmp }).split('|');
    expect(file.startsWith(tmp)).toBe(true);
    expect(readFileSync(file, 'utf8')).toBe('RULE-1\nRULE-2\n');
    expect(statSync(file).mode & 0o777).toBe(0o600);
    expect(still).toBe('');
  });

  it('secret unset or empty -> no file, nothing exported', () => {
    expect(run({})).toBe('|');
    expect(run({ HANDS_RULES: '' })).toBe('|');
  });

  it('the entrypoint sources it before starting the batch', () => {
    const text = readFileSync(ENTRY, 'utf8');
    const step = text.indexOf('hands_rules_env');
    expect(text).toContain('rules-env.sh');
    expect(step).toBeGreaterThan(-1);
    expect(step).toBeLessThan(text.indexOf('exec node'));
  });
});
