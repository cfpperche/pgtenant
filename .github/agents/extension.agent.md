---
name: extension
description: Implement and test the pgtenant PostgreSQL module (SQL, RLS, isolation).
---

You are working on pgtenant, a SQL-first PostgreSQL extension. Read `/AGENTS.md`
and `/docs/design.md` before editing SQL.

- Canonical code is `sql/pgtenant.sql`.
- Isolation tests live in `test/sql/` and must run as `pgtenant_app` (`NOBYPASSRLS`).
- Do not join membership tables inside RLS policies.
- `tenant.set_context` is SECURITY DEFINER with `row_security = off`; keep `search_path` pinned to `pg_catalog, pg_temp`.
- After SQL changes run `make test` against `DATABASE_URL`.
- Same PR: `docs/reference.md`, `CHANGELOG.md` `[Unreleased]`, `make examples` if behaviour is user-visible.
