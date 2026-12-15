import {
  BOX_MEDIA_DAILY_BUDGET_BYTES,
  BOX_UNKNOWN_SID_BUDGET_ENTRIES,
} from './box.constants';
import { UnknownSidBudget } from './box-unknown-sid-budget';

const MIB = 1024 * 1024;

describe('UnknownSidBudget', () => {
  it('refuses a sid past the daily budget exactly like a live queue and charges nothing for the refusal', () => {
    const budget = new UnknownSidBudget();
    for (let i = 0; i < 32; i++)
      expect(budget.charge('a', 32 * MIB)).toBe(true);
    expect(budget.charge('a', 4096)).toBe(false);
    // Another sid has its own budget.
    expect(budget.charge('b', 32 * MIB)).toBe(true);
    // A refused charge took nothing: giving a stored one back makes room.
    budget.refund('a', 4096);
    expect(budget.charge('a', 4096)).toBe(true);
    expect(BOX_MEDIA_DAILY_BUDGET_BYTES).toBe(32 * 32 * MIB);
  });

  it('keeps enforcing a sid charged after the table filled: the oldest sid makes room, not the new one', () => {
    // Review 2026-12-14: letting an untracked sid through on every call made
    // its budget unenforced, and 201-past-1-GiB told a dead sid from a live
    // queue again once 100 000 sids were tracked.
    const budget = new UnknownSidBudget();
    for (let i = 0; i < BOX_UNKNOWN_SID_BUDGET_ENTRIES; i++) {
      budget.charge(`filler${i}`, 4096);
    }
    expect(budget.charge('late', BOX_MEDIA_DAILY_BUDGET_BYTES)).toBe(true);
    expect(budget.charge('late', 4096)).toBe(false);
    // The oldest filler was evicted and starts afresh.
    expect(budget.charge('filler0', BOX_MEDIA_DAILY_BUDGET_BYTES)).toBe(true);
  });

  it('starts every sid afresh at the daily reset, and a refund never reaches into the new day', () => {
    const budget = new UnknownSidBudget();
    expect(budget.charge('a', BOX_MEDIA_DAILY_BUDGET_BYTES)).toBe(true);
    expect(budget.charge('a', 4096)).toBe(false);
    budget.reset();
    budget.refund('a', BOX_MEDIA_DAILY_BUDGET_BYTES);
    expect(budget.charge('a', BOX_MEDIA_DAILY_BUDGET_BYTES)).toBe(true);
    expect(budget.charge('a', 4096)).toBe(false);
  });
});
