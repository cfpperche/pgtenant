-- complain if script is sourced in psql, rather than via CREATE EXTENSION
\echo Use "CREATE EXTENSION pgtenant" to load this file. \quit

-- pgtenant 0.2.0
-- Tenant and workspace isolation for PostgreSQL.
-- SQL-only: load with psql -f sql/pgtenant.sql, or via CREATE EXTENSION pgtenant.

CREATE SCHEMA IF NOT EXISTS tenant;

COMMENT ON SCHEMA tenant IS
  'pgtenant: tenant/workspace catalog, session context, and isolation helpers';

-- ---------------------------------------------------------------------------
-- Identity
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.id()
RETURNS uuid
LANGUAGE sql
VOLATILE
PARALLEL SAFE
AS $$
  SELECT pg_catalog.gen_random_uuid();
$$;

COMMENT ON FUNCTION tenant.id() IS
  'Generate a new UUID. Public wrapper so callers do not depend on pgcrypto.';

CREATE FUNCTION tenant.slugify(input text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
STRICT
AS $$
  SELECT COALESCE(
    NULLIF(
      trim(BOTH '-' FROM lower(pg_catalog.regexp_replace(input, '[^a-zA-Z0-9]+', '-', 'g'))),
      ''
    ),
    'item'
  );
$$;

COMMENT ON FUNCTION tenant.slugify(text) IS
  'Turn a display name into a lowercase hyphenated slug.';

-- ---------------------------------------------------------------------------
-- Session context (GUCs). Fail-closed: missing setting => NULL.
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.current_tenant_id()
RETURNS uuid
LANGUAGE sql
STABLE
PARALLEL SAFE
AS $$
  SELECT NULLIF(pg_catalog.current_setting('tenant.id', true), '')::uuid;
$$;

COMMENT ON FUNCTION tenant.current_tenant_id() IS
  'UUID of the tenant in the current transaction context, or NULL.';

CREATE FUNCTION tenant.current_workspace_id()
RETURNS uuid
LANGUAGE sql
STABLE
PARALLEL SAFE
AS $$
  SELECT NULLIF(pg_catalog.current_setting('tenant.workspace_id', true), '')::uuid;
$$;

COMMENT ON FUNCTION tenant.current_workspace_id() IS
  'UUID of the workspace in the current transaction context, or NULL (all workspaces of the tenant).';

CREATE FUNCTION tenant.current_principal_id()
RETURNS uuid
LANGUAGE sql
STABLE
PARALLEL SAFE
AS $$
  SELECT NULLIF(pg_catalog.current_setting('tenant.principal_id', true), '')::uuid;
$$;

COMMENT ON FUNCTION tenant.current_principal_id() IS
  'UUID of the acting principal in the current transaction context, or NULL.';

CREATE FUNCTION tenant.has_context()
RETURNS boolean
LANGUAGE sql
STABLE
PARALLEL SAFE
AS $$
  SELECT tenant.current_tenant_id() IS NOT NULL;
$$;

COMMENT ON FUNCTION tenant.has_context() IS
  'True when a tenant has been set on the current transaction.';

CREATE FUNCTION tenant.clear_context(local boolean DEFAULT true)
RETURNS void
LANGUAGE plpgsql
VOLATILE
AS $$
BEGIN
  PERFORM pg_catalog.set_config('tenant.id', '', local);
  PERFORM pg_catalog.set_config('tenant.workspace_id', '', local);
  PERFORM pg_catalog.set_config('tenant.principal_id', '', local);
END;
$$;

COMMENT ON FUNCTION tenant.clear_context(boolean) IS
  'Clear tenant/workspace/principal GUCs. local=true (default) is transaction-scoped.';

-- ---------------------------------------------------------------------------
-- Catalog
-- ---------------------------------------------------------------------------

CREATE TABLE tenant.tenants (
  id uuid PRIMARY KEY DEFAULT tenant.id(),
  slug text NOT NULL,
  name text NOT NULL,
  status text NOT NULL DEFAULT 'active',
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT tenants_slug_format
    CHECK (slug ~ '^[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?$'),
  CONSTRAINT tenants_status_check
    CHECK (status IN ('active', 'suspended', 'deleted')),
  CONSTRAINT tenants_slug_key UNIQUE (slug)
);

COMMENT ON TABLE tenant.tenants IS
  'Billing/legal tenant. A customer of the application.';

CREATE TABLE tenant.workspaces (
  id uuid PRIMARY KEY DEFAULT tenant.id(),
  tenant_id uuid NOT NULL REFERENCES tenant.tenants(id) ON DELETE CASCADE,
  slug text NOT NULL,
  name text NOT NULL,
  status text NOT NULL DEFAULT 'active',
  is_default boolean NOT NULL DEFAULT false,
  metadata jsonb NOT NULL DEFAULT '{}'::jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT workspaces_slug_format
    CHECK (slug ~ '^[a-z0-9]([a-z0-9-]{0,62}[a-z0-9])?$'),
  CONSTRAINT workspaces_status_check
    CHECK (status IN ('active', 'suspended', 'deleted')),
  CONSTRAINT workspaces_tenant_slug_key UNIQUE (tenant_id, slug)
);

CREATE UNIQUE INDEX workspaces_one_default
  ON tenant.workspaces (tenant_id)
  WHERE is_default;

COMMENT ON TABLE tenant.workspaces IS
  'Operational unit inside a tenant. A tenant has one or more workspaces.';

CREATE TABLE tenant.principals (
  id uuid PRIMARY KEY DEFAULT tenant.id(),
  kind text NOT NULL,
  external_id text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT principals_kind_check
    CHECK (kind IN ('user', 'service')),
  CONSTRAINT principals_external_key UNIQUE (kind, external_id)
);

COMMENT ON TABLE tenant.principals IS
  'Actor identity. Authentication lives in the application; this is only the id.';

CREATE TABLE tenant.tenant_members (
  tenant_id uuid NOT NULL REFERENCES tenant.tenants(id) ON DELETE CASCADE,
  principal_id uuid NOT NULL REFERENCES tenant.principals(id) ON DELETE CASCADE,
  role text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (tenant_id, principal_id),
  CONSTRAINT tenant_members_role_check
    CHECK (role IN ('owner', 'admin', 'member'))
);

COMMENT ON TABLE tenant.tenant_members IS
  'Principal membership at tenant scope. owner and admin may omit workspace in set_context.';

CREATE TABLE tenant.workspace_members (
  workspace_id uuid NOT NULL REFERENCES tenant.workspaces(id) ON DELETE CASCADE,
  principal_id uuid NOT NULL REFERENCES tenant.principals(id) ON DELETE CASCADE,
  role text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, principal_id),
  CONSTRAINT workspace_members_role_check
    CHECK (role IN ('owner', 'admin', 'member', 'guest'))
);

COMMENT ON TABLE tenant.workspace_members IS
  'Principal membership at workspace scope.';

CREATE TABLE tenant.registered_tables (
  rel regclass PRIMARY KEY,
  scope text NOT NULL,
  registered_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT registered_tables_scope_check
    CHECK (scope IN ('tenant', 'workspace'))
);

COMMENT ON TABLE tenant.registered_tables IS
  'Application tables that pgtenant isolates via RLS.';

-- pg_dump: when installed as CREATE EXTENSION, dump user rows in the catalog.
DO $ext$
BEGIN
  PERFORM pg_catalog.pg_extension_config_dump('tenant.tenants', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.workspaces', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.principals', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.tenant_members', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.workspace_members', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.registered_tables', '');
EXCEPTION
  WHEN OTHERS THEN
    NULL; -- SQL-only install: not running inside CREATE EXTENSION
END;
$ext$;

-- ---------------------------------------------------------------------------
-- Catalog writes
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.create_tenant(
  name text,
  slug text DEFAULT NULL,
  metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS tenant.tenants
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  rec tenant.tenants;
  candidate text;
BEGIN
  IF name IS NULL OR btrim(name) = '' THEN
    RAISE EXCEPTION 'pgtenant: tenant name must not be empty'
      USING ERRCODE = '22023';
  END IF;

  candidate := COALESCE(NULLIF(btrim(slug), ''), tenant.slugify(name));
  IF EXISTS (SELECT 1 FROM tenant.tenants t WHERE t.slug = candidate) THEN
    candidate := candidate || '-' || substr(replace(tenant.id()::text, '-', ''), 1, 8);
  END IF;

  INSERT INTO tenant.tenants (name, slug, metadata)
  VALUES (btrim(name), candidate, COALESCE(metadata, '{}'::jsonb))
  RETURNING * INTO rec;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.create_tenant(text, text, jsonb) IS
  'Create a tenant. slug is generated from name when omitted.';

CREATE FUNCTION tenant.create_workspace(
  tenant_id uuid,
  name text,
  slug text DEFAULT NULL,
  is_default boolean DEFAULT false,
  metadata jsonb DEFAULT '{}'::jsonb
)
RETURNS tenant.workspaces
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  rec tenant.workspaces;
  candidate text;
BEGIN
  IF tenant_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant_id is required'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM tenant.tenants t WHERE t.id = tenant_id) THEN
    RAISE EXCEPTION 'pgtenant: tenant % does not exist', tenant_id
      USING ERRCODE = '22023';
  END IF;
  IF name IS NULL OR btrim(name) = '' THEN
    RAISE EXCEPTION 'pgtenant: workspace name must not be empty'
      USING ERRCODE = '22023';
  END IF;

  candidate := COALESCE(NULLIF(btrim(slug), ''), tenant.slugify(name));
  IF EXISTS (
    SELECT 1 FROM tenant.workspaces w
    WHERE w.tenant_id = create_workspace.tenant_id AND w.slug = candidate
  ) THEN
    candidate := candidate || '-' || substr(replace(tenant.id()::text, '-', ''), 1, 8);
  END IF;

  IF is_default THEN
    UPDATE tenant.workspaces w
    SET is_default = false
    WHERE w.tenant_id = create_workspace.tenant_id AND w.is_default;
  END IF;

  INSERT INTO tenant.workspaces (tenant_id, name, slug, is_default, metadata)
  VALUES (
    create_workspace.tenant_id,
    btrim(name),
    candidate,
    is_default,
    COALESCE(metadata, '{}'::jsonb)
  )
  RETURNING * INTO rec;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.create_workspace(uuid, text, text, boolean, jsonb) IS
  'Create a workspace under a tenant. The first default is unique per tenant.';

CREATE FUNCTION tenant.create_principal(
  kind text,
  external_id text DEFAULT NULL
)
RETURNS tenant.principals
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  rec tenant.principals;
BEGIN
  IF kind IS NULL OR kind NOT IN ('user', 'service') THEN
    RAISE EXCEPTION 'pgtenant: kind must be user or service'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO tenant.principals (kind, external_id)
  VALUES (kind, NULLIF(btrim(external_id), ''))
  RETURNING * INTO rec;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.create_principal(text, text) IS
  'Create a principal. external_id is the id in the application auth system.';

CREATE FUNCTION tenant.add_tenant_member(
  tenant_id uuid,
  principal_id uuid,
  role text DEFAULT 'member'
)
RETURNS tenant.tenant_members
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  rec tenant.tenant_members;
BEGIN
  IF role IS NULL OR role NOT IN ('owner', 'admin', 'member') THEN
    RAISE EXCEPTION 'pgtenant: tenant role must be owner, admin, or member'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO tenant.tenant_members AS m (tenant_id, principal_id, role)
  VALUES (
    add_tenant_member.tenant_id,
    add_tenant_member.principal_id,
    add_tenant_member.role
  )
  ON CONFLICT ON CONSTRAINT tenant_members_pkey DO UPDATE
    SET role = EXCLUDED.role
  RETURNING * INTO rec;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.add_tenant_member(uuid, uuid, text) IS
  'Grant or update a principal''s role on a tenant.';

CREATE FUNCTION tenant.add_workspace_member(
  workspace_id uuid,
  principal_id uuid,
  role text DEFAULT 'member'
)
RETURNS tenant.workspace_members
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  rec tenant.workspace_members;
BEGIN
  IF role IS NULL OR role NOT IN ('owner', 'admin', 'member', 'guest') THEN
    RAISE EXCEPTION 'pgtenant: workspace role must be owner, admin, member, or guest'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO tenant.workspace_members AS m (workspace_id, principal_id, role)
  VALUES (
    add_workspace_member.workspace_id,
    add_workspace_member.principal_id,
    add_workspace_member.role
  )
  ON CONFLICT ON CONSTRAINT workspace_members_pkey DO UPDATE
    SET role = EXCLUDED.role
  RETURNING * INTO rec;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.add_workspace_member(uuid, uuid, text) IS
  'Grant or update a principal''s role on a workspace.';

CREATE FUNCTION tenant.bootstrap(
  tenant_name text,
  principal_kind text DEFAULT 'user',
  principal_external_id text DEFAULT NULL,
  tenant_slug text DEFAULT NULL,
  workspace_name text DEFAULT 'Default'
)
RETURNS TABLE (
  tenant_id uuid,
  workspace_id uuid,
  principal_id uuid
)
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  t tenant.tenants;
  w tenant.workspaces;
  p tenant.principals;
BEGIN
  t := tenant.create_tenant(tenant_name, tenant_slug);
  w := tenant.create_workspace(t.id, workspace_name, is_default => true);
  p := tenant.create_principal(principal_kind, principal_external_id);
  PERFORM tenant.add_tenant_member(t.id, p.id, 'owner');
  PERFORM tenant.add_workspace_member(w.id, p.id, 'owner');
  tenant_id := t.id;
  workspace_id := w.id;
  principal_id := p.id;
  RETURN NEXT;
END;
$$;

COMMENT ON FUNCTION tenant.bootstrap(text, text, text, text, text) IS
  'Create a tenant, its default workspace, a principal, and owner memberships.';

-- ---------------------------------------------------------------------------
-- Context
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.set_context(
  tenant_id uuid,
  workspace_id uuid DEFAULT NULL,
  principal_id uuid DEFAULT NULL,
  local boolean DEFAULT true
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  tenant_role text;
  ws_tenant uuid;
BEGIN
  IF tenant_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant_id is required'
      USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM tenant.tenants t
    WHERE t.id = set_context.tenant_id AND t.status = 'active'
  ) THEN
    RAISE EXCEPTION 'pgtenant: tenant % is not active', tenant_id
      USING ERRCODE = '42501';
  END IF;

  IF principal_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: principal_id is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT tm.role
  INTO tenant_role
  FROM tenant.tenant_members tm
  WHERE tm.tenant_id = set_context.tenant_id
    AND tm.principal_id = set_context.principal_id;

  IF tenant_role IS NULL THEN
    RAISE EXCEPTION 'pgtenant: principal % is not a member of tenant %',
      principal_id, tenant_id
      USING ERRCODE = '42501';
  END IF;

  IF workspace_id IS NOT NULL THEN
    SELECT w.tenant_id
    INTO ws_tenant
    FROM tenant.workspaces w
    WHERE w.id = set_context.workspace_id AND w.status = 'active';

    IF ws_tenant IS NULL THEN
      RAISE EXCEPTION 'pgtenant: workspace % is not active', workspace_id
        USING ERRCODE = '42501';
    END IF;
    IF ws_tenant IS DISTINCT FROM set_context.tenant_id THEN
      RAISE EXCEPTION 'pgtenant: workspace % does not belong to tenant %',
        workspace_id, tenant_id
        USING ERRCODE = '42501';
    END IF;

    IF tenant_role NOT IN ('owner', 'admin')
       AND NOT EXISTS (
         SELECT 1 FROM tenant.workspace_members wm
         WHERE wm.workspace_id = set_context.workspace_id
           AND wm.principal_id = set_context.principal_id
       )
    THEN
      RAISE EXCEPTION 'pgtenant: principal % is not a member of workspace %',
        principal_id, workspace_id
        USING ERRCODE = '42501';
    END IF;
  ELSE
    -- Tenant-wide context (all workspaces): owner/admin only.
    IF tenant_role NOT IN ('owner', 'admin') THEN
      RAISE EXCEPTION 'pgtenant: principal % cannot set tenant-wide context (role %)',
        principal_id, tenant_role
        USING ERRCODE = '42501';
    END IF;
  END IF;

  PERFORM pg_catalog.set_config('tenant.id', tenant_id::text, local);
  PERFORM pg_catalog.set_config(
    'tenant.workspace_id',
    COALESCE(workspace_id::text, ''),
    local
  );
  PERFORM pg_catalog.set_config('tenant.principal_id', principal_id::text, local);
END;
$$;

COMMENT ON FUNCTION tenant.set_context(uuid, uuid, uuid, boolean) IS
  'Set transaction (default) or session context after verifying membership. Fail-closed.';

-- ---------------------------------------------------------------------------
-- Isolation trigger (column names are fixed in 0.1.0: tenant_id, workspace_id)
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.enforce_scope()
RETURNS trigger
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  scope text := TG_ARGV[0];
  ctx_tenant uuid := tenant.current_tenant_id();
  ctx_workspace uuid := tenant.current_workspace_id();
BEGIN
  IF ctx_tenant IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant context is not set'
      USING ERRCODE = '42501';
  END IF;

  IF NEW.tenant_id IS NULL THEN
    NEW.tenant_id := ctx_tenant;
  ELSIF NEW.tenant_id IS DISTINCT FROM ctx_tenant THEN
    RAISE EXCEPTION 'pgtenant: tenant_id % does not match context %',
      NEW.tenant_id, ctx_tenant
      USING ERRCODE = '42501';
  END IF;

  IF scope = 'workspace' THEN
    IF NEW.workspace_id IS NULL THEN
      IF ctx_workspace IS NULL THEN
        RAISE EXCEPTION 'pgtenant: workspace_id is required when context has no workspace'
          USING ERRCODE = '42501';
      END IF;
      NEW.workspace_id := ctx_workspace;
    ELSIF ctx_workspace IS NOT NULL
       AND NEW.workspace_id IS DISTINCT FROM ctx_workspace THEN
      RAISE EXCEPTION 'pgtenant: workspace_id % does not match context %',
        NEW.workspace_id, ctx_workspace
        USING ERRCODE = '42501';
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM tenant.workspaces w
      WHERE w.id = NEW.workspace_id AND w.tenant_id = NEW.tenant_id
    ) THEN
      RAISE EXCEPTION 'pgtenant: workspace % does not belong to tenant %',
        NEW.workspace_id, NEW.tenant_id
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION tenant.enforce_scope() IS
  'BEFORE INSERT/UPDATE trigger: fill tenant_id/workspace_id from context, reject mismatches.';

-- ---------------------------------------------------------------------------
-- Table registration
-- ---------------------------------------------------------------------------

CREATE FUNCTION tenant.register_table(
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
  'Add tenant_id (and workspace_id), FORCE RLS, isolation policy, and fill/reject trigger. Caller must own the table.';

CREATE FUNCTION tenant.unregister_table(rel regclass)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
BEGIN
  IF rel IS NULL THEN
    RAISE EXCEPTION 'pgtenant: rel is required'
      USING ERRCODE = '22023';
  END IF;
  EXECUTE format('DROP POLICY IF EXISTS pgtenant_isolation ON %s', rel);
  EXECUTE format('DROP TRIGGER IF EXISTS pgtenant_enforce_scope ON %s', rel);
  DELETE FROM tenant.registered_tables AS r WHERE r.rel = unregister_table.rel;
END;
$$;

COMMENT ON FUNCTION tenant.unregister_table(regclass) IS
  'Remove isolation policy and trigger. Leaves tenant_id/workspace_id columns in place.';

CREATE FUNCTION tenant.assert_isolated(
  rel regclass,
  other_tenant_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  ctx uuid := tenant.current_tenant_id();
  n bigint;
BEGIN
  IF ctx IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant context is not set'
      USING ERRCODE = '42501';
  END IF;
  IF other_tenant_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: other_tenant_id is required'
      USING ERRCODE = '22023';
  END IF;
  IF other_tenant_id = ctx THEN
    RAISE EXCEPTION 'pgtenant: other_tenant_id must differ from current tenant'
      USING ERRCODE = '22023';
  END IF;
  IF rel IS NULL THEN
    RAISE EXCEPTION 'pgtenant: rel is required'
      USING ERRCODE = '22023';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM tenant.registered_tables AS r WHERE r.rel = assert_isolated.rel
  ) THEN
    RAISE EXCEPTION 'pgtenant: % is not registered', rel
      USING ERRCODE = '22023';
  END IF;

  -- INVOKER on purpose: RLS of the caller must apply. A DEFINER check would
  -- see every tenant and always fail.
  EXECUTE format('SELECT count(*) FROM %s WHERE tenant_id = $1', rel)
    INTO n
    USING other_tenant_id;

  IF n > 0 THEN
    RAISE EXCEPTION
      'pgtenant: isolation failed: % visible row(s) of tenant % on %',
      n, other_tenant_id, rel
      USING ERRCODE = '42501';
  END IF;
END;
$$;

COMMENT ON FUNCTION tenant.assert_isolated(regclass, uuid) IS
  'Fail if the current context can see rows of other_tenant_id on a registered table. Call from the app role after set_context.';

-- ---------------------------------------------------------------------------
-- Catalog RLS (app role sees only the current tenant)
-- ---------------------------------------------------------------------------

ALTER TABLE tenant.tenants ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant.tenants FORCE ROW LEVEL SECURITY;
CREATE POLICY pgtenant_isolation ON tenant.tenants
  FOR ALL
  USING (id = tenant.current_tenant_id() AND tenant.current_tenant_id() IS NOT NULL)
  WITH CHECK (id = tenant.current_tenant_id() AND tenant.current_tenant_id() IS NOT NULL);

ALTER TABLE tenant.workspaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant.workspaces FORCE ROW LEVEL SECURITY;
CREATE POLICY pgtenant_isolation ON tenant.workspaces
  FOR ALL
  USING (
    tenant_id = tenant.current_tenant_id()
    AND tenant.current_tenant_id() IS NOT NULL
    AND (
      tenant.current_workspace_id() IS NULL
      OR id = tenant.current_workspace_id()
    )
  )
  WITH CHECK (
    tenant_id = tenant.current_tenant_id()
    AND tenant.current_tenant_id() IS NOT NULL
  );

ALTER TABLE tenant.tenant_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant.tenant_members FORCE ROW LEVEL SECURITY;
CREATE POLICY pgtenant_isolation ON tenant.tenant_members
  FOR ALL
  USING (tenant_id = tenant.current_tenant_id() AND tenant.current_tenant_id() IS NOT NULL)
  WITH CHECK (tenant_id = tenant.current_tenant_id() AND tenant.current_tenant_id() IS NOT NULL);

ALTER TABLE tenant.workspace_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant.workspace_members FORCE ROW LEVEL SECURITY;
CREATE POLICY pgtenant_isolation ON tenant.workspace_members
  FOR ALL
  USING (
    EXISTS (
      SELECT 1 FROM tenant.workspaces w
      WHERE w.id = workspace_id
        AND w.tenant_id = tenant.current_tenant_id()
        AND tenant.current_tenant_id() IS NOT NULL
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM tenant.workspaces w
      WHERE w.id = workspace_id
        AND w.tenant_id = tenant.current_tenant_id()
        AND tenant.current_tenant_id() IS NOT NULL
    )
  );

ALTER TABLE tenant.principals ENABLE ROW LEVEL SECURITY;
ALTER TABLE tenant.principals FORCE ROW LEVEL SECURITY;
CREATE POLICY pgtenant_self ON tenant.principals
  FOR SELECT
  USING (id = tenant.current_principal_id());

-- ---------------------------------------------------------------------------
-- Privileges
-- Catalog writes go through SECURITY DEFINER functions.
-- ---------------------------------------------------------------------------

REVOKE ALL ON SCHEMA tenant FROM PUBLIC;
GRANT USAGE ON SCHEMA tenant TO PUBLIC;

REVOKE ALL ON ALL TABLES IN SCHEMA tenant FROM PUBLIC;
GRANT SELECT ON tenant.tenants, tenant.workspaces, tenant.principals,
  tenant.tenant_members, tenant.workspace_members, tenant.registered_tables TO PUBLIC;

GRANT INSERT, UPDATE, DELETE ON tenant.registered_tables TO PUBLIC;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO PUBLIC;
