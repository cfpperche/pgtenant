# How to isolate parent/child foreign keys

Postgres **does not apply RLS** when checking a foreign key. A child table
defined as:

```sql
CREATE TABLE order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES orders(id),
  title text NOT NULL
);
SELECT tenant.register_table('order_items', 'workspace');
```

still lets tenant B insert a row whose `order_id` is tenant A's order. The id
exists. The check does not see isolation policies. That is documented
PostgreSQL behaviour, not a pgtenant bug.

The backstop is a composite key that includes `tenant_id`:

```sql
SELECT tenant.register_table('orders', 'workspace');
SELECT tenant.register_table('order_items', 'workspace');
SELECT tenant.register_reference('order_items', 'order_id', 'orders');
```

That adds `UNIQUE (tenant_id, workspace_id, id)` on `orders` (workspace
scope on both sides) and:

```sql
FOREIGN KEY (tenant_id, workspace_id, order_id)
  REFERENCES orders (tenant_id, workspace_id, id)
```

The trigger fills `tenant_id` from context **before** the FK runs. Beta's
insert becomes `(beta_tenant, acme_order_id)`, which is not a parent row.

`parent_column` defaults to the parent's single-column primary key. Pass it
when the key is not `id`.

## Proof

`test/sql/09_register_reference.sql` runs as `pgtenant_app`:

- control: `REFERENCES orders(id)` + RLS — Beta's attach **succeeds**
- `register_reference` — the same attach is `foreign_key_violation`
- same tenant, other workspace — also rejected (workspace is in the key)

HTTP: Acme `POST /orders/<id>/items` → 201; Beta, same UUID → 404.
`make request-path`. Example SQL: `examples/items.sql`.
