import { describe, expect, it } from 'vitest';
// @ts-expect-error plain .mjs without types
import { checkStartup, judgeStartup, main, parseStartupMs } from '../ops/worker-startup-check.mjs';

const OUT = (ms: string) => `Total Upload: 6000 KiB / gzip: 1500 KiB\nWorker Startup Time: ${ms} ms\nUploaded api (5.1 sec)\n`;

describe('parseStartupMs', () => {
  it('reads the number from wrangler deploy output', () => {
    expect(parseStartupMs(OUT('288'))).toBe(288);
    expect(parseStartupMs(OUT('88.5'))).toBe(88.5);
  });
  it('takes the last number when several workers print one, and null when there is none', () => {
    expect(parseStartupMs(`${OUT('100')}${OUT('320')}`)).toBe(320);
    expect(parseStartupMs('Uploaded api (5.1 sec)')).toBeNull();
    expect(parseStartupMs(undefined)).toBeNull();
  });
});

describe('judgeStartup thresholds (STARTUP-REAL-NUMBER-1221: warn 400, fail 600)', () => {
  it.each([
    [288, 'ok'],
    [399.9, 'ok'],
    [400, 'warn'],
    [599, 'warn'],
    [600, 'fail'],
    [900, 'fail'],
    [null, 'missing'],
  ])('%s ms is %s', (ms, state) => expect(judgeStartup(ms)).toBe(state));
});

describe('checkStartup and main', () => {
  it('ok and warn pass, fail stops, and no number is a failure (zero is never green)', () => {
    expect(checkStartup(OUT('288')).exit).toBe(0);
    expect(checkStartup(OUT('450')).exit).toBe(0);
    expect(checkStartup(OUT('450')).state).toBe('warn');
    expect(checkStartup(OUT('700')).exit).toBe(1);
    expect(checkStartup('nothing here').exit).toBe(1);
    expect(checkStartup('nothing here', { allowMissing: true }).exit).toBe(0);
  });
  it('the line names the app and the number', () => {
    expect(checkStartup(OUT('288'), { app: 'api' }).line).toContain('api: 288 ms');
  });
  it('main reads stdin, honours --warn/--fail, and rejects bad thresholds', () => {
    expect(main(['--app', 'api'], () => OUT('288'))).toBe(0);
    expect(main(['--fail', '200'], () => OUT('288'))).toBe(1);
    expect(main(['--warn', '700', '--fail', '600'], () => OUT('288'))).toBe(2);
  });
});
