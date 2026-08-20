-- pgtenant 0.4.0 → 0.5.0
-- SQL-only: psql -f sql/pgtenant--0.4.0--0.5.0.sql
-- CREATE EXTENSION: ALTER EXTENSION pgtenant UPDATE;

CREATE OR REPLACE FUNCTION tenant.assert_schema_isolated(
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


GRANT EXECUTE ON FUNCTION tenant.assert_schema_isolated(name, regclass[]) TO PUBLIC;
