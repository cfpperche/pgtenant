#!/usr/bin/env bash
# Living-docs gate. Versions, changelog, and SQL reference must move together.
# Pattern: Keep a Changelog + pgledger executable examples + COMMENT ON as API.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

fail=0
err() { echo "check-docs: $*" >&2; fail=1; }

control_version="$(sed -n "s/^default_version = '\\(.*\\)'/\\1/p" pgtenant.control)"
make_version="$(sed -n 's/^EXTVERSION = //p' Makefile)"
meta_version="$(python3 -c 'import json; print(json.load(open("META.json"))["version"])')"

if [[ -z "$control_version" ]]; then
  err "could not read default_version from pgtenant.control"
fi
if [[ "$control_version" != "$make_version" ]]; then
  err "version mismatch: pgtenant.control ($control_version) vs Makefile ($make_version)"
fi
if [[ "$control_version" != "$meta_version" ]]; then
  err "version mismatch: pgtenant.control ($control_version) vs META.json ($meta_version)"
fi

if ! grep -q '^## \[Unreleased\]' CHANGELOG.md; then
  err "CHANGELOG.md must have an ## [Unreleased] section (Keep a Changelog)"
fi
if ! grep -q "^## \[${control_version}\]" CHANGELOG.md; then
  err "CHANGELOG.md must contain ## [${control_version}] for the current version"
fi
if [[ "$control_version" != "0.1.0" ]]; then
  if ! ls sql/pgtenant--*--"${control_version}".sql >/dev/null 2>&1; then
    err "missing sql/pgtenant--<old>--${control_version}.sql upgrade script"
  fi
  if [[ ! -f sql/pgtenant--0.1.0.sql ]]; then
    err "missing frozen sql/pgtenant--0.1.0.sql (needed to test upgrades)"
  fi
  if [[ "$control_version" != "0.2.0" && ! -f sql/pgtenant--0.2.0.sql ]]; then
    err "missing frozen sql/pgtenant--0.2.0.sql (needed to test upgrades)"
  fi
  if [[ "$control_version" != "0.2.0" && "$control_version" != "0.3.0"
        && ! -f sql/pgtenant--0.3.0.sql ]]; then
    err "missing frozen sql/pgtenant--0.3.0.sql (needed to test upgrades)"
  fi
  if [[ "$control_version" != "0.2.0" && "$control_version" != "0.3.0"
        && "$control_version" != "0.4.0"
        && ! -f sql/pgtenant--0.4.0.sql ]]; then
    err "missing frozen sql/pgtenant--0.4.0.sql (needed to test upgrades)"
  fi
  if [[ "$control_version" != "0.2.0" && "$control_version" != "0.3.0"
        && "$control_version" != "0.4.0" && "$control_version" != "0.5.0"
        && ! -f sql/pgtenant--0.5.0.sql ]]; then
    err "missing frozen sql/pgtenant--0.5.0.sql (needed to test upgrades)"
  fi
fi

# Public API = CREATE FUNCTION tenant.<name> in the canonical SQL file.
# Internal trigger is tenant.enforce_scope — still documented.
mapfile -t funcs < <(grep -E '^CREATE FUNCTION tenant\.[a-z_]+' sql/pgtenant.sql \
  | sed -E 's/^CREATE FUNCTION (tenant\.[a-z_]+).*/\1/' \
  | sort -u)

if [[ "${#funcs[@]}" -lt 10 ]]; then
  err "expected to find public functions in sql/pgtenant.sql"
fi

for f in "${funcs[@]}"; do
  if ! grep -q "$f" docs/reference.md; then
    err "docs/reference.md is missing $f (SQL changed; update the reference in the same PR)"
  fi
done

# Example output must be present and not stale vs the generator header.
for sql in examples/*.sql; do
  [[ -e "$sql" ]] || continue
  out="${sql}.out"
  if [[ ! -f "$out" ]]; then
    err "missing $out — run: make examples"
  fi
done

# If examples were regenerated with CHECK_EXAMPLES_FRESH=1, require git-clean outs.
if [[ "${CHECK_EXAMPLES_FRESH:-0}" == "1" ]]; then
  DATABASE_URL="${DATABASE_URL:?}" bash scripts/run-examples.sh
  if ! git diff --exit-code -- examples/*.sql.out; then
    err "examples/*.sql.out drifted from SQL — commit the regenerated files"
  fi
fi

# Recorded leakbench (committed prints). Invariants, not volatile UUIDs.
results=bench/results/latest.json
if [[ ! -f "$results" ]]; then
  err "missing $results — run: make record-results"
elif [[ ! -f bench/results/leakbench.svg || ! -f bench/results/leakbench.png || ! -f bench/results/RESULTS.md ]]; then
  err "incomplete bench/results — run: make record-results"
else
  python3 - "$results" <<'PY' || err "bench/results/latest.json failed invariants"
import json, sys
p = sys.argv[1]
data = json.load(open(p))
app = data["appfilter"]["leaks"]
rls = data["pgtenant"]["leaks"]
headline = data.get("headline", "idor_read")
if headline != "idor_read":
    print(f"{p}: headline={headline!r}, want idor_read", file=sys.stderr)
    sys.exit(1)
if rls != 0:
    print(f"{p}: pgtenant leaks={rls}, want 0", file=sys.stderr)
    sys.exit(1)
if app <= 0:
    print(f"{p}: appfilter leaks={app}, want >0", file=sys.stderr)
    sys.exit(1)
demo_app = data["demo"]["appfilter"]["titles"]
demo_rls = data["demo"]["pgtenant"]["titles"]
secret = data.get("secret_title", "acme-secret")
if secret not in demo_app:
    print(f"{p}: demo appfilter missing {secret}", file=sys.stderr)
    sys.exit(1)
if secret in demo_rls:
    print(f"{p}: demo pgtenant leaked {secret}", file=sys.stderr)
    sys.exit(1)
print(f"recorded leakbench ok (appfilter={app} pgtenant={rls})")
PY
fi

pool=bench/results/poolbench.json
if [[ ! -f "$pool" ]]; then
  err "missing $pool — run: make record-results"
else
  python3 - "$pool" <<'PY' || err "bench/results/poolbench.json failed invariants"
import json, sys
p = sys.argv[1]
data = json.load(open(p))
sess = data["session_set"]
loc = data["set_local"]
if sess.get("leaks") != 1:
    print(f"{p}: session SET leaks={sess.get('leaks')}, want 1", file=sys.stderr)
    sys.exit(1)
if loc.get("leaks") != 0:
    print(f"{p}: SET LOCAL leaks={loc.get('leaks')}, want 0", file=sys.stderr)
    sys.exit(1)
if not sess.get("same_backend") or not loc.get("same_backend"):
    print(f"{p}: expected the same server backend (pool_size=1)", file=sys.stderr)
    sys.exit(1)
print("recorded poolbench ok (SET leaks, SET LOCAL does not)")
PY
fi

if [[ "$fail" -ne 0 ]]; then
  echo "living docs check failed" >&2
  exit 1
fi
echo "living docs ok (version $control_version, ${#funcs[@]} functions in reference)"
