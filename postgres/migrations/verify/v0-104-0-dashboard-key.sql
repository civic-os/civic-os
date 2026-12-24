-- Verify civic_os:v0-104-0-dashboard-key

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'metadata' AND table_name = 'dashboards' AND column_name = 'dashboard_key'
      AND data_type = 'text' AND is_nullable = 'YES'
  ) THEN
    RAISE EXCEPTION 'metadata.dashboards.dashboard_key is missing or not a nullable text column';
  END IF;

  IF (SELECT count(*) FROM pg_constraint
      WHERE conrelid = 'metadata.dashboards'::regclass
        AND (conname, contype) IN (('dashboards_dashboard_key_key', 'u'), ('dashboards_key_format', 'c'))) <> 2 THEN
    RAISE EXCEPTION 'metadata.dashboards lacks the unique or format constraint on dashboard_key';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_trigger
    WHERE tgrelid = 'metadata.dashboards'::regclass AND tgname = 'trg_dashboards_protect_key' AND tgenabled = 'O'
  ) THEN
    RAISE EXCEPTION 'trigger trg_dashboards_protect_key is missing or disabled';
  END IF;

  -- get_dashboards() returns the key (an OUT column of the set-returning function)
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'get_dashboards'
      AND p.prosecdef AND 'dashboard_key' = ANY(p.proargnames)
  ) THEN
    RAISE EXCEPTION 'get_dashboards() does not return dashboard_key';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'get_dashboard'
      AND p.prosecdef AND p.prosrc LIKE '%dashboard_key%'
  ) THEN
    RAISE EXCEPTION 'get_dashboard() does not return dashboard_key';
  END IF;

  IF NOT has_function_privilege('web_anon', 'public.get_dashboards()', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.get_dashboards()', 'EXECUTE')
     OR NOT has_function_privilege('web_anon', 'public.get_dashboard(int)', 'EXECUTE')
     OR NOT has_function_privilege('authenticated', 'public.get_dashboard(int)', 'EXECUTE') THEN
    RAISE EXCEPTION 'get_dashboards() or get_dashboard() is not executable by web_anon and authenticated';
  END IF;
END $$;
