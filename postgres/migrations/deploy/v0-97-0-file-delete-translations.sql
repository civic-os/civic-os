-- Deploy civic_os:v0-97-0-file-delete-translations to pg
-- requires: v0-97-0-file-soft-delete
--
-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Translations for v0.97.0 in the six core locales (en, es, fr, de, ar, ps):
--   ui  file.deleted, file.deleted_on (the Deleted chip on file fields), file.delete_* (the Delete
--       action on /admin/files), file.filter_* (its status and reason filters) and a11y.delete_file.
-- The English rows match src/app/i18n/en.translations.ts, so they appear with their defaults at
-- /admin/translations. The deletion reasons themselves are file_deleted_reason categories,
-- translated in v0-97-0-file-soft-delete.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'file.deleted', 'en', 'Deleted'),
('ui', 'file.deleted', 'es', 'Eliminado'),
('ui', 'file.deleted', 'fr', 'Supprimé'),
('ui', 'file.deleted', 'de', 'Gelöscht'),
('ui', 'file.deleted', 'ar', 'محذوف'),
('ui', 'file.deleted', 'ps', 'ړنګ شوی'),
('ui', 'file.deleted_on', 'en', 'Deleted on {{date}}'),
('ui', 'file.deleted_on', 'es', 'Eliminado el {{date}}'),
('ui', 'file.deleted_on', 'fr', 'Supprimé le {{date}}'),
('ui', 'file.deleted_on', 'de', 'Gelöscht am {{date}}'),
('ui', 'file.deleted_on', 'ar', 'حُذف في {{date}}'),
('ui', 'file.deleted_on', 'ps', 'په {{date}} ړنګ شو'),
('ui', 'file.delete_title', 'en', 'Delete File'),
('ui', 'file.delete_title', 'es', 'Eliminar archivo'),
('ui', 'file.delete_title', 'fr', 'Supprimer le fichier'),
('ui', 'file.delete_title', 'de', 'Datei löschen'),
('ui', 'file.delete_title', 'ar', 'حذف الملف'),
('ui', 'file.delete_title', 'ps', 'دوتنه ړنګول'),
('ui', 'file.delete_confirm', 'en', 'Delete {{name}}? Its stored copy and previews are removed. Records that use it will show it as deleted.'),
('ui', 'file.delete_confirm', 'es', '¿Eliminar {{name}}? Se quitan su copia almacenada y sus vistas previas. Los registros que lo usan lo mostrarán como eliminado.'),
('ui', 'file.delete_confirm', 'fr', 'Supprimer {{name}} ? Sa copie stockée et ses aperçus sont retirés. Les enregistrements qui l''utilisent l''afficheront comme supprimé.'),
('ui', 'file.delete_confirm', 'de', '{{name}} löschen? Die gespeicherte Kopie und die Vorschauen werden entfernt. Datensätze, die die Datei verwenden, zeigen sie als gelöscht an.'),
('ui', 'file.delete_confirm', 'ar', 'حذف {{name}}؟ ستُزال نسخته المخزنة ومعايناته. ستعرضه السجلات التي تستخدمه على أنه محذوف.'),
('ui', 'file.delete_confirm', 'ps', '{{name}} ړنګ شي؟ زېرمه شوې کاپي او مخکتنې یې لرې کېږي. هغه ریکارډونه چې دا کاروي، دا به د ړنګ شوي په توګه وښيي.'),
('ui', 'file.delete_failed', 'en', 'The file could not be deleted.'),
('ui', 'file.delete_failed', 'es', 'No se pudo eliminar el archivo.'),
('ui', 'file.delete_failed', 'fr', 'Le fichier n''a pas pu être supprimé.'),
('ui', 'file.delete_failed', 'de', 'Die Datei konnte nicht gelöscht werden.'),
('ui', 'file.delete_failed', 'ar', 'تعذر حذف الملف.'),
('ui', 'file.delete_failed', 'ps', 'دوتنه ړنګه نه شوه.'),
('ui', 'file.delete_forbidden', 'en', 'Only the person who uploaded this file or an administrator can delete it.'),
('ui', 'file.delete_forbidden', 'es', 'Solo la persona que subió este archivo o un administrador puede eliminarlo.'),
('ui', 'file.delete_forbidden', 'fr', 'Seule la personne qui a téléversé ce fichier ou un administrateur peut le supprimer.'),
('ui', 'file.delete_forbidden', 'de', 'Nur die Person, die diese Datei hochgeladen hat, oder ein Administrator kann sie löschen.'),
('ui', 'file.delete_forbidden', 'ar', 'لا يمكن حذف هذا الملف إلا للشخص الذي رفعه أو لمسؤول.'),
('ui', 'file.delete_forbidden', 'ps', 'یوازې هغه څوک چې دا دوتنه یې پورته کړې یا یو مدیر یې ړنګولی شي.'),
('ui', 'file.filter_status', 'en', 'Status'),
('ui', 'file.filter_status', 'es', 'Estado'),
('ui', 'file.filter_status', 'fr', 'Statut'),
('ui', 'file.filter_status', 'de', 'Status'),
('ui', 'file.filter_status', 'ar', 'الحالة'),
('ui', 'file.filter_status', 'ps', 'حالت'),
('ui', 'file.filter_status_all', 'en', 'All files'),
('ui', 'file.filter_status_all', 'es', 'Todos los archivos'),
('ui', 'file.filter_status_all', 'fr', 'Tous les fichiers'),
('ui', 'file.filter_status_all', 'de', 'Alle Dateien'),
('ui', 'file.filter_status_all', 'ar', 'كل الملفات'),
('ui', 'file.filter_status_all', 'ps', 'ټولې دوتنې'),
('ui', 'file.filter_status_active', 'en', 'Active'),
('ui', 'file.filter_status_active', 'es', 'Activos'),
('ui', 'file.filter_status_active', 'fr', 'Actifs'),
('ui', 'file.filter_status_active', 'de', 'Aktiv'),
('ui', 'file.filter_status_active', 'ar', 'نشطة'),
('ui', 'file.filter_status_active', 'ps', 'فعالې'),
('ui', 'file.filter_status_deleted', 'en', 'Deleted'),
('ui', 'file.filter_status_deleted', 'es', 'Eliminados'),
('ui', 'file.filter_status_deleted', 'fr', 'Supprimés'),
('ui', 'file.filter_status_deleted', 'de', 'Gelöscht'),
('ui', 'file.filter_status_deleted', 'ar', 'محذوفة'),
('ui', 'file.filter_status_deleted', 'ps', 'ړنګې شوې'),
('ui', 'file.filter_reason', 'en', 'Deletion reason'),
('ui', 'file.filter_reason', 'es', 'Motivo de eliminación'),
('ui', 'file.filter_reason', 'fr', 'Motif de suppression'),
('ui', 'file.filter_reason', 'de', 'Löschgrund'),
('ui', 'file.filter_reason', 'ar', 'سبب الحذف'),
('ui', 'file.filter_reason', 'ps', 'د ړنګولو لامل'),
('ui', 'file.filter_reason_any', 'en', 'Any reason'),
('ui', 'file.filter_reason_any', 'es', 'Cualquier motivo'),
('ui', 'file.filter_reason_any', 'fr', 'Tout motif'),
('ui', 'file.filter_reason_any', 'de', 'Beliebiger Grund'),
('ui', 'file.filter_reason_any', 'ar', 'أي سبب'),
('ui', 'file.filter_reason_any', 'ps', 'هر لامل'),
('ui', 'a11y.delete_file', 'en', 'Delete {{name}}'),
('ui', 'a11y.delete_file', 'es', 'Eliminar {{name}}'),
('ui', 'a11y.delete_file', 'fr', 'Supprimer {{name}}'),
('ui', 'a11y.delete_file', 'de', '{{name}} löschen'),
('ui', 'a11y.delete_file', 'ar', 'حذف {{name}}'),
('ui', 'a11y.delete_file', 'ps', '{{name}} ړنګول')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
