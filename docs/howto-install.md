# How to install

Two paths, same SQL. Pick the one your host allows.

## SQL-only (Neon, RDS, Aurora, Cloud SQL, Supabase, any managed Postgres)

No filesystem, no `CREATE EXTENSION` allowlist.

```bash
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant.sql
```

Put that statement in your migrator the same way [pgledger](https://github.com/pgr0ss/pgledger)
and [pgmq](https://github.com/pgmq/pgmq) do. Objects are ordinary schema objects;
`pg_dump` dumps them.

Requires PostgreSQL 16+.

## CREATE EXTENSION (self-hosted)

Needs `pg_config` and write access to `SHAREDIR/extension`.

```bash
make sql-script
make install   # as a Unix user who can write SHAREDIR
psql -c "CREATE EXTENSION pgtenant;"
```

`pgtenant.control` pins `schema = tenant`, `superuser = false`,
`relocatable = false`. Catalog rows are marked with `pg_extension_config_dump`
so they survive dump/restore of the extension.

## Upgrade

Do **not** `DROP SCHEMA tenant CASCADE` to pick up a new version. That deletes
tenants.

**SQL-only** (same files the migrator already runs):

```bash
# first install
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.1.0.sql
# later
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.1.0--0.2.0.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.2.0--0.3.0.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.3.0--0.4.0.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.4.0--0.5.0.sql
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f sql/pgtenant--0.5.0--0.6.0.sql
```

New databases can load current `sql/pgtenant.sql` (0.6.0) in one shot.

**CREATE EXTENSION** (self-hosted, after `make install` copied every
`sql/pgtenant--*.sql` into `SHAREDIR/extension`):

```sql
-- existing 0.1.0 … 0.5.0 install
ALTER EXTENSION pgtenant UPDATE;          -- to default_version (0.6.0)
-- or
ALTER EXTENSION pgtenant UPDATE TO '0.6.0';
```

`make test-upgrade` loads 0.1.0, applies every upgrade script, and checks that a
bootstrapped tenant row is still there and `tenant.assert_app_role` exists.
When the compose container is up it also runs `CREATE EXTENSION VERSION '0.1.0'`
then `ALTER EXTENSION UPDATE` (0.1.0 → 0.6.0).

## Docker (development)

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make test
```
