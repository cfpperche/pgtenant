-- CI: the request-path role must not be able to skip RLS.
-- Run via: make examples

SET client_min_messages TO warning;

DROP TABLE IF EXISTS app_role_orders;
CREATE TABLE app_role_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT rel, scope FROM tenant.register_table('app_role_orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON app_role_orders TO pgtenant_app;

SELECT tenant.assert_app_role('pgtenant_app');

GRANT ALL ON app_role_orders TO pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_app_role('pgtenant_app');
    RAISE EXCEPTION 'expected GRANT ALL (TRUNCATE) to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT 'truncate_rejected' AS grant_all;

REVOKE TRUNCATE ON app_role_orders FROM pgtenant_app;
SELECT tenant.assert_app_role('pgtenant_app');

DROP TABLE app_role_orders;
