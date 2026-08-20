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

## Forgotten filter: app vs pgtenant

The application still authenticates. The module is the backstop when a query
drops `WHERE tenant_id`. Leakbench injects that fault; the HTTP demo is the
same contrast on `curl`.

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make leakbench
```

Expect `appfilter leaks=10 pgtenant leaks=0`.

```bash
make demo          # http://127.0.0.1:18080
curl -s 'http://127.0.0.1:18080/orders?mode=appfilter'
curl -s 'http://127.0.0.1:18080/orders?mode=pgtenant'
```

`appfilter` includes `acme-secret`. `pgtenant` returns `"titles": []`.

Transaction helpers for pgx, psycopg, and node-pg: [recipes/](recipes/README.md).
CI helper: `SELECT tenant.assert_isolated('orders', :other_tenant_id);` after
`set_context`.

## Install

```bash
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant.sql
```

Self-hosted with PGXS: `make sql-script && make install`, then
`CREATE EXTENSION pgtenant`.

PostgreSQL 16+. Details: [docs/howto-install.md](docs/howto-install.md).

## Documentation

Living docs, kept in tree and gated by CI:

| | |
|---|---|
| [Tutorial](docs/tutorial.md) | Five minutes to isolated rows |
| [Install](docs/howto-install.md) | SQL-only vs `CREATE EXTENSION` |
| [App role](docs/howto-app-role.md) | Why the API must not be superuser |
| [Pooling](docs/howto-connection-pooling.md) | PgBouncer + `SET LOCAL` |
| [Reference](docs/reference.md) | SQL API |
| [Design](docs/design.md) | Native Postgres features this uses |
| [Changelog](CHANGELOG.md) | Keep a Changelog 1.1 |

`examples/hello.sql` plus its committed `.out` file is the executable tour.

## Develop

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make test
make check          # tests + examples + living-docs + leakbench
```

Coding agents: [AGENTS.md](AGENTS.md).

## License

[PostgreSQL License](LICENSE).
