-- Deploy civic_os:v0-90-1-map-picker-translations
-- Requires: v0-90-0-guided-form-setup-errors
--
-- v0.90.1 -- Keyboard path for the location picker (issue #99): the "Use map center" button,
-- its spoken confirmation ("Location set to <lat>, <lng>"), the edit map's region name and its
-- description, which says the arrow keys pan the map; and the inline errors that replace
-- "Use My Location"'s alert() (issue #109). Seeds the six core locales (en for
-- get_translation_defaults(), plus es/fr/de/ar/ps). Instance-agnostic UI strings only: no schema
-- change, no instance content.

BEGIN;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
('ui', 'a11y.use_map_center', 'en', 'Use map center'),
('ui', 'a11y.use_map_center', 'es', 'Usar el centro del mapa'),
('ui', 'a11y.use_map_center', 'fr', 'Utiliser le centre de la carte'),
('ui', 'a11y.use_map_center', 'de', 'Kartenmitte verwenden'),
('ui', 'a11y.use_map_center', 'ar', 'استخدام مركز الخريطة'),
('ui', 'a11y.use_map_center', 'ps', 'د نقشې مرکز وکاروئ'),
('ui', 'a11y.map_location_set', 'en', 'Location set to {{lat}}, {{lng}}'),
('ui', 'a11y.map_location_set', 'es', 'Ubicación fijada en {{lat}}, {{lng}}'),
('ui', 'a11y.map_location_set', 'fr', 'Emplacement défini sur {{lat}}, {{lng}}'),
('ui', 'a11y.map_location_set', 'de', 'Standort auf {{lat}}, {{lng}} gesetzt'),
('ui', 'a11y.map_location_set', 'ar', 'تم تحديد الموقع عند {{lat}}، {{lng}}'),
('ui', 'a11y.map_location_set', 'ps', 'موقعیت په {{lat}}، {{lng}} وټاکل شو'),
('ui', 'a11y.location_map', 'en', 'Location map'),
('ui', 'a11y.location_map', 'es', 'Mapa de ubicación'),
('ui', 'a11y.location_map', 'fr', 'Carte de l''emplacement'),
('ui', 'a11y.location_map', 'de', 'Standortkarte'),
('ui', 'a11y.location_map', 'ar', 'خريطة الموقع'),
('ui', 'a11y.location_map', 'ps', 'د موقعیت نقشه'),
('ui', 'a11y.map_keyboard_instructions', 'en', 'Use the arrow keys to move the map, plus and minus to zoom.'),
('ui', 'a11y.map_keyboard_instructions', 'es', 'Use las flechas para mover el mapa y las teclas más y menos para acercar o alejar.'),
('ui', 'a11y.map_keyboard_instructions', 'fr', 'Utilisez les flèches pour déplacer la carte, plus et moins pour zoomer.'),
('ui', 'a11y.map_keyboard_instructions', 'de', 'Mit den Pfeiltasten verschieben Sie die Karte, mit Plus und Minus zoomen Sie.'),
('ui', 'a11y.map_keyboard_instructions', 'ar', 'استخدم مفاتيح الأسهم لتحريك الخريطة، ومفتاحي الزائد والناقص للتكبير والتصغير.'),
('ui', 'a11y.map_keyboard_instructions', 'ps', 'د نقشې د خوځولو لپاره د غشو تڼۍ، او د لوییدو او کوچنیدو لپاره جمع او منفي وکاروئ.'),
('ui', 'a11y.location_unavailable', 'en', 'Unable to get your location. Please check your browser permissions.'),
('ui', 'a11y.location_unavailable', 'es', 'No se pudo obtener su ubicación. Revise los permisos del navegador.'),
('ui', 'a11y.location_unavailable', 'fr', 'Impossible d''obtenir votre position. Vérifiez les autorisations de votre navigateur.'),
('ui', 'a11y.location_unavailable', 'de', 'Ihr Standort konnte nicht ermittelt werden. Bitte prüfen Sie die Berechtigungen Ihres Browsers.'),
('ui', 'a11y.location_unavailable', 'ar', 'تعذّر تحديد موقعك. يُرجى التحقق من أذونات المتصفح.'),
('ui', 'a11y.location_unavailable', 'ps', 'ستاسو موقعیت ونه موندل شو. مهرباني وکړئ د خپل براوزر اجازې وګورئ.'),
('ui', 'a11y.location_unsupported', 'en', 'Geolocation is not supported by your browser.'),
('ui', 'a11y.location_unsupported', 'es', 'Su navegador no admite la geolocalización.'),
('ui', 'a11y.location_unsupported', 'fr', 'Votre navigateur ne prend pas en charge la géolocalisation.'),
('ui', 'a11y.location_unsupported', 'de', 'Ihr Browser unterstützt keine Standortbestimmung.'),
('ui', 'a11y.location_unsupported', 'ar', 'متصفحك لا يدعم تحديد الموقع الجغرافي.'),
('ui', 'a11y.location_unsupported', 'ps', 'ستاسو براوزر د جغرافيايي موقعیت ملاتړ نه کوي.')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

COMMIT;
