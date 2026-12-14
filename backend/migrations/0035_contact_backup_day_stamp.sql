-- Metadata audit 2026-12-14 (F2): `contact_backups."updatedAt"` was exact to
-- the millisecond, so a database reader saw the hour each account changed
-- its contact graph. From this release a changed write stamps only the start
-- of its UTC day (`ContactBackupService` `stampDay`); this rounds the rows
-- written before it the same way, so an account idle since the deploy does
-- not keep its exact stamp. No client reads the column.
--
-- The column is a plain `timestamp` (UTC wall time written by the backend),
-- so `date_trunc('day', …)` is the UTC day. The precision is gone for good:
-- there is no inverse. Re-running it changes nothing.
UPDATE public.contact_backups
   SET "updatedAt" = date_trunc('day', "updatedAt")
 WHERE "updatedAt" <> date_trunc('day', "updatedAt");
