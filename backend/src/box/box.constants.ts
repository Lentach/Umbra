/**
 * The box's fixed numbers (metadata-privacy PR1.1, design §3 I3/I5 + §4.1,
 * G3 surface A). Every one is part of the wire contract or an invariant, so
 * a change here is a contract change: `docs/contracts/wire.md` says the same.
 */

/** I5: every message blob is exactly this many bytes (outer layer, sealed + padded). */
export const BOX_BLOB_BYTES = 16384;

/** Decoded byte lengths of the base64url ids on the wire. */
export const BOX_RID_BYTES = 32;
export const BOX_SID_BYTES = 32;
export const BOX_NID_BYTES = 16;
export const BOX_MSG_ID_BYTES = 16;
export const BOX_MEDIA_ID_BYTES = 32;

/**
 * Plan D3: a box upload may carry `Box-Delete-Hash`, the SHA-256 of a secret
 * of this many bytes that only the uploading device holds; `DELETE
 * /box/media/:id` presents the secret itself in `Box-Delete-Secret`.
 */
export const BOX_MEDIA_DELETE_SECRET_BYTES = 32;
export const BOX_AUTH_PUB_BYTES = 32;
export const BOX_SIG_BYTES = 64;
export const BOX_CODE_BYTES = 16;

/** A normal queue refuses a send once it holds this many (`queue_full`; the client pauses that device and never retries the frame, E93a). */
export const BOX_NORMAL_QUEUE_CAP = 128;
/** A request queue (first contact only) keeps this many and drops the oldest. */
export const BOX_REQUEST_QUEUE_CAP = 50;

/** Unacknowledged `msg` frames in flight per socket (the credit window). */
export const BOX_DELIVERY_WINDOW = 16;
/** Rids per `subscribe` frame. */
export const BOX_SUBSCRIBE_MAX = 256;
/**
 * Distinct rids one socket may hold subscribed (E10). A device holds about
 * one queue per contact plus its self and request queues, so this covers a
 * thousand contacts; past it an entry is refused alone with `limit`, which
 * bounds what one flooding socket makes delivery track.
 */
export const BOX_SOCKET_RID_CAP = 1024;
/** Queues per `registerNotifier` activation frame (step 2). */
export const BOX_NOTIFIER_BATCH_MAX = 256;
/** A notifier token (FCM token or a Web Push subscription JSON). */
export const BOX_TOKEN_MAX_CHARS = 4096;

const DAY_MS = 24 * 60 * 60 * 1000;
/** I3: an undelivered message lives this long. */
export const BOX_MSG_TTL_MS = 30 * DAY_MS;
/** I3: an uploaded media blob lives this long. */
export const BOX_MEDIA_TTL_MS = 14 * DAY_MS;
/** I3: a queue nobody ever subscribed to is deleted after this long. */
export const BOX_UNCLAIMED_TTL_MS = DAY_MS;
/** I3: a queue not subscribed for this many whole days is reaped with its messages. */
export const BOX_IDLE_REAP_DAYS = 90;
/**
 * `touchedDay` is the Monday of the last subscribe's UTC week, so the idle
 * reaper waits this many more days (a week bucket's last day) and never
 * reaps a queue subscribed within `BOX_IDLE_REAP_DAYS`.
 */
export const BOX_TOUCH_BUCKET_SLACK_DAYS = 6;
/** A push-challenge code is accepted for this long after it was sent. */
export const BOX_CHALLENGE_TTL_MS = 10 * 60 * 1000;

/**
 * I5 media ladder: an upload's body is exactly one of these sizes. The 32 MiB
 * rung keeps today's 20 MiB plaintext file sendable once padded (owner,
 * 2026-09-24: raise now, not Phase 5); nginx lets it through only in
 * `location /box/` (`client_max_body_size 32m`, infra/nginx/fireplace.conf),
 * the rest of the vhost stays at 21m.
 */
export const BOX_MEDIA_LADDER: ReadonlyArray<{
  bytes: number;
  bucket: string;
}> = [
  { bytes: 4 * 1024, bucket: '4k' },
  { bytes: 16 * 1024, bucket: '16k' },
  { bytes: 64 * 1024, bucket: '64k' },
  { bytes: 256 * 1024, bucket: '256k' },
  { bytes: 1024 * 1024, bucket: '1m' },
  { bytes: 4 * 1024 * 1024, bucket: '4m' },
  { bytes: 16 * 1024 * 1024, bucket: '16m' },
  { bytes: 32 * 1024 * 1024, bucket: '32m' },
];

/**
 * Media bytes one NORMAL queue may receive per UTC day, charged at the RUNG
 * size (a 4.1 MiB file costs 16 MiB). The budget bounds disk use by whoever
 * holds a sid (a revoked peer keeps it until rotation, design §4.2): 32
 * top-rung files a day, ≤ 14 GiB per queue over the 14-day TTL. Owner's
 * number (2026-09-23; 256 MiB was 16 videos a day). `mediaBytesToday` is an
 * `integer`: budget + the top rung must stay below 2^31, so anything from
 * 2 GiB up needs that column widened first.
 * Request queues take no media — first contact never carries a file, and a
 * request sid is served to anyone who can search.
 */
export const BOX_MEDIA_DAILY_BUDGET_BYTES = 1024 * 1024 * 1024;
/**
 * Sids with no queue whose daily media budget the box tracks in memory
 * (`UnknownSidBudget`); a dead sid is charged and refused like a live queue.
 */
export const BOX_UNKNOWN_SID_BUDGET_ENTRIES = 100_000;

/**
 * The GLOBAL ceiling (owner decisions 30 and 145, E12): everything the box
 * holds, all queues together — 6 GiB of media on disk plus 120 000
 * undelivered 16 KiB blobs (~1.9 GiB), about 8 GB of the VPS disk Postgres
 * shares (19 GB free on 2026-11-21). Sized to the disk because the box's
 * contents are NOT in the nightly backups (decision 147), which would
 * otherwise multiply them by the 14 nights kept. Past either, a `send`
 * answers `quota_exceeded` and an upload `429 quota_exceeded`. Kept as
 * running totals in `box_totals` (migration 0024), never counted per send.
 */
export const BOX_GLOBAL_MSG_CEILING = 120_000;
export const BOX_GLOBAL_MEDIA_CEILING_BYTES = 6 * 1024 * 1024 * 1024;

/**
 * The OPEN band of each global ceiling (G5, BOX-CEILING-DOS): what any store
 * may fill. The rest, up to the ceiling, is reserved for stores into an
 * ESTABLISHED normal queue (`BOX_PROBATION_DAYS`), so whoever mints queues
 * to fill the box stops here while existing friendships keep sending. A
 * request queue never reaches the reserve: its sid is public.
 */
export const BOX_OPEN_MSG_CEILING = 60_000;
export const BOX_OPEN_MEDIA_CEILING_BYTES = 3 * 1024 * 1024 * 1024;

/** The ceiling the box runs with (`BoxModule`, the purge CLI). */
export const BOX_DEFAULT_CEILING = {
  msgs: BOX_GLOBAL_MSG_CEILING,
  mediaBytes: BOX_GLOBAL_MEDIA_CEILING_BYTES,
  openMsgs: BOX_OPEN_MSG_CEILING,
  openMediaBytes: BOX_OPEN_MEDIA_CEILING_BYTES,
} as const;

/**
 * A new normal queue is on probation until the UTC day this many days after
 * its creation (`box_queues."probationUntil"`, migration 0026). On or after
 * that day its owner's ack of a stored message establishes it, and so does
 * its owner's subscribe while it holds NOTHING (plan D2 O3, E145a): a
 * subscribe alone no longer turns a queue full of its own junk into a
 * reserve-band queue, while a queue the open band kept empty can still get
 * out of probation (E65c).
 */
export const BOX_PROBATION_DAYS = 7;

/**
 * Push coalescing per notifier, the existing tuning (design §4.5): wait this
 * long after the last send, but never longer than the max since the first.
 */
export const BOX_PUSH_DEBOUNCE_MS = 2500;
export const BOX_PUSH_MAX_WAIT_MS = 10000;

/** Per-/64 (IPv6) or per-address (IPv4) limits, per 15 minutes (G3 surface A §2). */
export const BOX_THROTTLE_TTL_MS = 15 * 60 * 1000;
export const BOX_LIMITS = {
  createQueue: 120,
  send: 1500,
  subscribe: 60,
  ack: 3000,
  deleteQueue: 300,
  registerNotifier: 30,
  mediaUpload: 300,
  mediaDownload: 3000,
  mediaDelete: 300,
} as const;
