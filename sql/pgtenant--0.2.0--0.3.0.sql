-- pgtenant 0.2.0 → 0.3.0
-- SQL-only: psql -f sql/pgtenant--0.2.0--0.3.0.sql
-- CREATE EXTENSION: ALTER EXTENSION pgtenant UPDATE;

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

DO $ext$
BEGIN
  PERFORM pg_catalog.pg_extension_config_dump('tenant.registered_references', '');
EXCEPTION
  WHEN OTHERS THEN
    NULL; -- SQL-only install: not running inside CREATE EXTENSION
END;
$ext$;

CREATE OR REPLACE FUNCTION tenant.register_reference(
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

CREATE OR REPLACE FUNCTION tenant.unregister_reference(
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


GRANT SELECT ON tenant.registered_references TO PUBLIC;
GRANT INSERT, UPDATE, DELETE ON tenant.registered_references TO PUBLIC;
GRANT EXECUTE ON FUNCTION tenant.register_reference(regclass, name, regclass, name) TO PUBLIC;
GRANT EXECUTE ON FUNCTION tenant.unregister_reference(regclass, name) TO PUBLIC;
