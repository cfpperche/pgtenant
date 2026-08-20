# Security

pgtenant is an isolation module. A bug here is a cross-tenant data leak.

## Report

Email **cfpperche@gmail.com** with a reproduction against `sql/pgtenant.sql`.
Do not open a public issue for an isolation bypass until a fix is published.

## Assumptions

- The application connects as a role with `NOSUPERUSER` and `NOBYPASSRLS`
  that does **not** own registered tables. See [docs/howto-app-role.md](docs/howto-app-role.md).
- `tenant.set_context` is called inside the same transaction as the queries
  (`SET LOCAL`). See [docs/howto-connection-pooling.md](docs/howto-connection-pooling.md).
- pgtenant does not authenticate users. It trusts `principal_id` after
  membership lookup in its own catalog.

## Scope

In scope: RLS policies, `set_context` membership checks, trigger fill/reject,
GUC leak across `COMMIT`, table-owner bypass without `FORCE`, child rows
that reference another tenant's parent (Postgres FK checks bypass RLS;
`register_reference` is the backstop), revoked membership and suspended
tenants (`set_context` must fail after offboard), application tables that
skipped `register_table` or lost `FORCE` RLS (`assert_schema_isolated`),
request-path roles with `TRUNCATE` / `BYPASSRLS` / table ownership
(`assert_app_role`; `TRUNCATE` bypasses RLS).

Out of scope: SQL injection in the application, stolen DB credentials,
superuser sessions.
