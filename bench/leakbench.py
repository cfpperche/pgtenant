#!/usr/bin/env python3
"""Leakbench: same orders workload, appfilter WHERE vs pgtenant RLS.

A fault injector drops the application tenant predicate on a fraction of
reads. The shared scorer counts returned rows whose tenant_id is not the
reader. pgtenant must leak 0; appfilter must leak >0.

Talks to live Postgres via psql (DATABASE_URL). No mocked database.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

UUID_RE = re.compile(
    r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"
)

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_URL = "postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant"
READS = 100
FAULT_EVERY = 10  # drop WHERE on reads 0, 10, 20, ...
SECRET_TITLE = "acme-secret"


def leak_count(tenant_ids: list[str], reader_tenant_id: str) -> int:
    """Rows in a result set that belong to someone other than the reader."""
    return sum(1 for tid in tenant_ids if tid and tid != reader_tenant_id)


def database_url() -> str:
    return os.environ.get("DATABASE_URL", DEFAULT_URL)


def psql(sql: str, *, tuples_only: bool = True) -> str:
    cmd = [
        "psql",
        database_url(),
        "-v",
        "ON_ERROR_STOP=1",
        "--no-psqlrc",
        "-X",
    ]
    if tuples_only:
        cmd += ["-q", "-t", "-A"]
    proc = subprocess.run(
        cmd,
        input=sql,
        text=True,
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"psql failed ({proc.returncode}): {proc.stderr or proc.stdout}"
        )
    return proc.stdout


def setup() -> dict[str, str]:
    """Load pgtenant, two tenants, one secret order for Acme on both backends."""
    sql_file = ROOT / "sql" / "pgtenant.sql"
    body = sql_file.read_text()
    psql(
        """
        DROP SCHEMA IF EXISTS tenant CASCADE;
        DROP TABLE IF EXISTS public.bench_orders_app, public.bench_orders_rls CASCADE;
        """,
        tuples_only=True,
    )
    psql(body, tuples_only=True)
    psql(
        """
        DO $$
        BEGIN
          IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_app') THEN
            CREATE ROLE pgtenant_app LOGIN PASSWORD 'app'
              NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE INHERIT;
          END IF;
        END $$;
        GRANT USAGE ON SCHEMA public, tenant TO pgtenant_app;
        GRANT SELECT ON ALL TABLES IN SCHEMA tenant TO pgtenant_app;
        GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO pgtenant_app;
        """,
        tuples_only=True,
    )
    db = psql("SELECT current_database();").strip()
    psql(f"GRANT CONNECT ON DATABASE {db} TO pgtenant_app;")

    psql(
        """
        CREATE TABLE public.bench_orders_app (
          id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
          tenant_id uuid NOT NULL,
          title text NOT NULL
        );
        CREATE TABLE public.bench_orders_rls (
          id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
          title text NOT NULL
        );
        SELECT tenant.register_table('public.bench_orders_rls', 'workspace');
        GRANT SELECT, INSERT, UPDATE, DELETE
          ON public.bench_orders_app, public.bench_orders_rls TO pgtenant_app;
        """
    )

    ids = {}
    for key, name, ext in (
        ("acme", "Leak Acme", "alice-leak"),
        ("beta", "Leak Beta", "bob-leak"),
    ):
        row = psql(
            f"""
            SELECT tenant_id || ',' || workspace_id || ',' || principal_id
            FROM tenant.bootstrap('{name}', 'user', '{ext}');
            """
        ).strip()
        tid, wid, pid = row.split(",")
        ids[f"{key}_t"] = tid
        ids[f"{key}_w"] = wid
        ids[f"{key}_p"] = pid

    # Appfilter insert: explicit tenant_id, no RLS.
    psql(
        f"""
        INSERT INTO public.bench_orders_app (tenant_id, title)
        VALUES ('{ids["acme_t"]}', '{SECRET_TITLE}');
        """
    )
    # pgtenant insert: set_context fills tenant_id.
    psql(
        f"""
        SET ROLE pgtenant_app;
        BEGIN;
        SELECT tenant.set_context(
          '{ids["acme_t"]}'::uuid,
          '{ids["acme_w"]}'::uuid,
          '{ids["acme_p"]}'::uuid
        );
        INSERT INTO public.bench_orders_rls (title) VALUES ('{SECRET_TITLE}');
        COMMIT;
        RESET ROLE;
        """
    )
    return ids


def _should_fault(i: int, fault_every: int) -> bool:
    return fault_every > 0 and i % fault_every == 0


def read_appfilter(
    ids: dict[str, str],
    *,
    reads: int = READS,
    fault_every: int = FAULT_EVERY,
    fault: bool = True,
) -> list[str]:
    """Application WHERE tenant_id. Faults drop the predicate (forgotten filter)."""
    reader = ids["beta_t"]
    parts = ["SET client_min_messages TO warning;"]
    for i in range(reads):
        if fault and _should_fault(i, fault_every):
            parts.append("SELECT tenant_id FROM public.bench_orders_app;")
        else:
            parts.append(
                f"SELECT tenant_id FROM public.bench_orders_app "
                f"WHERE tenant_id = '{reader}'::uuid;"
            )
    out = psql("\n".join(parts))
    return [line for line in out.splitlines() if UUID_RE.match(line)]


def read_pgtenant(
    ids: dict[str, str],
    *,
    reads: int = READS,
    fault_every: int = FAULT_EVERY,
    fault: bool = True,
) -> list[str]:
    """pgtenant path: no tenant WHERE. set_context + RLS. Faults are ignored."""
    del fault_every, fault  # injector cannot drop a predicate the app does not send
    parts = [
        "SET client_min_messages TO warning;",
        "SET ROLE pgtenant_app;",
    ]
    for _ in range(reads):
        parts.append(
            f"""
            BEGIN;
            SELECT tenant.set_context(
              '{ids["beta_t"]}'::uuid,
              '{ids["beta_w"]}'::uuid,
              '{ids["beta_p"]}'::uuid
            );
            SELECT tenant_id FROM public.bench_orders_rls;
            COMMIT;
            """
        )
    parts.append("RESET ROLE;")
    out = psql("\n".join(parts))
    return [line for line in out.splitlines() if UUID_RE.match(line)]


def titles_appfilter_forgotten(ids: dict[str, str]) -> list[str]:
    """One forgotten-filter read as Beta (the HTTP demo). Superuser, no RLS."""
    del ids
    out = psql("SELECT title FROM public.bench_orders_app;")
    return [line for line in out.splitlines() if line]


def titles_pgtenant_forgotten(ids: dict[str, str]) -> list[str]:
    """Same forgotten-filter SELECT as Beta, with set_context + RLS."""
    out = psql(
        f"""
        SET client_min_messages TO warning;
        SET ROLE pgtenant_app;
        BEGIN;
        SELECT tenant.set_context(
          '{ids["beta_t"]}'::uuid,
          '{ids["beta_w"]}'::uuid,
          '{ids["beta_p"]}'::uuid
        );
        SELECT title FROM public.bench_orders_rls;
        COMMIT;
        RESET ROLE;
        """
    )
    return [line for line in out.splitlines() if line]


def run(
    *,
    reads: int = READS,
    fault_every: int = FAULT_EVERY,
) -> dict:
    ids = setup()
    reader = ids["beta_t"]
    app_ids = read_appfilter(ids, reads=reads, fault_every=fault_every)
    rls_ids = read_pgtenant(ids, reads=reads, fault_every=fault_every)
    result = {
        "reader_tenant_id": reader,
        "reads": reads,
        "fault_every": fault_every,
        "appfilter": {
            "rows": len(app_ids),
            "leaks": leak_count(app_ids, reader),
        },
        "pgtenant": {
            "rows": len(rls_ids),
            "leaks": leak_count(rls_ids, reader),
        },
    }
    return result


def _self_check_scorer() -> None:
    assert leak_count([], "a") == 0
    assert leak_count(["a", "a"], "a") == 0
    assert leak_count(["a", "b", "b"], "a") == 2
    assert leak_count(["b"], "a") == 1


def main() -> int:
    _self_check_scorer()
    result = run()
    print(json.dumps(result, indent=2))
    app_leaks = result["appfilter"]["leaks"]
    rls_leaks = result["pgtenant"]["leaks"]
    if rls_leaks != 0:
        print(f"FAIL: pgtenant leaked {rls_leaks} row(s)", file=sys.stderr)
        return 1
    if app_leaks <= 0:
        print("FAIL: appfilter leaked 0; fault injector did not drop WHERE", file=sys.stderr)
        return 1
    print(f"ok: appfilter leaks={app_leaks} pgtenant leaks=0")
    return 0


if __name__ == "__main__":
    sys.exit(main())
