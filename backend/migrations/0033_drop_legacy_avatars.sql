-- Release B (decision 138): the legacy server-side profile photo is gone. A
-- profile photo is an end-to-end file that travels over the box since release
-- A; nothing reads or writes these any more. The avatar FILES under
-- MEDIA_DIR/avatars/ are deleted by hand at deploy, not by code.
--
-- Dropped WITHOUT CASCADE so an unexpected dependent aborts the boot instead
-- of vanishing. IF EXISTS keeps a dev database bootable, where TypeORM
-- `synchronize` no longer creates them (their entity/columns were removed).
-- The table goes first: nothing else references it, and its indexes
-- (uq_user_profile_photos_primary, idx_user_profile_photos_user_order,
-- idx_user_profile_photos_user_position) and its serial sequence go with it.
--
-- Data is NOT restored by the inverse (migrations/down/0033_*.down.sql): it
-- only re-creates the empty shape an image <= 0.2.118 needs to boot.
DROP TABLE IF EXISTS public.user_profile_photos;
ALTER TABLE public.users DROP COLUMN IF EXISTS "profilePictureUrl";
ALTER TABLE public.users DROP COLUMN IF EXISTS "profilePicturePublicId";
