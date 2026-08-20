# How to suspend a tenant and revoke a member

pgtenant is not auth. It does not expire sessions in the application. It
does refuse a `set_context` after the catalog says the tenant is not
active or the principal is not a member.

Until 0.4.0 those columns and checks existed; nothing in the API wrote
them. The application role cannot `UPDATE` catalog tables (RLS + grants).
Use the `SECURITY DEFINER` functions.

## Revoke

```sql
SELECT tenant.remove_tenant_member($tenant_id, $principal_id);
```

The next `set_context` for that pair raises `42501`. Workspace membership
is separate:

```sql
SELECT tenant.remove_workspace_member($workspace_id, $principal_id);
```

The last `owner` at that scope cannot be removed or demoted
(`add_*_member` to `member` also fails). Add a second owner first.

## Suspend

```sql
SELECT tenant.set_tenant_status($tenant_id, 'suspended');
-- later
SELECT tenant.set_tenant_status($tenant_id, 'active');
```

Rows stay. `set_context` fails for every principal of that tenant until
status is `active` again. `deleted` is the same fail-closed gate;
pgtenant does not cascade-delete application tables.

A single workspace:

```sql
SELECT tenant.set_workspace_status($workspace_id, 'suspended');
```

`set_context` with that `workspace_id` fails. Tenant-wide context
(`workspace_id` NULL) still works for tenant `owner`/`admin`.

## Proof

`test/sql/10_lifecycle.sql` runs the sequence as `pgtenant_app`. Executable
tour: `examples/lifecycle.sql`.
