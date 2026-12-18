-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Consent evidence retention (v0.97.0)
--
-- A signed consent form is kept while the consent can still matter and removed a set period after
-- the consent ended (revoked, or expired). The consent record stays: its status, dates and the
-- evidence_file reference are history. Only the file is deleted, through core's
-- metadata.delete_file(file_id, 'retention'): the file row stays as a deleted record with the
-- reason "Retention period ended", and the consolidated worker deletes the stored object and its
-- thumbnails after FILE_ORPHAN_TTL (default 7 days). Until then an operator can undo a wrong run
-- by clearing deleted_at on the file row.
--
-- The period is an instance setting (consent_evidence_retention_days, default 365), so
-- operators change it at /admin/config without a code change. The job runs daily.

BEGIN;

-- =====================================================
-- 1. SETTING
-- =====================================================

INSERT INTO metadata.instance_config_groups (group_key, display_name, description, icon, sort_order)
VALUES ('records', 'Records', 'How long records and their files are kept', 'inventory_2', 60)
ON CONFLICT (group_key) DO NOTHING;

INSERT INTO metadata.instance_config
  (config_key, config_type, display_name, description, group_key, sort_order, is_public, default_value)
VALUES
  ('consent_evidence_retention_days', 'integer', 'Consent evidence retention (days)',
   'Days after a consent is revoked or expires before its evidence file is deleted. The consent record is kept.',
   'records', 10, false, '365')
ON CONFLICT (config_key) DO NOTHING;

-- =====================================================
-- 2. JOB
-- =====================================================

CREATE OR REPLACE FUNCTION public.run_consent_evidence_retention()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, metadata
AS $$
DECLARE
  v_days    INT;
  v_deleted INT := 0;
  r RECORD;
BEGIN
  v_days := COALESCE(public.get_config('consent_evidence_retention_days')::INT, 365);
  IF v_days < 1 THEN
    RETURN jsonb_build_object(
      'success', false,
      'message', format('consent_evidence_retention_days must be at least 1, got %s', v_days));
  END IF;

  FOR r IN
    SELECT DISTINCT cc.evidence_file
    FROM public.client_consents cc
    JOIN metadata.statuses s ON s.id = cc.status_id
    JOIN metadata.files f ON f.id = cc.evidence_file
    WHERE s.entity_type = 'client_consent'
      AND s.status_key IN ('revoked', 'expired')
      AND COALESCE(cc.revoked_date, cc.expires_date) < CURRENT_DATE - v_days
      AND f.deleted_at IS NULL
  LOOP
    IF metadata.delete_file(r.evidence_file, 'retention') THEN
      v_deleted := v_deleted + 1;
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'success', true,
    'message', format('Deleted %s consent evidence files older than %s days', v_deleted, v_days),
    'details', jsonb_build_object('deleted', v_deleted, 'retention_days', v_days));
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('success', false, 'message', SQLERRM);
END;
$$;

-- The worker runs the job as the database owner; no API role calls it.
REVOKE EXECUTE ON FUNCTION public.run_consent_evidence_retention() FROM PUBLIC;

COMMENT ON FUNCTION public.run_consent_evidence_retention() IS
  'Daily job: deletes (metadata.delete_file, reason retention) the evidence files of consents revoked or expired more than consent_evidence_retention_days ago. Keeps the consent records.';

INSERT INTO metadata.scheduled_jobs (name, function_name, schedule, timezone, description)
VALUES ('consent_evidence_retention', 'run_consent_evidence_retention', '30 2 * * *', 'America/Detroit',
        'Deletes the evidence files of consents that ended more than the retention period ago')
ON CONFLICT (name) DO UPDATE SET
  function_name = EXCLUDED.function_name,
  schedule = EXCLUDED.schedule,
  timezone = EXCLUDED.timezone,
  description = EXCLUDED.description;

-- =====================================================
-- 3. TRANSLATIONS (the example's locales)
-- =====================================================

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
  ('instance_config_group', 'records.display_name', 'es', 'Registros'),
  ('instance_config_group', 'records.display_name', 'ar', 'السجلات'),
  ('instance_config_group', 'records.display_name', 'ps', 'ریکارډونه'),
  ('instance_config_group', 'records.display_name', 'fr', 'Dossiers'),
  ('instance_config_group', 'records.display_name', 'de', 'Datensätze'),

  ('instance_config', 'consent_evidence_retention_days.display_name', 'es', 'Conservación de pruebas de consentimiento (días)'),
  ('instance_config', 'consent_evidence_retention_days.display_name', 'ar', 'مدة الاحتفاظ بأدلة الموافقة (بالأيام)'),
  ('instance_config', 'consent_evidence_retention_days.display_name', 'ps', 'د رضایت د شواهدو ساتل (ورځې)'),
  ('instance_config', 'consent_evidence_retention_days.display_name', 'fr', 'Conservation des preuves de consentement (jours)'),
  ('instance_config', 'consent_evidence_retention_days.display_name', 'de', 'Aufbewahrung von Einwilligungsnachweisen (Tage)'),

  ('instance_config', 'consent_evidence_retention_days.description', 'es', 'Días después de que un consentimiento se revoca o vence antes de eliminar su archivo de prueba. Se conserva el registro del consentimiento.'),
  ('instance_config', 'consent_evidence_retention_days.description', 'ar', 'عدد الأيام بعد إلغاء الموافقة أو انتهائها قبل حذف ملف الدليل الخاص بها. يُحتفظ بسجل الموافقة.'),
  ('instance_config', 'consent_evidence_retention_days.description', 'ps', 'د رضایت له لغوه کېدو یا پای ته رسېدو وروسته هغه ورځې چې د هغه د شواهدو فایل تر ړنګېدو مخکې تېرېږي. د رضایت ریکارډ ساتل کېږي.'),
  ('instance_config', 'consent_evidence_retention_days.description', 'fr', 'Nombre de jours après la révocation ou l''expiration d''un consentement avant la suppression de son fichier de preuve. Le dossier du consentement est conservé.'),
  ('instance_config', 'consent_evidence_retention_days.description', 'de', 'Tage nach dem Widerruf oder Ablauf einer Einwilligung, bevor ihre Nachweisdatei gelöscht wird. Der Einwilligungsdatensatz bleibt erhalten.')
ON CONFLICT DO NOTHING;

COMMIT;
