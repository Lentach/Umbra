-- Metadata audit 2026-12-14 (box F3/F4): the box stored exact instants that
-- let anyone reading the database or a backup group one send's fan-out, or
-- read a device's last-active day off its request queue. From this file the
-- box stores only buckets (`backend/src/box/box-time.ts`):
--
--   box_msgs."createdAt"   midnight UTC of the send day (was exact to the µs)
--   box_msgs."expiresAt"   midnight UTC, 31 days after that day: a message
--                          lives 30-31 days, never less than before
--   box_media."expiresAt"  midnight UTC, 15 days after the upload day: a
--                          medium lives 14-15 days
--   box_queues."claimBy"   the next full UTC hour (was exact): a queue never
--                          subscribed lives 24-25 h
--   box_queues."touchedDay" the MONDAY of the subscribe's UTC week (was the
--                          day); the 90-day idle reaper waits 6 more days
--
-- Order inside a queue can no longer come from "createdAt" (a day), so
-- box_msgs gets "seq": 1 + the highest seq the queue holds when the message
-- is stored (under the queue's row lock). It is only an order WITHIN one
-- queue, restarts when the queue empties, and links nothing across queues.
-- The old (rid, createdAt, id) index is replaced by (rid, seq).
--
-- Rows already stored are rounded the same way (never shortening a
-- lifetime), so the day the media budget was charged on still reads as
-- expiresAt - 15 d. The precision is gone for good: there is no inverse.
--
-- Names match `backend/src/box/entities/*.entity.ts` exactly (dev
-- `synchronize` runs after this file).
ALTER TABLE public.box_msgs
  ADD COLUMN IF NOT EXISTS "seq" integer NOT NULL DEFAULT 0;

UPDATE public.box_msgs m
   SET "seq" = r.n
  FROM (SELECT id,
               row_number() OVER (PARTITION BY rid ORDER BY "createdAt", id)::int AS n
          FROM public.box_msgs) r
 WHERE m.id = r.id;

CREATE INDEX IF NOT EXISTS "idx_box_msgs_rid_seq"
  ON public.box_msgs (rid, "seq");
DROP INDEX IF EXISTS public."idx_box_msgs_rid_created";

UPDATE public.box_msgs
   SET "createdAt" = date_trunc('day', "createdAt" AT TIME ZONE 'UTC') AT TIME ZONE 'UTC',
       "expiresAt" = (date_trunc('day', "createdAt" AT TIME ZONE 'UTC')
                      + interval '31 days') AT TIME ZONE 'UTC';

UPDATE public.box_media
   SET "expiresAt" = (date_trunc('day', ("expiresAt" - interval '14 days') AT TIME ZONE 'UTC')
                      + interval '15 days') AT TIME ZONE 'UTC';

UPDATE public.box_queues
   SET "claimBy" = (date_trunc('hour', ("claimBy" - interval '1 microsecond') AT TIME ZONE 'UTC')
                    + interval '1 hour') AT TIME ZONE 'UTC'
 WHERE "claimBy" IS NOT NULL;

UPDATE public.box_queues
   SET "touchedDay" = date_trunc('week', "touchedDay")::date
 WHERE "touchedDay" IS NOT NULL;
