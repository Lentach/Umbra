import {
  boxClaimBy,
  boxMediaChargeDay,
  boxMediaExpiry,
  boxMsgExpiry,
  boxWeekStart,
} from './box-time';

const at = (iso: string): number => Date.parse(iso);

describe('box-time', () => {
  it.each([
    ['a Monday', '2026-12-14T00:00:00Z', '2026-12-14'],
    ['a Wednesday', '2026-12-16T13:45:10Z', '2026-12-14'],
    ['the Sunday before it', '2026-12-13T23:59:59Z', '2026-12-07'],
    ['a year boundary', '2027-01-01T10:00:00Z', '2026-12-28'],
  ])('puts %s in the week of its Monday', (_name, instant, monday) => {
    expect(boxWeekStart(at(instant))).toBe(monday);
  });

  it('reads a medium’s charge day back from its expiry, whatever the time of day it was uploaded', () => {
    for (const iso of ['2026-12-14T00:00:01Z', '2026-12-14T23:59:59Z']) {
      const expiry = boxMediaExpiry(at(iso));
      expect(boxMediaChargeDay(expiry).toISOString()).toBe(
        '2026-12-14T00:00:00.000Z',
      );
    }
  });

  it('never shortens a lifetime: a message keeps at least 30 days, a medium 14, a claim 24 h', () => {
    const now = at('2026-12-14T23:59:59Z');
    const day = 24 * 60 * 60 * 1000;
    expect(boxMsgExpiry(now).getTime() - now).toBeGreaterThanOrEqual(30 * day);
    expect(boxMediaExpiry(now).getTime() - now).toBeGreaterThanOrEqual(
      14 * day,
    );
    expect(boxClaimBy(now, day).getTime() - now).toBeGreaterThanOrEqual(day);
    expect(boxClaimBy(at('2026-12-14T10:00:00Z'), day).toISOString()).toBe(
      '2026-12-15T10:00:00.000Z',
    );
  });
});
