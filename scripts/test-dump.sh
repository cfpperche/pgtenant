#!/usr/bin/env bash
# pg_dump / restore: catalog rows and a registered table survive.
# SQL-only always. CREATE EXTENSION when compose pgtenant_postgres is writable.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DATABASE_URL:-}" ]]; then
  echo "DATABASE_URL is not set" >&2
  exit 2
fi

psql_admin=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q)

url_for_db() {
  python3 -c '
import os, sys
from urllib.parse import urlparse, urlunparse
u = urlparse(os.environ["DATABASE_URL"])
print(urlunparse(u._replace(path="/" + sys.argv[1])))
' "$1"
}

SRC_DB=pgtenant_dump_src
DST_DB=pgtenant_dump_dst
SRC_URL="$(url_for_db "$SRC_DB")"
DST_URL="$(url_for_db "$DST_DB")"

drop_dump_dbs() {
  "${psql_admin[@]}" <<SQL
SELECT pg_terminate_backend(pid)
FROM pg_stat_activity
WHERE datname IN ('${SRC_DB}', '${DST_DB}')
  AND pid <> pg_backend_pid();
DROP DATABASE IF EXISTS ${SRC_DB};
DROP DATABASE IF EXISTS ${DST_DB};
SQL
}

make_dump_dbs() {
  drop_dump_dbs
  "${psql_admin[@]}" -c "CREATE DATABASE ${SRC_DB};"
  "${psql_admin[@]}" -c "CREATE DATABASE ${DST_DB};"
}

setup_workload() {
  local url="$1"
  psql "$url" -v ON_ERROR_STOP=1 --no-psqlrc -X -q <<'SQL'
CREATE TABLE public.dump_orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.dump_orders', 'workspace');
SELECT tenant.bootstrap('Dump Co', 'user', 'dump-alice');
BEGIN;
SELECT tenant.set_context(t.id, w.id, p.id)
FROM tenant.tenants t
JOIN tenant.workspaces w ON w.tenant_id = t.id AND w.is_default
JOIN tenant.principals p ON p.external_id = 'dump-alice'
WHERE t.name = 'Dump Co';
INSERT INTO public.dump_orders (title) VALUES ('acme-secret');
COMMIT;
SQL
}

verify_restore() {
  local url="$1"
  local label="$2"
  local psqlv=(psql "$url" -v ON_ERROR_STOP=1 --no-psqlrc -X -At -q)
  local name rel title members

  name="$("${psqlv[@]}" -c "SELECT name FROM tenant.tenants WHERE name = 'Dump Co';")"
  if [[ "$name" != "Dump Co" ]]; then
    echo "FAIL $label: tenant did not survive restore (got ${name:-empty})" >&2
    return 1
  fi

  rel="$("${psqlv[@]}" -c "SELECT rel::text FROM tenant.registered_tables;")"
  if [[ "$rel" != *dump_orders* ]]; then
    echo "FAIL $label: registered_tables missing dump_orders (got ${rel:-empty})" >&2
    return 1
  fi

  title="$("${psqlv[@]}" -c "SELECT title FROM public.dump_orders;")"
  if [[ "$title" != "acme-secret" ]]; then
    echo "FAIL $label: dump_orders row missing (got ${title:-empty})" >&2
    return 1
  fi

  members="$("${psqlv[@]}" -c "SELECT count(*) FROM tenant.tenant_members;")"
  if [[ "$members" != "1" ]]; then
    echo "FAIL $label: tenant_members count=$members want 1" >&2
    return 1
  fi

  echo "   $label restore ok (tenant Dump Co, dump_orders acme-secret)"
}

DUMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/pgtenant-dump.XXXXXX")"
cleanup() {
  rm -rf "$DUMP_DIR"
  drop_dump_dbs >/dev/null 2>&1 || true
}
trap cleanup EXIT

echo ">> SQL-only: dump and restore"
make_dump_dbs
psql "$SRC_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -f sql/pgtenant.sql
setup_workload "$SRC_URL"
pg_dump "$SRC_URL" --no-owner --no-acl -f "$DUMP_DIR/sql-only.sql"
psql "$DST_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -f "$DUMP_DIR/sql-only.sql"
verify_restore "$DST_URL" "sql-only"

if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx pgtenant_postgres; then
  echo ">> CREATE EXTENSION: dump and restore"
  make -s sql-script
  docker exec -u 0 pgtenant_postgres bash -c '
    set -euo pipefail
    dest="$(pg_config --sharedir)/extension"
    cp /src/pgtenant.control "$dest/pgtenant.control"
    cp /src/sql/pgtenant--*.sql "$dest/"
  '
  make_dump_dbs
  psql "$SRC_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -c "CREATE EXTENSION pgtenant;"
  setup_workload "$SRC_URL"
  pg_dump "$SRC_URL" --no-owner --no-acl -f "$DUMP_DIR/extension.sql"
  if ! grep -q 'CREATE EXTENSION IF NOT EXISTS pgtenant' "$DUMP_DIR/extension.sql"; then
    echo "FAIL: extension dump missing CREATE EXTENSION pgtenant" >&2
    exit 1
  fi
  psql "$DST_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -f "$DUMP_DIR/extension.sql"
  want_ver="$(sed -n "s/^default_version = '\\(.*\\)'/\\1/p" pgtenant.control)"
  ver="$(psql "$DST_URL" -Atqc "SELECT extversion FROM pg_extension WHERE extname = 'pgtenant';")"
  if [[ "$ver" != "$want_ver" ]]; then
    echo "FAIL: restored extension version=$ver want $want_ver" >&2
    exit 1
  fi
  verify_restore "$DST_URL" "CREATE EXTENSION"
else
  echo ">> skipping CREATE EXTENSION dump (container pgtenant_postgres not running)"
fi

echo "dump/restore tests passed"
