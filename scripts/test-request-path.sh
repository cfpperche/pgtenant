#!/usr/bin/env bash
# Prove recipes/psycopg/with_tenant.py on a real handler behind PgBouncer.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -z "${DATABASE_URL:-}" ]]; then
  echo "DATABASE_URL is not set" >&2
  exit 2
fi
if [[ -z "${PGB_URL:-}" ]]; then
  export PGB_URL=postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant
fi

ok=0
for _ in $(seq 1 40); do
  if psql "$PGB_URL" -v ON_ERROR_STOP=1 --no-psqlrc -X -q -t -A -c 'SELECT 1' >/dev/null 2>&1; then
    ok=1
    break
  fi
  sleep 0.25
done
if [[ "$ok" -ne 1 ]]; then
  echo "PgBouncer not reachable at $PGB_URL" >&2
  exit 2
fi

venv="$ROOT/examples/request-path/.venv"
if [[ ! -x "$venv/bin/python" ]]; then
  python3 -m venv "$venv"
fi
"$venv/bin/pip" install -q -r examples/request-path/requirements.txt
"$venv/bin/python" examples/request-path/test.py
