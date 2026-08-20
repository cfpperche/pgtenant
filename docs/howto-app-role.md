# How to run the application as a non-owner

RLS does not apply to:

- superusers
- roles with `BYPASSRLS`
- the table owner, **unless** `FORCE ROW LEVEL SECURITY` is on

`register_table` turns FORCE on. Superuser still bypasses. The request path
must not use superuser.

```sql
CREATE ROLE app LOGIN PASSWORD '…'
  NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE;

GRANT USAGE ON SCHEMA public, tenant TO app;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app;
GRANT SELECT ON ALL TABLES IN SCHEMA tenant TO app;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO app;
```

Create and register tables as a migrator role. Connect the API as `app`.

```sql
BEGIN;
SELECT tenant.set_context($1, $2, $3);  -- tenant, workspace, principal
-- application queries
COMMIT;
```

Confirm the role cannot skip RLS:

```sql
SELECT rolname, rolsuper, rolbypassrls
FROM pg_roles
WHERE rolname = 'app';
```

Both flags must be false. `test/sql/07_force_rls.sql` asserts that a
non-superuser table owner with FORCE enabled sees zero rows without context.
