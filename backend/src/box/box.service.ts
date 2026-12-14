import { Inject, Injectable } from '@nestjs/common';
import { randomBytes } from 'crypto';
import { DataSource } from 'typeorm';
import {
  BOX_IDLE_REAP_DAYS,
  BOX_MEDIA_DAILY_BUDGET_BYTES,
  BOX_MEDIA_LADDER,
  BOX_NID_BYTES,
  BOX_NORMAL_QUEUE_CAP,
  BOX_PROBATION_DAYS,
  BOX_REQUEST_QUEUE_CAP,
  BOX_RID_BYTES,
  BOX_SID_BYTES,
  BOX_MSG_ID_BYTES,
  BOX_TOUCH_BUCKET_SLACK_DAYS,
  BOX_UNCLAIMED_TTL_MS,
} from './box.constants';
import {
  boxClaimBy,
  boxDayStart,
  boxMediaChargeDay,
  boxMsgExpiry,
  boxWeekStart,
} from './box-time';
import { UnknownSidBudget } from './box-unknown-sid-budget';
import type { NotifierPlatform, QueueKind } from './box-wire';

export interface QueueAddress {
  rid: Buffer;
  sid: Buffer;
  nid: Buffer;
}

export type EnqueueResult =
  | { result: 'stored'; rid: Buffer; nid: Buffer }
  | { result: 'full' }
  /** The global message ceiling is reached (decision 30); nothing was stored. */
  | { result: 'over_ceiling' }
  /** Unknown or deleted sid: the caller answers `ok` anyway (no block oracle). */
  | { result: 'dropped' };

export type MediaCharge = 'charged' | 'over_budget' | 'over_ceiling';

/**
 * Which queues an operator purge takes (plan D2 O2, decisions 145 and 148):
 * NORMAL queues holding at least `minMsgs` with a message stored before
 * `olderThan` that nobody acked since — the fullest first, at most
 * `maxQueues`. An honest owner who reads its queue acks within minutes.
 * Request queues are never taken (decision 148).
 */
export interface PurgeCriteria {
  minMsgs: number;
  olderThan: Date;
  maxQueues: number;
  /** Count what would go; delete nothing and lock nothing. */
  dryRun: boolean;
}

/** Counts only: an operator command prints these, never an address. */
export interface PurgeResult {
  queues: number;
  msgs: number;
}

/** An upload about to be streamed to `path`, on one ladder rung. */
export interface NewMedia {
  id: Buffer;
  path: string;
  bucket: string;
  bytes: number;
  expiresAt: Date;
  /** SHA-256 of the uploader's delete secret, or null (reaper-only). */
  deleteHash: Buffer | null;
}

/**
 * A queue's notifier, with `waiting`: its messages delivery would hand out
 * (not expired) that may wake a device (not `quiet`, decision 61) — the
 * count a Web Push wake-up carries (decision 77). Not `msgCount`, which
 * counts quiet rows too. `ids`: those messages' ids (hex), read in the same
 * statement as the count, so two reads compare which messages a wake-up
 * already announced without any clock (the box stores only day-coarse times).
 */
export interface NotifierTarget {
  platform: NotifierPlatform;
  token: string;
  waiting: number;
  ids: string[];
}

const RUNG_BYTE_BY_BUCKET = new Map<string, number>(
  BOX_MEDIA_LADDER.map((r): [string, number] => [r.bucket, r.bytes]),
);

/**
 * The global ceiling's numbers (decision 30), each with its OPEN band: what a
 * store into anything but an established normal queue may fill (G5). Injected,
 * not imported, so the integration suite can lower them instead of writing
 * 2 GiB; the module provides the `box.constants.ts` values.
 */
export interface BoxCeiling {
  msgs: number;
  mediaBytes: number;
  openMsgs: number;
  openMediaBytes: number;
}
export const BOX_CEILING = Symbol('BOX_CEILING');

/**
 * SQL over a `box_queues` row: a NORMAL queue whose owner acked a message in
 * it, or subscribed it while it held nothing, after its probation (`ack`,
 * `markSubscribed`). Only its stores may use the top band of the ceiling.
 */
const ESTABLISHED = `(kind = 'normal' AND "probationUntil" IS NULL)`;

/** The UTC calendar day of `at`, as Postgres `date` text. */
function utcDay(at: Date): string {
  return at.toISOString().slice(0, 10);
}

/**
 * Every read and write of the box tables. Raw SQL on purpose: each counter
 * change (`msgCount`, `mediaBytesToday`, the global totals) happens in the
 * SAME statement or transaction as the row change it counts, so a crash or a
 * race can never leave a count that lets a queue — or the box — exceed its
 * cap.
 *
 * THE GLOBAL CEILING (decision 30, E12) is one row, `box_totals` (migration
 * 0024): `msgCount` = every `box_msgs` row, `mediaBytes` = every `box_media`
 * row at its rung size. `enqueue` and `chargeMedia` check and bump it with
 * ONE conditional UPDATE on its primary key; counting the tables instead
 * would scan up to 120 000 rows on every send. Each path that removes a
 * message or a medium gives it back in the same statement: ack, the TTL
 * sweep, `deleteQueue` and the reaper (a queue's `msgCount` is exactly the
 * rows its FK cascade removes), `deleteMedia`. A request-queue eviction
 * replaces a message, so the total does not move. The price: every send and
 * upload serialises on that row for the rest of its three-statement
 * transaction — accepted at the box's per-IP send rate. Its top band is
 * reserved (G5): the same UPDATE's bound is the whole ceiling only for a
 * store into an ESTABLISHED normal queue, read under that queue's lock, and
 * the open band (`BoxCeiling.openMsgs` / `openMediaBytes`) for every other.
 *
 * `repo.query()` on Postgres answers DELETE/UPDATE with `[rows, rowCount]`
 * and SELECT/INSERT with `rows` (backend/CLAUDE.md §4) — a `WITH` statement
 * by its OUTER verb; every call below destructures accordingly.
 *
 * LOCK ORDER, everywhere: `box_queues` rows first — several at once only in
 * rid order — then `box_msgs` rows, then the one `box_totals` row LAST:
 * after taking it a transaction only writes rows it already holds or inserts
 * new ones, so it never waits while holding it. `enqueue` must hold the
 * queue while it evicts a message, so any writer that deletes a message and
 * then touches the queue's counter (ack, the expiry sweep) takes the queue
 * lock FIRST; the opposite order deadlocks an ack against a flood on a full
 * request queue (40P01, reproduced by the integration suite). The FK
 * cascades (queue → msgs) already follow this order, and a message row is
 * only ever written under its queue's lock.
 */
@Injectable()
export class BoxService {
  /**
   * The daily media budget of sids that name no queue, so a dead sid is
   * charged like a live one (audit 2026-12-14 F2); in memory, see the class.
   */
  private readonly deadSidBudget = new UnknownSidBudget();

  constructor(
    private readonly db: DataSource,
    @Inject(BOX_CEILING) private readonly ceiling: BoxCeiling,
  ) {}

  /**
   * Idempotent per `authPub`: a client whose answer was lost retries with the
   * same key and gets the SAME queue back rather than an orphan. Only the key
   * holder can sign for it, so returning the existing address leaks nothing.
   * `null` when that key already owns a queue of the other kind. A normal
   * queue starts on probation (`ack` or `markSubscribed` ends it); a request queue never needs
   * it, so it keeps no creation trace.
   */
  async createQueue(
    kind: QueueKind,
    authPub: Buffer,
  ): Promise<QueueAddress | null> {
    const probationUntil = new Date();
    probationUntil.setUTCDate(probationUntil.getUTCDate() + BOX_PROBATION_DAYS);
    const inserted: { rid: Buffer; sid: Buffer; nid: Buffer }[] =
      await this.db.query(
        `INSERT INTO public.box_queues
           (rid, sid, nid, "recipientAuthPub", kind, "claimBy", "probationUntil")
         VALUES ($1, $2, $3, $4, $5, $6, $7)
         ON CONFLICT ("recipientAuthPub") DO NOTHING
         RETURNING rid, sid, nid`,
        [
          randomBytes(BOX_RID_BYTES),
          randomBytes(BOX_SID_BYTES),
          randomBytes(BOX_NID_BYTES),
          authPub,
          kind,
          boxClaimBy(Date.now(), BOX_UNCLAIMED_TTL_MS),
          kind === 'normal' ? utcDay(probationUntil) : null,
        ],
      );
    if (inserted.length === 1) return inserted[0];
    const existing: (QueueAddress & { kind: QueueKind })[] =
      await this.db.query(
        `SELECT rid, sid, nid, kind FROM public.box_queues
        WHERE "recipientAuthPub" = $1`,
        [authPub],
      );
    const queue = existing[0];
    if (!queue || queue.kind !== kind) return null;
    return { rid: queue.rid, sid: queue.sid, nid: queue.nid };
  }

  /**
   * Stores one blob. A normal queue refuses when full; a request queue drops
   * its oldest instead (first contact must never be blocked by a spammer who
   * holds the public request sid) — which replaces a message, so it is taken
   * even at the global ceiling. Any other blob past its share of the ceiling
   * is refused: all of it for an ESTABLISHED normal queue, the open band for
   * every other (G5). So is a blob for an unknown sid past the whole ceiling:
   * a dead sid must read like the live queue a block deletes, a friend's
   * established one (no block oracle). The queue row is locked for the
   * duration, so the count checks and the insert cannot interleave with
   * another send. `quiet` (decision 61) only marks the row so the
   * socket-gone wake skips it; caps, expiry and delivery are the same.
   */
  async enqueue(
    sid: Buffer,
    blob: Buffer,
    quiet = false,
  ): Promise<EnqueueResult> {
    return this.db.transaction(async (tx) => {
      const rows: {
        rid: Buffer;
        nid: Buffer;
        kind: QueueKind;
        msgCount: number;
        established: boolean;
      }[] = await tx.query(
        `SELECT rid, nid, kind, "msgCount", ${ESTABLISHED} AS established
           FROM public.box_queues WHERE sid = $1 FOR UPDATE`,
        [sid],
      );
      const queue = rows[0];
      if (!queue) {
        // Read only. A missing totals row fails closed, as in the UPDATE below.
        const room: { fits: boolean }[] = await tx.query(
          `SELECT "msgCount" < $1 AS fits FROM public.box_totals WHERE id = 1`,
          [this.ceiling.msgs],
        );
        return room[0]?.fits === true
          ? ({ result: 'dropped' } as const)
          : ({ result: 'over_ceiling' } as const);
      }
      if (queue.kind === 'normal' && queue.msgCount >= BOX_NORMAL_QUEUE_CAP) {
        return { result: 'full' } as const;
      }
      let evicted = 0;
      if (queue.kind === 'request' && queue.msgCount >= BOX_REQUEST_QUEUE_CAP) {
        [, evicted] = await tx.query(
          `DELETE FROM public.box_msgs WHERE id = (
             SELECT id FROM public.box_msgs WHERE rid = $1
              ORDER BY seq, id LIMIT 1)`,
          [queue.rid],
        );
      }
      if (evicted === 0) {
        const [, grown]: [unknown, number] = await tx.query(
          `UPDATE public.box_totals SET "msgCount" = "msgCount" + 1
            WHERE id = 1 AND "msgCount" < $1`,
          [
            queue.established
              ? this.ceiling.msgs
              : Math.min(this.ceiling.openMsgs, this.ceiling.msgs),
          ],
        );
        if (grown === 0) return { result: 'over_ceiling' } as const;
        await tx.query(
          `UPDATE public.box_queues SET "msgCount" = "msgCount" + 1
            WHERE rid = $1`,
          [queue.rid],
        );
      }
      // Day-coarse times (`box-time.ts`); the order inside the queue is
      // `seq`, taken under the queue lock held since the SELECT above.
      const now = Date.now();
      await tx.query(
        `INSERT INTO public.box_msgs
           (id, rid, blob, "createdAt", "expiresAt", quiet, seq)
         VALUES ($1, $2, $3, $4, $5, $6,
           (SELECT COALESCE(MAX(seq), 0) + 1 FROM public.box_msgs
             WHERE rid = $2))`,
        [
          randomBytes(BOX_MSG_ID_BYTES),
          queue.rid,
          blob,
          boxDayStart(now),
          boxMsgExpiry(now),
          quiet,
        ],
      );
      return { result: 'stored', rid: queue.rid, nid: queue.nid } as const;
    });
  }

  /**
   * Where a `live` blob for `sid` goes: its rid, or null for an unknown sid
   * AND for a request queue — a public sid, and first contact is never live,
   * so it is no free channel into its owner's socket. Read only: a `live`
   * send (decision 61) stores and counts nothing.
   */
  async liveRidBySid(sid: Buffer): Promise<Buffer | null> {
    const rows: { rid: Buffer }[] = await this.db.query(
      `SELECT rid FROM public.box_queues WHERE sid = $1 AND kind = 'normal'`,
      [sid],
    );
    return rows[0]?.rid ?? null;
  }

  /** The auth key of each rid that exists, keyed by its base64url form. */
  async authKeysByRid(rids: Buffer[]): Promise<Map<string, Buffer>> {
    const rows: { rid: Buffer; recipientAuthPub: Buffer }[] =
      await this.db.query(
        `SELECT rid, "recipientAuthPub" FROM public.box_queues
          WHERE rid = ANY($1::bytea[])`,
        [rids],
      );
    return new Map(
      rows.map((r) => [r.rid.toString('base64url'), r.recipientAuthPub]),
    );
  }

  /** The auth key of each nid whose queue exists, keyed by its base64url form. */
  async authKeysByNid(nids: Buffer[]): Promise<Map<string, Buffer>> {
    const rows: { nid: Buffer; recipientAuthPub: Buffer }[] =
      await this.db.query(
        `SELECT nid, "recipientAuthPub" FROM public.box_queues
          WHERE nid = ANY($1::bytea[])`,
        [nids],
      );
    return new Map(
      rows.map((r) => [r.nid.toString('base64url'), r.recipientAuthPub]),
    );
  }

  /**
   * The nid of each queue in `rids` still holding a message delivery would
   * hand out (not expired) that may wake a device (not `quiet`, decision
   * 61): a socket that owned them went away, and what it was handed may be
   * unread. Read-only, so the lock order (queue rows before msg rows) is not
   * involved.
   */
  async waitingNids(rids: Buffer[]): Promise<Buffer[]> {
    const rows: { nid: Buffer }[] = await this.db.query(
      `SELECT q.nid FROM public.box_queues q
        WHERE q.rid = ANY($1::bytea[])
          AND EXISTS (SELECT 1 FROM public.box_msgs m
                       WHERE m.rid = q.rid AND m."expiresAt" > now()
                         AND NOT m.quiet)`,
      [rids],
    );
    return rows.map((r) => r.nid);
  }

  /**
   * A subscribe claims the queue (clears `claimBy`) and stamps the Monday of
   * its UTC week in `touchedDay`; the probation tests below still use the
   * exact UTC day.
   * One on or after a normal queue's probation day also ESTABLISHES it
   * (clears `probationUntil`), like `ack`, but only while the queue holds
   * NOTHING (plan D2 O3, E145a). That empty case is E65c's: a queue on
   * probation behind a full open band could never store the message it
   * would have to ack, and stayed on probation for good. A queue that does
   * hold messages gets out by acking one; a subscribe alone would let whoever
   * minted a queue full of junk move it into the reserved band just by
   * waiting a week. The WHERE skips rows already in that state: a reconnect
   * loop must not rewrite every row of a device on every connect.
   */
  async markSubscribed(rids: Buffer[]): Promise<void> {
    const now = Date.now();
    await this.db.query(
      `UPDATE public.box_queues
          SET "touchedDay" = $3::date, "claimBy" = NULL,
              "probationUntil" = CASE
                WHEN "probationUntil" <= $2::date AND "msgCount" = 0
                THEN NULL ELSE "probationUntil" END
        WHERE rid IN (
          SELECT rid FROM public.box_queues
           WHERE rid = ANY($1::bytea[])
             AND ("touchedDay" IS DISTINCT FROM $3::date OR "claimBy" IS NOT NULL
                  OR ("probationUntil" <= $2::date AND "msgCount" = 0))
           ORDER BY rid FOR UPDATE)`,
      [rids, utcDay(new Date(now)), boxWeekStart(now)],
    );
  }

  /**
   * Idempotent: acking a message that is already gone changes nothing. An
   * ack that removes one on or after the queue's probation day ESTABLISHES
   * it (clears `probationUntil`): its owner still reads it a week on.
   */
  async ack(rid: Buffer, id: Buffer): Promise<void> {
    await this.db.transaction(async (tx) => {
      await tx.query(
        `SELECT 1 FROM public.box_queues WHERE rid = $1 FOR UPDATE`,
        [rid],
      );
      await tx.query(
        `WITH gone AS (
           DELETE FROM public.box_msgs WHERE rid = $1 AND id = $2 RETURNING rid),
         queue AS (
           UPDATE public.box_queues
              SET "msgCount" = "msgCount" - (SELECT count(*) FROM gone),
                  "probationUntil" = CASE WHEN "probationUntil" <= $3::date
                    THEN NULL ELSE "probationUntil" END
            WHERE rid = $1 AND EXISTS (SELECT 1 FROM gone))
         UPDATE public.box_totals
            SET "msgCount" = "msgCount" - (SELECT count(*) FROM gone)
          WHERE id = 1 AND EXISTS (SELECT 1 FROM gone)`,
        [rid, id, utcDay(new Date())],
      );
    });
  }

  /**
   * Messages and the notifier go with it (FK cascades); the global total
   * gives back the queue's `msgCount`, which is exactly what the cascade
   * removes.
   */
  async deleteQueue(rid: Buffer): Promise<void> {
    await this.db.query(
      `WITH gone AS (
         DELETE FROM public.box_queues WHERE rid = $1 RETURNING "msgCount")
       UPDATE public.box_totals
          SET "msgCount" = "msgCount" - (SELECT sum("msgCount") FROM gone)
        WHERE id = 1 AND EXISTS (SELECT 1 FROM gone)`,
      [rid],
    );
  }

  /**
   * Up to `perRid` oldest undelivered ids of each rid, skipping the ids
   * already in flight on the asking socket. Ids only: blobs are fetched for
   * the few that win the round-robin, never for a whole backlog.
   */
  async pendingHeads(
    rids: Buffer[],
    inFlight: Buffer[],
    perRid: number,
  ): Promise<{ rid: Buffer; id: Buffer }[]> {
    return this.db.query(
      `SELECT rid, id FROM (
         SELECT m.rid, m.id, row_number() OVER (
                  PARTITION BY m.rid ORDER BY m.seq, m.id) AS rn
           FROM public.box_msgs m
          WHERE m.rid = ANY($1::bytea[])
            AND NOT (m.id = ANY($2::bytea[]))
            AND m."expiresAt" > now()) t
        WHERE rn <= $3
        ORDER BY rid, rn`,
      [rids, inFlight, perRid],
    );
  }

  /** The blobs of these ids that still exist, keyed by id in base64url. */
  async blobs(ids: Buffer[]): Promise<Map<string, Buffer>> {
    const rows: { id: Buffer; blob: Buffer }[] = await this.db.query(
      `SELECT id, blob FROM public.box_msgs
        WHERE id = ANY($1::bytea[]) AND "expiresAt" > now()`,
      [ids],
    );
    return new Map(rows.map((r) => [r.id.toString('base64url'), r.blob]));
  }

  /**
   * Points each of `nids` at the token. Selected from `box_queues`, so a
   * queue deleted since its signature was checked is skipped, not an FK
   * error.
   */
  async saveNotifiers(
    nids: Buffer[],
    platform: NotifierPlatform,
    token: string,
  ): Promise<void> {
    await this.db.query(
      `INSERT INTO public.box_notifiers (nid, token, platform, "verifiedAt")
       SELECT q.nid, $2, $3, now() FROM public.box_queues q
        WHERE q.nid = ANY($1::bytea[])
       ON CONFLICT (nid) DO UPDATE
         SET token = EXCLUDED.token, platform = EXCLUDED.platform,
             "verifiedAt" = EXCLUDED."verifiedAt"`,
      [nids, token, platform],
    );
  }

  async notifierFor(nid: Buffer): Promise<NotifierTarget | null> {
    const rows: NotifierTarget[] = await this.db.query(
      `SELECT n.platform, n.token, w.waiting, w.ids
         FROM public.box_notifiers n
         CROSS JOIN LATERAL (
           SELECT count(*)::int AS waiting,
                  COALESCE(array_agg(encode(m.id, 'hex')), '{}') AS ids
             FROM public.box_msgs m
             JOIN public.box_queues q ON q.rid = m.rid
            WHERE q.nid = n.nid AND m."expiresAt" > now() AND NOT m.quiet
         ) w
        WHERE n.nid = $1`,
      [nid],
    );
    return rows[0] ?? null;
  }

  /** The push service said the token is gone; keep a row re-registered since. */
  async dropNotifier(nid: Buffer, token: string): Promise<void> {
    await this.db.query(
      `DELETE FROM public.box_notifiers WHERE nid = $1 AND token = $2`,
      [nid, token],
    );
  }

  /**
   * Charges an upload to the daily budget of the NORMAL queue behind `sid`
   * AND to the global media total, and records it — one transaction, so the
   * total always counts exactly the `box_media` rows (a crash between a
   * charge and the row cannot strand bytes). The row names no queue ("budget
   * without link"). The queue row is locked, so parallel uploads cannot
   * overdraw either budget. Past its share of the global ceiling — all of it
   * for an ESTABLISHED queue, the open band for a new one (G5) — an upload is
   * refused.
   *
   * An unknown or deleted sid (or none) is charged and STORED exactly like a
   * live queue's upload, so upload-then-fetch cannot tell a dead queue from
   * a live one (audit 2026-12-14 F2): it has the same daily budget
   * (`UnknownSidBudget`, in memory) and the global total takes its bytes. It
   * is bounded by the OPEN band, like a new queue: bounded by the whole
   * ceiling it would let anyone fill the band reserved for established
   * friendships with random sids, which is the DoS the band exists to stop.
   * The price: while the open band is full a dead sid answers 429 and an
   * established queue still 201, a test that costs filling the open band
   * (the flood decision 65 already accepts).
   */
  async chargeMedia(sid: Buffer | null, media: NewMedia): Promise<MediaCharge> {
    const deadKey = sid?.toString('base64url') ?? null;
    const dead = { charged: false };
    const giveBack = (): void => {
      if (dead.charged && deadKey) {
        this.deadSidBudget.refund(deadKey, media.bytes);
      }
    };
    let charge: MediaCharge;
    try {
      charge = await this.db.transaction(async (tx) => {
        const rows: {
          kind: QueueKind;
          mediaBytesToday: number;
          established: boolean;
        }[] = sid
          ? await tx.query(
              `SELECT kind, "mediaBytesToday", ${ESTABLISHED} AS established
               FROM public.box_queues WHERE sid = $1 FOR UPDATE`,
              [sid],
            )
          : [];
        const queue = rows[0];
        if (!queue) {
          if (deadKey) {
            if (!this.deadSidBudget.charge(deadKey, media.bytes)) {
              return 'over_budget';
            }
            dead.charged = true;
          }
          const [, grown]: [unknown, number] = await tx.query(
            `UPDATE public.box_totals SET "mediaBytes" = "mediaBytes" + $1
            WHERE id = 1 AND "mediaBytes" + $1 <= $2`,
            [
              media.bytes,
              Math.min(this.ceiling.openMediaBytes, this.ceiling.mediaBytes),
            ],
          );
          if (grown === 0) return 'over_ceiling';
          await tx.query(
            `INSERT INTO public.box_media
             (id, path, "sizeBucket", "expiresAt", "deleteHash")
           VALUES ($1, $2, $3, $4, $5)`,
            [
              media.id,
              media.path,
              media.bucket,
              media.expiresAt,
              media.deleteHash,
            ],
          );
          return 'charged';
        }
        if (
          queue.kind !== 'normal' ||
          queue.mediaBytesToday + media.bytes > BOX_MEDIA_DAILY_BUDGET_BYTES
        ) {
          return 'over_budget';
        }
        const [, grown]: [unknown, number] = await tx.query(
          `UPDATE public.box_totals SET "mediaBytes" = "mediaBytes" + $1
          WHERE id = 1 AND "mediaBytes" + $1 <= $2`,
          [
            media.bytes,
            queue.established
              ? this.ceiling.mediaBytes
              : Math.min(this.ceiling.openMediaBytes, this.ceiling.mediaBytes),
          ],
        );
        if (grown === 0) return 'over_ceiling';
        await tx.query(
          `UPDATE public.box_queues
            SET "mediaBytesToday" = "mediaBytesToday" + $2
          WHERE sid = $1`,
          [sid, media.bytes],
        );
        await tx.query(
          `INSERT INTO public.box_media
           (id, path, "sizeBucket", "expiresAt", "deleteHash")
         VALUES ($1, $2, $3, $4, $5)`,
          [
            media.id,
            media.path,
            media.bucket,
            media.expiresAt,
            media.deleteHash,
          ],
        );
        return 'charged';
      });
    } catch (error) {
      giveBack();
      throw error;
    }
    if (charge !== 'charged') giveBack();
    return charge;
  }

  /**
   * The rows go, and the global total gives back their rung sizes. With
   * `refundTo` (the sid that was charged: a failed upload of its own row)
   * the queue's daily budget gets the bytes back in the same transaction —
   * only those charged today, and never below zero, so a refund after the
   * 00:00 UTC reset cannot eat into the new day. The reaper and the
   * uploader's DELETE pass none: a stored file that is later deleted keeps
   * its day's charge. A refund for an upload charged in the last
   * milliseconds before 00:00 UTC can still land after the reset and take
   * back up to that one upload's bytes of the new day (never below zero).
   */
  async deleteMedia(
    ids: Buffer[],
    refundTo: Buffer | null = null,
  ): Promise<void> {
    await this.db.transaction(async (tx) => {
      // The lock order of `chargeMedia`: the queue row, then the totals row.
      if (refundTo) {
        await tx.query(
          `SELECT 1 FROM public.box_queues WHERE sid = $1 FOR UPDATE`,
          [refundTo],
        );
      }
      const [gone]: [{ sizeBucket: string; expiresAt: Date }[], number] =
        await tx.query(
          `DELETE FROM public.box_media WHERE id = ANY($1::bytea[])
           RETURNING "sizeBucket", "expiresAt"`,
          [ids],
        );
      if (gone.length === 0) return;
      let total = 0;
      let chargedToday = 0;
      const today = utcDay(new Date());
      for (const row of gone) {
        const bytes = RUNG_BYTE_BY_BUCKET.get(row.sizeBucket) ?? 0;
        total += bytes;
        // The row names no queue and no creation time: its charge day is
        // read back from its day-coarse expiry. A charge from before the
        // 00:00 UTC reset is already gone from the budget.
        const chargedOn = utcDay(boxMediaChargeDay(row.expiresAt));
        if (chargedOn === today) chargedToday += bytes;
      }
      await tx.query(
        `UPDATE public.box_totals SET "mediaBytes" = "mediaBytes" - $1
          WHERE id = 1`,
        [total],
      );
      if (refundTo && chargedToday > 0) {
        await tx.query(
          `UPDATE public.box_queues
              SET "mediaBytesToday" = GREATEST("mediaBytesToday" - $2, 0)
            WHERE sid = $1`,
          [refundTo, chargedToday],
        );
        // A sid with no queue has its budget in memory (`chargeMedia`).
        this.deadSidBudget.refund(refundTo.toString('base64url'), chargedToday);
      }
    });
  }

  /** The stored path of a live media id, or null. */
  async mediaPath(id: Buffer): Promise<string | null> {
    const rows: { path: string }[] = await this.db.query(
      `SELECT path FROM public.box_media WHERE id = $1 AND "expiresAt" > now()`,
      [id],
    );
    return rows[0]?.path ?? null;
  }

  /**
   * The stored path and delete hash of a media id, expired or not (a
   * deletion may beat the reaper); null when no row holds it.
   */
  async mediaForDelete(
    id: Buffer,
  ): Promise<{ path: string; deleteHash: Buffer | null } | null> {
    const rows: { path: string; deleteHash: Buffer | null }[] =
      await this.db.query(
        `SELECT path, "deleteHash" FROM public.box_media WHERE id = $1`,
        [id],
      );
    return rows[0] ?? null;
  }

  async expiredMedia(): Promise<{ id: Buffer; path: string }[]> {
    return this.db.query(
      `SELECT id, path FROM public.box_media WHERE "expiresAt" <= now()`,
    );
  }

  /**
   * I3: expired messages go, and their queues' counts and the global total
   * follow in the same statement. The queues are locked first (rid order)
   * and only THEIR messages are deleted, against one fixed cutoff, so a
   * message expiring mid-sweep on an unlocked queue cannot reintroduce the
   * msg-then-queue order.
   */
  async deleteExpiredMessages(): Promise<void> {
    const cutoff = new Date();
    await this.db.transaction(async (tx) => {
      const locked: { rid: Buffer }[] = await tx.query(
        `SELECT rid FROM public.box_queues
          WHERE rid IN (
            SELECT rid FROM public.box_msgs WHERE "expiresAt" <= $1)
          ORDER BY rid FOR UPDATE`,
        [cutoff],
      );
      if (locked.length === 0) return;
      await tx.query(
        `WITH gone AS (
           DELETE FROM public.box_msgs
            WHERE "expiresAt" <= $1 AND rid = ANY($2::bytea[])
            RETURNING rid),
         queues AS (
           UPDATE public.box_queues q
              SET "msgCount" = q."msgCount" - g.n
             FROM (SELECT rid, count(*)::int AS n FROM gone GROUP BY rid) g
            WHERE q.rid = g.rid)
         UPDATE public.box_totals
            SET "msgCount" = "msgCount" - (SELECT count(*) FROM gone)
          WHERE id = 1 AND EXISTS (SELECT 1 FROM gone)`,
        [cutoff, locked.map((r) => r.rid)],
      );
    });
  }

  /**
   * I3: a queue never subscribed within 24 h of creation, and a queue not
   * subscribed for 90 whole days, are deleted with their messages and
   * notifier; the global total gives back their `msgCount`s in the same
   * statement. Returns the rids so live delivery state can forget them.
   */
  async reapQueues(now: Date): Promise<Buffer[]> {
    // `touchedDay` is the Monday of the last subscribe's week: wait for the
    // week's last day too, so nothing subscribed within 90 days is reaped.
    const cutoff = new Date(now.getTime());
    cutoff.setUTCDate(
      cutoff.getUTCDate() - BOX_IDLE_REAP_DAYS - BOX_TOUCH_BUCKET_SLACK_DAYS,
    );
    // A SELECT outside, so `query()` answers the rows alone.
    const rows: { rid: Buffer }[] = await this.db.query(
      `WITH gone AS (
         DELETE FROM public.box_queues
          WHERE rid IN (
            SELECT rid FROM public.box_queues
             WHERE ("claimBy" IS NOT NULL AND "claimBy" <= $1)
                OR ("touchedDay" IS NOT NULL AND "touchedDay" < $2::date)
             ORDER BY rid FOR UPDATE)
          RETURNING rid, "msgCount"),
       total AS (
         UPDATE public.box_totals
            SET "msgCount" = "msgCount" - (SELECT sum("msgCount") FROM gone)
          WHERE id = 1 AND EXISTS (SELECT 1 FROM gone))
       SELECT rid FROM gone`,
      [now, utcDay(cutoff)],
    );
    return rows.map((r) => r.rid);
  }

  /**
   * The operator purge (plan D2 O2, decisions 145 and 148; `box-purge.cli.ts`):
   * every message of the normal queues `criteria` picks is deleted and the
   * global total gives them back. Nothing else about a queue changes — its
   * address, and an established queue's place in the reserved band, stay
   * (decision 148), so a falsely picked friend only loses what was waiting
   * (the residual decision 145 accepted). Media is not touched: a box medium
   * names no queue (I1). The criteria are checked again under the queue
   * locks, so a queue drained between the pick and the lock is skipped. Lock
   * order as everywhere: queue rows in rid order, their messages, the totals.
   */
  async purgeStaleBacklogs(criteria: PurgeCriteria): Promise<PurgeResult> {
    const stale = `q.kind = 'normal' AND q."msgCount" >= $1
            AND EXISTS (SELECT 1 FROM public.box_msgs m
                         WHERE m.rid = q.rid
                           AND m."createdAt" + interval '1 day' <= $2)`;
    const args = [criteria.minMsgs, criteria.olderThan];
    if (criteria.dryRun) {
      const picked: { msgCount: number }[] = await this.db.query(
        `SELECT q."msgCount" FROM public.box_queues q WHERE ${stale}
          ORDER BY q."msgCount" DESC, q.rid LIMIT $3`,
        [...args, criteria.maxQueues],
      );
      return {
        queues: picked.length,
        msgs: picked.reduce((sum, q) => sum + q.msgCount, 0),
      };
    }
    return this.db.transaction(async (tx) => {
      const picked: { rid: Buffer }[] = await tx.query(
        `SELECT q.rid FROM public.box_queues q WHERE ${stale}
          ORDER BY q."msgCount" DESC, q.rid LIMIT $3`,
        [...args, criteria.maxQueues],
      );
      if (picked.length === 0) return { queues: 0, msgs: 0 };
      const locked: { rid: Buffer }[] = await tx.query(
        `SELECT q.rid FROM public.box_queues q
          WHERE q.rid = ANY($3::bytea[]) AND ${stale}
          ORDER BY q.rid FOR UPDATE`,
        [...args, picked.map((r) => r.rid)],
      );
      if (locked.length === 0) return { queues: 0, msgs: 0 };
      // A SELECT outside, so `query()` answers the rows alone.
      const gone: { n: number }[] = await tx.query(
        `WITH gone AS (
           DELETE FROM public.box_msgs WHERE rid = ANY($1::bytea[])
           RETURNING rid),
         queues AS (
           UPDATE public.box_queues q
              SET "msgCount" = q."msgCount" - g.n
             FROM (SELECT rid, count(*)::int AS n FROM gone GROUP BY rid) g
            WHERE q.rid = g.rid),
         total AS (
           UPDATE public.box_totals
              SET "msgCount" = "msgCount" - (SELECT count(*) FROM gone)
            WHERE id = 1 AND EXISTS (SELECT 1 FROM gone))
         SELECT count(*)::int AS n FROM gone`,
        [locked.map((r) => r.rid)],
      );
      return { queues: locked.length, msgs: gone[0]?.n ?? 0 };
    });
  }

  /**
   * The running totals (one primary-key row) for the ceiling warning (#204);
   * null when the row is missing (every store is then refused).
   */
  async totals(): Promise<{ msgCount: number; mediaBytes: number } | null> {
    const rows: { msgCount: number; mediaBytes: string }[] =
      await this.db.query(
        `SELECT "msgCount", "mediaBytes" FROM public.box_totals WHERE id = 1`,
      );
    if (rows.length === 0) return null;
    // pg returns bigint as a string; 2 GiB is far inside Number's exact range.
    return {
      msgCount: Number(rows[0].msgCount),
      mediaBytes: Number(rows[0].mediaBytes),
    };
  }

  /** The daily media budget restarts at 00:00 UTC. */
  async resetMediaBudgets(): Promise<void> {
    this.deadSidBudget.reset();
    await this.db.query(
      `UPDATE public.box_queues SET "mediaBytesToday" = 0
        WHERE rid IN (
          SELECT rid FROM public.box_queues WHERE "mediaBytesToday" <> 0
           ORDER BY rid FOR UPDATE)`,
    );
  }
}
