-- pgtenant 0.5.0 → 0.6.0
-- SQL-only: psql -f sql/pgtenant--0.5.0--0.6.0.sql
-- CREATE EXTENSION: ALTER EXTENSION pgtenant UPDATE;

CREATE OR REPLACE FUNCTION tenant.register_table(
  rel regclass,
  scope text
)
RETURNS tenant.registered_tables
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  rec tenant.registered_tables;
  table_name text;
  policy_sql text;
BEGIN
  IF rel IS NULL THEN
    RAISE EXCEPTION 'pgtenant: rel is required'
      USING ERRCODE = '22023';
  END IF;
  IF scope IS NULL OR scope NOT IN ('tenant', 'workspace') THEN
    RAISE EXCEPTION 'pgtenant: scope must be tenant or workspace'
      USING ERRCODE = '22023';
  END IF;

  table_name := rel::text;

  IF NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = rel
      AND a.attname = 'tenant_id'
      AND NOT a.attisdropped
  ) THEN
    EXECUTE format('ALTER TABLE %s ADD COLUMN tenant_id uuid', rel);
  END IF;

  IF scope = 'workspace' AND NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute a
    WHERE a.attrelid = rel
      AND a.attname = 'workspace_id'
      AND NOT a.attisdropped
  ) THEN
    EXECUTE format('ALTER TABLE %s ADD COLUMN workspace_id uuid', rel);
  END IF;

  EXECUTE format(
    'ALTER TABLE %s ALTER COLUMN tenant_id SET DEFAULT tenant.current_tenant_id()',
    rel
  );

  IF scope = 'workspace' THEN
    EXECUTE format(
      'ALTER TABLE %s ALTER COLUMN workspace_id SET DEFAULT tenant.current_workspace_id()',
      rel
    );
  END IF;

  BEGIN
    EXECUTE format(
      'ALTER TABLE %s ADD CONSTRAINT %I FOREIGN KEY (tenant_id) REFERENCES tenant.tenants(id)',
      rel,
      format('%s_tenant_id_fkey', (SELECT c.relname FROM pg_catalog.pg_class c WHERE c.oid = rel))
    );
  EXCEPTION
    WHEN duplicate_object THEN NULL;
  END;

  IF scope = 'workspace' THEN
    BEGIN
      EXECUTE format(
        'ALTER TABLE %s ADD CONSTRAINT %I FOREIGN KEY (workspace_id) REFERENCES tenant.workspaces(id)',
        rel,
        format('%s_workspace_id_fkey', (SELECT c.relname FROM pg_catalog.pg_class c WHERE c.oid = rel))
      );
    EXCEPTION
      WHEN duplicate_object THEN NULL;
    END;
  END IF;

  IF scope = 'workspace' THEN
    EXECUTE format(
      'CREATE INDEX IF NOT EXISTS %I ON %s (tenant_id, workspace_id)',
      format('%s_tenant_workspace_idx', (SELECT c.relname FROM pg_catalog.pg_class c WHERE c.oid = rel)),
      rel
    );
  ELSE
    EXECUTE format(
      'CREATE INDEX IF NOT EXISTS %I ON %s (tenant_id)',
      format('%s_tenant_id_idx', (SELECT c.relname FROM pg_catalog.pg_class c WHERE c.oid = rel)),
      rel
    );
  END IF;

  EXECUTE format('ALTER TABLE %s ENABLE ROW LEVEL SECURITY', rel);
  EXECUTE format('ALTER TABLE %s FORCE ROW LEVEL SECURITY', rel);

  EXECUTE format('DROP POLICY IF EXISTS pgtenant_isolation ON %s', rel);

  IF scope = 'workspace' THEN
    policy_sql := format(
      $p$
      CREATE POLICY pgtenant_isolation ON %s
        FOR ALL
        USING (
          tenant_id = tenant.current_tenant_id()
          AND tenant.current_tenant_id() IS NOT NULL
          AND (
            tenant.current_workspace_id() IS NULL
            OR workspace_id = tenant.current_workspace_id()
          )
        )
        WITH CHECK (
          tenant_id = tenant.current_tenant_id()
          AND tenant.current_tenant_id() IS NOT NULL
          AND (
            tenant.current_workspace_id() IS NULL
            OR workspace_id = tenant.current_workspace_id()
          )
        )
      $p$,
      rel
    );
  ELSE
    policy_sql := format(
      $p$
      CREATE POLICY pgtenant_isolation ON %s
        FOR ALL
        USING (
          tenant_id = tenant.current_tenant_id()
          AND tenant.current_tenant_id() IS NOT NULL
        )
        WITH CHECK (
          tenant_id = tenant.current_tenant_id()
          AND tenant.current_tenant_id() IS NOT NULL
        )
      $p$,
      rel
    );
  END IF;
  EXECUTE policy_sql;

  EXECUTE format('DROP TRIGGER IF EXISTS pgtenant_enforce_scope ON %s', rel);
  EXECUTE format(
    'CREATE TRIGGER pgtenant_enforce_scope
       BEFORE INSERT OR UPDATE ON %s
       FOR EACH ROW
       EXECUTE FUNCTION tenant.enforce_scope(%L)',
    rel,
    scope
  );

  -- TRUNCATE bypasses RLS. PUBLIC must not gain it; the request-path role
  -- is checked by tenant.assert_app_role.
  EXECUTE format('REVOKE TRUNCATE ON %s FROM PUBLIC', rel);

  INSERT INTO tenant.registered_tables AS r (rel, scope)
  VALUES (register_table.rel, register_table.scope)
  ON CONFLICT ON CONSTRAINT registered_tables_pkey DO UPDATE
    SET scope = EXCLUDED.scope,
        registered_at = now()
  RETURNING * INTO rec;

  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.register_table(regclass, text) IS
  'Add tenant_id (and workspace_id), FORCE RLS, isolation policy, fill/reject trigger, and REVOKE TRUNCATE FROM PUBLIC. Caller must own the table.';


DO $revoke$
DECLARE
  r regclass;
BEGIN
  FOR r IN
    SELECT c.oid::regclass
    FROM tenant.registered_tables AS rt
    JOIN pg_catalog.pg_class c ON c.oid = rt.rel
  LOOP
    BEGIN
      EXECUTE format('REVOKE TRUNCATE ON %s FROM PUBLIC', r);
    EXCEPTION
      WHEN insufficient_privilege THEN NULL;
    END;
  END LOOP;
END;
$revoke$;

CREATE OR REPLACE FUNCTION tenant.assert_app_role(role_name name)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  problems text[] := '{}';
  r record;
  role_oid oid;
BEGIN
  IF role_name IS NULL OR role_name = '' THEN
    RAISE EXCEPTION 'pgtenant: role_name is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT a.oid INTO role_oid
  FROM pg_catalog.pg_roles a
  WHERE a.rolname = assert_app_role.role_name;
  IF role_oid IS NULL THEN
    RAISE EXCEPTION 'pgtenant: role % does not exist', role_name
      USING ERRCODE = '22023';
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_roles a
    WHERE a.oid = role_oid AND a.rolsuper
  ) THEN
    problems := problems || (role_name::text || ': is SUPERUSER');
  END IF;

  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_roles a
    WHERE a.oid = role_oid AND a.rolbypassrls
  ) THEN
    problems := problems || (role_name::text || ': has BYPASSRLS');
  END IF;

  FOR r IN
    SELECT rt.rel, c.relowner
    FROM tenant.registered_tables AS rt
    JOIN pg_catalog.pg_class c ON c.oid = rt.rel
    ORDER BY rt.rel::text
  LOOP
    IF r.relowner = role_oid THEN
      problems := problems || format('%s: owns registered table %s', role_name, r.rel);
      CONTINUE;
    END IF;
    IF pg_catalog.has_table_privilege(role_oid, r.rel, 'TRUNCATE') THEN
      problems := problems || format('%s: has TRUNCATE on %s', role_name, r.rel);
    END IF;
  END LOOP;

  IF pg_catalog.array_length(problems, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'pgtenant: role % is not a safe request-path role: %',
      role_name, pg_catalog.array_to_string(problems, '; ')
      USING ERRCODE = '42501';
  END IF;
END;
$$;

COMMENT ON FUNCTION tenant.assert_app_role(name) IS
  'Fail if the role is SUPERUSER, BYPASSRLS, owns a registered table, or has TRUNCATE on one. Call from CI as the migrator. TRUNCATE bypasses RLS.';


GRANT EXECUTE ON FUNCTION tenant.assert_app_role(name) TO PUBLIC;
