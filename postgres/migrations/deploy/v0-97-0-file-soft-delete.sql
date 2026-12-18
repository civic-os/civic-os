-- Deploy civic_os:v0-97-0-file-soft-delete to pg
-- requires: v0-96-0-record-invitation-translations
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- File soft delete (issue #165, v0.97.0). A deleted file keeps its metadata.files row as a record of
-- what was there, who deleted it, when and why; the consolidated worker deletes its S3 objects (the
-- original and the thumbnails) and stamps objects_purged_at. Design: docs/notes/FILE_DELETE_DESIGN.md.
--
--   category group file_deleted_reason           deleted, unreferenced, retention (translated)
--   metadata.files.deleted_at / deleted_by /     soft-delete state; both deleted_at and the reason, or neither
--     deleted_reason_id / objects_purged_at
--   public.delete_file_record(id)                now marks the file deleted (owner or admin), reason 'deleted'
--   metadata.delete_file(id, reason_key)         the same for integrator SQL (retention jobs), any reason but
--                                                'unreferenced'; closed to the API roles
--   public.files                                 adds the deleted columns and the translated reason; no URLs
--                                                for a deleted file
--   public.get_file_storage_stats()              counts only files whose objects are kept
--   metadata.mark_unreferenced_files(limit)      worker: marks claimed files their record no longer holds
--   metadata.files_to_purge(grace, limit)        worker: restores re-referenced files, returns the due ones
--   metadata.mark_file_purged(id, original_key)  worker: stamps objects_purged_at once the objects are gone
--
-- Worker functions live in metadata (not exposed by PostgREST), are SECURITY DEFINER with a fixed
-- search_path and are closed to PUBLIC. The category rows are seeded with ON CONFLICT DO NOTHING, so an
-- instance's own edits are kept.

BEGIN;

-- ---------------------------------------------------------------------------
-- 1. Deletion reasons: a core category group. Integrators may add reasons (a retention policy's own key);
--    'unreferenced' is the worker's and is never set by hand.
-- ---------------------------------------------------------------------------
INSERT INTO metadata.category_groups (entity_type, description) VALUES
  ('file_deleted_reason', 'Why a file was deleted. Core reasons: deleted, unreferenced, retention. Since v0.97.0.')
ON CONFLICT (entity_type) DO NOTHING;

INSERT INTO metadata.categories (entity_type, category_key, display_name, description, color, sort_order) VALUES
  ('file_deleted_reason', 'deleted', 'Deleted',
   'Deleted by its owner or an administrator. Its contents were removed right away.', '#6B7280', 1),
  ('file_deleted_reason', 'unreferenced', 'No longer used',
   'Replaced or removed from its record, or its record was deleted. Its contents are removed after a grace period, and the file is restored if a record uses it again before then.', '#9CA3AF', 2),
  ('file_deleted_reason', 'retention', 'Retention period ended',
   'Removed under a records retention policy. Its contents are removed after a grace period.', '#7C3AED', 3)
ON CONFLICT DO NOTHING;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
  ('category', 'file_deleted_reason.deleted.display_name', 'es', 'Eliminado'),
  ('category', 'file_deleted_reason.deleted.display_name', 'fr', 'Supprimé'),
  ('category', 'file_deleted_reason.deleted.display_name', 'de', 'Gelöscht'),
  ('category', 'file_deleted_reason.deleted.display_name', 'ar', 'محذوف'),
  ('category', 'file_deleted_reason.deleted.display_name', 'ps', 'ړنګ شوی'),
  ('category', 'file_deleted_reason.deleted.description', 'es', 'Eliminado por su propietario o por un administrador. Su contenido se quitó de inmediato.'),
  ('category', 'file_deleted_reason.deleted.description', 'fr', 'Supprimé par son propriétaire ou par un administrateur. Son contenu a été retiré immédiatement.'),
  ('category', 'file_deleted_reason.deleted.description', 'de', 'Von der Person, die die Datei hochgeladen hat, oder von einem Administrator gelöscht. Der Inhalt wurde sofort entfernt.'),
  ('category', 'file_deleted_reason.deleted.description', 'ar', 'حذفه مالكه أو أحد المسؤولين. أُزيل محتواه على الفور.'),
  ('category', 'file_deleted_reason.deleted.description', 'ps', 'د خپل خاوند یا یوه مدیر له خوا ړنګ شوی. منځپانګه یې سمدستي لرې شوه.'),
  ('category', 'file_deleted_reason.unreferenced.display_name', 'es', 'Ya no se usa'),
  ('category', 'file_deleted_reason.unreferenced.display_name', 'fr', 'Plus utilisé'),
  ('category', 'file_deleted_reason.unreferenced.display_name', 'de', 'Nicht mehr verwendet'),
  ('category', 'file_deleted_reason.unreferenced.display_name', 'ar', 'لم يعد مستخدمًا'),
  ('category', 'file_deleted_reason.unreferenced.display_name', 'ps', 'نور نه کارول کېږي'),
  ('category', 'file_deleted_reason.unreferenced.description', 'es', 'Se reemplazó o se quitó de su registro, o se eliminó su registro. Su contenido se quita tras un período de gracia, y el archivo se restaura si un registro vuelve a usarlo antes.'),
  ('category', 'file_deleted_reason.unreferenced.description', 'fr', 'Remplacé ou retiré de son enregistrement, ou son enregistrement a été supprimé. Son contenu est retiré après un délai de grâce, et le fichier est rétabli si un enregistrement l''utilise de nouveau d''ici là.'),
  ('category', 'file_deleted_reason.unreferenced.description', 'de', 'Ersetzt oder aus seinem Datensatz entfernt, oder der Datensatz wurde gelöscht. Der Inhalt wird nach einer Karenzzeit entfernt, und die Datei wird wiederhergestellt, wenn ein Datensatz sie vorher wieder verwendet.'),
  ('category', 'file_deleted_reason.unreferenced.description', 'ar', 'استُبدل أو أُزيل من سجله، أو حُذف سجله. يُزال محتواه بعد فترة سماح، ويُستعاد الملف إذا استخدمه سجل مرة أخرى قبل ذلك.'),
  ('category', 'file_deleted_reason.unreferenced.description', 'ps', 'بدل شوی یا له خپل ریکارډ څخه لرې شوی، یا یې ریکارډ ړنګ شوی. منځپانګه یې د مهلت له پای ته رسېدو وروسته لرې کېږي، او که تر هغه مخکې یو ریکارډ بیا وکاروي، دوتنه بېرته راګرځي.'),
  ('category', 'file_deleted_reason.retention.display_name', 'es', 'Fin del período de conservación'),
  ('category', 'file_deleted_reason.retention.display_name', 'fr', 'Fin de la durée de conservation'),
  ('category', 'file_deleted_reason.retention.display_name', 'de', 'Aufbewahrungsfrist abgelaufen'),
  ('category', 'file_deleted_reason.retention.display_name', 'ar', 'انتهت مدة الاحتفاظ'),
  ('category', 'file_deleted_reason.retention.display_name', 'ps', 'د ساتنې موده پای ته رسېدلې'),
  ('category', 'file_deleted_reason.retention.description', 'es', 'Quitado según una política de conservación de registros. Su contenido se quita tras un período de gracia.'),
  ('category', 'file_deleted_reason.retention.description', 'fr', 'Retiré en application d''une politique de conservation des dossiers. Son contenu est retiré après un délai de grâce.'),
  ('category', 'file_deleted_reason.retention.description', 'de', 'Aufgrund einer Aufbewahrungsrichtlinie entfernt. Der Inhalt wird nach einer Karenzzeit entfernt.'),
  ('category', 'file_deleted_reason.retention.description', 'ar', 'أُزيل بموجب سياسة الاحتفاظ بالسجلات. يُزال محتواه بعد فترة سماح.'),
  ('category', 'file_deleted_reason.retention.description', 'ps', 'د ریکارډونو د ساتنې د تګلارې له مخې لرې شوی. منځپانګه یې د مهلت له پای ته رسېدو وروسته لرې کېږي.')
ON CONFLICT DO NOTHING;

-- ---------------------------------------------------------------------------
-- 2. Soft-delete columns. A deleted row keeps its keys: they name the objects the worker deletes, and
--    after the purge they record where the file was.
-- ---------------------------------------------------------------------------
ALTER TABLE metadata.files
  ADD COLUMN deleted_at TIMESTAMPTZ,
  ADD COLUMN deleted_by UUID,
  ADD COLUMN deleted_reason_id INTEGER REFERENCES metadata.categories(id) ON DELETE RESTRICT,
  ADD COLUMN objects_purged_at TIMESTAMPTZ,
  ADD CONSTRAINT files_deleted_reason_paired CHECK ((deleted_at IS NULL) = (deleted_reason_id IS NULL)),
  ADD CONSTRAINT files_deleted_by_needs_deleted CHECK (deleted_by IS NULL OR deleted_at IS NOT NULL),
  ADD CONSTRAINT files_purged_needs_deleted CHECK (objects_purged_at IS NULL OR deleted_at IS NOT NULL);

COMMENT ON COLUMN metadata.files.deleted_at IS
  'When the file was deleted (soft delete: the row stays). NULL for a live file. Since v0.97.0.';
COMMENT ON COLUMN metadata.files.deleted_by IS
  'The user who deleted the file; NULL when the worker or an integrator job did. Since v0.97.0.';
COMMENT ON COLUMN metadata.files.deleted_reason_id IS
  'Why: a category in the file_deleted_reason group. Set exactly when deleted_at is. Since v0.97.0.';
COMMENT ON COLUMN metadata.files.objects_purged_at IS
  'When the worker deleted the S3 original and thumbnails. NULL while the objects may still exist. Since v0.97.0.';

CREATE INDEX idx_files_deleted_reason ON metadata.files (deleted_reason_id);
CREATE INDEX idx_files_unpurged_deleted ON metadata.files (deleted_at)
  WHERE deleted_at IS NOT NULL AND objects_purged_at IS NULL;
-- The sweep's anti-join starts from the live claimed files of one file column.
CREATE INDEX idx_files_owner_column ON metadata.files (entity_type, property_name)
  WHERE deleted_at IS NULL AND entity_id <> '';

-- The reason must come from the file_deleted_reason group (a foreign key cannot say which group).
CREATE FUNCTION metadata.check_file_deleted_reason()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, metadata
AS $$
BEGIN
  IF NEW.deleted_reason_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM metadata.categories c
    WHERE c.id = NEW.deleted_reason_id AND c.entity_type = 'file_deleted_reason'
  ) THEN
    RAISE EXCEPTION 'A file''s deleted reason must be a file_deleted_reason category, got id %', NEW.deleted_reason_id
      USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.check_file_deleted_reason() FROM PUBLIC;

CREATE TRIGGER check_file_deleted_reason
  BEFORE INSERT OR UPDATE OF deleted_reason_id ON metadata.files
  FOR EACH ROW EXECUTE FUNCTION metadata.check_file_deleted_reason();

-- ---------------------------------------------------------------------------
-- 3. Deleting a file marks it. The worker deletes the objects.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata._file_deleted_reason_id(p_reason_key TEXT)
RETURNS INTEGER
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
  SELECT c.id FROM metadata.categories c
  WHERE c.entity_type = 'file_deleted_reason' AND c.category_key = p_reason_key;
$$;

REVOKE EXECUTE ON FUNCTION metadata._file_deleted_reason_id(TEXT) FROM PUBLIC;

COMMENT ON FUNCTION metadata._file_deleted_reason_id(TEXT) IS
  'The id of a file_deleted_reason category by key, NULL when there is none. Internal. Since v0.97.0.';

CREATE OR REPLACE FUNCTION public.delete_file_record(p_file_id UUID)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata, public
AS $$
DECLARE
  v_file metadata.files;
  v_reason INTEGER;
BEGIN
  SELECT * INTO v_file FROM metadata.files f
  WHERE f.id = p_file_id
    AND (f.created_by = public.current_user_id() OR public.is_admin())
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not authorized to delete this file or file not found'
      USING ERRCODE = '42501';
  END IF;

  IF v_file.deleted_at IS NOT NULL THEN
    RETURN; -- already deleted: keep the first reason and time
  END IF;

  v_reason := metadata._file_deleted_reason_id('deleted');
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'The file_deleted_reason category ''deleted'' is missing'
      USING ERRCODE = '55000';
  END IF;

  UPDATE metadata.files f
  SET deleted_at = NOW(),
      deleted_by = public.current_user_id(),
      deleted_reason_id = v_reason,
      updated_at = NOW()
  WHERE f.id = p_file_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_file_record(UUID) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_file_record(UUID) TO authenticated;

COMMENT ON FUNCTION public.delete_file_record(UUID) IS
  'Delete a file: marks it deleted with reason ''deleted'' (the row stays; the worker deletes its objects at its next tick). Only the uploader or an admin; 42501 otherwise or when the file does not exist. Deleting a deleted file changes nothing. Since v0.39.0; soft delete since v0.97.0.';

CREATE FUNCTION metadata.delete_file(p_file_id UUID, p_reason_key TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
DECLARE
  v_reason INTEGER;
  v_deleted_at TIMESTAMPTZ;
BEGIN
  IF p_reason_key IS NULL OR p_reason_key = 'unreferenced' THEN
    RAISE EXCEPTION 'delete_file: give a file_deleted_reason key other than unreferenced, got %',
      COALESCE(p_reason_key, 'NULL')
      USING ERRCODE = '22023';
  END IF;

  v_reason := metadata._file_deleted_reason_id(p_reason_key);
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'delete_file: no file_deleted_reason category has the key %', p_reason_key
      USING ERRCODE = '22023',
            HINT = 'Add it to metadata.categories with entity_type = ''file_deleted_reason''.';
  END IF;

  SELECT f.deleted_at INTO v_deleted_at FROM metadata.files f WHERE f.id = p_file_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'delete_file: no file has the id %', p_file_id USING ERRCODE = 'P0002';
  END IF;
  IF v_deleted_at IS NOT NULL THEN
    RETURN false;
  END IF;

  UPDATE metadata.files f
  SET deleted_at = NOW(), deleted_by = NULL, deleted_reason_id = v_reason, updated_at = NOW()
  WHERE f.id = p_file_id;
  RETURN true;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.delete_file(UUID, TEXT) FROM PUBLIC;

COMMENT ON FUNCTION metadata.delete_file(UUID, TEXT) IS
  'Marks a file deleted for a reason (a file_deleted_reason key other than unreferenced, e.g. retention). Returns true when this call deleted it, false when it was already deleted. The worker deletes its objects after FILE_ORPHAN_TTL (key deleted: at its next tick). For integrator SQL such as retention jobs; not callable through the API. Raises 22023 for a missing or unknown reason, P0002 for an unknown file. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 4. public.files: the deleted state and its translated reason. A deleted file has no URLs, even
--    before its objects are purged.
-- ---------------------------------------------------------------------------
DROP VIEW public.files;

CREATE VIEW public.files WITH (security_invoker = true) AS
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
  CASE WHEN f.deleted_at IS NULL
       THEN metadata.file_download_url(f.s3_bucket, f.s3_original_key, f.file_name)
  END AS download_url,
  f.deleted_at,
  c.category_key::text AS deleted_reason_key,
  CASE WHEN c.id IS NOT NULL THEN
    metadata.t('category', c.entity_type || '.' || c.category_key || '.display_name', c.display_name)
  END AS deleted_reason,
  CASE WHEN c.id IS NOT NULL THEN
    metadata.t('category', c.entity_type || '.' || c.category_key || '.description', c.description)
  END AS deleted_reason_description,
  f.objects_purged_at
FROM metadata.files f
LEFT JOIN metadata.categories c ON c.id = f.deleted_reason_id
-- A NULL bucket makes file_urls() return NULLs without signing anything.
LEFT JOIN LATERAL metadata.file_urls(CASE WHEN f.deleted_at IS NULL THEN f.s3_bucket END, f.s3_original_key,
                                     f.s3_thumbnail_small_key, f.s3_thumbnail_medium_key,
                                     f.s3_thumbnail_large_key, f.is_public) u ON true;

COMMENT ON VIEW public.files IS
  'Files the caller may read (RLS on metadata.files), with display and download URLs: direct for public files, SigV4-signed otherwise (v0.88.0). A deleted file (v0.97.0) keeps its row with deleted_at, its reason (key, translated name and description) and objects_purged_at, and has no URLs. Read-only: writes go through RPCs.';

GRANT SELECT ON public.files TO web_anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_file_storage_stats()
RETURNS TABLE(total_count BIGINT, total_size_bytes BIGINT)
LANGUAGE sql
STABLE
SECURITY INVOKER
AS $$
  SELECT COUNT(*)::BIGINT, COALESCE(SUM(file_size), 0)::BIGINT
  FROM metadata.files
  WHERE objects_purged_at IS NULL;
$$;

COMMENT ON FUNCTION public.get_file_storage_stats() IS
  'File storage statistics (count and total size) of the files whose objects are kept: deleted files count until the worker purges them. RLS-filtered per calling user. Since v0.39.0; purged files left out since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 5. Worker: the SQL text that lists, from $1 (uuid[]), the ids some foreign key to metadata.files still
--    holds (the photo gallery junction included). NULL when no column references metadata.files.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata._file_references_query()
RETURNS TEXT
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
  SELECT format('SELECT array_agg(x) FROM (%s) s(x)',
                string_agg(format('SELECT t.%I FROM %I.%I t WHERE t.%I = ANY ($1)',
                                  r.column_name, r.schema_name, r.table_name, r.column_name),
                           ' UNION '))
  FROM metadata._file_reference_columns(false) r
  HAVING COUNT(*) > 0;
$$;

REVOKE EXECUTE ON FUNCTION metadata._file_references_query() FROM PUBLIC;

COMMENT ON FUNCTION metadata._file_references_query() IS
  'SQL returning the subset of $1 (uuid[]) that a foreign key to metadata.files holds; NULL when none exists. Internal to the file delete functions. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 6. Worker: mark claimed files that their record no longer holds. A file is a candidate when it was
--    uploaded for a file column (a public column with a foreign key to metadata.files) or a photo gallery
--    column (a public column with a foreign key to metadata.photo_galleries), is live, is older than a day
--    (an upload on an Edit page is referenced only when the record is saved), has no live thumbnail job,
--    and that column, or the gallery junction, no longer holds it. A candidate that any foreign key still
--    holds is left alone. Files with no property name (static assets, notes, action parameters) are never
--    candidates.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata.mark_unreferenced_files(p_limit INTEGER DEFAULT 500)
RETURNS INTEGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
#variable_conflict use_column
DECLARE
  v_sql TEXT;
  v_candidates UUID[];
  v_referenced UUID[];
  v_reason INTEGER;
  v_count INTEGER;
BEGIN
  v_reason := metadata._file_deleted_reason_id('unreferenced');
  IF v_reason IS NULL THEN
    RAISE EXCEPTION 'The file_deleted_reason category ''unreferenced'' is missing' USING ERRCODE = '55000';
  END IF;

  -- One anti-join per owner column: files uploaded for it that it no longer holds.
  SELECT string_agg(q, ' UNION ALL ') INTO v_sql
  FROM (
    SELECT format(
             'SELECT f.id, f.created_at FROM metadata.files f WHERE f.entity_type = %L AND f.property_name = %L'
             ' AND f.deleted_at IS NULL AND f.entity_id <> '''' AND f.created_at < NOW() - INTERVAL ''1 day'''
             ' AND NOT EXISTS (SELECT 1 FROM public.%I t WHERE t.%I = f.id)',
             r.table_name, r.column_name, r.table_name, r.column_name) AS q
    FROM metadata._file_reference_columns(false) r
    WHERE r.schema_name = 'public'
    UNION ALL
    SELECT format(
             'SELECT f.id, f.created_at FROM metadata.files f WHERE f.entity_type = %L AND f.property_name = %L'
             ' AND f.deleted_at IS NULL AND f.entity_id <> '''' AND f.created_at < NOW() - INTERVAL ''1 day'''
             ' AND NOT EXISTS (SELECT 1 FROM metadata.photo_gallery_files g WHERE g.file_id = f.id)',
             c.relname, a.attname)
    FROM pg_constraint con
    JOIN pg_class c ON c.oid = con.conrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
    WHERE con.contype = 'f'
      AND con.confrelid = 'metadata.photo_galleries'::regclass
      AND con.conparentid = 0
      AND cardinality(con.conkey) = 1
      AND n.nspname = 'public'
  ) parts;

  IF v_sql IS NULL THEN
    RETURN 0;
  END IF;

  EXECUTE format(
    'SELECT array_agg(c.id) FROM (SELECT DISTINCT ON (x.id) x.id, x.created_at FROM (%s) x) c', v_sql)
  INTO v_candidates;
  IF v_candidates IS NULL THEN
    RETURN 0;
  END IF;

  -- Any foreign key that still holds a candidate keeps it.
  v_sql := metadata._file_references_query();
  IF v_sql IS NOT NULL THEN
    EXECUTE v_sql INTO v_referenced USING v_candidates;
  END IF;

  WITH due AS (
    SELECT f.id
    FROM metadata.files f
    WHERE f.id = ANY (v_candidates)
      AND NOT (f.id = ANY (COALESCE(v_referenced, '{}'::uuid[])))
      AND f.deleted_at IS NULL
      AND NOT metadata._file_thumbnail_job_live(f.id)
    ORDER BY f.created_at, f.id
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  )
  UPDATE metadata.files f
  SET deleted_at = NOW(), deleted_by = NULL, deleted_reason_id = v_reason, updated_at = NOW()
  FROM due
  WHERE f.id = due.id;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.mark_unreferenced_files(INTEGER) FROM PUBLIC;

COMMENT ON FUNCTION metadata.mark_unreferenced_files(INTEGER) IS
  'Marks deleted, reason unreferenced, the claimed files (older than a day, no live thumbnail job) uploaded for a public file or photo gallery column that neither that column nor any other foreign key to metadata.files still holds. Returns how many it marked, at most p_limit. Worker only. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 6b. Worker: delete linked photo galleries that no column holds any more (a deleted record's gallery,
--     or one whose column was cleared). A gallery is a candidate when it is linked (entity_id set; drafts
--     are cleanup_draft_galleries()'s), unchanged for a day, and its entity type and property name name a
--     public column with a foreign key to metadata.photo_galleries. A candidate that any foreign key to
--     metadata.photo_galleries still holds is left alone. Its photo_gallery_files rows cascade, so the
--     same tick's mark_unreferenced_files() marks its images 'unreferenced', purged after the grace.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata.delete_orphaned_galleries(p_limit INTEGER DEFAULT 500)
RETURNS INTEGER
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
#variable_conflict use_column
DECLARE
  v_candidates UUID[];
  v_held_sql TEXT;
  v_held UUID[];
  v_count INTEGER;
BEGIN
  -- Linked galleries, unchanged for a day, whose column still exists.
  SELECT array_agg(g.id) INTO v_candidates
  FROM metadata.photo_galleries g
  WHERE g.entity_id IS NOT NULL
    AND g.updated_at < NOW() - INTERVAL '1 day'
    AND EXISTS (
      SELECT 1
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
      WHERE con.contype = 'f'
        AND con.confrelid = 'metadata.photo_galleries'::regclass
        AND con.conparentid = 0
        AND cardinality(con.conkey) = 1
        AND n.nspname = 'public'
        AND c.relname = g.entity_type
        AND a.attname = g.property_name);
  IF v_candidates IS NULL THEN
    RETURN 0;
  END IF;

  -- The candidates any foreign key to metadata.photo_galleries holds, in any schema, except the gallery's
  -- own image rows (photo_gallery_files), which belong to it and go with it.
  SELECT string_agg(format('SELECT t.%I FROM %I.%I t WHERE t.%I = ANY ($1)',
                           a.attname, n.nspname, c.relname, a.attname), ' UNION ')
  INTO v_held_sql
  FROM pg_constraint con
  JOIN pg_class c ON c.oid = con.conrelid
  JOIN pg_namespace n ON n.oid = c.relnamespace
  JOIN pg_attribute a ON a.attrelid = con.conrelid AND a.attnum = con.conkey[1]
  WHERE con.contype = 'f'
    AND con.confrelid = 'metadata.photo_galleries'::regclass
    AND con.conrelid <> 'metadata.photo_gallery_files'::regclass
    AND con.conparentid = 0
    AND cardinality(con.conkey) = 1;
  IF v_held_sql IS NOT NULL THEN
    EXECUTE format('SELECT array_agg(h) FROM (%s) held(h)', v_held_sql) INTO v_held USING v_candidates;
  END IF;

  WITH due AS (
    SELECT g.id
    FROM metadata.photo_galleries g
    WHERE g.id = ANY (v_candidates)
      AND NOT (g.id = ANY (COALESCE(v_held, '{}'::uuid[])))
      AND g.updated_at < NOW() - INTERVAL '1 day'
    ORDER BY g.updated_at, g.id
    LIMIT p_limit
    FOR UPDATE SKIP LOCKED
  )
  DELETE FROM metadata.photo_galleries g
  USING due
  WHERE g.id = due.id;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.delete_orphaned_galleries(INTEGER) FROM PUBLIC;

COMMENT ON FUNCTION metadata.delete_orphaned_galleries(INTEGER) IS
  'Deletes linked photo galleries (unchanged for a day) of a public gallery column that no foreign key to metadata.photo_galleries holds; their image rows cascade, and the same reconcile tick marks the images unreferenced. Returns how many it deleted, at most p_limit. Worker only. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 7. Worker: the deleted files whose objects are due for deletion. First restores 'unreferenced' files
--    that a foreign key holds again. Then returns, locked against other workers for this statement, the
--    claimed deleted files with kept objects and no live thumbnail job whose reason is 'deleted' or whose
--    grace has passed. A deleted staged file is purged like any other: unclaimed_file_references() skips
--    deleted files, and a claim that read the file before it was deleted fails its compare-and-set (the
--    delete moves updated_at), so a claim never copies a purged object.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata.files_to_purge(p_grace INTERVAL, p_limit INTEGER DEFAULT 100)
RETURNS TABLE (
  file_id UUID,
  s3_bucket TEXT,
  s3_original_key TEXT,
  s3_thumbnail_small_key TEXT,
  s3_thumbnail_medium_key TEXT,
  s3_thumbnail_large_key TEXT
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
#variable_conflict use_column
DECLARE
  v_unreferenced INTEGER;
  v_deleted INTEGER;
  v_marked UUID[];
  v_referenced UUID[];
  v_sql TEXT;
BEGIN
  IF p_grace IS NULL OR p_grace < INTERVAL '1 hour' THEN
    RAISE EXCEPTION 'files_to_purge: the grace must be at least 1 hour, got %', p_grace
      USING ERRCODE = '22023';
  END IF;

  v_unreferenced := metadata._file_deleted_reason_id('unreferenced');
  v_deleted := metadata._file_deleted_reason_id('deleted');

  -- Restore: an unreferenced file that a record holds again is live again.
  SELECT array_agg(f.id) INTO v_marked
  FROM metadata.files f
  WHERE f.deleted_at IS NOT NULL
    AND f.objects_purged_at IS NULL
    AND f.deleted_reason_id = v_unreferenced;

  IF v_marked IS NOT NULL THEN
    v_sql := metadata._file_references_query();
    IF v_sql IS NOT NULL THEN
      EXECUTE v_sql INTO v_referenced USING v_marked;
    END IF;
    IF v_referenced IS NOT NULL THEN
      UPDATE metadata.files f
      SET deleted_at = NULL, deleted_by = NULL, deleted_reason_id = NULL, updated_at = NOW()
      WHERE f.id = ANY (v_referenced)
        AND f.deleted_reason_id = v_unreferenced
        AND f.objects_purged_at IS NULL;
    END IF;
  END IF;

  RETURN QUERY
  SELECT f.id, f.s3_bucket::text, f.s3_original_key, f.s3_thumbnail_small_key,
         f.s3_thumbnail_medium_key, f.s3_thumbnail_large_key
  FROM metadata.files f
  WHERE f.deleted_at IS NOT NULL
    AND f.objects_purged_at IS NULL
    AND (f.deleted_reason_id = v_deleted OR f.deleted_at < NOW() - p_grace)
    AND NOT metadata._file_thumbnail_job_live(f.id)
  ORDER BY f.deleted_at, f.id
  LIMIT p_limit
  FOR UPDATE OF f SKIP LOCKED;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.files_to_purge(INTERVAL, INTEGER) FROM PUBLIC;

COMMENT ON FUNCTION metadata.files_to_purge(INTERVAL, INTEGER) IS
  'Restores unreferenced files that a foreign key holds again, then returns the deleted files whose objects are due for deletion: reason deleted at once, any other reason once p_grace (at least 1 hour) has passed since deleted_at; files with a live thumbnail job wait. The worker deletes the objects, then calls mark_file_purged(). Worker only. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 8. Worker: the objects are gone. Guarded by the original key the worker deleted, so a row whose keys
--    changed since files_to_purge() read it stays for the next tick.
-- ---------------------------------------------------------------------------
CREATE FUNCTION metadata.mark_file_purged(p_file_id UUID, p_original_key TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, metadata
AS $$
DECLARE
  v_count INTEGER;
BEGIN
  UPDATE metadata.files f
  SET objects_purged_at = NOW(), updated_at = NOW()
  WHERE f.id = p_file_id
    AND f.deleted_at IS NOT NULL
    AND f.objects_purged_at IS NULL
    AND f.s3_original_key IS NOT DISTINCT FROM p_original_key;
  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count = 1;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.mark_file_purged(UUID, TEXT) FROM PUBLIC;

COMMENT ON FUNCTION metadata.mark_file_purged(UUID, TEXT) IS
  'Stamps objects_purged_at on a deleted file once the worker has deleted its objects (or found them missing). The row keeps its keys. Returns false when the file is not deleted, already purged, or its original key is no longer p_original_key. Worker only. Since v0.97.0.';

-- ---------------------------------------------------------------------------
-- 9. The reconcile never claims a deleted staged file: its objects are, or are about to be, purged.
-- ---------------------------------------------------------------------------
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
    AND f.deleted_at IS NULL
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
  'Staged files (entity_id = '''') that a public table references, one row per file with its first owner (table name, then lowest primary key), oldest first. Skips photo_gallery files, deleted files (v0.97.0) and files with a live thumbnail job. seen_updated_at is the claim_file() compare-and-set token. Worker only. Since v0.87.0.';

NOTIFY pgrst, 'reload schema';

COMMIT;
