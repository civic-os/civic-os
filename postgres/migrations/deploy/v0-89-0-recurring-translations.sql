-- Deploy civic_os:v0-89-0-recurring-translations
-- Requires: v0-88-0-signed-file-urls-translations
--
-- v0.89.0 -- UI strings for recurring series, seeded for the six core locales
-- (en for get_translation_defaults(), plus es/ar/fr/de/ps):
-- - error.recurrence_rule_unreadable: shown by the recurring time slot editor when
--   its schedule preview cannot read the rule (it used to guess a schedule that
--   ignored BYDAY and BYSETPOS, and checked conflicts against that guess).
-- - series.template_status_note: shown beside a Status column in the read-only
--   series template, which the template editor no longer offers (template
--   updates never change Status).
-- - a11y.include_in_template: accessible name of each property's "include"
--   checkbox in the series template editor, followed by the property name.
-- Instance-agnostic UI strings only: no schema change, no instance content.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'error.recurrence_rule_unreadable', 'en', 'This repeat rule cannot be read, so its schedule cannot be previewed. Check the repeat settings.'),
('ui', 'error.recurrence_rule_unreadable', 'es', 'No se puede leer esta regla de repetición, así que no se puede previsualizar su calendario. Revise la configuración de repetición.'),
('ui', 'error.recurrence_rule_unreadable', 'ar', 'تعذرت قراءة قاعدة التكرار هذه، لذا لا يمكن معاينة جدولها. تحقق من إعدادات التكرار.'),
('ui', 'error.recurrence_rule_unreadable', 'fr', 'Cette règle de répétition est illisible, son calendrier ne peut donc pas être prévisualisé. Vérifiez les paramètres de répétition.'),
('ui', 'error.recurrence_rule_unreadable', 'de', 'Diese Wiederholungsregel kann nicht gelesen werden, daher ist keine Vorschau des Zeitplans möglich. Prüfen Sie die Wiederholungseinstellungen.'),
('ui', 'error.recurrence_rule_unreadable', 'ps', 'د تکرار دا قاعده نه لوستل کېږي، نو د هغې د مهالوېش مخکتنه نه شي کېدای. د تکرار امستنې وګورئ.'),
('ui', 'series.template_status_note', 'en', 'Set when the schedule was created. Change an occurrence''s status through its actions.'),
('ui', 'series.template_status_note', 'es', 'Se fijó al crear el calendario. Cambie el estado de una ocurrencia mediante sus acciones.'),
('ui', 'series.template_status_note', 'ar', 'تم تعيينها عند إنشاء الجدول. غيّر حالة أي موعد من خلال إجراءاته.'),
('ui', 'series.template_status_note', 'fr', 'Défini à la création du calendrier. Modifiez le statut d''une occurrence par ses actions.'),
('ui', 'series.template_status_note', 'de', 'Wird beim Anlegen des Zeitplans festgelegt. Ändern Sie den Status eines Termins über seine Aktionen.'),
('ui', 'series.template_status_note', 'ps', 'دا د مهالوېش د جوړولو پر مهال ټاکل شوی. د یوې پېښې حالت د هغې د کړنو له لارې بدل کړئ.'),
('ui', 'a11y.include_in_template', 'en', 'Include in template'),
('ui', 'a11y.include_in_template', 'es', 'Incluir en la plantilla'),
('ui', 'a11y.include_in_template', 'ar', 'تضمين في القالب'),
('ui', 'a11y.include_in_template', 'fr', 'Inclure dans le modèle'),
('ui', 'a11y.include_in_template', 'de', 'In Vorlage aufnehmen'),
('ui', 'a11y.include_in_template', 'ps', 'په کينډۍ کې شامل کړئ')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
