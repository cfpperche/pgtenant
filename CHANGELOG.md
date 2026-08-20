# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

The current version is the `default_version` in `pgtenant.control`. CI fails if
that value, `Makefile` `EXTVERSION`, `META.json` `version`, and the heading
below disagree.

## [Unreleased]

### Added

- `tenant.assert_isolated(rel, other_tenant_id)` — fail if the current context can see another tenant's rows on a registered table. Exercised as `pgtenant_app` in `test/sql/08_assert_isolated.sql`.
- Leakbench (`bench/leakbench.py`, `make leakbench`): same orders workload with an application `WHERE tenant_id` backend versus pgtenant `set_context` + RLS. A fault injector drops the application predicate; pgtenant leak count is 0 and appfilter is not.
- HTTP demo (`bench/demo.py`, `make demo`) of that forgotten-filter contrast, curl-able as `/orders?mode=appfilter` and `/orders?mode=pgtenant`.
- Copy-paste transaction helpers for pgx, psycopg 3, and node-pg under `recipes/`.
- Recorded leakbench in-tree: `make record-results` writes `bench/results/` (JSON, Markdown, SVG, PNG from Chrome).
- Leakbench headline is IDOR (`WHERE id = $foreign`), plus UPDATE-by-id and table-owner FORCE RLS. Open `SELECT *` is a labeled control, not the story.

## [0.1.0] - 2026-08-20

### Added

- SQL-first module with dual install: `psql -f sql/pgtenant.sql` (Neon, RDS, Cloud SQL, Supabase) and `CREATE EXTENSION pgtenant` (self-hosted via PGXS).
- Catalog for tenants, workspaces, principals, and membership at both levels.
- `tenant.bootstrap()` to create a tenant, default workspace, and owner in one call.
- `tenant.set_context()` with membership checks and `SET LOCAL` by default (PgBouncer transaction pooling).
- `tenant.register_table(rel, scope)` for `tenant` or `workspace` scope: columns, indexes, `ENABLE` + `FORCE ROW LEVEL SECURITY`, isolation policy, fill/reject trigger.
- Isolation tests that run as a `NOBYPASSRLS` role, including cross-tenant, cross-workspace, foreign `tenant_id` insert, context leak after `COMMIT`, and table-owner FORCE RLS.
- Living documentation: `docs/` (Diátaxis), executable `examples/*.sql` with committed `.out` files, and `scripts/check-docs.sh`.

[unreleased]: https://github.com/cfpperche/pgtenant/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/cfpperche/pgtenant/releases/tag/v0.1.0
