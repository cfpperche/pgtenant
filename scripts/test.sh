#!/usr/bin/env bash
# Isolation tests. Fail closed: any SQL error or RAISE EXCEPTION fails the run.
# Requires a superuser connection in DATABASE_URL (docker-compose default).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DATABASE_URL:-}" ]]; then
  echo "DATABASE_URL is not set" >&2
  exit 2
fi

psql=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -t -A)

echo ">> loading sql/pgtenant.sql"
"${psql[@]}" -c "DROP EXTENSION IF EXISTS pgtenant CASCADE;" || true
"${psql[@]}" -c "DROP SCHEMA IF EXISTS tenant CASCADE;"
"${psql[@]}" -c "DROP SCHEMA IF EXISTS iso CASCADE;"
"${psql[@]}" -c "DROP TABLE IF EXISTS public.orders, public.invoices, public.notes, public.bench_orders_app, public.bench_orders_rls, public.request_orders, public.request_order_items, public.order_items, public.order_items_plain, public.app_role_orders, public.app_role_owned;"
"${psql[@]}" -f sql/pgtenant.sql

echo ">> creating non-superuser roles (pgtenant_app, pgtenant_owner)"
"${psql[@]}" <<'SQL'
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_app') THEN
    CREATE ROLE pgtenant_app LOGIN PASSWORD 'app'
      NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE INHERIT;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_owner') THEN
    CREATE ROLE pgtenant_owner LOGIN PASSWORD 'owner'
      NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE INHERIT;
  END IF;
END $$;

GRANT USAGE ON SCHEMA public TO pgtenant_app, pgtenant_owner;
GRANT CREATE ON SCHEMA public TO pgtenant_owner;
GRANT USAGE ON SCHEMA tenant TO pgtenant_app, pgtenant_owner;
GRANT SELECT, REFERENCES ON ALL TABLES IN SCHEMA tenant TO pgtenant_app, pgtenant_owner;
GRANT INSERT, UPDATE, DELETE ON tenant.registered_tables TO pgtenant_app, pgtenant_owner;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO pgtenant_app, pgtenant_owner;
ALTER DEFAULT PRIVILEGES IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO pgtenant_app;
SQL
db="$("${psql[@]}" -At -c 'SELECT current_database()')"
"${psql[@]}" -c "GRANT CONNECT ON DATABASE ${db} TO pgtenant_app, pgtenant_owner"

failed=0
for f in test/sql/*.sql; do
  echo ">> TEST $f"
  if ! "${psql[@]}" -f "$f"; then
    echo "FAIL $f" >&2
    failed=1
  else
    echo "   ok"
  fi
done

if [[ "$failed" -ne 0 ]]; then
  echo "tests failed" >&2
  exit 1
fi
echo "all tests passed"
