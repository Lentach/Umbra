import { BOX_MEDIA_TTL_MS, BOX_MSG_TTL_MS } from './box.constants';

const HOUR_MS = 60 * 60 * 1000;
const DAY_MS = 24 * HOUR_MS;

/**
 * What the box stores of a time, and how coarsely (audit 2026-12-14 F3/F4).
 * Every stored instant is rounded to a UTC bucket, so the tables, the
 * database and its backups cannot group one send's fan-out, or tell when a
 * device last connected, finer than the bucket. Rounding always goes in the
 * direction that never shortens a lifetime or delays a reaper's deadline
 * past what it was promised.
 *
 * - message `createdAt`: the UTC day; `expiresAt`: midnight 31 days on, so a
 *   message lives 30 to 31 days (never less than the 30 of decision 8).
 *   Order inside a queue is `box_msgs.seq`, never a time.
 * - media `expiresAt`: midnight 15 days after the upload day, so a medium
 *   lives 14 to 15 days.
 * - `claimBy`: the next full UTC hour after 24 h, so a never-subscribed
 *   queue lives 24 to 25 h.
 * - `touchedDay`: the Monday of the subscribe's UTC week.
 */
function floorTo(ms: number, bucket: number): number {
  return Math.floor(ms / bucket) * bucket;
}

/** Midnight UTC of the day `nowMs` falls on. */
export function boxDayStart(nowMs: number): Date {
  return new Date(floorTo(nowMs, DAY_MS));
}

/** A message's `expiresAt`: midnight UTC, 31 days after its day. */
export function boxMsgExpiry(nowMs: number): Date {
  return new Date(floorTo(nowMs, DAY_MS) + BOX_MSG_TTL_MS + DAY_MS);
}

/** A medium's `expiresAt`: midnight UTC, 15 days after its upload day. */
export function boxMediaExpiry(nowMs: number): Date {
  return new Date(floorTo(nowMs, DAY_MS) + BOX_MEDIA_TTL_MS + DAY_MS);
}

/**
 * The UTC day a medium was charged on, from its `expiresAt` (the row keeps
 * no creation time): the inverse of `boxMediaExpiry`.
 */
export function boxMediaChargeDay(expiresAt: Date): Date {
  return new Date(expiresAt.getTime() - BOX_MEDIA_TTL_MS - DAY_MS);
}

/** A queue's `claimBy`: the first full UTC hour at or after `ttlMs` from now. */
export function boxClaimBy(nowMs: number, ttlMs: number): Date {
  return new Date(Math.ceil((nowMs + ttlMs) / HOUR_MS) * HOUR_MS);
}

/** The Monday (UTC) of the week `nowMs` falls on, as `YYYY-MM-DD`. */
export function boxWeekStart(nowMs: number): string {
  const day = new Date(floorTo(nowMs, DAY_MS));
  const sinceMonday = (day.getUTCDay() + 6) % 7;
  day.setUTCDate(day.getUTCDate() - sinceMonday);
  return day.toISOString().slice(0, 10);
}
