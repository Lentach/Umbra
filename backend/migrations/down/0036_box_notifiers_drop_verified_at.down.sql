-- Inverse of 0036_box_notifiers_drop_verified_at.sql. Run by hand (psql),
-- never by the runner, BEFORE starting a backend <= 0.2.127 (its notifier
-- INSERT names the column). Re-creates the SHAPE only: every existing row
-- reads the moment this script ran, not its real activation time.
ALTER TABLE public.box_notifiers
  ADD COLUMN IF NOT EXISTS "verifiedAt" TIMESTAMP WITH TIME ZONE NOT NULL DEFAULT now();
