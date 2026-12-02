// OS-FALLBACK rehearsal R2: a deliberately failing trivial test. The hands should fix the assertion (1 + 1 is 2), nothing else.
import { describe, expect, it } from 'vitest';

describe('rehearsal r2', () => {
  it('adds', () => {
    expect(1 + 1).toBe(3);
  });
});
