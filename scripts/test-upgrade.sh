#!/usr/bin/env bash
# Install 0.1.0, apply upgrades through 0.6.0, prove catalog rows survive and
# tenant.assert_app_role exists. SQL-only always; CREATE EXTENSION when
# the compose container pgtenant_postgres is writable.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DATABASE_URL:-}" ]]; then
  echo "DATABASE_URL is not set" >&2
  exit 2
fi

psql=(psql "$DATABASE_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q)

count_fn() {
  local name="$1"
  "${psql[@]}" -At -c \
    "SELECT count(*) FROM pg_proc p
     JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'tenant' AND p.proname = '${name}';"
}

echo ">> SQL-only: load 0.1.0"
"${psql[@]}" -c "DROP EXTENSION IF EXISTS pgtenant CASCADE;" || true
"${psql[@]}" -c "DROP SCHEMA IF EXISTS tenant CASCADE;"
"${psql[@]}" -f sql/pgtenant--0.1.0.sql

if [[ "$(count_fn assert_app_role)" != "0" ]]; then
  echo "FAIL: assert_app_role must not exist on 0.1.0" >&2
  exit 1
fi

tid="$("${psql[@]}" -At -c "SELECT tenant_id FROM tenant.bootstrap('Upgrade Co', 'user', 'upgrade-0-1');")"
if [[ -z "$tid" ]]; then
  echo "FAIL: bootstrap on 0.1.0 returned no tenant_id" >&2
  exit 1
fi

echo ">> SQL-only: apply sql/pgtenant--0.1.0--0.2.0.sql"
"${psql[@]}" -f sql/pgtenant--0.1.0--0.2.0.sql
echo ">> SQL-only: apply sql/pgtenant--0.2.0--0.3.0.sql"
"${psql[@]}" -f sql/pgtenant--0.2.0--0.3.0.sql
echo ">> SQL-only: apply sql/pgtenant--0.3.0--0.4.0.sql"
"${psql[@]}" -f sql/pgtenant--0.3.0--0.4.0.sql
echo ">> SQL-only: apply sql/pgtenant--0.4.0--0.5.0.sql"
"${psql[@]}" -f sql/pgtenant--0.4.0--0.5.0.sql
echo ">> SQL-only: apply sql/pgtenant--0.5.0--0.6.0.sql"
"${psql[@]}" -f sql/pgtenant--0.5.0--0.6.0.sql

if [[ "$(count_fn assert_isolated)" != "1" ]]; then
  echo "FAIL: assert_isolated missing after SQL-only upgrade" >&2
  exit 1
fi
if [[ "$(count_fn set_tenant_status)" != "1" ]]; then
  echo "FAIL: set_tenant_status missing after SQL-only upgrade" >&2
  exit 1
fi
if [[ "$(count_fn assert_schema_isolated)" != "1" ]]; then
  echo "FAIL: assert_schema_isolated missing after SQL-only upgrade" >&2
  exit 1
fi
if [[ "$(count_fn assert_app_role)" != "1" ]]; then
  echo "FAIL: assert_app_role missing after SQL-only upgrade" >&2
  exit 1
fi

got="$("${psql[@]}" -At -c "SELECT name FROM tenant.tenants WHERE id = '$tid'::uuid;")"
if [[ "$got" != "Upgrade Co" ]]; then
  echo "FAIL: tenant row did not survive SQL-only upgrade (got: $got)" >&2
  exit 1
fi

echo "   sql-only upgrade ok (tenant $tid survived 0.1.0→0.6.0)"

if docker ps --format '{{.Names}}' 2>/dev/null | grep -qx pgtenant_postgres; then
  echo ">> CREATE EXTENSION: 0.1.0 then ALTER EXTENSION UPDATE to 0.6.0"
  make -s sql-script
  docker exec -u 0 pgtenant_postgres bash -c '
    set -euo pipefail
    dest="$(pg_config --sharedir)/extension"
    {
      printf "%s\n" "-- complain if script is sourced in psql, rather than via CREATE EXTENSION" \
        "\\echo Use \"CREATE EXTENSION pgtenant\" to load this file. \\quit" ""
      sed "/^CREATE SCHEMA IF NOT EXISTS tenant;/d" /src/sql/pgtenant--0.1.0.sql
    } > "$dest/pgtenant--0.1.0.sql"
    sed "/^CREATE SCHEMA IF NOT EXISTS tenant;/d" /src/sql/pgtenant--0.2.0.sql \
      > "$dest/pgtenant--0.2.0.sql"
    cp /src/sql/pgtenant--0.3.0.sql "$dest/pgtenant--0.3.0.sql"
    cp /src/sql/pgtenant--0.4.0.sql "$dest/pgtenant--0.4.0.sql"
    cp /src/sql/pgtenant--0.5.0.sql "$dest/pgtenant--0.5.0.sql"
    cp /src/sql/pgtenant--0.6.0.sql "$dest/pgtenant--0.6.0.sql"
    cp /src/sql/pgtenant--0.1.0--0.2.0.sql "$dest/pgtenant--0.1.0--0.2.0.sql"
    cp /src/sql/pgtenant--0.2.0--0.3.0.sql "$dest/pgtenant--0.2.0--0.3.0.sql"
    cp /src/sql/pgtenant--0.3.0--0.4.0.sql "$dest/pgtenant--0.3.0--0.4.0.sql"
    cp /src/sql/pgtenant--0.4.0--0.5.0.sql "$dest/pgtenant--0.4.0--0.5.0.sql"
    cp /src/sql/pgtenant--0.5.0--0.6.0.sql "$dest/pgtenant--0.5.0--0.6.0.sql"
    cat > "$dest/pgtenant.control" <<EOF
comment = '\''Tenant and workspace isolation for PostgreSQL'\''
default_version = '\''0.6.0'\''
relocatable = false
schema = '\''tenant'\''
superuser = false
EOF
  '
  "${psql[@]}" -c "DROP EXTENSION IF EXISTS pgtenant CASCADE;" || true
  "${psql[@]}" -c "DROP SCHEMA IF EXISTS tenant CASCADE;"
  "${psql[@]}" -c "CREATE EXTENSION pgtenant VERSION '0.1.0';"
  ver="$("${psql[@]}" -At -c "SELECT extversion FROM pg_extension WHERE extname = 'pgtenant';")"
  if [[ "$ver" != "0.1.0" ]]; then
    echo "FAIL: CREATE EXTENSION VERSION 0.1.0 got $ver" >&2
    exit 1
  fi
  if [[ "$(count_fn assert_app_role)" != "0" ]]; then
    echo "FAIL: 0.1.0 extension must not have assert_app_role" >&2
    exit 1
  fi
  tid="$("${psql[@]}" -At -c "SELECT tenant_id FROM tenant.bootstrap('Ext Upgrade', 'user', 'upgrade-ext');")"
  "${psql[@]}" -c "ALTER EXTENSION pgtenant UPDATE;"
  ver="$("${psql[@]}" -At -c "SELECT extversion FROM pg_extension WHERE extname = 'pgtenant';")"
  if [[ "$ver" != "0.6.0" ]]; then
    echo "FAIL: ALTER EXTENSION UPDATE got $ver, want 0.6.0" >&2
    exit 1
  fi
  if [[ "$(count_fn assert_app_role)" != "1" ]]; then
    echo "FAIL: assert_app_role missing after ALTER EXTENSION UPDATE" >&2
    exit 1
  fi
  if [[ "$(count_fn assert_schema_isolated)" != "1" ]]; then
    echo "FAIL: assert_schema_isolated missing after ALTER EXTENSION UPDATE" >&2
    exit 1
  fi
  if [[ "$(count_fn set_tenant_status)" != "1" ]]; then
    echo "FAIL: set_tenant_status missing after ALTER EXTENSION UPDATE" >&2
    exit 1
  fi
  got="$("${psql[@]}" -At -c "SELECT name FROM tenant.tenants WHERE id = '$tid'::uuid;")"
  if [[ "$got" != "Ext Upgrade" ]]; then
    echo "FAIL: tenant row did not survive ALTER EXTENSION UPDATE" >&2
    exit 1
  fi
  echo "   CREATE EXTENSION upgrade ok (0.1.0 → 0.6.0, tenant survived)"
else
  echo ">> skipping CREATE EXTENSION path (container pgtenant_postgres not running)"
fi

echo "upgrade tests passed"
