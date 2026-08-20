# How to use pgtenant with a connection pooler

`tenant.set_context(..., local => true)` (the default) calls
`set_config(name, value, true)`, which is `SET LOCAL`. The setting lives until
the current transaction ends.

That is the supported mode with **PgBouncer transaction pooling** (and any
pooler that multiplexes transactions, not sessions).

```sql
BEGIN;
SELECT tenant.set_context($tenant, $workspace, $principal);  -- SET LOCAL
SELECT * FROM orders;
COMMIT;  -- context discarded; the connection may be given to another client
```

Do not:

- `SET tenant.id = …` at session scope and then return the connection to a
  transaction pool
- call `set_context(..., local => false)` unless the pooler is in **session**
  mode and you reset on release (`DISCARD ALL` or `tenant.clear_context(false)`)

Statement pooling is incompatible: `SET LOCAL` would not apply to the next
statement on a different server connection.

`test/sql/06_set_local.sql` commits, then asserts `current_tenant_id()` is
NULL and that `SELECT` returns no rows.
