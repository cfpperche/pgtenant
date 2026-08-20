# AGENTS.md

pgtenant is a **SQL-first PostgreSQL extension**: tenant + workspace isolation
with RLS. No application runtime. Canonical implementation: `sql/pgtenant.sql`.

Human docs: `README.md` and `docs/`. This file is for coding agents
([agents.md](https://agents.md/) / AAIF). Claude Code loads `CLAUDE.md`, which
imports this file.

## Commands

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make test          # isolation tests as NOBYPASSRLS roles
make test-upgrade  # 0.1.0 → 0.6.0; catalog rows must survive
make test-dump     # pg_dump / restore catalog + registered table
make examples      # regenerate examples/*.sql.out
make check-docs    # versions + CHANGELOG + docs/reference.md vs SQL
make leakbench     # IDOR / owner FORCE / open SELECT
make poolbench     # PgBouncer transaction pool: SET vs SET LOCAL
make demo          # curl demo on :18080
make request-path  # HTTP POST/GET via recipe + PgBouncer; IDOR → 404
make record-results  # write bench/results (JSON, SVG, PNG, RESULTS.md)
make check         # test + test-upgrade + test-dump + examples + check-docs + leakbench + poolbench + request-path
```

CI: `.github/workflows/ci.yml` (Postgres 16/17/18). A change is not done until
`make check` is green.

## Architecture

```sql
BEGIN;
SELECT tenant.set_context($tenant_id, $workspace_id, $principal_id); -- SET LOCAL
-- DML on registered tables
COMMIT;  -- context discarded
```

- Catalog writes: `tenant.create_*` / `bootstrap` / `add_*_member` (`SECURITY DEFINER`, `row_security = off`).
- Isolation: `tenant.register_table(rel, 'tenant'|'workspace')` — caller owns the table.
- Nested FKs: `tenant.register_reference(child, column, parent)` — composite key; Postgres FK checks bypass RLS.
- Lifecycle: `set_*_status` / `remove_*_member`. Never drop the last owner.
- CI: `tenant.assert_schema_isolated(nsp, except_rel)` after migrations.
- Request-path role: `tenant.assert_app_role(role)`. No SUPERUSER, BYPASSRLS, table ownership, or TRUNCATE.
- Policies compare columns to `tenant.current_*()`. Do **not** JOIN membership tables inside a policy.
- Authentication is out of scope. `principals.external_id` is the app's user id.

## Code style

SQL only in `sql/pgtenant.sql` until a numbered update script is required
(`sql/pgtenant--0.5.0--0.6.0.sql`). Schema-qualify (`tenant.foo`, `pg_catalog.current_setting`).
DEFINER functions pin `search_path` and `row_security`.

```sql
-- good: fail closed, STABLE, used by RLS
CREATE FUNCTION tenant.current_tenant_id()
RETURNS uuid
LANGUAGE sql STABLE PARALLEL SAFE
AS $$
  SELECT NULLIF(pg_catalog.current_setting('tenant.id', true), '')::uuid;
$$;

-- bad: membership join in a policy (per-row)
USING (tenant_id IN (SELECT tenant_id FROM tenant.tenant_members WHERE …));
```

New user-visible behaviour: add a file under `test/sql/` that `RAISE EXCEPTION`
on failure, running as `pgtenant_app` (`NOBYPASSRLS`). Isolation bugs found as
superuser are not bugs.

## Living docs (same PR as the SQL)

1. `CHANGELOG.md` — Keep a Changelog 1.1. Keep `[Unreleased]` at the top. Ship
   by renaming it to `[x.y.z] - YYYY-MM-DD`.
2. `docs/reference.md` — every `CREATE FUNCTION tenant.*` must appear (CI).
3. User-visible behaviour — `examples/*.sql` + committed `*.sql.out`.
4. Versions must match: `pgtenant.control` `default_version`, `Makefile`
   `EXTVERSION`, `META.json` `version`, changelog heading.

## Boundaries

**Always**

- English in repo prose (PostgreSQL / PGXN convention).
- PostgreSQL 16+ only. No C. No `shared_preload_libraries`.
- Default `set_context(..., local => true)`.
- `FORCE ROW LEVEL SECURITY` on registered tables.

**Ask first**

- Changing GUC names, column names (`tenant_id` / `workspace_id`), or membership roles.
- Adding a C helper, event trigger, or superuser requirement.
- Auth, JWT, passwords, SSO.

**Never**

- Commit secrets or a superuser for the request path.
- Log tenant data in test output beyond what `examples/*.sql.out` already shows.
- Implement schema-per-tenant or database-per-tenant in this module.
