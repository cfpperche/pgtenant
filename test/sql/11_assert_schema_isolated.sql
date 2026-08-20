-- CI gate: a table that looks isolated (ENABLE RLS, tenant_id) is not enough.
-- Dedicated schema so leftover public tables from other tests do not matter.

DROP SCHEMA IF EXISTS iso CASCADE;
CREATE SCHEMA iso;
GRANT USAGE ON SCHEMA iso TO pgtenant_app;

SET ROLE pgtenant_app;
SELECT tenant.assert_schema_isolated('iso');
RESET ROLE;

CREATE TABLE iso.ghost (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);

CREATE TABLE iso.weak (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid,
  title text NOT NULL
);
ALTER TABLE iso.weak ENABLE ROW LEVEL SECURITY;

CREATE TABLE iso.migrations (
  id int PRIMARY KEY
);

SET ROLE pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated('iso');
    RAISE EXCEPTION 'expected unregistered schema to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;

SELECT tenant.register_table('iso.ghost', 'tenant');
SELECT tenant.register_table('iso.weak', 'tenant');
GRANT SELECT ON iso.ghost, iso.weak, iso.migrations TO pgtenant_app;

-- migrations is the allowlisted global table.
SET ROLE pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated('iso');
    RAISE EXCEPTION 'expected missing allowlist (migrations) to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT tenant.assert_schema_isolated(
  'iso',
  ARRAY['iso.migrations']::regclass[]
);
RESET ROLE;

-- Registered but FORCE dropped: the review-looking ENABLE RLS footgun.
ALTER TABLE iso.ghost NO FORCE ROW LEVEL SECURITY;
SET ROLE pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated(
      'iso',
      ARRAY['iso.migrations']::regclass[]
    );
    RAISE EXCEPTION 'expected missing FORCE RLS to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
ALTER TABLE iso.ghost FORCE ROW LEVEL SECURITY;

DROP POLICY pgtenant_isolation ON iso.weak;
SET ROLE pgtenant_app;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated(
      'iso',
      ARRAY['iso.migrations']::regclass[]
    );
    RAISE EXCEPTION 'expected missing policy to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
RESET ROLE;
SELECT tenant.register_table('iso.weak', 'tenant');

SET ROLE pgtenant_app;
SELECT tenant.assert_schema_isolated(
  'iso',
  ARRAY['iso.migrations']::regclass[]
);
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_schema_isolated('does_not_exist');
    RAISE EXCEPTION 'expected missing schema to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;
RESET ROLE;

DROP SCHEMA iso CASCADE;
