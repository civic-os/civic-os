-- Revert civic_os:v0-97-0-file-soft-delete from pg
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Restores hard delete. Rows marked deleted lose their soft-delete state and come back as live files;
-- a purged file's row then names objects that no longer exist, so its URLs fail. Before reverting on
-- an instance that has purged files, delete those rows (objects_purged_at IS NOT NULL) or accept
-- broken links in their place.

BEGIN;

-- The v0.87.0 claim query
CREATE OR REPLACE FUNCTION metadata.unclaimed_file_references(p_limit INTEGER DEFAULT 100)
RETURNS TABLE (
  file_id UUID,
  table_name NAME,
  column_name NAME,
  entity_id TEXT,
  s3_bucket TEXT,
  s3_original_key TEXT,
  s3_thumbnail_small_key TEXT,
  s3_thumbnail_medium_key TEXT,
  s3_thumbnail_large_key TEXT,
  seen_updated_at TIMESTAMPTZ
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
DECLARE
  v_staged UUID[];
  v_refs TEXT;
BEGIN
  SELECT array_agg(f.id) INTO v_staged
  FROM metadata.files f
  WHERE f.entity_id = ''
    AND f.entity_type <> 'photo_gallery'
    AND NOT metadata._file_thumbnail_job_live(f.id);

  IF v_staged IS NULL THEN
    RETURN;
  END IF;

  SELECT string_agg(
           format(
             'SELECT %L::name AS table_name, %L::name AS column_name, t.%I::text AS entity_id, %s AS sort_num, t.%I AS file_id FROM public.%I t WHERE t.%I = ANY ($1)',
             r.table_name, r.column_name, r.pk_name,
             CASE WHEN r.pk_numeric THEN format('t.%I::numeric', r.pk_name) ELSE 'NULL::numeric' END,
             r.column_name, r.table_name, r.column_name),
           ' UNION ALL ')
  INTO v_refs
  FROM metadata._file_reference_columns(true) r;

  IF v_refs IS NULL THEN
    RETURN;
  END IF;

  RETURN QUERY EXECUTE format(
    $q$
    WITH refs AS (%s),
    firsts AS (
      SELECT DISTINCT ON (r.file_id) r.file_id, r.table_name, r.column_name, r.entity_id
      FROM refs r
      ORDER BY r.file_id, r.table_name, r.sort_num NULLS LAST, r.entity_id, r.column_name
    )
    SELECT f.id, x.table_name, x.column_name, x.entity_id, f.s3_bucket::text, f.s3_original_key,
           f.s3_thumbnail_small_key, f.s3_thumbnail_medium_key, f.s3_thumbnail_large_key, f.updated_at
    FROM firsts x
    JOIN metadata.files f ON f.id = x.file_id
    ORDER BY f.created_at, f.id
    LIMIT $2
    $q$, v_refs)
  USING v_staged, p_limit;
END;
$$;

COMMENT ON FUNCTION metadata.unclaimed_file_references(INTEGER) IS
  'Staged files (entity_id = '''') that a public table references, one row per file with its first owner (table name, then lowest primary key), oldest first. Skips photo_gallery files and files with a live thumbnail job. seen_updated_at is the claim_file() compare-and-set token. Worker only. Since v0.87.0.';

DROP FUNCTION metadata.mark_file_purged(UUID, TEXT);
DROP FUNCTION metadata.files_to_purge(INTERVAL, INTEGER);
DROP FUNCTION metadata.delete_orphaned_galleries(INTEGER);
DROP FUNCTION metadata.mark_unreferenced_files(INTEGER);
DROP FUNCTION metadata._file_references_query();

-- The v0.88.0 view
DROP VIEW public.files;

CREATE VIEW public.files
WITH (security_invoker = true) AS
SELECT
  f.id,
  f.entity_type,
  f.entity_id,
  f.file_name,
  f.file_type,
  f.file_size,
  f.s3_key_prefix,
  f.s3_original_key,
  f.s3_thumbnail_small_key,
  f.s3_thumbnail_medium_key,
  f.s3_thumbnail_large_key,
  f.thumbnail_status,
  f.thumbnail_error,
  f.created_by,
  f.created_at,
  f.updated_at,
  f.s3_bucket,
  f.property_name,
  f.is_public,
  u.url,
  u.thumb_small_url,
  u.thumb_medium_url,
  u.thumb_large_url,
  metadata.file_download_url(f.s3_bucket, f.s3_original_key, f.file_name) AS download_url
FROM metadata.files f
LEFT JOIN LATERAL metadata.file_urls(
  f.s3_bucket, f.s3_original_key, f.s3_thumbnail_small_key, f.s3_thumbnail_medium_key,
  f.s3_thumbnail_large_key, f.is_public) u ON true;

COMMENT ON VIEW public.files IS
    'Files the caller may see (RLS on metadata.files, security_invoker) with their URLs: url and thumb_*_url are direct for public files and signed (valid at least 15 minutes) otherwise; download_url is signed and downloads under file_name. URLs are NULL until the S3 signing config is published. Read-only: writes go through RPCs. URL columns added in v0.88.0.';

GRANT SELECT ON public.files TO web_anon, authenticated;

-- The v0.39.0 stats and delete
CREATE OR REPLACE FUNCTION public.get_file_storage_stats()
RETURNS TABLE(total_count BIGINT, total_size_bytes BIGINT) AS $$
  SELECT COUNT(*)::BIGINT, COALESCE(SUM(file_size), 0)::BIGINT
  FROM metadata.files;
$$ LANGUAGE sql STABLE SECURITY INVOKER;

COMMENT ON FUNCTION public.get_file_storage_stats() IS
  'Get file storage statistics (count + total size). RLS-filtered per calling user (v0.39.0)';

-- CREATE OR REPLACE keeps the v0.97.0 SET search_path; drop it to restore the v0.39.0 definition exactly.
DROP FUNCTION public.delete_file_record(UUID);

CREATE FUNCTION public.delete_file_record(p_file_id UUID)
RETURNS void AS $$
DECLARE
  v_deleted BOOLEAN;
BEGIN
  -- Atomic ownership check + delete (eliminates TOCTOU race)
  WITH deleted AS (
    DELETE FROM metadata.files
    WHERE id = p_file_id
      AND (created_by = current_user_id() OR is_admin())
    RETURNING id
  )
  SELECT EXISTS(SELECT 1 FROM deleted) INTO v_deleted;

  IF NOT v_deleted THEN
    RAISE EXCEPTION 'Not authorized to delete this file or file not found'
      USING ERRCODE = '42501';
  END IF;
END;
$$ LANGUAGE plpgsql VOLATILE SECURITY DEFINER;

REVOKE EXECUTE ON FUNCTION public.delete_file_record(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_file_record(UUID) TO authenticated;

COMMENT ON FUNCTION public.delete_file_record IS
  'Delete a file record. Only file owner or admin can delete (v0.39.0)';

DROP FUNCTION metadata.delete_file(UUID, TEXT);
DROP FUNCTION metadata._file_deleted_reason_id(TEXT);

DROP TRIGGER check_file_deleted_reason ON metadata.files;
DROP FUNCTION metadata.check_file_deleted_reason();

DROP INDEX metadata.idx_files_owner_column;
DROP INDEX metadata.idx_files_unpurged_deleted;
DROP INDEX metadata.idx_files_deleted_reason;

ALTER TABLE metadata.files
  DROP CONSTRAINT files_purged_needs_deleted,
  DROP CONSTRAINT files_deleted_by_needs_deleted,
  DROP CONSTRAINT files_deleted_reason_paired,
  DROP COLUMN objects_purged_at,
  DROP COLUMN deleted_reason_id,
  DROP COLUMN deleted_by,
  DROP COLUMN deleted_at;

DELETE FROM metadata.translations
WHERE source_type = 'category' AND source_key LIKE 'file\_deleted\_reason.%';
DELETE FROM metadata.category_groups WHERE entity_type = 'file_deleted_reason'; -- cascades to its categories

NOTIFY pgrst, 'reload schema';

COMMIT;
