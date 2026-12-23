import { describe, expect, it } from 'vitest';
import { releasableLength } from './sentence-stream';

const shown = (t: string): string => t.slice(0, releasableLength(t));

describe('releasableLength: only whole sentences leave the stream', () => {
  it('holds the sentence still being written', () => {
    expect(shown('الشحن متاح. والسعر')).toBe('الشحن متاح.');
    expect(shown('الشحن متاح.')).toBe('');
  });
  it('knows both question marks', () => {
    expect(shown('عايز تعرف حاجة؟ قولي')).toBe('عايز تعرف حاجة؟');
    expect(shown('Need more? Ask')).toBe('Need more?');
  });
  it('never cuts an amount, an order number or a link', () => {
    expect(shown('السعر 3.')).toBe('');
    expect(shown('السعر 3.5 جنيه')).toBe('');
    expect(shown('الأوردر #10.2 وصل')).toBe('');
    expect(shown('Open https://ebda.app/a.b/c?d=1')).toBe('');
    expect(shown('Read [the guide. here](https://ebda.app/x')).toBe('');
  });
  it('waits for a marker or a quoted label to close', () => {
    expect(shown('Open [[cap:store. ')).toBe('');
    expect(shown('دوس «حفظ. ')).toBe('');
    expect(shown('Press "Save. ')).toBe('');
  });
  it('a list line is one unit and a numbered list is held to its end', () => {
    expect(shown('Steps:\n1. Open it. Then save.\n2. ')).toBe('Steps:\n');
    expect(shown('Steps:\n1. Open it.\n2. Save it.\n')).toBe('Steps:\n');
    expect(shown('Steps:\n1. Open it.\n2. Save it.\nDone now. x')).toBe('Steps:\n1. Open it.\n2. Save it.\nDone now.');
    expect(shown('- Open it. ')).toBe('');
    expect(shown('- Open it. Save.\n')).toBe('- Open it. Save.\n');
  });
});
