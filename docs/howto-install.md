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

Version lives in `pgtenant.control`. From 0.1.0 onward, ship
`sql/pgtenant--<old>--<new>.sql` and:

```sql
ALTER EXTENSION pgtenant UPDATE;
```

SQL-only installs re-apply by dropping `schema tenant CASCADE` only when you
accept data loss, or by running numbered upgrade scripts (same files) by hand.
A migrator is the expected wrapper.

## Docker (development)

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make test
```
