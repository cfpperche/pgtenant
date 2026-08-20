-- complain if script is sourced in psql, rather than via CREATE EXTENSION
\echo Use "CREATE EXTENSION pgtenant" to load this file. \quit

-- pgtenant 0.6.0
-- Tenant and workspace isolation for PostgreSQL.
-- SQL-only: load with psql -f sql/pgtenant.sql, or via CREATE EXTENSION pgtenant.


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

CREATE TABLE tenant.registered_references (
  child regclass NOT NULL,
  child_column name NOT NULL,
  parent regclass NOT NULL,
  parent_column name NOT NULL,
  constraint_name name NOT NULL,
  unique_constraint_name name NOT NULL,
  registered_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (child, child_column)
);

COMMENT ON TABLE tenant.registered_references IS
  'Composite FKs (tenant_id [, workspace_id], fk). Postgres FK checks bypass RLS; this is the backstop.';

-- pg_dump: when installed as CREATE EXTENSION, dump user rows in the catalog.
DO $ext$
BEGIN
  PERFORM pg_catalog.pg_extension_config_dump('tenant.tenants', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.workspaces', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.principals', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.tenant_members', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.workspace_members', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.registered_tables', '');
  PERFORM pg_catalog.pg_extension_config_dump('tenant.registered_references', '');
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

  IF add_tenant_member.role IS DISTINCT FROM 'owner'
     AND EXISTS (
       SELECT 1 FROM tenant.tenant_members AS m
       WHERE m.tenant_id = add_tenant_member.tenant_id
         AND m.principal_id = add_tenant_member.principal_id
         AND m.role = 'owner'
     )
     AND (
       SELECT count(*) FROM tenant.tenant_members AS m
       WHERE m.tenant_id = add_tenant_member.tenant_id
         AND m.role = 'owner'
     ) = 1
  THEN
    RAISE EXCEPTION 'pgtenant: cannot demote the last owner of tenant %',
      tenant_id
      USING ERRCODE = '42501';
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
  'Grant or update a principal''s role on a tenant. Refuses to demote the last owner.';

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

  IF add_workspace_member.role IS DISTINCT FROM 'owner'
     AND EXISTS (
       SELECT 1 FROM tenant.workspace_members AS m
       WHERE m.workspace_id = add_workspace_member.workspace_id
         AND m.principal_id = add_workspace_member.principal_id
         AND m.role = 'owner'
     )
     AND (
       SELECT count(*) FROM tenant.workspace_members AS m
       WHERE m.workspace_id = add_workspace_member.workspace_id
         AND m.role = 'owner'
     ) = 1
  THEN
    RAISE EXCEPTION 'pgtenant: cannot demote the last owner of workspace %',
      workspace_id
      USING ERRCODE = '42501';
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
  'Grant or update a principal''s role on a workspace. Refuses to demote the last owner.';

CREATE FUNCTION tenant.set_tenant_status(
  tenant_id uuid,
  status text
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
BEGIN
  IF tenant_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant_id is required'
      USING ERRCODE = '22023';
  END IF;
  IF status IS NULL OR status NOT IN ('active', 'suspended', 'deleted') THEN
    RAISE EXCEPTION 'pgtenant: status must be active, suspended, or deleted'
      USING ERRCODE = '22023';
  END IF;

  UPDATE tenant.tenants AS t
  SET status = set_tenant_status.status
  WHERE t.id = set_tenant_status.tenant_id
  RETURNING * INTO rec;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'pgtenant: tenant % does not exist', tenant_id
      USING ERRCODE = '22023';
  END IF;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.set_tenant_status(uuid, text) IS
  'Set tenants.status (active, suspended, deleted). set_context refuses non-active.';

CREATE FUNCTION tenant.set_workspace_status(
  workspace_id uuid,
  status text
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
BEGIN
  IF workspace_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: workspace_id is required'
      USING ERRCODE = '22023';
  END IF;
  IF status IS NULL OR status NOT IN ('active', 'suspended', 'deleted') THEN
    RAISE EXCEPTION 'pgtenant: status must be active, suspended, or deleted'
      USING ERRCODE = '22023';
  END IF;

  UPDATE tenant.workspaces AS w
  SET status = set_workspace_status.status
  WHERE w.id = set_workspace_status.workspace_id
  RETURNING * INTO rec;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'pgtenant: workspace % does not exist', workspace_id
      USING ERRCODE = '22023';
  END IF;
  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.set_workspace_status(uuid, text) IS
  'Set workspaces.status (active, suspended, deleted). set_context refuses non-active.';

CREATE FUNCTION tenant.remove_tenant_member(
  tenant_id uuid,
  principal_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  member_role text;
  owner_count int;
BEGIN
  IF tenant_id IS NULL OR principal_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: tenant_id and principal_id are required'
      USING ERRCODE = '22023';
  END IF;

  SELECT m.role INTO member_role
  FROM tenant.tenant_members AS m
  WHERE m.tenant_id = remove_tenant_member.tenant_id
    AND m.principal_id = remove_tenant_member.principal_id;

  IF member_role IS NULL THEN
    RAISE EXCEPTION 'pgtenant: principal % is not a member of tenant %',
      principal_id, tenant_id
      USING ERRCODE = '22023';
  END IF;

  IF member_role = 'owner' THEN
    SELECT count(*) INTO owner_count
    FROM tenant.tenant_members AS m
    WHERE m.tenant_id = remove_tenant_member.tenant_id
      AND m.role = 'owner';
    IF owner_count <= 1 THEN
      RAISE EXCEPTION 'pgtenant: cannot remove the last owner of tenant %',
        tenant_id
        USING ERRCODE = '42501';
    END IF;
  END IF;

  DELETE FROM tenant.tenant_members AS m
  WHERE m.tenant_id = remove_tenant_member.tenant_id
    AND m.principal_id = remove_tenant_member.principal_id;
END;
$$;

COMMENT ON FUNCTION tenant.remove_tenant_member(uuid, uuid) IS
  'Revoke tenant membership. Refuses to remove the last owner. set_context then fails for that principal.';

CREATE FUNCTION tenant.remove_workspace_member(
  workspace_id uuid,
  principal_id uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
SET row_security = off
AS $$
DECLARE
  member_role text;
  owner_count int;
BEGIN
  IF workspace_id IS NULL OR principal_id IS NULL THEN
    RAISE EXCEPTION 'pgtenant: workspace_id and principal_id are required'
      USING ERRCODE = '22023';
  END IF;

  SELECT m.role INTO member_role
  FROM tenant.workspace_members AS m
  WHERE m.workspace_id = remove_workspace_member.workspace_id
    AND m.principal_id = remove_workspace_member.principal_id;

  IF member_role IS NULL THEN
    RAISE EXCEPTION 'pgtenant: principal % is not a member of workspace %',
      principal_id, workspace_id
      USING ERRCODE = '22023';
  END IF;

  IF member_role = 'owner' THEN
    SELECT count(*) INTO owner_count
    FROM tenant.workspace_members AS m
    WHERE m.workspace_id = remove_workspace_member.workspace_id
      AND m.role = 'owner';
    IF owner_count <= 1 THEN
      RAISE EXCEPTION 'pgtenant: cannot remove the last owner of workspace %',
        workspace_id
        USING ERRCODE = '42501';
    END IF;
  END IF;

  DELETE FROM tenant.workspace_members AS m
  WHERE m.workspace_id = remove_workspace_member.workspace_id
    AND m.principal_id = remove_workspace_member.principal_id;
END;
$$;

COMMENT ON FUNCTION tenant.remove_workspace_member(uuid, uuid) IS
  'Revoke workspace membership. Refuses to remove the last owner.';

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

CREATE FUNCTION tenant.register_reference(
  child regclass,
  child_column name,
  parent regclass,
  parent_column name DEFAULT NULL
)
RETURNS tenant.registered_references
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  child_scope text;
  parent_scope text;
  include_ws boolean;
  child_typ oid;
  parent_typ oid;
  parent_col name;
  wanted name[];
  have name[];
  uq_name name;
  fk_name name;
  parent_rel name;
  child_rel name;
  rec tenant.registered_references;
  r record;
BEGIN
  IF child IS NULL OR child_column IS NULL OR parent IS NULL THEN
    RAISE EXCEPTION 'pgtenant: child, child_column, and parent are required'
      USING ERRCODE = '22023';
  END IF;

  SELECT rt.scope INTO child_scope
  FROM tenant.registered_tables AS rt
  WHERE rt.rel = register_reference.child;
  IF child_scope IS NULL THEN
    RAISE EXCEPTION 'pgtenant: % is not registered', child
      USING ERRCODE = '22023';
  END IF;

  SELECT rt.scope INTO parent_scope
  FROM tenant.registered_tables AS rt
  WHERE rt.rel = register_reference.parent;
  IF parent_scope IS NULL THEN
    RAISE EXCEPTION 'pgtenant: % is not registered', parent
      USING ERRCODE = '22023';
  END IF;

  SELECT a.atttypid INTO child_typ
  FROM pg_catalog.pg_attribute a
  WHERE a.attrelid = child
    AND a.attname = child_column
    AND NOT a.attisdropped
    AND a.attnum > 0;
  IF child_typ IS NULL THEN
    RAISE EXCEPTION 'pgtenant: column %.% does not exist', child, child_column
      USING ERRCODE = '22023';
  END IF;

  parent_col := parent_column;
  IF parent_col IS NULL THEN
    SELECT a.attname INTO parent_col
    FROM pg_catalog.pg_constraint c
    JOIN pg_catalog.pg_attribute a
      ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
    WHERE c.conrelid = parent
      AND c.contype = 'p'
      AND pg_catalog.array_length(c.conkey, 1) = 1;
    IF parent_col IS NULL THEN
      RAISE EXCEPTION
        'pgtenant: % has no single-column primary key; pass parent_column',
        parent
        USING ERRCODE = '22023';
    END IF;
  END IF;

  SELECT a.atttypid INTO parent_typ
  FROM pg_catalog.pg_attribute a
  WHERE a.attrelid = parent
    AND a.attname = parent_col
    AND NOT a.attisdropped
    AND a.attnum > 0;
  IF parent_typ IS NULL THEN
    RAISE EXCEPTION 'pgtenant: column %.% does not exist', parent, parent_col
      USING ERRCODE = '22023';
  END IF;
  IF parent_typ IS DISTINCT FROM child_typ THEN
    RAISE EXCEPTION 'pgtenant: %.% type does not match %.%',
      child, child_column, parent, parent_col
      USING ERRCODE = '22023';
  END IF;

  include_ws := (child_scope = 'workspace' AND parent_scope = 'workspace');
  IF include_ws THEN
    wanted := ARRAY['tenant_id'::name, 'workspace_id'::name, parent_col];
  ELSE
    wanted := ARRAY['tenant_id'::name, parent_col];
  END IF;

  SELECT c.relname INTO STRICT parent_rel
  FROM pg_catalog.pg_class c WHERE c.oid = parent;
  SELECT c.relname INTO STRICT child_rel
  FROM pg_catalog.pg_class c WHERE c.oid = child;

  FOR r IN
    SELECT c.conname, c.conkey
    FROM pg_catalog.pg_constraint c
    WHERE c.conrelid = parent AND c.contype IN ('u', 'p')
  LOOP
    SELECT pg_catalog.array_agg(a.attname ORDER BY u.ord)
    INTO have
    FROM pg_catalog.unnest(r.conkey) WITH ORDINALITY AS u(attnum, ord)
    JOIN pg_catalog.pg_attribute a
      ON a.attrelid = parent AND a.attnum = u.attnum;
    IF have IS NOT DISTINCT FROM wanted THEN
      uq_name := r.conname;
      EXIT;
    END IF;
  END LOOP;

  IF uq_name IS NULL THEN
    IF include_ws THEN
      uq_name := left(
        format('pgtenant_%s_tenant_workspace_%s_key', parent_rel, parent_col),
        63
      );
    ELSE
      uq_name := left(
        format('pgtenant_%s_tenant_%s_key', parent_rel, parent_col),
        63
      );
    END IF;
    BEGIN
      IF include_ws THEN
        EXECUTE format(
          'ALTER TABLE %s ADD CONSTRAINT %I UNIQUE (tenant_id, workspace_id, %I)',
          parent, uq_name, parent_col
        );
      ELSE
        EXECUTE format(
          'ALTER TABLE %s ADD CONSTRAINT %I UNIQUE (tenant_id, %I)',
          parent, uq_name, parent_col
        );
      END IF;
    EXCEPTION
      WHEN duplicate_object THEN
        NULL;
    END;
  END IF;

  fk_name := left(format('pgtenant_%s_%s_fkey', child_rel, child_column), 63);
  BEGIN
    IF include_ws THEN
      EXECUTE format(
        'ALTER TABLE %s ADD CONSTRAINT %I
           FOREIGN KEY (tenant_id, workspace_id, %I)
           REFERENCES %s (tenant_id, workspace_id, %I)',
        child, fk_name, child_column, parent, parent_col
      );
    ELSE
      EXECUTE format(
        'ALTER TABLE %s ADD CONSTRAINT %I
           FOREIGN KEY (tenant_id, %I)
           REFERENCES %s (tenant_id, %I)',
        child, fk_name, child_column, parent, parent_col
      );
    END IF;
  EXCEPTION
    WHEN duplicate_object THEN
      NULL;
  END;

  INSERT INTO tenant.registered_references AS rr (
    child, child_column, parent, parent_column,
    constraint_name, unique_constraint_name
  )
  VALUES (
    register_reference.child,
    register_reference.child_column,
    register_reference.parent,
    parent_col,
    fk_name,
    uq_name
  )
  ON CONFLICT ON CONSTRAINT registered_references_pkey DO UPDATE
    SET parent = EXCLUDED.parent,
        parent_column = EXCLUDED.parent_column,
        constraint_name = EXCLUDED.constraint_name,
        unique_constraint_name = EXCLUDED.unique_constraint_name,
        registered_at = now()
  RETURNING * INTO rec;

  RETURN rec;
END;
$$;

COMMENT ON FUNCTION tenant.register_reference(regclass, name, regclass, name) IS
  'Composite FK (tenant_id [, workspace_id], child_column) → parent. Caller must own both tables. FK checks bypass RLS; this is the nested-IDOR backstop.';

CREATE FUNCTION tenant.unregister_reference(
  child regclass,
  child_column name
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  fk name;
BEGIN
  IF child IS NULL OR child_column IS NULL THEN
    RAISE EXCEPTION 'pgtenant: child and child_column are required'
      USING ERRCODE = '22023';
  END IF;
  SELECT rr.constraint_name INTO fk
  FROM tenant.registered_references AS rr
  WHERE rr.child = unregister_reference.child
    AND rr.child_column = unregister_reference.child_column;
  IF fk IS NOT NULL THEN
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT IF EXISTS %I', child, fk);
  END IF;
  DELETE FROM tenant.registered_references AS rr
  WHERE rr.child = unregister_reference.child
    AND rr.child_column = unregister_reference.child_column;
END;
$$;

COMMENT ON FUNCTION tenant.unregister_reference(regclass, name) IS
  'Drop the composite FK created by register_reference. Leaves the unique constraint on the parent.';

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

CREATE FUNCTION tenant.assert_schema_isolated(
  nsp name,
  except_rel regclass[] DEFAULT '{}'::regclass[]
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
  problems text[] := '{}';
  skip oid[];
  r record;
  is_reg boolean;
  has_policy boolean;
  has_trigger boolean;
  ns oid;
BEGIN
  IF nsp IS NULL OR nsp = '' THEN
    RAISE EXCEPTION 'pgtenant: schema name is required'
      USING ERRCODE = '22023';
  END IF;

  SELECT n.oid INTO ns
  FROM pg_catalog.pg_namespace n
  WHERE n.nspname = assert_schema_isolated.nsp;
  IF ns IS NULL THEN
    RAISE EXCEPTION 'pgtenant: schema % does not exist', nsp
      USING ERRCODE = '22023';
  END IF;

  SELECT COALESCE(pg_catalog.array_agg(x::oid), '{}'::oid[])
  INTO skip
  FROM pg_catalog.unnest(COALESCE(except_rel, '{}'::regclass[])) AS x;

  FOR r IN
    SELECT c.oid,
           c.relname,
           c.relrowsecurity,
           c.relforcerowsecurity,
           pg_catalog.format('%I.%I', nsp, c.relname) AS qname
    FROM pg_catalog.pg_class c
    WHERE c.relnamespace = ns
      AND c.relkind IN ('r', 'p')
      AND NOT c.relispartition
    ORDER BY c.relname
  LOOP
    IF r.oid = ANY (skip) THEN
      CONTINUE;
    END IF;

    SELECT EXISTS (
      SELECT 1 FROM tenant.registered_tables AS rt WHERE rt.rel = r.oid
    ) INTO is_reg;

    IF NOT is_reg THEN
      problems := problems || (r.qname || ': not registered');
      CONTINUE;
    END IF;

    IF NOT r.relrowsecurity THEN
      problems := problems || (r.qname || ': RLS not enabled');
    ELSIF NOT r.relforcerowsecurity THEN
      problems := problems || (r.qname || ': RLS not forced');
    END IF;

    SELECT EXISTS (
      SELECT 1 FROM pg_catalog.pg_policy p
      WHERE p.polrelid = r.oid AND p.polname = 'pgtenant_isolation'
    ) INTO has_policy;
    IF NOT has_policy THEN
      problems := problems || (r.qname || ': missing policy pgtenant_isolation');
    END IF;

    SELECT EXISTS (
      SELECT 1 FROM pg_catalog.pg_trigger t
      WHERE t.tgrelid = r.oid
        AND t.tgname = 'pgtenant_enforce_scope'
        AND NOT t.tgisinternal
    ) INTO has_trigger;
    IF NOT has_trigger THEN
      problems := problems || (r.qname || ': missing trigger pgtenant_enforce_scope');
    END IF;
  END LOOP;

  IF pg_catalog.array_length(problems, 1) IS NOT NULL THEN
    RAISE EXCEPTION 'pgtenant: schema % is not isolated: %',
      nsp, pg_catalog.array_to_string(problems, '; ')
      USING ERRCODE = '42501';
  END IF;
END;
$$;

COMMENT ON FUNCTION tenant.assert_schema_isolated(name, regclass[]) IS
  'Fail if a table in the schema is not registered with ENABLE+FORCE RLS, policy, and trigger. except_rel is an allowlist (migrations, etc.). Call from CI as the app role.';

CREATE FUNCTION tenant.assert_app_role(role_name name)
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
  tenant.tenant_members, tenant.workspace_members, tenant.registered_tables,
  tenant.registered_references TO PUBLIC;

GRANT INSERT, UPDATE, DELETE ON tenant.registered_tables,
  tenant.registered_references TO PUBLIC;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO PUBLIC;
