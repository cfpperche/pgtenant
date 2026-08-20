# How to fail CI when a table is not isolated

`tenant.assert_isolated` proves one query after `set_context`. It does not
prove the migrator called `register_table`. The regression is a new table
that looks isolated:

```sql
CREATE TABLE invoices (
  id uuid PRIMARY KEY,
  tenant_id uuid,
  title text NOT NULL
);
ALTER TABLE invoices ENABLE ROW LEVEL SECURITY;
```

The owner is still exempt (`FORCE` is off). There is no `pgtenant` policy.

After migrations, from the application role:

```sql
SELECT tenant.assert_schema_isolated(
  'public',
  ARRAY['schema_migrations']::regclass[]
);
```

Every ordinary table in that schema must be registered (ENABLE + FORCE,
policy `pgtenant_isolation`, trigger `pgtenant_enforce_scope`) or listed
in the allowlist.

`make test` runs `test/sql/11_assert_schema_isolated.sql` as `pgtenant_app`.
Executable tour: `examples/schema_isolated.sql`.
