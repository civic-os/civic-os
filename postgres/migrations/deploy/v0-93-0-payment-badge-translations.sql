-- Deploy civic_os:v0-93-0-payment-badge-translations
-- Requires: v0-93-0-payment-entity-events
--
-- v0.93.0 -- Translate the payment badge: its status labels, the "Refund failed" marker added with
-- payment events, and the refund breakdown and error its toggletip shows (the breakdown was a
-- hover-only English tooltip). Seeds the six core locales (en for get_translation_defaults(), plus
-- es/fr/de/ar/ps). Instance-agnostic UI strings only: no schema change, no instance content.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'payment.badge.none', 'en', 'No payment'),
('ui', 'payment.badge.none', 'es', 'Sin pago'),
('ui', 'payment.badge.none', 'fr', 'Aucun paiement'),
('ui', 'payment.badge.none', 'de', 'Keine Zahlung'),
('ui', 'payment.badge.none', 'ar', 'لا يوجد دفع'),
('ui', 'payment.badge.none', 'ps', 'هېڅ تادیه نشته'),
('ui', 'payment.badge.refunded', 'en', 'Refunded'),
('ui', 'payment.badge.refunded', 'es', 'Reembolsado'),
('ui', 'payment.badge.refunded', 'fr', 'Remboursé'),
('ui', 'payment.badge.refunded', 'de', 'Erstattet'),
('ui', 'payment.badge.refunded', 'ar', 'مُسترد'),
('ui', 'payment.badge.refunded', 'ps', 'بیرته ورکړل شوی'),
('ui', 'payment.badge.partial_refund', 'en', '{{amount}} - Partial Refund'),
('ui', 'payment.badge.partial_refund', 'es', '{{amount}} - Reembolso parcial'),
('ui', 'payment.badge.partial_refund', 'fr', '{{amount}} - Remboursement partiel'),
('ui', 'payment.badge.partial_refund', 'de', '{{amount}} - Teilerstattung'),
('ui', 'payment.badge.partial_refund', 'ar', '{{amount}} - استرداد جزئي'),
('ui', 'payment.badge.partial_refund', 'ps', '{{amount}} - جزوي بیرته ورکړه'),
('ui', 'payment.badge.refund_pending', 'en', 'Refund Pending'),
('ui', 'payment.badge.refund_pending', 'es', 'Reembolso pendiente'),
('ui', 'payment.badge.refund_pending', 'fr', 'Remboursement en attente'),
('ui', 'payment.badge.refund_pending', 'de', 'Erstattung ausstehend'),
('ui', 'payment.badge.refund_pending', 'ar', 'الاسترداد قيد الانتظار'),
('ui', 'payment.badge.refund_pending', 'ps', 'بیرته ورکړه په تمه ده'),
('ui', 'payment.badge.refund_failed', 'en', 'Refund failed'),
('ui', 'payment.badge.refund_failed', 'es', 'Reembolso fallido'),
('ui', 'payment.badge.refund_failed', 'fr', 'Échec du remboursement'),
('ui', 'payment.badge.refund_failed', 'de', 'Erstattung fehlgeschlagen'),
('ui', 'payment.badge.refund_failed', 'ar', 'فشل الاسترداد'),
('ui', 'payment.badge.refund_failed', 'ps', 'بیرته ورکړه ناکامه شوه'),
('ui', 'payment.badge.subject', 'en', 'Payment'),
('ui', 'payment.badge.subject', 'es', 'Pago'),
('ui', 'payment.badge.subject', 'fr', 'Paiement'),
('ui', 'payment.badge.subject', 'de', 'Zahlung'),
('ui', 'payment.badge.subject', 'ar', 'الدفع'),
('ui', 'payment.badge.subject', 'ps', 'تادیه'),
('ui', 'payment.badge.partial_detail', 'en', 'Refunded {{refunded}} of {{amount}}; {{net}} still charged.'),
('ui', 'payment.badge.partial_detail', 'es', 'Reembolsado {{refunded}} de {{amount}}; {{net}} sigue cobrado.'),
('ui', 'payment.badge.partial_detail', 'fr', 'Remboursé {{refunded}} sur {{amount}} ; {{net}} reste débité.'),
('ui', 'payment.badge.partial_detail', 'de', '{{refunded}} von {{amount}} erstattet; {{net}} bleibt belastet.'),
('ui', 'payment.badge.partial_detail', 'ar', 'تم استرداد {{refunded}} من {{amount}}؛ ولا يزال {{net}} مُحصّلًا.'),
('ui', 'payment.badge.partial_detail', 'ps', 'له {{amount}} څخه {{refunded}} بیرته ورکړل شول؛ {{net}} لا هم اخیستل شوي.'),
('ui', 'payment.badge.full_detail', 'en', 'Fully refunded {{amount}}.'),
('ui', 'payment.badge.full_detail', 'es', 'Reembolsado por completo: {{amount}}.'),
('ui', 'payment.badge.full_detail', 'fr', 'Entièrement remboursé : {{amount}}.'),
('ui', 'payment.badge.full_detail', 'de', 'Vollständig erstattet: {{amount}}.'),
('ui', 'payment.badge.full_detail', 'ar', 'تم استرداد {{amount}} بالكامل.'),
('ui', 'payment.badge.full_detail', 'ps', '{{amount}} په بشپړه توګه بیرته ورکړل شول.'),
('ui', 'payment.badge.refund_count', 'en', 'Made in {{count}} refunds.'),
('ui', 'payment.badge.refund_count', 'es', 'En {{count}} reembolsos.'),
('ui', 'payment.badge.refund_count', 'fr', 'En {{count}} remboursements.'),
('ui', 'payment.badge.refund_count', 'de', 'In {{count}} Erstattungen.'),
('ui', 'payment.badge.refund_count', 'ar', 'على {{count}} دفعات استرداد.'),
('ui', 'payment.badge.refund_count', 'ps', 'په {{count}} بیرته ورکړو کې.'),
('ui', 'payment.badge.refund_error', 'en', 'The latest refund failed: {{error}}'),
('ui', 'payment.badge.refund_error', 'es', 'El último reembolso falló: {{error}}'),
('ui', 'payment.badge.refund_error', 'fr', 'Le dernier remboursement a échoué : {{error}}'),
('ui', 'payment.badge.refund_error', 'de', 'Die letzte Erstattung ist fehlgeschlagen: {{error}}'),
('ui', 'payment.badge.refund_error', 'ar', 'فشل آخر استرداد: {{error}}'),
('ui', 'payment.badge.refund_error', 'ps', 'وروستۍ بیرته ورکړه ناکامه شوه: {{error}}')
ON CONFLICT DO NOTHING;

COMMIT;
