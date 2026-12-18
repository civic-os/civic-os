-- Deploy civic_os:v0-95-0-record-link-translations to pg
-- requires: v0-95-0-record-links
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Translations for v0.95.0 in the six core locales (en, es, fr, de, ar, ps):
--   constraint_message  record_link_duplicate_email, record_link_account_has_record
-- The English rows match metadata.constraint_messages, so the messages appear with their
-- defaults at /admin/translations.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('constraint_message', 'record_link_duplicate_email', 'en', 'Another record that is not linked to an account already uses this email address.'),
('constraint_message', 'record_link_duplicate_email', 'es', 'Otro registro que no está vinculado a una cuenta ya usa esta dirección de correo electrónico.'),
('constraint_message', 'record_link_duplicate_email', 'fr', 'Un autre enregistrement non lié à un compte utilise déjà cette adresse e-mail.'),
('constraint_message', 'record_link_duplicate_email', 'de', 'Ein anderer Datensatz, der mit keinem Konto verknüpft ist, verwendet diese E-Mail-Adresse bereits.'),
('constraint_message', 'record_link_duplicate_email', 'ar', 'يستخدم سجل آخر غير مرتبط بحساب عنوان البريد الإلكتروني هذا بالفعل.'),
('constraint_message', 'record_link_duplicate_email', 'ps', 'بل ریکارډ چې له کوم حساب سره تړلی نه دی، دا برېښنالیک پته دمخه کاروي.'),

('constraint_message', 'record_link_account_has_record', 'en', 'An account with this email address already has a record here.'),
('constraint_message', 'record_link_account_has_record', 'es', 'Una cuenta con esta dirección de correo electrónico ya tiene un registro aquí.'),
('constraint_message', 'record_link_account_has_record', 'fr', 'Un compte avec cette adresse e-mail a déjà un enregistrement ici.'),
('constraint_message', 'record_link_account_has_record', 'de', 'Ein Konto mit dieser E-Mail-Adresse hat hier bereits einen Datensatz.'),
('constraint_message', 'record_link_account_has_record', 'ar', 'يوجد بالفعل سجل هنا لحساب بعنوان البريد الإلكتروني هذا.'),
('constraint_message', 'record_link_account_has_record', 'ps', 'د دې برېښنالیک پتې یو حساب دمخه دلته ریکارډ لري.')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
