-- CI: every table in the app schema is registered, or explicitly allowlisted.
-- Run via: make examples

SET client_min_messages TO warning;

DROP SCHEMA IF EXISTS app CASCADE;
CREATE SCHEMA app;
GRANT USAGE ON SCHEMA app TO pgtenant_app;

CREATE TABLE app.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
CREATE TABLE app.schema_migrations (
  version text PRIMARY KEY
);

SET ROLE pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated('app');
    RAISE EXCEPTION 'expected unregistered app schema to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

SELECT rel, scope FROM tenant.register_table('app.orders', 'workspace');
GRANT SELECT ON app.orders, app.schema_migrations TO pgtenant_app;

SET ROLE pgtenant_app;
SELECT tenant.assert_schema_isolated(
  'app',
  ARRAY['app.schema_migrations']::regclass[]
);
RESET ROLE;

DROP SCHEMA app CASCADE;
