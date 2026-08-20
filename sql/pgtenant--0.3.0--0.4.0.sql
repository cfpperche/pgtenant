-- pgtenant 0.3.0 → 0.4.0
-- SQL-only: psql -f sql/pgtenant--0.3.0--0.4.0.sql
-- CREATE EXTENSION: ALTER EXTENSION pgtenant UPDATE;

CREATE OR REPLACE FUNCTION tenant.add_tenant_member(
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

CREATE OR REPLACE FUNCTION tenant.add_workspace_member(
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

CREATE OR REPLACE FUNCTION tenant.set_tenant_status(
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

CREATE OR REPLACE FUNCTION tenant.set_workspace_status(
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

CREATE OR REPLACE FUNCTION tenant.remove_tenant_member(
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

CREATE OR REPLACE FUNCTION tenant.remove_workspace_member(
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


GRANT EXECUTE ON FUNCTION tenant.set_tenant_status(uuid, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION tenant.set_workspace_status(uuid, text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION tenant.remove_tenant_member(uuid, uuid) TO PUBLIC;
GRANT EXECUTE ON FUNCTION tenant.remove_workspace_member(uuid, uuid) TO PUBLIC;
