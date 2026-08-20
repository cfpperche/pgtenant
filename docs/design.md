# Design

Why this module exists and which native PostgreSQL features it uses.

## Problem

SaaS apps share one Postgres database across customers. Application `WHERE
tenant_id = $1` filters fail closed only when every query remembers them. Row
Level Security is the database feature that makes a missed filter return zero
rows instead of another tenant's data.

Tutorials stop at:

```sql
USING (tenant_id = current_setting('app.tenant_id')::uuid)
```

Production needs a second isolation axis (workspace), membership checks before
the GUC is set, FORCE RLS so table owners are not exempt, `SET LOCAL` so
poolers do not leak context, and tests that run as `NOBYPASSRLS`.

## Native Postgres, not a rewrite

| Feature | Use |
|---|---|
| Row Level Security | Isolation. `ENABLE` + `FORCE` + `USING`/`WITH CHECK`. |
| Custom GUCs (`tenant.id`) | Request context. Dotted names need no `postgresql.conf`. |
| `set_config(..., is_local)` | Transaction-scoped context (`SET LOCAL`). |
| `SECURITY DEFINER` + `SET search_path` + `SET row_security = off` | Membership checks and catalog writes without search-path attacks or RLS deadlock. |
| `STABLE` SQL functions | Policy expressions the planner can use with an index on `tenant_id`. |
| `CREATE EXTENSION` control file | Packaging. `pg_extension_config_dump` for catalog data. |
| Roles `NOBYPASSRLS` | The application is not a superuser and not the table owner. |
| Composite unique + FK | Nested IDOR. Postgres FK checks bypass RLS; `(tenant_id, parent_id)` does not. |

There is no C library. That is the [pgmq](https://github.com/pgmq/pgmq) /
[pgledger](https://github.com/pgr0ss/pgledger) install path, so Neon and RDS
work.

## Tenant vs workspace

| Object | Meaning | Analogues |
|---|---|---|
| Tenant | Who pays; legal boundary | Slack Enterprise Grid org, Linear workspace |
| Workspace | Where work lives; N per tenant | Slack workspace, Notion teamspace, Linear team |
| Principal | Who acts (id only) | User in Clerk/Auth0/your app |

Membership is checked **once** in `set_context`. Policies compare columns to
GUCs. Joining `tenant_members` inside a policy per row is the common
performance failure this design avoids.

## Non-goals (0.1)

- Authentication (passwords, JWT, sessions)
- Custom RBAC / permission strings
- Schema-per-tenant or database-per-tenant
- Quotas, billing
- Event triggers (usually need superuser)
- Physical partitioning by tenant

## Packaging

Canonical source is `sql/pgtenant.sql`. `make sql-script` prepends the
`\echo … \quit` guard from the [PostgreSQL extension example](https://www.postgresql.org/docs/current/extend-extensions.html)
and writes `sql/pgtenant--0.6.0.sql` for `CREATE EXTENSION`.
`pg_extension_config_dump` marks catalog tables so `pg_dump` restores
tenants and `registered_tables`. `make test-dump` round-trips both install
paths.
