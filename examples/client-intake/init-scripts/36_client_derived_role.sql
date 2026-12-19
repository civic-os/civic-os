-- Copyright (C) 2023-2026 Civic OS, L3C
-- SPDX-License-Identifier: AGPL-3.0-or-later
--
-- Active clients land on their own dashboard (v0.101.0, derived roles)
--
-- A client signs in with only the user role, so before this script every client landed on the
-- public ECS Welcome page, whether their intake was pending or done. A derived role gives the
-- signed-in client a marker role, active_client, while their linked clients record has status
-- active. Core computes it on each request from the record: nothing is stored in user_roles or
-- sent to Keycloak, and the role leaves as soon as the record moves to inactive or is deleted.
--
-- active_client holds no permissions. The client's own records stay readable through the
-- existing row-level security (clients.user_id = current_user_id()); the role only picks the
-- landing dashboard. Staff land by their stored roles as before: at equal priority a stored
-- role other than user wins over a derived one, and staff defaults carry their own priority.
--
-- See docs/INTEGRATOR_GUIDE.md (Derived Roles).

BEGIN;

-- Runs without a JWT: the deployment role path of add_profile_extension_role().
SELECT public.add_profile_extension_role(
  'clients', 'active_client', 'Active Client', 'status_id', ARRAY['active']
);

DO $$
DECLARE
  v_dashboard_id INT;
BEGIN
  SELECT id INTO v_dashboard_id FROM metadata.dashboards WHERE display_name = 'My Services';

  IF v_dashboard_id IS NULL THEN
    -- Not public: only active clients (and admins) see it.
    INSERT INTO metadata.dashboards (display_name, description, is_public, created_by, sort_order)
    VALUES ('My Services', 'Your referrals and service needs', FALSE, NULL, 5)
    RETURNING id INTO v_dashboard_id;
  END IF;

  DELETE FROM metadata.dashboard_widgets WHERE dashboard_id = v_dashboard_id;

  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, title, config, sort_order, width, height)
  VALUES (
    v_dashboard_id, 'markdown', NULL,
    jsonb_build_object(
      'content', '# Welcome back

Your intake is complete. Below are the referrals your case worker made for you and the services
you asked about. Open your client record from **My Profile** to update your contact details.',
      'enableHtml', false
    ),
    1, 2, 1
  );

  -- Row-level security limits both lists to the signed-in client's own records.
  INSERT INTO metadata.dashboard_widgets (dashboard_id, widget_type, entity_key, title, config, sort_order, width, height)
  VALUES (
    v_dashboard_id, 'filtered_list', 'referrals', 'My Referrals',
    jsonb_build_object(
      'orderBy', 'referral_date',
      'orderDirection', 'desc',
      'limit', 10,
      'showColumns', jsonb_build_array('display_name', 'partner_id', 'referral_type_id', 'referral_date', 'status_id'),
      'emptyMessage', 'No referrals yet.'
    ),
    2, 2, 1
  );

  -- The landing default for active clients; dashboard_role_defaults syncs into dashboard_roles,
  -- and a default row also lets the role see this non-public dashboard.
  INSERT INTO metadata.dashboard_role_defaults (role_id, dashboard_id, priority)
  SELECT r.id, v_dashboard_id, 0
  FROM metadata.roles r
  WHERE r.role_key = 'active_client'
  ON CONFLICT (role_id) DO UPDATE
    SET dashboard_id = EXCLUDED.dashboard_id,
        priority = EXCLUDED.priority;
END $$;

-- Direct INSERT (not RPC) because init scripts run without JWT context.
INSERT INTO metadata.schema_decisions (title, decision, entity_types)
SELECT
  'Land active clients on My Services through a derived role',
  'Clients sign in with only the user role, so they all landed on the public welcome page. '
  'A derived role active_client, computed by core from the linked clients record while its '
  'status is active, makes My Services their landing dashboard without a stored role to grant '
  'and revoke by hand. The role holds no permissions: row-level security on clients.user_id '
  'still decides what a client reads.',
  ARRAY['clients']::NAME[]
WHERE NOT EXISTS (
  SELECT 1 FROM metadata.schema_decisions
  WHERE title = 'Land active clients on My Services through a derived role'
);

NOTIFY pgrst, 'reload schema';

COMMIT;
