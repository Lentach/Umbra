import {
  BOX_MEDIA_DAILY_BUDGET_BYTES,
  BOX_UNKNOWN_SID_BUDGET_ENTRIES,
} from './box.constants';

/**
 * The daily media budget of a sid that names NO queue (audit 2026-12-14 F2).
 * An upload to an unknown or deleted sid is stored like a live one, so
 * upload-then-fetch cannot tell a dead queue from a live one. A live normal
 * queue keeps its budget in `box_queues."mediaBytesToday"`; a dead sid has
 * no row, so its budget lives here — bytes charged today per sid — and it
 * answers `429 quota_exceeded` past `BOX_MEDIA_DAILY_BUDGET_BYTES` exactly
 * like a live queue.
 *
 * In memory ON PURPOSE, never in a table: a row per dead sid would put "someone
 * still uploads to the queue a block deleted" into the nightly backups. It is
 * emptied at 00:00 UTC with the queues' budgets, and a restart empties it
 * too (at most one extra day's budget for a dead sid). The key is the sid's
 * base64url text and is never logged.
 *
 * Bounded: at most `BOX_UNKNOWN_SID_BUDGET_ENTRIES` sids are tracked; a
 * further fresh sid evicts the OLDEST tracked one (a `Map` keeps insertion
 * order), so every tracked sid keeps its budget enforced. An evicted sid
 * starts a fresh budget, which a flood of 100 000 other sids costs, and the
 * open band of the global ceiling bounds the bytes either way.
 * Node runs each call to completion, so a check and its charge never
 * interleave with another upload's.
 */
export class UnknownSidBudget {
  private readonly spent = new Map<string, number>();

  /** True when `bytes` fit today's budget of `key` (and are now charged). */
  charge(key: string, bytes: number): boolean {
    const before = this.spent.get(key);
    if (before === undefined) {
      if (bytes > BOX_MEDIA_DAILY_BUDGET_BYTES) return false;
      if (this.spent.size >= BOX_UNKNOWN_SID_BUDGET_ENTRIES) {
        const oldest = this.spent.keys().next();
        if (!oldest.done) this.spent.delete(oldest.value);
      }
      this.spent.set(key, bytes);
      return true;
    }
    if (before + bytes > BOX_MEDIA_DAILY_BUDGET_BYTES) return false;
    this.spent.set(key, before + bytes);
    return true;
  }

  /**
   * Gives bytes back (an upload that stored nothing). Never below zero, and
   * a key the daily reset removed stays removed.
   */
  refund(key: string, bytes: number): void {
    const before = this.spent.get(key);
    if (before === undefined) return;
    if (before > bytes) this.spent.set(key, before - bytes);
    else this.spent.delete(key);
  }

  /** The budget restarts at 00:00 UTC. */
  reset(): void {
    this.spent.clear();
  }
}
