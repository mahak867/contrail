-- Feed media from the app. Additive only.
--
-- The photo's main colour as "#rrggbb", measured on the device before upload and shown as the photo's placeholder
-- while it loads. Null for photos from older apps (they get the plain placeholder).
ALTER TABLE photos ADD COLUMN tint TEXT;
