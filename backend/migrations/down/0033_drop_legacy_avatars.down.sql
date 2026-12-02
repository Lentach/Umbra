-- Inverse of 0033_drop_legacy_avatars.sql. Run by hand (psql), never by the
-- runner. Re-creates the SHAPE an image <= 0.2.118 boots and queries against
-- (the two nullable users columns and the empty user_profile_photos table,
-- as left by 0001 + 0007 + 0008). Data is NOT restored.
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS "profilePictureUrl" character varying;
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS "profilePicturePublicId" character varying;

CREATE TABLE IF NOT EXISTS public.user_profile_photos (
  id SERIAL PRIMARY KEY,
  "userId" integer NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  url text NOT NULL,
  "storageKey" text NULL,
  "isPrimary" boolean NOT NULL DEFAULT false,
  "createdAt" timestamp NOT NULL DEFAULT NOW(),
  "position" integer NOT NULL DEFAULT 0
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_user_profile_photos_primary
  ON public.user_profile_photos ("userId")
  WHERE "isPrimary";
CREATE INDEX IF NOT EXISTS idx_user_profile_photos_user_order
  ON public.user_profile_photos ("userId", "isPrimary" DESC, "createdAt", id);
CREATE INDEX IF NOT EXISTS idx_user_profile_photos_user_position
  ON public.user_profile_photos ("userId", "position");
