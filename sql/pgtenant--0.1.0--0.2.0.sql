-- pgtenant 0.1.0 → 0.2.0
-- SQL-only: psql -f sql/pgtenant--0.1.0--0.2.0.sql
-- CREATE EXTENSION: ALTER EXTENSION pgtenant UPDATE;

CREATE OR REPLACE FUNCTION tenant.assert_isolated(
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

GRANT EXECUTE ON FUNCTION tenant.assert_isolated(regclass, uuid) TO PUBLIC;
