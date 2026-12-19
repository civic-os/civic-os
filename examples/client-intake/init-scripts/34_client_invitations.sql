-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Client invitations (v0.96.0)
--
-- Staff record a walk-in client, then either invite the client to sign in (an email with a
-- single-use link; the record links when they accept) or create the account for them (core
-- provisions the user with no extra roles and links the record once the account exists).
-- Both actions call core's invite_record_person() / provision_record_person(), which check
-- update permission on clients, so no user management rights are needed.

BEGIN;

-- Name columns let core create the account from the record.
UPDATE metadata.user_profile_extensions
SET link_first_name_column = 'first_name',
    link_last_name_column = 'last_name'
WHERE table_name = 'clients';

CREATE OR REPLACE FUNCTION public.invite_client(p_entity_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, metadata, pg_catalog
AS $$
DECLARE
  v_result JSONB := public.invite_record_person('clients', p_entity_id::TEXT);
BEGIN
  RETURN jsonb_build_object(
    'success', (v_result->>'success')::BOOLEAN,
    'message', v_result->>'message',
    'refresh', true);
END;
$$;

CREATE OR REPLACE FUNCTION public.create_client_account(p_entity_id BIGINT)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, metadata, pg_catalog
AS $$
DECLARE
  v_result JSONB := public.provision_record_person('clients', p_entity_id::TEXT);
BEGIN
  RETURN jsonb_build_object(
    'success', (v_result->>'success')::BOOLEAN,
    'message', v_result->>'message',
    'refresh', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.invite_client(BIGINT) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.create_client_account(BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.invite_client(BIGINT) TO authenticated;
GRANT EXECUTE ON FUNCTION public.create_client_account(BIGINT) TO authenticated;

-- Shown while the record has no account; enabled once it has an email address.
INSERT INTO metadata.entity_actions (
  table_name, action_name, display_name, description,
  rpc_function, icon, button_style, sort_order,
  requires_confirmation, confirmation_message, default_success_message,
  visibility_condition, enabled_condition, disabled_tooltip, refresh_after_action
) VALUES
  ('clients', 'invite_to_sign_in', 'Invite to Sign In', 'Email the client a link to sign in and see their record',
   'invite_client', 'forward_to_inbox', 'primary', 30,
   TRUE, 'Email this client an invitation to sign in?',
   'Invitation sent.',
   '{"field": "user_id", "operator": "is_null"}'::jsonb,
   '{"field": "email", "operator": "is_not_null"}'::jsonb,
   'Add an email address to invite this client.',
   TRUE),

  ('clients', 'create_account', 'Create Account', 'Create the client''s account now and link this record to it',
   'create_client_account', 'person_add', 'secondary', 31,
   TRUE, 'Create an account for this client? They get a welcome email to set a password.',
   'The account is being created.',
   '{"field": "user_id", "operator": "is_null"}'::jsonb,
   '{"field": "email", "operator": "is_not_null"}'::jsonb,
   'Add an email address to create an account.',
   TRUE)
ON CONFLICT DO NOTHING;

INSERT INTO metadata.entity_action_roles (entity_action_id, role_id)
SELECT ea.id, r.id
FROM metadata.entity_actions ea
CROSS JOIN metadata.roles r
WHERE ea.table_name = 'clients'
  AND ea.action_name IN ('invite_to_sign_in', 'create_account')
  AND r.role_key IN ('staff', 'admin')
ON CONFLICT DO NOTHING;

INSERT INTO metadata.translations (source_type, source_key, locale, translated_text) VALUES
  ('action', 'clients.invite_to_sign_in.display_name', 'es', 'Invitar a iniciar sesión'),
  ('action', 'clients.invite_to_sign_in.description', 'es', 'Enviar al cliente un enlace para iniciar sesión y ver su registro'),
  ('action', 'clients.invite_to_sign_in.confirmation_message', 'es', '¿Enviar a este cliente una invitación para iniciar sesión?'),
  ('action', 'clients.invite_to_sign_in.success_message', 'es', 'Invitación enviada.'),
  ('action', 'clients.invite_to_sign_in.disabled_tooltip', 'es', 'Agregue un correo electrónico para invitar a este cliente.'),
  ('action', 'clients.create_account.display_name', 'es', 'Crear cuenta'),
  ('action', 'clients.create_account.description', 'es', 'Crear ahora la cuenta del cliente y vincular este registro'),
  ('action', 'clients.create_account.confirmation_message', 'es', '¿Crear una cuenta para este cliente? Recibirá un correo de bienvenida para establecer una contraseña.'),
  ('action', 'clients.create_account.success_message', 'es', 'Se está creando la cuenta.'),
  ('action', 'clients.create_account.disabled_tooltip', 'es', 'Agregue un correo electrónico para crear una cuenta.'),

  ('action', 'clients.invite_to_sign_in.display_name', 'ar', 'دعوة لتسجيل الدخول'),
  ('action', 'clients.invite_to_sign_in.description', 'ar', 'إرسال رابط إلى العميل لتسجيل الدخول والاطلاع على سجله'),
  ('action', 'clients.invite_to_sign_in.confirmation_message', 'ar', 'هل تريد إرسال دعوة لتسجيل الدخول إلى هذا العميل؟'),
  ('action', 'clients.invite_to_sign_in.success_message', 'ar', 'تم إرسال الدعوة.'),
  ('action', 'clients.invite_to_sign_in.disabled_tooltip', 'ar', 'أضف عنوان بريد إلكتروني لدعوة هذا العميل.'),
  ('action', 'clients.create_account.display_name', 'ar', 'إنشاء حساب'),
  ('action', 'clients.create_account.description', 'ar', 'إنشاء حساب العميل الآن وربط هذا السجل به'),
  ('action', 'clients.create_account.confirmation_message', 'ar', 'هل تريد إنشاء حساب لهذا العميل؟ سيتلقى رسالة ترحيب لتعيين كلمة مرور.'),
  ('action', 'clients.create_account.success_message', 'ar', 'جارٍ إنشاء الحساب.'),
  ('action', 'clients.create_account.disabled_tooltip', 'ar', 'أضف عنوان بريد إلكتروني لإنشاء حساب.'),

  ('action', 'clients.invite_to_sign_in.display_name', 'ps', 'د ننوتلو لپاره بلنه'),
  ('action', 'clients.invite_to_sign_in.description', 'ps', 'پیرودونکي ته د ننوتلو او خپل ریکارډ لیدو لپاره لینک ولیږئ'),
  ('action', 'clients.invite_to_sign_in.confirmation_message', 'ps', 'دې پیرودونکي ته د ننوتلو بلنه ولیږل شي؟'),
  ('action', 'clients.invite_to_sign_in.success_message', 'ps', 'بلنه ولیږل شوه.'),
  ('action', 'clients.invite_to_sign_in.disabled_tooltip', 'ps', 'د دې پیرودونکي د بللو لپاره بریښنالیک پته اضافه کړئ.'),
  ('action', 'clients.create_account.display_name', 'ps', 'حساب جوړ کړئ'),
  ('action', 'clients.create_account.description', 'ps', 'اوس د پیرودونکي حساب جوړ کړئ او دا ریکارډ ورسره وتړئ'),
  ('action', 'clients.create_account.confirmation_message', 'ps', 'د دې پیرودونکي لپاره حساب جوړ شي؟ دوی به د پټنوم ټاکلو لپاره د ښه راغلاست بریښنالیک ترلاسه کړي.'),
  ('action', 'clients.create_account.success_message', 'ps', 'حساب جوړیږي.'),
  ('action', 'clients.create_account.disabled_tooltip', 'ps', 'د حساب جوړولو لپاره بریښنالیک پته اضافه کړئ.'),

  ('action', 'clients.invite_to_sign_in.display_name', 'fr', 'Inviter à se connecter'),
  ('action', 'clients.invite_to_sign_in.description', 'fr', 'Envoyer au client un lien pour se connecter et voir son dossier'),
  ('action', 'clients.invite_to_sign_in.confirmation_message', 'fr', 'Envoyer à ce client une invitation à se connecter ?'),
  ('action', 'clients.invite_to_sign_in.success_message', 'fr', 'Invitation envoyée.'),
  ('action', 'clients.invite_to_sign_in.disabled_tooltip', 'fr', 'Ajoutez une adresse e-mail pour inviter ce client.'),
  ('action', 'clients.create_account.display_name', 'fr', 'Créer un compte'),
  ('action', 'clients.create_account.description', 'fr', 'Créer maintenant le compte du client et y lier ce dossier'),
  ('action', 'clients.create_account.confirmation_message', 'fr', 'Créer un compte pour ce client ? Il recevra un e-mail de bienvenue pour définir un mot de passe.'),
  ('action', 'clients.create_account.success_message', 'fr', 'Le compte est en cours de création.'),
  ('action', 'clients.create_account.disabled_tooltip', 'fr', 'Ajoutez une adresse e-mail pour créer un compte.'),

  ('action', 'clients.invite_to_sign_in.display_name', 'de', 'Zur Anmeldung einladen'),
  ('action', 'clients.invite_to_sign_in.description', 'de', 'Dem Klienten einen Link senden, um sich anzumelden und seinen Datensatz zu sehen'),
  ('action', 'clients.invite_to_sign_in.confirmation_message', 'de', 'Diesem Klienten eine Einladung zur Anmeldung senden?'),
  ('action', 'clients.invite_to_sign_in.success_message', 'de', 'Einladung gesendet.'),
  ('action', 'clients.invite_to_sign_in.disabled_tooltip', 'de', 'Fügen Sie eine E-Mail-Adresse hinzu, um diesen Klienten einzuladen.'),
  ('action', 'clients.create_account.display_name', 'de', 'Konto erstellen'),
  ('action', 'clients.create_account.description', 'de', 'Das Konto des Klienten jetzt erstellen und diesen Datensatz damit verknüpfen'),
  ('action', 'clients.create_account.confirmation_message', 'de', 'Ein Konto für diesen Klienten erstellen? Er erhält eine Willkommens-E-Mail, um ein Passwort festzulegen.'),
  ('action', 'clients.create_account.success_message', 'de', 'Das Konto wird erstellt.'),
  ('action', 'clients.create_account.disabled_tooltip', 'de', 'Fügen Sie eine E-Mail-Adresse hinzu, um ein Konto zu erstellen.')
ON CONFLICT (source_type, source_key, locale) DO NOTHING;

INSERT INTO metadata.schema_decisions (title, decision, entity_types)
VALUES (
  'Let staff invite clients to sign in or create their accounts',
  'Walk-in clients often have no account when staff record them. Staff can now email a '
  'single-use sign-in invitation from the client record, or create the account directly '
  'when the client cannot register themselves. Both actions run under the clients update '
  'permission staff already hold, so staff need no user management rights, and the account '
  'gets no roles beyond the default.',
  ARRAY['clients']::NAME[]
);

NOTIFY pgrst, 'reload schema';

COMMIT;
