-- Revert civic_os:v0-92-0-recurring-conflict-rpc
--
-- Restores preview_recurring_conflicts() as v0.76.5 left it (body, comment, PUBLIC revoked, granted to
-- authenticated) and public.schema_entities without recurring_conflict_rpc. A view column cannot be
-- removed in place, so the view is dropped and re-created, with everything built on it captured and
-- re-created around it (the v0.81.0 pattern, plus the row security policies that read it). Then drops the trigger, its function and the column:
-- the conflict function names stored in it are lost; the integrators' functions themselves stay.
-- Deletes only translation rows still holding the text this change seeded.

BEGIN;

-- ============================================================================
-- 1. preview_recurring_conflicts(), as v0.76.5 left it
-- ============================================================================

CREATE FUNCTION public.preview_recurring_conflicts(
  p_entity_table name,
  p_scope_column name,
  p_scope_value text,
  p_time_slot_column name,
  p_occurrences timestamp with time zone[]
) RETURNS TABLE(occurrence_index integer, occurrence_start timestamp with time zone,
                occurrence_end timestamp with time zone, has_conflict boolean,
                conflicting_id bigint, conflicting_display text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
AS $function$
DECLARE
    v_idx INTEGER := 0;
    v_start TIMESTAMPTZ;
    v_end TIMESTAMPTZ;
    v_slot TSTZRANGE;
    v_query TEXT;
    v_conflict RECORD;
    v_scope_type TEXT;
BEGIN
    IF current_user_id() IS NULL AND NOT metadata._is_db_admin() THEN
        RAISE EXCEPTION 'Authentication required';
    END IF;

    IF NOT has_permission(p_entity_table::text, 'read') AND NOT metadata._is_db_admin() THEN
        RAISE EXCEPTION 'Permission denied'
            USING HINT = format('Requires %s:read permission', p_entity_table);
    END IF;

    SELECT data_type INTO v_scope_type
    FROM information_schema.columns
    WHERE table_schema = 'public' AND table_name = p_entity_table AND column_name = p_scope_column;

    FOR v_idx IN 1..array_length(p_occurrences, 1)
    LOOP
        v_start := p_occurrences[v_idx][1];
        v_end := p_occurrences[v_idx][2];
        v_slot := tstzrange(v_start, v_end, '[)');

        v_query := format(
            'SELECT id, COALESCE(display_name, ''#'' || id::text) as display_name
             FROM public.%I WHERE %I = $1::%s AND %I && $2 LIMIT 1',
            p_entity_table, p_scope_column, COALESCE(v_scope_type, 'text'), p_time_slot_column
        );

        BEGIN
            EXECUTE v_query INTO v_conflict USING p_scope_value, v_slot;

            occurrence_index := v_idx;
            occurrence_start := v_start;
            occurrence_end := v_end;

            IF v_conflict.id IS NOT NULL THEN
                has_conflict := TRUE;
                conflicting_id := v_conflict.id;
                conflicting_display := v_conflict.display_name;
            ELSE
                has_conflict := FALSE;
                conflicting_id := NULL;
                conflicting_display := NULL;
            END IF;

            RETURN NEXT;
        EXCEPTION WHEN undefined_column THEN
            occurrence_index := v_idx;
            occurrence_start := v_start;
            occurrence_end := v_end;
            has_conflict := FALSE;
            conflicting_id := NULL;
            conflicting_display := NULL;
            RETURN NEXT;
        END;
    END LOOP;
END;
$function$;

COMMENT ON FUNCTION public.preview_recurring_conflicts(NAME, NAME, TEXT, NAME, TIMESTAMPTZ[]) IS
    'Preview conflicts before creating a recurring series.
     Returns table of occurrences with conflict status.
     Added in v0.19.0.';

REVOKE EXECUTE ON FUNCTION public.preview_recurring_conflicts(NAME, NAME, TEXT, NAME, TIMESTAMPTZ[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.preview_recurring_conflicts(NAME, NAME, TEXT, NAME, TIMESTAMPTZ[]) TO authenticated;

-- ============================================================================
-- 2. public.schema_entities without recurring_conflict_rpc
-- ============================================================================
-- 2a. Capture and drop everything built on the view (no CASCADE: an unexpected dependent that is
-- not a view stops the revert instead of vanishing).


CREATE TEMP TABLE _v092_dependent_views ON COMMIT DROP AS
WITH RECURSIVE chain AS (
  SELECT c.oid, 1 AS lvl
  FROM pg_depend d
  JOIN pg_rewrite r ON r.oid = d.objid
  JOIN pg_class c ON c.oid = r.ev_class
  WHERE d.classid = 'pg_rewrite'::regclass
    AND d.refclassid = 'pg_class'::regclass
    AND d.refobjid = 'public.schema_entities'::regclass
    AND c.oid <> d.refobjid
  UNION ALL
  SELECT c.oid, ch.lvl + 1
  FROM chain ch
  JOIN pg_depend d ON d.refobjid = ch.oid AND d.refclassid = 'pg_class'::regclass AND d.classid = 'pg_rewrite'::regclass
  JOIN pg_rewrite r ON r.oid = d.objid
  JOIN pg_class c ON c.oid = r.ev_class
  WHERE c.oid <> ch.oid
)
SELECT n.nspname AS nsp,
       c.relname AS rel,
       c.relkind AS kind,
       max(ch.lvl) AS lvl,
       pg_get_viewdef(c.oid) AS viewdef,
       array_to_string(c.reloptions, ',') AS options,
       obj_description(c.oid, 'pg_class') AS comment,
       (SELECT string_agg(format('GRANT %s ON %I.%I TO %s', a.privilege_type, n.nspname, c.relname,
                                 CASE WHEN a.grantee = 0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(a.grantee)) END), '; ')
        FROM aclexplode(c.relacl) a WHERE a.grantee <> c.relowner) AS grants
FROM chain ch
JOIN pg_class c ON c.oid = ch.oid
JOIN pg_namespace n ON n.oid = c.relnamespace
GROUP BY n.nspname, c.relname, c.relkind, c.oid;

-- Row security policies that read the view or one of its dependents (v0.81.2's menu_nodes_select
-- does), rebuilt from pg_policies after the views are back.
CREATE TEMP TABLE _v092_dependent_policies ON COMMIT DROP AS
SELECT DISTINCT
       format('DROP POLICY %I ON %I.%I', p.policyname, p.schemaname, p.tablename) AS drop_sql,
       format('CREATE POLICY %I ON %I.%I AS %s FOR %s TO %s%s%s',
              p.policyname, p.schemaname, p.tablename, p.permissive, p.cmd,
              (SELECT string_agg(CASE WHEN r = 'public' THEN 'PUBLIC' ELSE quote_ident(r) END, ', ') FROM unnest(p.roles) r),
              COALESCE(' USING (' || p.qual || ')', ''),
              COALESCE(' WITH CHECK (' || p.with_check || ')', '')) AS create_sql
FROM pg_depend d
JOIN pg_policy pol ON pol.oid = d.objid
JOIN pg_class t ON t.oid = pol.polrelid
JOIN pg_namespace tn ON tn.oid = t.relnamespace
JOIN pg_policies p ON p.schemaname = tn.nspname AND p.tablename = t.relname AND p.policyname = pol.polname
WHERE d.classid = 'pg_policy'::regclass
  AND d.refclassid = 'pg_class'::regclass
  AND (d.refobjid = 'public.schema_entities'::regclass
       OR d.refobjid IN (SELECT format('%I.%I', nsp, rel)::regclass FROM _v092_dependent_views));

DO $$
DECLARE r RECORD;
BEGIN
  IF EXISTS (SELECT 1 FROM _v092_dependent_views WHERE kind <> 'v') THEN
    RAISE EXCEPTION 'A materialized view depends on public.schema_entities; drop it before this revert';
  END IF;
  FOR r IN SELECT * FROM _v092_dependent_policies LOOP
    EXECUTE r.drop_sql;
  END LOOP;
  FOR r IN SELECT * FROM _v092_dependent_views ORDER BY lvl DESC, nsp, rel LOOP
    EXECUTE format('DROP VIEW %I.%I', r.nsp, r.rel);
  END LOOP;
END $$;

DROP VIEW public.schema_entities;

-- 2b. The v0.81.0 body

CREATE VIEW public.schema_entities AS
SELECT
    metadata.t('entity', tables.table_name::text || '.display_name',
      COALESCE(entities.display_name, tables.table_name::text)) AS display_name,
    COALESCE(entities.sort_order, 0) AS sort_order,
    metadata.t('entity', tables.table_name::text || '.description',
      entities.description) AS description,
    entities.search_fields,
    COALESCE(entities.show_map, false) AS show_map,
    entities.map_property_name,
    tables.table_name,
    has_permission(tables.table_name::text, 'create'::text) AS insert,
    has_permission(tables.table_name::text, 'read'::text) AS "select",
    has_permission(tables.table_name::text, 'update'::text) AS update,
    has_permission(tables.table_name::text, 'delete'::text) AS delete,
    COALESCE(entities.show_calendar, false) AS show_calendar,
    entities.calendar_property_name,
    entities.calendar_color_property,
    entities.payment_initiation_rpc,
    entities.payment_capture_mode,
    COALESCE(entities.enable_notes, false) AS enable_notes,
    COALESCE(entities.supports_recurring, false) AS supports_recurring,
    entities.recurring_property_name,
    (tables.table_type::text = 'VIEW'::text) AS is_view,
    entities.guided_form_key,
    entities.map_color_property,
    COALESCE(entities.is_rich_junction, false) AS is_rich_junction,
    entities.fulltext_search_column,
    entities.substring_search_column
FROM information_schema.tables
LEFT JOIN metadata.entities ON entities.table_name = tables.table_name::name
WHERE tables.table_schema::name = 'public'::name
  AND tables.table_type::text IN ('BASE TABLE', 'VIEW')
  AND (tables.table_type::text = 'BASE TABLE' OR entities.table_name IS NOT NULL)
  AND NOT (
    tables.table_type::text = 'VIEW' AND (
      tables.table_name::text LIKE 'schema_%'
      OR tables.table_name::text IN (
        'time_slot_series', 'time_slot_instances', 'civic_os_users', 'managed_users',
        'gallery_admin', 'photo_galleries', 'photo_gallery_files', 'photo_gallery_config'
      )
    )
  )
ORDER BY (COALESCE(entities.sort_order, 0)), tables.table_name;

COMMENT ON VIEW public.schema_entities IS
    'Entity metadata view. Updated in v0.58.0 to wrap display_name and description '
    'with metadata.t() for multi-language support.';

GRANT SELECT ON public.schema_entities TO web_anon, authenticated;

-- 2c. Re-create the dependent views from the captured definitions, parents first, then the policies.

DO $$
DECLARE r RECORD;
BEGIN
  FOR r IN SELECT * FROM _v092_dependent_views ORDER BY lvl, nsp, rel LOOP
    EXECUTE format('CREATE VIEW %I.%I AS %s', r.nsp, r.rel, regexp_replace(r.viewdef, ';\s*$', ''));
    IF r.options IS NOT NULL AND r.options <> '' THEN
      EXECUTE format('ALTER VIEW %I.%I SET (%s)', r.nsp, r.rel, r.options);
    END IF;
    IF r.comment IS NOT NULL THEN
      EXECUTE format('COMMENT ON VIEW %I.%I IS %L', r.nsp, r.rel, r.comment);
    END IF;
    IF r.grants IS NOT NULL THEN
      EXECUTE r.grants;
    END IF;
  END LOOP;
  FOR r IN SELECT * FROM _v092_dependent_policies LOOP
    EXECUTE r.create_sql;
  END LOOP;
END $$;

-- ============================================================================

-- ============================================================================
-- 3. The trigger, its function and the column
-- ============================================================================

DROP TRIGGER check_recurring_conflict_rpc ON metadata.entities;
DROP FUNCTION metadata.check_recurring_conflict_rpc();
ALTER TABLE metadata.entities DROP COLUMN recurring_conflict_rpc;

-- ============================================================================
-- 4. Translations still holding the seeded text
-- ============================================================================

DELETE FROM metadata.translations t
USING (VALUES
  ('series.conflicts_checking', 'en', 'Checking for overlaps with existing records…'),
  ('series.conflicts_checking', 'es', 'Buscando superposiciones con registros existentes…'),
  ('series.conflicts_checking', 'fr', 'Recherche de chevauchements avec des enregistrements existants…'),
  ('series.conflicts_checking', 'de', 'Überschneidungen mit vorhandenen Einträgen werden gesucht…'),
  ('series.conflicts_checking', 'ar', 'جارٍ البحث عن تداخلات مع السجلات الموجودة…'),
  ('series.conflicts_checking', 'ps', 'د موجودو ریکارډونو سره د ټکر لټون روان دی…'),
  ('series.conflicts_summary', 'en', 'Overlapping dates: {{count}} of {{total}}'),
  ('series.conflicts_summary', 'es', 'Fechas que se superponen: {{count}} de {{total}}'),
  ('series.conflicts_summary', 'fr', 'Dates qui se chevauchent : {{count}} sur {{total}}'),
  ('series.conflicts_summary', 'de', 'Überschneidende Termine: {{count}} von {{total}}'),
  ('series.conflicts_summary', 'ar', 'التواريخ المتداخلة: {{count}} من {{total}}'),
  ('series.conflicts_summary', 'ps', 'ټکر لرونکې نېټې: {{count}} له {{total}} څخه'),
  ('series.conflicts_none', 'en', 'No dates overlap existing records.'),
  ('series.conflicts_none', 'es', 'Ninguna fecha se superpone con registros existentes.'),
  ('series.conflicts_none', 'fr', 'Aucune date ne chevauche des enregistrements existants.'),
  ('series.conflicts_none', 'de', 'Kein Termin überschneidet sich mit vorhandenen Einträgen.'),
  ('series.conflicts_none', 'ar', 'لا يتداخل أي تاريخ مع السجلات الموجودة.'),
  ('series.conflicts_none', 'ps', 'هېڅ نېټه له موجودو ریکارډونو سره ټکر نه لري.'),
  ('series.conflicts_failed', 'en', 'Could not check for overlaps. You can still create the series.'),
  ('series.conflicts_failed', 'es', 'No se pudieron comprobar las superposiciones. Aún puede crear la serie.'),
  ('series.conflicts_failed', 'fr', 'Impossible de vérifier les chevauchements. Vous pouvez tout de même créer la série.'),
  ('series.conflicts_failed', 'de', 'Überschneidungen konnten nicht geprüft werden. Sie können die Serie trotzdem erstellen.'),
  ('series.conflicts_failed', 'ar', 'تعذّر التحقق من التداخلات. لا يزال بإمكانك إنشاء السلسلة.'),
  ('series.conflicts_failed', 'ps', 'ټکرونه ونه کتل شول. تاسو لا هم کولی شئ لړۍ جوړه کړئ.'),
  ('series.conflicts_overlaps', 'en', 'Overlaps'),
  ('series.conflicts_overlaps', 'es', 'Se superpone'),
  ('series.conflicts_overlaps', 'fr', 'Chevauchement'),
  ('series.conflicts_overlaps', 'de', 'Überschneidung'),
  ('series.conflicts_overlaps', 'ar', 'تداخل'),
  ('series.conflicts_overlaps', 'ps', 'ټکر'),
  ('series.preview_skip_note', 'en', 'Dates that break a scheduling rule are skipped when the series is created.'),
  ('series.preview_skip_note', 'es', 'Las fechas que incumplan una regla de programación se omiten al crear la serie.'),
  ('series.preview_skip_note', 'fr', 'Les dates qui enfreignent une règle de planification sont ignorées lors de la création de la série.'),
  ('series.preview_skip_note', 'de', 'Termine, die gegen eine Planungsregel verstoßen, werden beim Erstellen der Serie übersprungen.'),
  ('series.preview_skip_note', 'ar', 'تُتخطّى التواريخ التي تخالف قاعدة جدولة عند إنشاء السلسلة.'),
  ('series.preview_skip_note', 'ps', 'هغه نېټې چې د مهالوېش یو قاعده ماتوي، د لړۍ د جوړولو پر مهال پرېښودل کېږي.'),
  ('series.preview_limit_note', 'en', 'Only the first {{count}} dates are shown and checked. The series continues past them.'),
  ('series.preview_limit_note', 'es', 'Solo se muestran y se comprueban las primeras {{count}} fechas. La serie continúa después de ellas.'),
  ('series.preview_limit_note', 'fr', 'Seules les {{count}} premières dates sont affichées et vérifiées. La série continue au-delà.'),
  ('series.preview_limit_note', 'de', 'Nur die ersten {{count}} Termine werden angezeigt und geprüft. Die Serie geht darüber hinaus weiter.'),
  ('series.preview_limit_note', 'ar', 'تُعرض أول {{count}} تاريخًا فقط وتُفحص. تستمر السلسلة بعدها.'),
  ('series.preview_limit_note', 'ps', 'یوازې لومړۍ {{count}} نېټې ښودل کېږي او کتل کېږي. لړۍ له هغو وروسته هم دوام کوي.'),
  ('series.template_help', 'en', 'Unchecked fields are left out of new occurrences: they get their default value, or stay empty. A checked field left blank is saved empty.'),
  ('series.template_help', 'es', 'Los campos sin marcar no se incluyen en las nuevas repeticiones: toman su valor predeterminado o quedan vacíos. Un campo marcado que se deja en blanco se guarda vacío.'),
  ('series.template_help', 'fr', 'Les champs non cochés ne sont pas repris dans les nouvelles occurrences : ils prennent leur valeur par défaut ou restent vides. Un champ coché laissé vide est enregistré vide.'),
  ('series.template_help', 'de', 'Nicht angehakte Felder werden in neue Termine nicht übernommen: Sie erhalten ihren Standardwert oder bleiben leer. Ein angehaktes, leeres Feld wird leer gespeichert.'),
  ('series.template_help', 'ar', 'الحقول غير المحددة لا تُضمَّن في التكرارات الجديدة: تأخذ قيمتها الافتراضية أو تبقى فارغة. والحقل المحدد الذي يُترك فارغًا يُحفظ فارغًا.'),
  ('series.template_help', 'ps', 'ناټاکلې ساحې په نویو پېښو کې نه شاملېږي: خپل ډیفالټ ارزښت اخلي یا خالي پاتې کېږي. هغه ټاکلې ساحه چې خالي پرېښودل شي، خالي ساتل کېږي.'),
  ('series.template_required_warning', 'en', '{{field}} is required and has no default value. Unchecked, every new occurrence will fail to save.'),
  ('series.template_required_warning', 'es', '{{field}} es obligatorio y no tiene valor predeterminado. Si no se marca, ninguna repetición nueva podrá guardarse.'),
  ('series.template_required_warning', 'fr', '{{field}} est obligatoire et n''a pas de valeur par défaut. S''il n''est pas coché, aucune nouvelle occurrence ne pourra être enregistrée.'),
  ('series.template_required_warning', 'de', '{{field}} ist ein Pflichtfeld ohne Standardwert. Ohne Haken kann kein neuer Termin gespeichert werden.'),
  ('series.template_required_warning', 'ar', '{{field}} مطلوب وليس له قيمة افتراضية. إذا لم يُحدَّد، فسيفشل حفظ كل تكرار جديد.'),
  ('series.template_required_warning', 'ps', '{{field}} اړین دی او ډیفالټ ارزښت نه لري. که ونه ټاکل شي، هېڅ نوې پېښه به خوندي نه شي.'),
  ('a11y.opens_new_tab', 'en', 'Opens in a new tab'),
  ('a11y.opens_new_tab', 'es', 'Se abre en una pestaña nueva'),
  ('a11y.opens_new_tab', 'fr', 'S''ouvre dans un nouvel onglet'),
  ('a11y.opens_new_tab', 'de', 'Wird in einem neuen Tab geöffnet'),
  ('a11y.opens_new_tab', 'ar', 'يُفتح في علامة تبويب جديدة'),
  ('a11y.opens_new_tab', 'ps', 'په نوې ټب کې پرانیستل کېږي')
) AS seeded(source_key, locale, translated_text)
WHERE t.source_type = 'ui'
  AND t.source_key = seeded.source_key
  AND t.locale = seeded.locale
  AND t.translated_text = seeded.translated_text;

COMMIT;
