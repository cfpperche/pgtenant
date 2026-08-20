# Tutorial

Five minutes from an empty database to isolated rows. Same shape as Nile's
`SET nile.tenant_id` walkthrough, implemented as a loadable module.

## 1. Load the module

```bash
psql postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant \
  -v ON_ERROR_STOP=1 -f sql/pgtenant.sql
```

Or, on a self-hosted server with the files in `SHAREDIR`:

```sql
CREATE EXTENSION pgtenant;
```

## 2. Create a tenant

```sql
SELECT * FROM tenant.bootstrap('Acme', 'user', 'alice');
```

That row is the whole starting graph: tenant, default workspace, principal,
owner on both.

## 3. Register a table

```sql
CREATE TABLE orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);

SELECT tenant.register_table('orders', 'workspace');
```

`orders` now has `tenant_id` and `workspace_id`, FORCE RLS, and a trigger that
fills those columns from context.

## 4. Write inside a transaction

```sql
BEGIN;
SELECT tenant.set_context(
  '<tenant_id>'::uuid,
  '<workspace_id>'::uuid,
  '<principal_id>'::uuid
);
INSERT INTO orders (title) VALUES ('first order');
SELECT * FROM orders;
COMMIT;
```

After `COMMIT`, `SET LOCAL` is gone. A `SELECT` with no context returns zero
rows, not an error.

## 5. Prove isolation

Bootstrap a second tenant, `set_context` to it, and `SELECT` from `orders`.
You should see nothing. That test lives in `test/sql/02_isolation_tenants.sql`.

Next: [Install](howto-install.md), [App role](howto-app-role.md),
[Connection pooling](howto-connection-pooling.md),
[Request path](howto-request-path.md),
[Parent/child FKs](howto-references.md),
[Suspend and revoke](howto-lifecycle.md),
[Schema CI](howto-schema-isolated.md), [Reference](reference.md).
