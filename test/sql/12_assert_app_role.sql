-- Request-path role: not superuser, not BYPASSRLS, not table owner, no TRUNCATE.
-- TRUNCATE bypasses RLS; GRANT ALL is the production footgun.

DROP TABLE IF EXISTS public.app_role_orders;
CREATE TABLE public.app_role_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.app_role_orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.app_role_orders TO pgtenant_app;

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.acme_p', principal_id::text, false)
FROM tenant.bootstrap('App Role Acme', 'user', 'alice-app-role');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('App Role Beta', 'user', 'bob-app-role');

SET ROLE pgtenant_app;
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.app_role_orders (title) VALUES ('acme secret');
COMMIT;
RESET ROLE;

-- Migrator CI: pgtenant_app is a safe request-path role.
SELECT tenant.assert_app_role('pgtenant_app');

-- Control: GRANT ALL includes TRUNCATE, which ignores RLS.
GRANT ALL ON public.app_role_orders TO pgtenant_app;

SET ROLE pgtenant_app;
BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
TRUNCATE public.app_role_orders;
COMMIT;
RESET ROLE;

DO $$
BEGIN
  IF (SELECT count(*) FROM public.app_role_orders) <> 0 THEN
    RAISE EXCEPTION 'expected TRUNCATE as Beta to wipe Acme rows (control)';
  END IF;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('pgtenant_app');
    RAISE EXCEPTION 'expected TRUNCATE grant to fail assert_app_role';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

REVOKE TRUNCATE ON public.app_role_orders FROM pgtenant_app;
SELECT tenant.assert_app_role('pgtenant_app');

-- Restore a row and prove TRUNCATE is denied.
SET ROLE pgtenant_app;
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.app_role_orders (title) VALUES ('acme secret');
COMMIT;
DO $$
BEGIN
  BEGIN
    TRUNCATE public.app_role_orders;
    RAISE EXCEPTION 'expected TRUNCATE to be denied after REVOKE';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

-- Table owner is not a request-path role (FORCE still applies; ownership is the footgun).
SET ROLE pgtenant_owner;
CREATE TABLE public.app_role_owned (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.app_role_owned', 'tenant');
RESET ROLE;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('pgtenant_owner');
    RAISE EXCEPTION 'expected table owner to fail assert_app_role';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

SET ROLE pgtenant_owner;
DROP TABLE public.app_role_owned;
RESET ROLE;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('pgtenant');
    RAISE EXCEPTION 'expected SUPERUSER connection role to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('does_not_exist');
    RAISE EXCEPTION 'expected missing role to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_bypass') THEN
    CREATE ROLE pgtenant_bypass NOSUPERUSER BYPASSRLS NOCREATEDB NOCREATEROLE;
  END IF;
END $$;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('pgtenant_bypass');
    RAISE EXCEPTION 'expected BYPASSRLS role to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
DROP ROLE pgtenant_bypass;

DROP TABLE public.app_role_orders;
