-- Deploy civic_os:v0-89-0-recurring-translations
-- Requires: v0-88-0-signed-file-urls-translations
--
-- v0.89.0 -- UI strings for recurring series, seeded for the six core locales
-- (en for get_translation_defaults(), plus es/ar/fr/de/ps):
-- - error.recurrence_rule_unreadable: shown by the recurring time slot editor when
--   its schedule preview cannot read the rule (it used to guess a schedule that
--   ignored BYDAY and BYSETPOS, and checked conflicts against that guess).
-- Instance-agnostic UI strings only: no schema change, no instance content.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'error.recurrence_rule_unreadable', 'en', 'This repeat rule cannot be read, so its schedule cannot be previewed. Check the repeat settings.'),
('ui', 'error.recurrence_rule_unreadable', 'es', 'No se puede leer esta regla de repetición, así que no se puede previsualizar su calendario. Revise la configuración de repetición.'),
('ui', 'error.recurrence_rule_unreadable', 'ar', 'تعذرت قراءة قاعدة التكرار هذه، لذا لا يمكن معاينة جدولها. تحقق من إعدادات التكرار.'),
('ui', 'error.recurrence_rule_unreadable', 'fr', 'Cette règle de répétition est illisible, son calendrier ne peut donc pas être prévisualisé. Vérifiez les paramètres de répétition.'),
('ui', 'error.recurrence_rule_unreadable', 'de', 'Diese Wiederholungsregel kann nicht gelesen werden, daher ist keine Vorschau des Zeitplans möglich. Prüfen Sie die Wiederholungseinstellungen.'),
('ui', 'error.recurrence_rule_unreadable', 'ps', 'د تکرار دا قاعده نه لوستل کېږي، نو د هغې د مهالوېش مخکتنه نه شي کېدای. د تکرار امستنې وګورئ.')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
