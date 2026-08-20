# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The current version is the `default_version` in `pgtenant.control`. CI fails if
that value, `Makefile` `EXTVERSION`, `META.json` `version`, and the heading
below disagree.

## [Unreleased]

## [0.6.1] - 2026-08-20

Git tag only. `pgtenant.control` `default_version` remains **0.6.0**. There is no `sql/pgtenant--0.6.0--0.6.1.sql`.

### Added

- `make test-dump`: `pg_dump` / restore of a bootstrapped tenant and a registered table. Catalog rows, membership, and the isolated order survive. SQL-only always; `CREATE EXTENSION` when compose is up.

## [0.6.0] - 2026-08-20

### Added

- `tenant.assert_app_role(role_name)` — CI gate for the request-path role. Fails if the role is `SUPERUSER`, has `BYPASSRLS`, owns a registered table, or has `TRUNCATE` on one. `TRUNCATE` bypasses RLS; `GRANT ALL` is the usual way to get it. Exercised in `test/sql/12_assert_app_role.sql`.
- Upgrade path from 0.5.0: `sql/pgtenant--0.5.0--0.6.0.sql`. `make test-upgrade` chains 0.1.0 → 0.6.0.

### Changed

- `tenant.register_table` revokes `TRUNCATE` from `PUBLIC` on the relation. The table owner / migrator can still truncate; the request-path role must not be granted it.

## [0.5.0] - 2026-08-20

### Added

- `tenant.assert_schema_isolated(nsp, except_rel)` — CI gate after migrations. Every ordinary table in the schema must be `register_table`d (ENABLE + FORCE RLS, policy `pgtenant_isolation`, trigger `pgtenant_enforce_scope`) or listed in `except_rel`. Catches `ENABLE ROW LEVEL SECURITY` without `FORCE`, dropped policies, and forgotten registration. Exercised as `pgtenant_app` in `test/sql/11_assert_schema_isolated.sql`.
- Upgrade path from 0.4.0: `sql/pgtenant--0.4.0--0.5.0.sql`. `make test-upgrade` chains 0.1.0 → 0.5.0.

## [0.4.0] - 2026-08-20

### Added

- `tenant.set_tenant_status` / `tenant.set_workspace_status` — write `active` / `suspended` / `deleted`. `set_context` already refused non-active; the catalog can now reach those states through the API.
- `tenant.remove_tenant_member` / `tenant.remove_workspace_member` — revoke membership. After revoke, `set_context` for that principal fails (`42501`).
- Last-owner guard: cannot remove or demote the last `owner` at tenant or workspace scope.
- Upgrade path from 0.3.0: `sql/pgtenant--0.3.0--0.4.0.sql`. `make test-upgrade` chains 0.1.0 → 0.4.0.

### Changed

- `tenant.add_tenant_member` and `tenant.add_workspace_member` refuse to demote the last owner (same guard as remove).

## [0.3.0] - 2026-08-20

### Added

- `tenant.register_reference(child, child_column, parent)` — composite `FOREIGN KEY (tenant_id [, workspace_id], fk)` so a child row cannot point at another tenant's parent. Postgres FK checks bypass RLS; this is the nested-IDOR backstop. `tenant.unregister_reference` drops the constraint. Exercised as `pgtenant_app` in `test/sql/09_register_reference.sql`.
- Upgrade path from 0.2.0: `sql/pgtenant--0.2.0--0.3.0.sql` (SQL-only) and `ALTER EXTENSION pgtenant UPDATE` (CREATE EXTENSION). Catalog rows survive. `make test-upgrade` chains 0.1.0 → 0.3.0.
- Poolbench (`make poolbench`): PgBouncer transaction pooling with `default_pool_size=1`. Session `SET` leaks the previous tenant to the next client on the same backend; `tenant.set_context` (`SET LOCAL`) does not.
- Request-path example (`make request-path`): HTTP `POST /orders`, `GET /orders/<id>`, and `POST /orders/<id>/items` using the real `recipes/psycopg/with_tenant.py` helper through PgBouncer. CI asserts that Beta's GET of Acme's id is 404, and that Beta's POST of an item onto that id is 404.

## [0.2.0] - 2026-08-20

### Added

- `tenant.assert_isolated(rel, other_tenant_id)` — fail if the current context can see another tenant's rows on a registered table. Exercised as `pgtenant_app` in `test/sql/08_assert_isolated.sql`.
- Upgrade path from 0.1.0: `sql/pgtenant--0.1.0--0.2.0.sql` (SQL-only) and `ALTER EXTENSION pgtenant UPDATE` (CREATE EXTENSION). Catalog rows survive. `make test-upgrade`.
- Leakbench (`make leakbench`): IDOR read/write, table-owner FORCE RLS, open `SELECT *` as a labeled control. Recorded results in `bench/results/`.
- HTTP demo (`make demo`): `GET /idor?mode=appfilter|pgtenant`.
- Copy-paste transaction helpers for pgx, psycopg 3, and node-pg under `recipes/`.
- `make record-results` writes JSON, Markdown, SVG, and a Chrome PNG of the last run.

## [0.1.0] - 2026-08-20

### Added

- SQL-first module with dual install: `psql -f sql/pgtenant.sql` (Neon, RDS, Cloud SQL, Supabase) and `CREATE EXTENSION pgtenant` (self-hosted via PGXS).
- Catalog for tenants, workspaces, principals, and membership at both levels.
- `tenant.bootstrap()` to create a tenant, default workspace, and owner in one call.
- `tenant.set_context()` with membership checks and `SET LOCAL` by default (PgBouncer transaction pooling).
- `tenant.register_table(rel, scope)` for `tenant` or `workspace` scope: columns, indexes, `ENABLE` + `FORCE ROW LEVEL SECURITY`, isolation policy, fill/reject trigger.
- Isolation tests that run as a `NOBYPASSRLS` role, including cross-tenant, cross-workspace, foreign `tenant_id` insert, context leak after `COMMIT`, and table-owner FORCE RLS.
- Living documentation: `docs/` (Diátaxis), executable `examples/*.sql` with committed `.out` files, and `scripts/check-docs.sh`.

[unreleased]: https://github.com/cfpperche/pgtenant/compare/v0.6.1...HEAD
[0.6.1]: https://github.com/cfpperche/pgtenant/compare/v0.6.0...v0.6.1
[0.6.0]: https://github.com/cfpperche/pgtenant/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/cfpperche/pgtenant/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/cfpperche/pgtenant/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/cfpperche/pgtenant/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/cfpperche/pgtenant/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/cfpperche/pgtenant/releases/tag/v0.1.0
