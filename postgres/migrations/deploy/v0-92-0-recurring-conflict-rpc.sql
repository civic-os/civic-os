-- Deploy civic_os:v0-92-0-recurring-conflict-rpc
-- Requires: v0-91-0-revoke-public-temp
--
-- v0.92.0 -- A conflict check the integrator writes for the create-series wizard (issue #203).
--
-- What counts as a conflict for a new recurring series is instance knowledge: the same room, any
-- booking at a single venue, or only the approved events that a later approval would collide with.
-- In the shipped examples the recurring entity (reservation_requests) has no exclusion constraint;
-- the constraints sit on the tables approval writes into, so no generic check of the entity finds
-- anything. The integrator writes one function and names it in
-- metadata.entities.recurring_conflict_rpc; the wizard calls it through PostgREST with the
-- caller's JWT and lists what it returns. The list is a warning and never blocks creation.
--
-- Contract (checked by a trigger on metadata.entities, error 22023 otherwise):
--   public.<name>(p_template jsonb, p_occurrences tstzrange[])
--   RETURNS TABLE(occurrence_index int, display_name text, entity_type text, entity_id text)
--   occurrence_index is 1-based into p_occurrences; entity_type and entity_id, when both are set,
--   link the row to its Detail page. SECURITY INVOKER is expected, so RLS decides what each
--   caller sees; a SECURITY DEFINER function is accepted with a NOTICE (it must guard itself).
--
-- public.schema_entities gains the column at its end through CREATE OR REPLACE, which keeps its
-- dependents, comment and grants. The view has no reloptions (a definer bridge by design), so
-- there are none to repeat.
--
-- preview_recurring_conflicts() is dropped: its only caller, the property-level recurring editor,
-- is removed in this release; it guessed the conflict rule from one scope column and returned, with
-- definer rights, display names that the caller's RLS may hide.
--
-- Seeds the six core locales for the wizard's overlap list and the series template help.

BEGIN;

-- ============================================================================
-- 1. The column and its contract check
-- ============================================================================

ALTER TABLE metadata.entities ADD COLUMN recurring_conflict_rpc NAME;

COMMENT ON COLUMN metadata.entities.recurring_conflict_rpc IS
  'Name of a function in public that the create-series wizard calls to list a new series'' '
  'overlaps: (p_template jsonb, p_occurrences tstzrange[]) RETURNS TABLE(occurrence_index int, '
  'display_name text, entity_type text, entity_id text). Write it SECURITY INVOKER so RLS applies. '
  'Added in v0.92.0.';

CREATE FUNCTION metadata.check_recurring_conflict_rpc()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
DECLARE
  v_proc regprocedure;
  v_retset BOOLEAN;
  v_secdef BOOLEAN;
  v_out TEXT;
  v_in TEXT;
  v_expected CONSTANT TEXT := 'occurrence_index integer, display_name text, entity_type text, entity_id text';
BEGIN
  IF NEW.recurring_conflict_rpc IS NULL THEN
    RETURN NEW;
  END IF;

  v_proc := to_regprocedure(format('public.%I(jsonb, tstzrange[])', NEW.recurring_conflict_rpc));
  IF v_proc IS NULL THEN
    RAISE EXCEPTION 'recurring_conflict_rpc %: no function public.%(jsonb, tstzrange[])',
      NEW.recurring_conflict_rpc, NEW.recurring_conflict_rpc
      USING ERRCODE = '22023',
            HINT = 'Create the function before naming it; see INTEGRATOR_GUIDE.md (Recurring Conflict Check).';
  END IF;

  SELECT p.proretset, p.prosecdef,
         (SELECT string_agg(format('%s %s', n, format_type(t, NULL)), ', ' ORDER BY i)
            FROM unnest(p.proargnames, p.proallargtypes, p.proargmodes) WITH ORDINALITY AS a(n, t, m, i)
           WHERE m IN ('o', 't')),
         -- PostgREST passes arguments by name, so the input names are part of the contract.
         (SELECT string_agg(n, ', ' ORDER BY i)
            FROM unnest(p.proargnames, p.proargmodes) WITH ORDINALITY AS a(n, m, i)
           WHERE m IN ('i', 'b'))
    INTO v_retset, v_secdef, v_out, v_in
    FROM pg_proc p
   WHERE p.oid = v_proc;

  IF NOT v_retset OR v_out IS DISTINCT FROM v_expected THEN
    RAISE EXCEPTION 'recurring_conflict_rpc %: public.%(jsonb, tstzrange[]) must return TABLE(%), not %',
      NEW.recurring_conflict_rpc, NEW.recurring_conflict_rpc, v_expected,
      COALESCE('TABLE(' || v_out || ')', format_type((SELECT prorettype FROM pg_proc WHERE oid = v_proc), NULL))
      USING ERRCODE = '22023';
  END IF;

  IF v_in IS DISTINCT FROM 'p_template, p_occurrences' THEN
    RAISE EXCEPTION 'recurring_conflict_rpc %: name the arguments p_template and p_occurrences (PostgREST calls by name), not %',
      NEW.recurring_conflict_rpc, COALESCE(v_in, 'unnamed arguments')
      USING ERRCODE = '22023';
  END IF;

  IF NOT has_function_privilege('authenticated', v_proc, 'EXECUTE') THEN
    RAISE NOTICE 'recurring_conflict_rpc %: authenticated cannot execute the function, so every check will fail until it is granted',
      NEW.recurring_conflict_rpc;
  END IF;

  IF v_secdef THEN
    RAISE NOTICE 'recurring_conflict_rpc %: the function is SECURITY DEFINER, so RLS does not decide what callers see; it must check access itself',
      NEW.recurring_conflict_rpc;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION metadata.check_recurring_conflict_rpc() FROM PUBLIC;

COMMENT ON FUNCTION metadata.check_recurring_conflict_rpc() IS
  'Refuses a metadata.entities.recurring_conflict_rpc that names no function with the conflict '
  'check signature, argument names and return columns (22023); notices a function authenticated '
  'cannot execute or one that is SECURITY DEFINER. Added in v0.92.0.';

CREATE TRIGGER check_recurring_conflict_rpc
  BEFORE INSERT OR UPDATE OF recurring_conflict_rpc ON metadata.entities
  FOR EACH ROW EXECUTE FUNCTION metadata.check_recurring_conflict_rpc();

-- ============================================================================
-- 2. public.schema_entities: the v0.81.0 body with recurring_conflict_rpc appended
-- ============================================================================

CREATE OR REPLACE VIEW public.schema_entities AS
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
    entities.substring_search_column,
    entities.recurring_conflict_rpc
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

-- ============================================================================
-- 3. Drop preview_recurring_conflicts()
-- ============================================================================

DROP FUNCTION public.preview_recurring_conflicts(NAME, NAME, TEXT, NAME, TIMESTAMPTZ[]);

-- ============================================================================
-- 4. UI strings: the wizard's overlap list and the series template help
-- ============================================================================

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'series.conflicts_checking', 'en', 'Checking for overlaps with existing records…'),
('ui', 'series.conflicts_checking', 'es', 'Buscando superposiciones con registros existentes…'),
('ui', 'series.conflicts_checking', 'fr', 'Recherche de chevauchements avec des enregistrements existants…'),
('ui', 'series.conflicts_checking', 'de', 'Überschneidungen mit vorhandenen Einträgen werden gesucht…'),
('ui', 'series.conflicts_checking', 'ar', 'جارٍ البحث عن تداخلات مع السجلات الموجودة…'),
('ui', 'series.conflicts_checking', 'ps', 'د موجودو ریکارډونو سره د ټکر لټون روان دی…'),
('ui', 'series.conflicts_summary', 'en', 'Overlapping dates: {{count}} of {{total}}'),
('ui', 'series.conflicts_summary', 'es', 'Fechas que se superponen: {{count}} de {{total}}'),
('ui', 'series.conflicts_summary', 'fr', 'Dates qui se chevauchent : {{count}} sur {{total}}'),
('ui', 'series.conflicts_summary', 'de', 'Überschneidende Termine: {{count}} von {{total}}'),
('ui', 'series.conflicts_summary', 'ar', 'التواريخ المتداخلة: {{count}} من {{total}}'),
('ui', 'series.conflicts_summary', 'ps', 'ټکر لرونکې نېټې: {{count}} له {{total}} څخه'),
('ui', 'series.conflicts_none', 'en', 'No dates overlap existing records.'),
('ui', 'series.conflicts_none', 'es', 'Ninguna fecha se superpone con registros existentes.'),
('ui', 'series.conflicts_none', 'fr', 'Aucune date ne chevauche des enregistrements existants.'),
('ui', 'series.conflicts_none', 'de', 'Kein Termin überschneidet sich mit vorhandenen Einträgen.'),
('ui', 'series.conflicts_none', 'ar', 'لا يتداخل أي تاريخ مع السجلات الموجودة.'),
('ui', 'series.conflicts_none', 'ps', 'هېڅ نېټه له موجودو ریکارډونو سره ټکر نه لري.'),
('ui', 'series.conflicts_failed', 'en', 'Could not check for overlaps. You can still create the series.'),
('ui', 'series.conflicts_failed', 'es', 'No se pudieron comprobar las superposiciones. Aún puede crear la serie.'),
('ui', 'series.conflicts_failed', 'fr', 'Impossible de vérifier les chevauchements. Vous pouvez tout de même créer la série.'),
('ui', 'series.conflicts_failed', 'de', 'Überschneidungen konnten nicht geprüft werden. Sie können die Serie trotzdem erstellen.'),
('ui', 'series.conflicts_failed', 'ar', 'تعذّر التحقق من التداخلات. لا يزال بإمكانك إنشاء السلسلة.'),
('ui', 'series.conflicts_failed', 'ps', 'ټکرونه ونه کتل شول. تاسو لا هم کولی شئ لړۍ جوړه کړئ.'),
('ui', 'series.conflicts_overlaps', 'en', 'Overlaps'),
('ui', 'series.conflicts_overlaps', 'es', 'Se superpone'),
('ui', 'series.conflicts_overlaps', 'fr', 'Chevauchement'),
('ui', 'series.conflicts_overlaps', 'de', 'Überschneidung'),
('ui', 'series.conflicts_overlaps', 'ar', 'تداخل'),
('ui', 'series.conflicts_overlaps', 'ps', 'ټکر'),
('ui', 'series.preview_skip_note', 'en', 'Dates that break a scheduling rule are skipped when the series is created.'),
('ui', 'series.preview_skip_note', 'es', 'Las fechas que incumplan una regla de programación se omiten al crear la serie.'),
('ui', 'series.preview_skip_note', 'fr', 'Les dates qui enfreignent une règle de planification sont ignorées lors de la création de la série.'),
('ui', 'series.preview_skip_note', 'de', 'Termine, die gegen eine Planungsregel verstoßen, werden beim Erstellen der Serie übersprungen.'),
('ui', 'series.preview_skip_note', 'ar', 'تُتخطّى التواريخ التي تخالف قاعدة جدولة عند إنشاء السلسلة.'),
('ui', 'series.preview_skip_note', 'ps', 'هغه نېټې چې د مهالوېش یو قاعده ماتوي، د لړۍ د جوړولو پر مهال پرېښودل کېږي.'),
('ui', 'series.preview_limit_note', 'en', 'Only the first {{count}} dates are shown and checked. The series continues past them.'),
('ui', 'series.preview_limit_note', 'es', 'Solo se muestran y se comprueban las primeras {{count}} fechas. La serie continúa después de ellas.'),
('ui', 'series.preview_limit_note', 'fr', 'Seules les {{count}} premières dates sont affichées et vérifiées. La série continue au-delà.'),
('ui', 'series.preview_limit_note', 'de', 'Nur die ersten {{count}} Termine werden angezeigt und geprüft. Die Serie geht darüber hinaus weiter.'),
('ui', 'series.preview_limit_note', 'ar', 'تُعرض أول {{count}} تاريخًا فقط وتُفحص. تستمر السلسلة بعدها.'),
('ui', 'series.preview_limit_note', 'ps', 'یوازې لومړۍ {{count}} نېټې ښودل کېږي او کتل کېږي. لړۍ له هغو وروسته هم دوام کوي.'),
('ui', 'series.template_help', 'en', 'Unchecked fields are left out of new occurrences: they get their default value, or stay empty. A checked field left blank is saved empty.'),
('ui', 'series.template_help', 'es', 'Los campos sin marcar no se incluyen en las nuevas repeticiones: toman su valor predeterminado o quedan vacíos. Un campo marcado que se deja en blanco se guarda vacío.'),
('ui', 'series.template_help', 'fr', 'Les champs non cochés ne sont pas repris dans les nouvelles occurrences : ils prennent leur valeur par défaut ou restent vides. Un champ coché laissé vide est enregistré vide.'),
('ui', 'series.template_help', 'de', 'Nicht angehakte Felder werden in neue Termine nicht übernommen: Sie erhalten ihren Standardwert oder bleiben leer. Ein angehaktes, leeres Feld wird leer gespeichert.'),
('ui', 'series.template_help', 'ar', 'الحقول غير المحددة لا تُضمَّن في التكرارات الجديدة: تأخذ قيمتها الافتراضية أو تبقى فارغة. والحقل المحدد الذي يُترك فارغًا يُحفظ فارغًا.'),
('ui', 'series.template_help', 'ps', 'ناټاکلې ساحې په نویو پېښو کې نه شاملېږي: خپل ډیفالټ ارزښت اخلي یا خالي پاتې کېږي. هغه ټاکلې ساحه چې خالي پرېښودل شي، خالي ساتل کېږي.'),
('ui', 'series.template_required_warning', 'en', '{{field}} is required and has no default value. Unchecked, every new occurrence will fail to save.'),
('ui', 'series.template_required_warning', 'es', '{{field}} es obligatorio y no tiene valor predeterminado. Si no se marca, ninguna repetición nueva podrá guardarse.'),
('ui', 'series.template_required_warning', 'fr', '{{field}} est obligatoire et n''a pas de valeur par défaut. S''il n''est pas coché, aucune nouvelle occurrence ne pourra être enregistrée.'),
('ui', 'series.template_required_warning', 'de', '{{field}} ist ein Pflichtfeld ohne Standardwert. Ohne Haken kann kein neuer Termin gespeichert werden.'),
('ui', 'series.template_required_warning', 'ar', '{{field}} مطلوب وليس له قيمة افتراضية. إذا لم يُحدَّد، فسيفشل حفظ كل تكرار جديد.'),
('ui', 'series.template_required_warning', 'ps', '{{field}} اړین دی او ډیفالټ ارزښت نه لري. که ونه ټاکل شي، هېڅ نوې پېښه به خوندي نه شي.'),
('ui', 'a11y.opens_new_tab', 'en', 'Opens in a new tab'),
('ui', 'a11y.opens_new_tab', 'es', 'Se abre en una pestaña nueva'),
('ui', 'a11y.opens_new_tab', 'fr', 'S''ouvre dans un nouvel onglet'),
('ui', 'a11y.opens_new_tab', 'de', 'Wird in einem neuen Tab geöffnet'),
('ui', 'a11y.opens_new_tab', 'ar', 'يُفتح في علامة تبويب جديدة'),
('ui', 'a11y.opens_new_tab', 'ps', 'په نوې ټب کې پرانیستل کېږي')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
