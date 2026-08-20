# pgtenant

Tenant and workspace isolation for PostgreSQL.

SQL-only module: tables, functions, row-level security. Any language with a
Postgres client can use it. Dual install, same code — `\i sql/pgtenant.sql`
on managed Postgres (Neon, RDS, Cloud SQL, Supabase), or
`CREATE EXTENSION pgtenant` on self-hosted.

```sql
SELECT * FROM tenant.bootstrap('Acme', 'user', 'alice');

CREATE TABLE orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('orders', 'workspace');

BEGIN;
SELECT tenant.set_context(:tenant_id, :workspace_id, :principal_id);
INSERT INTO orders (title) VALUES ('first order');
SELECT * FROM orders;          -- this tenant, this workspace
COMMIT;                        -- context gone (SET LOCAL)
```

A second tenant that `set_context`s to itself sees zero of those rows.

## IDOR: app vs pgtenant

`SELECT *` without a `WHERE` is a tautology — of course it leaks. The headline
is **IDOR**: `WHERE id = $other_tenant_order`. Reviewers still see a filter.
Recorded against **PostgreSQL 18.6**:

| Scenario | appfilter | pgtenant |
|---|---:|---:|
| **idor_read** `WHERE id = $foreign` | 1 | **0** |
| idor_write `UPDATE ... WHERE id = $foreign` | 1 | **0** |
| owner_scan (table owner, no context; FORCE RLS) | 1 | **0** |
| open_select (control: no WHERE) | 1 | **0** |

![Leakbench: IDOR leaks on appfilter, zero on pgtenant](bench/results/leakbench.png)

Full capture: [bench/results/RESULTS.md](bench/results/RESULTS.md). Refresh with
`make record-results`.

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make leakbench
make demo
curl -s 'http://127.0.0.1:18080/idor?mode=appfilter'   # titles: ["acme-secret"]
curl -s 'http://127.0.0.1:18080/idor?mode=pgtenant'    # titles: []
```

PgBouncer transaction pooling (same server backend, next client): session `SET`
leaks; `set_context` does not — [poolbench](bench/results/poolbench.md).

A request handler that imports the psycopg recipe and talks through PgBouncer:
Acme `POST /orders`, Beta `GET` that id → **404**; Beta
`POST /orders/<id>/items` → **404** (composite FK, because Postgres FK checks
bypass RLS) — [examples/request-path](examples/request-path/).
`make request-path`.

Transaction helpers for pgx, psycopg, and node-pg: [recipes/](recipes/README.md).
CI helpers: `SELECT tenant.assert_isolated('orders', :other_tenant_id);` after
`set_context`; `SELECT tenant.assert_schema_isolated('public', ARRAY['schema_migrations']);`
after migrations; `SELECT tenant.assert_app_role('app');` for the request-path
role (`TRUNCATE` bypasses RLS).

## Install

```bash
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant.sql
```

Self-hosted with PGXS: `make sql-script && make install`, then
`CREATE EXTENSION pgtenant`.

PostgreSQL 16+. Current version **0.6.0**. From an older install, do not drop
the schema — run the `sql/pgtenant--*--*.sql` upgrade scripts in order, or
`ALTER EXTENSION pgtenant UPDATE`. Details: [docs/howto-install.md](docs/howto-install.md).

## Documentation

Living docs, kept in tree and gated by CI:

| | |
|---|---|
| [Tutorial](docs/tutorial.md) | Five minutes to isolated rows |
| [Install](docs/howto-install.md) | SQL-only vs `CREATE EXTENSION` |
| [App role](docs/howto-app-role.md) | Request path: no SUPERUSER, no TRUNCATE |
| [Pooling](docs/howto-connection-pooling.md) | PgBouncer + `SET LOCAL` |
| [Request path](docs/howto-request-path.md) | HTTP handler + recipe + IDOR 404 |
| [Parent/child FKs](docs/howto-references.md) | Nested IDOR; FK checks bypass RLS |
| [Suspend and revoke](docs/howto-lifecycle.md) | Offboard: status + remove member |
| [Schema CI](docs/howto-schema-isolated.md) | Fail if a table skipped `register_table` |
| [Reference](docs/reference.md) | SQL API |
| [Design](docs/design.md) | Native Postgres features this uses |
| [Changelog](CHANGELOG.md) | Keep a Changelog 1.1 |

`examples/*.sql` plus committed `.out` files are the executable tour.

## Develop

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make test
make check          # tests + upgrade + dump + examples + living-docs + leakbench + poolbench + request-path
```

Coding agents: [AGENTS.md](AGENTS.md).

## License

[PostgreSQL License](LICENSE).
