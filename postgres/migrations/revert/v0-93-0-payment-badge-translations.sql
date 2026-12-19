-- Revert civic_os:v0-93-0-payment-badge-translations
--
-- Deletes only rows still holding the text this change seeded. A row an integrator customized
-- (deploy uses ON CONFLICT DO NOTHING, so it may predate this change or have been edited since)
-- is left in place.

BEGIN;

DELETE FROM metadata.translations t
USING (VALUES
  ('payment.badge.none', 'en', 'No payment'),
  ('payment.badge.none', 'es', 'Sin pago'),
  ('payment.badge.none', 'fr', 'Aucun paiement'),
  ('payment.badge.none', 'de', 'Keine Zahlung'),
  ('payment.badge.none', 'ar', 'لا يوجد دفع'),
  ('payment.badge.none', 'ps', 'هېڅ تادیه نشته'),
  ('payment.badge.refunded', 'en', 'Refunded'),
  ('payment.badge.refunded', 'es', 'Reembolsado'),
  ('payment.badge.refunded', 'fr', 'Remboursé'),
  ('payment.badge.refunded', 'de', 'Erstattet'),
  ('payment.badge.refunded', 'ar', 'مُسترد'),
  ('payment.badge.refunded', 'ps', 'بیرته ورکړل شوی'),
  ('payment.badge.partial_refund', 'en', '{{amount}} - Partial Refund'),
  ('payment.badge.partial_refund', 'es', '{{amount}} - Reembolso parcial'),
  ('payment.badge.partial_refund', 'fr', '{{amount}} - Remboursement partiel'),
  ('payment.badge.partial_refund', 'de', '{{amount}} - Teilerstattung'),
  ('payment.badge.partial_refund', 'ar', '{{amount}} - استرداد جزئي'),
  ('payment.badge.partial_refund', 'ps', '{{amount}} - جزوي بیرته ورکړه'),
  ('payment.badge.refund_pending', 'en', 'Refund Pending'),
  ('payment.badge.refund_pending', 'es', 'Reembolso pendiente'),
  ('payment.badge.refund_pending', 'fr', 'Remboursement en attente'),
  ('payment.badge.refund_pending', 'de', 'Erstattung ausstehend'),
  ('payment.badge.refund_pending', 'ar', 'الاسترداد قيد الانتظار'),
  ('payment.badge.refund_pending', 'ps', 'بیرته ورکړه په تمه ده'),
  ('payment.badge.refund_failed', 'en', 'Refund failed'),
  ('payment.badge.refund_failed', 'es', 'Reembolso fallido'),
  ('payment.badge.refund_failed', 'fr', 'Échec du remboursement'),
  ('payment.badge.refund_failed', 'de', 'Erstattung fehlgeschlagen'),
  ('payment.badge.refund_failed', 'ar', 'فشل الاسترداد'),
  ('payment.badge.refund_failed', 'ps', 'بیرته ورکړه ناکامه شوه'),
  ('payment.badge.subject', 'en', 'Payment'),
  ('payment.badge.subject', 'es', 'Pago'),
  ('payment.badge.subject', 'fr', 'Paiement'),
  ('payment.badge.subject', 'de', 'Zahlung'),
  ('payment.badge.subject', 'ar', 'الدفع'),
  ('payment.badge.subject', 'ps', 'تادیه'),
  ('payment.badge.partial_detail', 'en', 'Refunded {{refunded}} of {{amount}}; {{net}} still charged.'),
  ('payment.badge.partial_detail', 'es', 'Reembolsado {{refunded}} de {{amount}}; {{net}} sigue cobrado.'),
  ('payment.badge.partial_detail', 'fr', 'Remboursé {{refunded}} sur {{amount}} ; {{net}} reste débité.'),
  ('payment.badge.partial_detail', 'de', '{{refunded}} von {{amount}} erstattet; {{net}} bleibt belastet.'),
  ('payment.badge.partial_detail', 'ar', 'تم استرداد {{refunded}} من {{amount}}؛ ولا يزال {{net}} مُحصّلًا.'),
  ('payment.badge.partial_detail', 'ps', 'له {{amount}} څخه {{refunded}} بیرته ورکړل شول؛ {{net}} لا هم اخیستل شوي.'),
  ('payment.badge.full_detail', 'en', 'Fully refunded {{amount}}.'),
  ('payment.badge.full_detail', 'es', 'Reembolsado por completo: {{amount}}.'),
  ('payment.badge.full_detail', 'fr', 'Entièrement remboursé : {{amount}}.'),
  ('payment.badge.full_detail', 'de', 'Vollständig erstattet: {{amount}}.'),
  ('payment.badge.full_detail', 'ar', 'تم استرداد {{amount}} بالكامل.'),
  ('payment.badge.full_detail', 'ps', '{{amount}} په بشپړه توګه بیرته ورکړل شول.'),
  ('payment.badge.refund_count', 'en', 'Made in {{count}} refunds.'),
  ('payment.badge.refund_count', 'es', 'En {{count}} reembolsos.'),
  ('payment.badge.refund_count', 'fr', 'En {{count}} remboursements.'),
  ('payment.badge.refund_count', 'de', 'In {{count}} Erstattungen.'),
  ('payment.badge.refund_count', 'ar', 'على {{count}} دفعات استرداد.'),
  ('payment.badge.refund_count', 'ps', 'په {{count}} بیرته ورکړو کې.'),
  ('payment.badge.refund_error', 'en', 'The latest refund failed: {{error}}'),
  ('payment.badge.refund_error', 'es', 'El último reembolso falló: {{error}}'),
  ('payment.badge.refund_error', 'fr', 'Le dernier remboursement a échoué : {{error}}'),
  ('payment.badge.refund_error', 'de', 'Die letzte Erstattung ist fehlgeschlagen: {{error}}'),
  ('payment.badge.refund_error', 'ar', 'فشل آخر استرداد: {{error}}'),
  ('payment.badge.refund_error', 'ps', 'وروستۍ بیرته ورکړه ناکامه شوه: {{error}}'),
  ('a11y.handler_errors', 'en', 'Handler errors'),
  ('a11y.handler_errors', 'es', 'Errores del controlador de eventos'),
  ('a11y.handler_errors', 'fr', 'Erreurs du gestionnaire d’événements'),
  ('a11y.handler_errors', 'de', 'Fehler des Ereignis-Handlers'),
  ('a11y.handler_errors', 'ar', 'أخطاء معالج الأحداث'),
  ('a11y.handler_errors', 'ps', 'د پېښو د سمبالوونکي تېروتنې')
) AS seeded(source_key, locale, translated_text)
WHERE t.source_type = 'ui'
  AND t.source_key = seeded.source_key
  AND t.locale = seeded.locale
  AND t.translated_text = seeded.translated_text;

COMMIT;
