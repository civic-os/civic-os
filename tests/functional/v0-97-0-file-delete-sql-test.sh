#!/bin/bash
# =============================================================================
# Functional Test: v0-97-0 file soft delete (SQL)
# =============================================================================
# Covers v0-97-0-file-soft-delete on throwaway tables, in one rolled-back transaction, so it runs on a bare
# migrated database (CI) as well as on an example stack:
#   - the file_deleted_reason category group (three keys, translated in five locales) and the reason
#     trigger (23514 for a category of another group), the three CHECK constraints;
#   - public.delete_file_record(): the uploader and an admin delete, anyone else gets 42501; it marks the
#     row (reason deleted, deleted_by) instead of removing it; a second call keeps the first reason, time
#     and deleter;
#   - metadata.delete_file(): any reason but unreferenced (22023 for that, NULL or an unknown key), P0002
#     for an unknown file, true then false;
#   - public.files: a deleted file has no URLs (signed or download) and a translated reason;
#     get_file_storage_stats() leaves out purged files;
#   - mark_unreferenced_files(): marks claimed files older than a day that their column no longer holds
#     (file and photo gallery columns), never one any foreign key holds, a staged file, a file without a
#     property name, a recent one or one with a live thumbnail job;
#   - delete_orphaned_galleries(): deletes linked galleries unchanged for a day that no foreign key holds,
#     oldest first up to the limit, and their image rows, so mark_unreferenced_files() then marks the images;
#     never a draft, a recent gallery, one its column or another foreign key holds, or one whose property is
#     not a gallery column;
#   - files_to_purge(): 22023 under 1 hour; reason deleted at once, others after the grace; restores a
#     re-referenced unreferenced file but not a retention one; includes deleted staged files; waits for a
#     live thumbnail job; leaves out purged files;
#   - mark_file_purged(): guarded by the original key; unclaimed_file_references() skips deleted files;
#   - every worker function is a definer with a fixed search_path, closed to web_anon and authenticated;
#     delete_file_record() is open to authenticated only; the view is security_invoker.
#
# Usage:
#   ./tests/functional/v0-97-0-file-delete-sql-test.sh
#
# Environment overrides (the psql user must be a superuser):
#   DATABASE_URL   postgres://postgres:securepassword123@localhost:15432/civic_os_db
#
# Copyright (C) 2023-2026 Civic OS, L3C
# AGPL-3.0-or-later
# =============================================================================

set -uo pipefail

DATABASE_URL="${DATABASE_URL:-postgres://postgres:securepassword123@localhost:15432/civic_os_db}"

RED='\033[0;31m'; GREEN='\033[0;32m'; BOLD='\033[1m'; NC='\033[0m'

echo -e "${BOLD}v0-97-0 file soft delete: SQL functions (rolled back)${NC}"

OUT=$(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -q -o /dev/null 2>&1 <<'SQL'
BEGIN;
SET LOCAL client_min_messages = notice;
SELECT set_config('request.jwt.claims', '{}', true);

CREATE FUNCTION pg_temp.expect_sqlstate(p_sql text, p_state text) RETURNS boolean LANGUAGE plpgsql AS $$
BEGIN
  EXECUTE p_sql;
  RETURN false;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE = p_state;
END $$;

CREATE FUNCTION pg_temp.as_claims(p_sub uuid, p_admin boolean) RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', json_build_object('sub', p_sub,
    'realm_access', json_build_object('roles', CASE WHEN p_admin THEN json_build_array('admin') ELSE json_build_array('user') END))::text, true)::void;
$$;
GRANT EXECUTE ON FUNCTION pg_temp.expect_sqlstate(text, text), pg_temp.as_claims(uuid, boolean) TO PUBLIC;

-- A file row with a record (entity '' = staged), a column and an age; 'pending' queues a thumbnail job.
CREATE FUNCTION pg_temp.file(p_id uuid, p_type text, p_entity text, p_prop text, p_age interval DEFAULT interval '2 days',
                             p_status text DEFAULT 'not_applicable', p_owner uuid DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO metadata.files (id, entity_type, entity_id, file_name, file_type, file_size, s3_bucket, s3_original_key,
                              s3_thumbnail_small_key, thumbnail_status, property_name)
  VALUES (p_id, p_type, p_entity, 'f.png', 'image/png', 10, 'test-bucket',
          p_type || '/' || CASE WHEN p_entity = '' THEN '_new' ELSE p_entity END || '/' || p_id || '/original.png',
          p_type || '/' || CASE WHEN p_entity = '' THEN '_new' ELSE p_entity END || '/' || p_id || '/thumb-small.jpg',
          p_status, p_prop);
  UPDATE metadata.files SET created_at = now() - p_age, created_by = p_owner WHERE id = p_id;
  RETURN p_id;
END $$;

CREATE FUNCTION pg_temp.deleted(p_id uuid) RETURNS text LANGUAGE sql AS $$
  SELECT coalesce(c.category_key::text, 'live') FROM metadata.files f
  LEFT JOIN metadata.categories c ON c.id = f.deleted_reason_id WHERE f.id = p_id
$$;

CREATE FUNCTION pg_temp.due(p_grace interval) RETURNS uuid[] LANGUAGE sql AS $$
  SELECT coalesce(array_agg(file_id), '{}') FROM metadata.files_to_purge(p_grace, 1000)
$$;

-- Fixed S3 config, so a live file has signed URLs to lose.
SELECT metadata.publish_deployment_config(jsonb_build_object(
  's3_access_key_id', 'TESTKEYID', 's3_secret_access_key', 'testsecret', 's3_region', 'us-east-1',
  's3_public_endpoint', 'http://files.example.test:9000', 's3_bucket', 'test-bucket'));

-- Owner, another user, an admin.
INSERT INTO metadata.civic_os_users (id, display_name) VALUES
  ('00000000-0000-4000-8000-0000000000a1', 'Owner'),
  ('00000000-0000-4000-8000-0000000000a2', 'Other'),
  ('00000000-0000-4000-8000-0000000000a3', 'Admin');

INSERT INTO metadata.photo_galleries (id, entity_type, property_name) VALUES
  ('00000000-0000-7000-8000-0000000000c1', 'fd_items', 'gallery');
CREATE TABLE public.fd_items (
  id BIGSERIAL PRIMARY KEY,
  doc UUID REFERENCES metadata.files(id),
  gallery UUID REFERENCES metadata.photo_galleries(id)
);
CREATE TABLE public.fd_other (id BIGSERIAL PRIMARY KEY, doc UUID REFERENCES metadata.files(id));

-- RPC files
SELECT pg_temp.file('00000000-0000-7000-8000-000000000001', 'fd_items', '1', 'doc', interval '1 hour', 'not_applicable', '00000000-0000-4000-8000-0000000000a1');
SELECT pg_temp.file('00000000-0000-7000-8000-000000000002', 'fd_items', '1', 'doc', interval '1 hour', 'not_applicable', '00000000-0000-4000-8000-0000000000a2');
SELECT pg_temp.file('00000000-0000-7000-8000-000000000003', 'fd_items', '1', 'doc', interval '1 hour');
-- sweep candidates
SELECT pg_temp.file('00000000-0000-7000-8000-000000000011', 'fd_items', '1', 'doc');                    -- unheld: marked
SELECT pg_temp.file('00000000-0000-7000-8000-000000000012', 'fd_items', '2', 'doc');                    -- held by its column
SELECT pg_temp.file('00000000-0000-7000-8000-000000000013', 'fd_items', '3', 'doc', interval '2 hours'); -- too recent
SELECT pg_temp.file('00000000-0000-7000-8000-000000000014', 'fd_items', '', 'doc');                     -- staged
SELECT pg_temp.file('00000000-0000-7000-8000-000000000015', 'fd_items', '4', NULL);                     -- no column
SELECT pg_temp.file('00000000-0000-7000-8000-000000000016', 'fd_items', '5', 'doc');                    -- held by fd_other
SELECT pg_temp.file('00000000-0000-7000-8000-000000000017', 'fd_items', '6', 'gallery');                -- in the gallery
SELECT pg_temp.file('00000000-0000-7000-8000-000000000018', 'fd_items', '6', 'gallery');                -- removed from it: marked
SELECT pg_temp.file('00000000-0000-7000-8000-000000000019', 'fd_items', '7', 'doc', interval '2 days', 'pending'); -- live job
-- purge candidates
SELECT pg_temp.file('00000000-0000-7000-8000-000000000021', 'fd_items', '', 'doc', interval '1 hour');   -- staged, referenced, deleted

INSERT INTO public.fd_items (id, doc) VALUES (2, '00000000-0000-7000-8000-000000000012'), (9, '00000000-0000-7000-8000-000000000021');
INSERT INTO public.fd_other (doc) VALUES ('00000000-0000-7000-8000-000000000016');
INSERT INTO metadata.photo_gallery_files (gallery_id, file_id) VALUES
  ('00000000-0000-7000-8000-0000000000c1', '00000000-0000-7000-8000-000000000017');
INSERT INTO metadata.category_groups (entity_type, description) VALUES ('fd_other_group', 'test') ON CONFLICT DO NOTHING;
INSERT INTO metadata.categories (entity_type, category_key, display_name) VALUES ('fd_other_group', 'x', 'X');

-- ---- seed, constraints, trigger ----------------------------------------------
DO $$
DECLARE
  v_other int := (SELECT id FROM metadata.categories WHERE entity_type = 'fd_other_group');
BEGIN
  ASSERT (SELECT string_agg(category_key, ',' ORDER BY sort_order) FROM metadata.categories
          WHERE entity_type = 'file_deleted_reason' AND category_key IN ('deleted', 'unreferenced', 'retention'))
         = 'deleted,unreferenced,retention', 'the three core reasons are seeded in order';
  ASSERT (SELECT count(*) FROM metadata.translations WHERE source_type = 'category'
          AND source_key LIKE 'file\_deleted\_reason.%' AND locale IN ('es', 'fr', 'de', 'ar', 'ps')) = 30,
         'name and description of each reason in five locales';
  ASSERT pg_temp.expect_sqlstate(format(
    'UPDATE metadata.files SET deleted_at = now(), deleted_reason_id = %s WHERE id = %L', v_other, '00000000-0000-7000-8000-000000000003'), '23514'),
    'a category of another group is refused';
  ASSERT pg_temp.expect_sqlstate(
    'UPDATE metadata.files SET deleted_at = now() WHERE id = ''00000000-0000-7000-8000-000000000003''', '23514'),
    'deleted_at needs a reason';
  ASSERT pg_temp.expect_sqlstate(
    'UPDATE metadata.files SET deleted_by = ''00000000-0000-4000-8000-0000000000a1'' WHERE id = ''00000000-0000-7000-8000-000000000003''', '23514'),
    'deleted_by needs deleted_at';
  ASSERT pg_temp.expect_sqlstate(
    'UPDATE metadata.files SET objects_purged_at = now() WHERE id = ''00000000-0000-7000-8000-000000000003''', '23514'),
    'objects_purged_at needs deleted_at';
END $$;

-- ---- delete_file_record() as API callers -------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000a2', false);
DO $$
BEGIN
  ASSERT pg_temp.expect_sqlstate('SELECT public.delete_file_record(''00000000-0000-7000-8000-000000000001'')', '42501'),
    'another user cannot delete the owner''s file';
  ASSERT pg_temp.expect_sqlstate('SELECT public.delete_file_record(''00000000-0000-7000-8000-0000000000ff'')', '42501'),
    'an unknown file is refused like a forbidden one';
END $$;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000a1', false);
SELECT public.delete_file_record('00000000-0000-7000-8000-000000000001');
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000a3', true);
SELECT public.delete_file_record('00000000-0000-7000-8000-000000000002');
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);

DO $$
BEGIN
  ASSERT (SELECT pg_temp.deleted(id) = 'deleted' AND deleted_by = '00000000-0000-4000-8000-0000000000a1' AND objects_purged_at IS NULL
          FROM metadata.files WHERE id = '00000000-0000-7000-8000-000000000001'), 'the owner''s delete marks the row';
  ASSERT (SELECT pg_temp.deleted(id) = 'deleted' AND deleted_by = '00000000-0000-4000-8000-0000000000a3'
          FROM metadata.files WHERE id = '00000000-0000-7000-8000-000000000002'), 'an admin deletes another user''s file';
  UPDATE metadata.files SET deleted_at = now() - interval '3 days' WHERE id = '00000000-0000-7000-8000-000000000001';
END $$;

-- a second delete, by an admin, keeps the first time and deleter
SET LOCAL ROLE authenticated;
SELECT pg_temp.as_claims('00000000-0000-4000-8000-0000000000a3', true);
SELECT public.delete_file_record('00000000-0000-7000-8000-000000000001');
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);

DO $$
DECLARE
  v_row public.files;
  v_live public.files;
BEGIN
  ASSERT (SELECT deleted_at < now() - interval '2 days' AND deleted_by = '00000000-0000-4000-8000-0000000000a1'
          FROM metadata.files WHERE id = '00000000-0000-7000-8000-000000000001'), 'deleting a deleted file changes nothing';

  -- ---- metadata.delete_file() ------------------------------------------------
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.delete_file(''00000000-0000-7000-8000-000000000003'', ''unreferenced'')', '22023'), 'unreferenced is the worker''s';
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.delete_file(''00000000-0000-7000-8000-000000000003'', NULL)', '22023'), 'a reason is required';
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.delete_file(''00000000-0000-7000-8000-000000000003'', ''nope'')', '22023'), 'an unknown key is refused';
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.delete_file(''00000000-0000-7000-8000-0000000000ff'', ''retention'')', 'P0002'), 'an unknown file';
  ASSERT metadata.delete_file('00000000-0000-7000-8000-000000000003', 'retention'), 'the first call deletes';
  ASSERT NOT metadata.delete_file('00000000-0000-7000-8000-000000000003', 'deleted'), 'the second reports it was already deleted';
  ASSERT (SELECT pg_temp.deleted(id) = 'retention' AND deleted_by IS NULL FROM metadata.files
          WHERE id = '00000000-0000-7000-8000-000000000003'), 'a job''s delete keeps its reason and no deleter';

  -- ---- public.files ----------------------------------------------------------
  SELECT * INTO v_live FROM public.files WHERE id = '00000000-0000-7000-8000-000000000011';
  ASSERT v_live.url IS NOT NULL AND v_live.thumb_small_url IS NOT NULL AND v_live.download_url IS NOT NULL
         AND v_live.deleted_at IS NULL AND v_live.deleted_reason_key IS NULL AND v_live.deleted_reason IS NULL,
         'a live file has URLs and no deleted state';
  SELECT * INTO v_row FROM public.files WHERE id = '00000000-0000-7000-8000-000000000003';
  ASSERT v_row.url IS NULL AND v_row.thumb_small_url IS NULL AND v_row.thumb_medium_url IS NULL
         AND v_row.thumb_large_url IS NULL AND v_row.download_url IS NULL, 'a deleted file has no URLs';
  ASSERT v_row.deleted_reason_key = 'retention' AND v_row.deleted_reason = 'Retention period ended'
         AND v_row.deleted_reason_description LIKE 'Removed under a records retention policy%', 'the reason in English';
  PERFORM set_config('request.headers', '{"accept-language": "es"}', true);
  ASSERT (SELECT deleted_reason FROM public.files WHERE id = '00000000-0000-7000-8000-000000000003') = 'Fin del período de conservación',
    'the reason is translated';
  PERFORM set_config('request.headers', '{}', true);
END $$;

-- ---- mark_unreferenced_files() -----------------------------------------------
DO $$
DECLARE
  v_n int;
BEGIN
  v_n := metadata.mark_unreferenced_files(10000);
  ASSERT v_n >= 2, format('at least the two test files were marked, got %s', v_n);
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000011') = 'unreferenced', 'a file its column no longer holds';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000018') = 'unreferenced', 'a photo removed from its gallery';
  ASSERT (SELECT deleted_by IS NULL FROM metadata.files WHERE id = '00000000-0000-7000-8000-000000000011'), 'no deleter';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000012') = 'live', 'held by its column';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000013') = 'live', 'under a day old';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000014') = 'live', 'staged files are the reconcile''s';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000015') = 'live', 'no property name';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000016') = 'live', 'held by another foreign key';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000017') = 'live', 'still in its gallery';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000019') = 'live', 'its thumbnail job is live';
  ASSERT metadata.mark_unreferenced_files(10000) = 0 OR pg_temp.deleted('00000000-0000-7000-8000-000000000012') = 'live',
    'a second run marks nothing new among the test files';
END $$;

-- ---- delete_orphaned_galleries() ---------------------------------------------
CREATE TABLE public.fd_gallery_holder (id BIGSERIAL PRIMARY KEY, gallery UUID REFERENCES metadata.photo_galleries(id));
INSERT INTO metadata.photo_galleries (id, entity_type, entity_id, property_name) VALUES
  ('00000000-0000-7000-8000-0000000000c2', 'fd_items', '20', 'gallery'),   -- its record is gone: deleted
  ('00000000-0000-7000-8000-0000000000c3', 'fd_items', '21', 'gallery'),   -- held by its column
  ('00000000-0000-7000-8000-0000000000c4', 'fd_items', '22', 'gallery'),   -- changed an hour ago
  ('00000000-0000-7000-8000-0000000000c5', 'fd_items', NULL, 'gallery'),   -- a draft
  ('00000000-0000-7000-8000-0000000000c6', 'fd_items', '23', 'doc'),       -- not a gallery column
  ('00000000-0000-7000-8000-0000000000c7', 'fd_items', '24', 'gallery'),   -- held by another foreign key
  ('00000000-0000-7000-8000-0000000000c8', 'fd_items', '25', 'gallery');   -- deleted on the second call
SELECT pg_temp.file('00000000-0000-7000-8000-000000000031', 'fd_items', '20', 'gallery');
SELECT pg_temp.file('00000000-0000-7000-8000-000000000032', 'fd_items', '21', 'gallery');
INSERT INTO metadata.photo_gallery_files (gallery_id, file_id) VALUES
  ('00000000-0000-7000-8000-0000000000c2', '00000000-0000-7000-8000-000000000031'),
  ('00000000-0000-7000-8000-0000000000c3', '00000000-0000-7000-8000-000000000032');
INSERT INTO public.fd_items (id, gallery) VALUES (21, '00000000-0000-7000-8000-0000000000c3');
INSERT INTO public.fd_gallery_holder (gallery) VALUES ('00000000-0000-7000-8000-0000000000c7');
-- after the image rows, whose trigger touches updated_at; c2 is the oldest gallery in the database
UPDATE metadata.photo_galleries SET updated_at = CASE id
    WHEN '00000000-0000-7000-8000-0000000000c2' THEN timestamptz '2000-01-01'
    WHEN '00000000-0000-7000-8000-0000000000c4' THEN now() - interval '1 hour'
    ELSE now() - interval '2 days' END
WHERE id IN ('00000000-0000-7000-8000-0000000000c2', '00000000-0000-7000-8000-0000000000c3', '00000000-0000-7000-8000-0000000000c4',
             '00000000-0000-7000-8000-0000000000c5', '00000000-0000-7000-8000-0000000000c6', '00000000-0000-7000-8000-0000000000c7',
             '00000000-0000-7000-8000-0000000000c8');

DO $$
DECLARE
  v_gone uuid[];
BEGIN
  ASSERT metadata.delete_orphaned_galleries(1) = 1, 'the limit caps the deletes';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.photo_galleries WHERE id = '00000000-0000-7000-8000-0000000000c2'), 'oldest first';
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.photo_gallery_files WHERE gallery_id = '00000000-0000-7000-8000-0000000000c2'),
    'its image rows cascade';
  ASSERT metadata.delete_orphaned_galleries(10000) >= 1, 'the second call deletes the rest';
  SELECT coalesce(array_agg(x), '{}') INTO v_gone FROM unnest(ARRAY[
    '00000000-0000-7000-8000-0000000000c3', '00000000-0000-7000-8000-0000000000c4', '00000000-0000-7000-8000-0000000000c5',
    '00000000-0000-7000-8000-0000000000c6', '00000000-0000-7000-8000-0000000000c7', '00000000-0000-7000-8000-0000000000c8']::uuid[]) x
  WHERE NOT EXISTS (SELECT 1 FROM metadata.photo_galleries g WHERE g.id = x);
  ASSERT v_gone = ARRAY['00000000-0000-7000-8000-0000000000c8']::uuid[],
    format('only c8 is deleted; held, recent, draft and non-gallery ones stay, deleted: %s', v_gone);
  ASSERT metadata.mark_unreferenced_files(10000) >= 1, 'the images are marked next';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000031') = 'unreferenced', 'an image of a deleted gallery';
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000032') = 'live', 'an image of a held gallery';
END $$;

-- ---- files_to_purge() / mark_file_purged() -----------------------------------
DO $$
DECLARE
  v_due uuid[];
BEGIN
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.files_to_purge(interval ''30 minutes'')', '22023'), 'grace under 1 hour';
  ASSERT pg_temp.expect_sqlstate('SELECT metadata.files_to_purge(NULL)', '22023'), 'grace NULL';

  -- staged file 21 is deleted by its owner before the reconcile claims it
  PERFORM metadata.delete_file('00000000-0000-7000-8000-000000000021', 'deleted');
  ASSERT NOT EXISTS (SELECT 1 FROM metadata.unclaimed_file_references(1000)
                     WHERE file_id = '00000000-0000-7000-8000-000000000021'), 'the reconcile skips a deleted staged file';

  v_due := pg_temp.due(interval '7 days');
  ASSERT '00000000-0000-7000-8000-000000000001' = ANY (v_due), 'reason deleted: at once';
  ASSERT '00000000-0000-7000-8000-000000000021' = ANY (v_due), 'a deleted staged file too';
  ASSERT NOT '00000000-0000-7000-8000-000000000003' = ANY (v_due), 'retention waits for the grace';
  ASSERT NOT '00000000-0000-7000-8000-000000000011' = ANY (v_due), 'unreferenced waits for the grace';

  -- re-referenced before the grace: the unreferenced file comes back, the retention one stays deleted
  INSERT INTO public.fd_items (id, doc) VALUES (1, '00000000-0000-7000-8000-000000000011');
  INSERT INTO public.fd_other (doc) VALUES ('00000000-0000-7000-8000-000000000003');
  UPDATE metadata.files SET deleted_at = now() - interval '8 days'
  WHERE id IN ('00000000-0000-7000-8000-000000000011', '00000000-0000-7000-8000-000000000003', '00000000-0000-7000-8000-000000000018');
  v_due := pg_temp.due(interval '7 days');
  ASSERT pg_temp.deleted('00000000-0000-7000-8000-000000000011') = 'live'
         AND (SELECT deleted_at IS NULL AND deleted_by IS NULL FROM metadata.files WHERE id = '00000000-0000-7000-8000-000000000011'),
         'a re-referenced unreferenced file is restored';
  ASSERT NOT '00000000-0000-7000-8000-000000000011' = ANY (v_due), 'and not purged';
  ASSERT '00000000-0000-7000-8000-000000000003' = ANY (v_due), 'retention past the grace, even when referenced';
  ASSERT '00000000-0000-7000-8000-000000000018' = ANY (v_due), 'unreferenced past the grace';

  -- a deleted file with a live thumbnail job waits
  PERFORM metadata.delete_file('00000000-0000-7000-8000-000000000019', 'deleted');
  ASSERT NOT '00000000-0000-7000-8000-000000000019' = ANY (pg_temp.due(interval '7 days')), 'a live thumbnail job holds the purge';

  -- mark_file_purged()
  ASSERT NOT metadata.mark_file_purged('00000000-0000-7000-8000-000000000001', 'some/other/key'), 'a changed key is refused';
  ASSERT NOT metadata.mark_file_purged('00000000-0000-7000-8000-000000000012',
               'fd_items/2/00000000-0000-7000-8000-000000000012/original.png'), 'a live file cannot be purged';
  ASSERT metadata.mark_file_purged('00000000-0000-7000-8000-000000000001',
           'fd_items/1/00000000-0000-7000-8000-000000000001/original.png'), 'the original key matches';
  ASSERT NOT metadata.mark_file_purged('00000000-0000-7000-8000-000000000001',
               'fd_items/1/00000000-0000-7000-8000-000000000001/original.png'), 'only once';
  ASSERT (SELECT objects_purged_at IS NOT NULL AND s3_original_key IS NOT NULL FROM metadata.files
          WHERE id = '00000000-0000-7000-8000-000000000001'), 'the row keeps its keys';
  ASSERT NOT '00000000-0000-7000-8000-000000000001' = ANY (pg_temp.due(interval '7 days')), 'a purged file is done';

  -- get_file_storage_stats() counts kept objects only
  ASSERT (SELECT total_count FROM public.get_file_storage_stats())
         = (SELECT count(*) FROM metadata.files WHERE objects_purged_at IS NULL), 'purged files are not counted';
  ASSERT (SELECT total_size_bytes FROM public.get_file_storage_stats())
         = (SELECT coalesce(sum(file_size), 0) FROM metadata.files WHERE objects_purged_at IS NULL), 'nor their size';
END $$;

-- ---- privileges --------------------------------------------------------------
DO $$
DECLARE
  v_fn regprocedure;
BEGIN
  FOREACH v_fn IN ARRAY ARRAY[
    'metadata.delete_file(uuid, text)', 'metadata._file_deleted_reason_id(text)', 'metadata._file_references_query()',
    'metadata.mark_unreferenced_files(integer)', 'metadata.delete_orphaned_galleries(integer)', 'metadata.files_to_purge(interval, integer)',
    'metadata.mark_file_purged(uuid, text)', 'metadata.unclaimed_file_references(integer)']::regprocedure[]
  LOOP
    ASSERT (SELECT prosecdef AND array_to_string(proconfig, ',') LIKE 'search_path=%' FROM pg_proc WHERE oid = v_fn),
      format('%s is a definer with a fixed search_path', v_fn);
    ASSERT NOT has_function_privilege('web_anon', v_fn, 'EXECUTE') AND NOT has_function_privilege('authenticated', v_fn, 'EXECUTE'),
      format('%s is closed to the API roles', v_fn);
  END LOOP;
  ASSERT has_function_privilege('authenticated', 'public.delete_file_record(uuid)', 'EXECUTE')
         AND NOT has_function_privilege('web_anon', 'public.delete_file_record(uuid)', 'EXECUTE'), 'delete_file_record: authenticated only';
  ASSERT NOT has_function_privilege('web_anon', 'metadata.check_file_deleted_reason()', 'EXECUTE'), 'the trigger function is closed';
  ASSERT (SELECT 'security_invoker=true' = ANY (reloptions) FROM pg_class WHERE oid = 'public.files'::regclass),
    'public.files is security_invoker';
  RAISE NOTICE 'ALL ASSERTIONS PASSED';
END $$;

ROLLBACK;
SQL
)
RC=$?

if [ $RC -eq 0 ] && grep -q "ALL ASSERTIONS PASSED" <<<"$OUT"; then
  echo -e "${GREEN}PASS${NC}: file soft delete SQL functions"
  exit 0
fi
echo "$OUT"
echo -e "${RED}FAIL${NC}: file soft delete SQL functions"
exit 1
