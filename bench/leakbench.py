#!/usr/bin/env python3
"""Leakbench: query shapes that pass code review, not a dropped WHERE.

Headline is IDOR: GET-by-id of another tenant's row. The app still has a
WHERE; it is just the wrong column. Also: UPDATE-by-id, table-owner scan
without FORCE RLS, and an open SELECT as a labeled control.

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
SECRET_TITLE = "acme-secret"
HEADLINE = "idor_read"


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


def _uuids(out: str) -> list[str]:
    return [line for line in out.splitlines() if UUID_RE.match(line)]


def _lines(out: str) -> list[str]:
    return [line for line in out.splitlines() if line]


def setup() -> dict[str, str]:
    """Two tenants, one Acme order on each backend. RLS table owned by a
    non-superuser so FORCE RLS is actually observable."""
    sql_file = ROOT / "sql" / "pgtenant.sql"
    body = sql_file.read_text()
    psql(
        """
        DROP SCHEMA IF EXISTS tenant CASCADE;
        DROP TABLE IF EXISTS public.bench_orders_app, public.bench_orders_rls CASCADE;
        """
    )
    psql(body)
    psql(
        """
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
        GRANT USAGE ON SCHEMA public, tenant TO pgtenant_app, pgtenant_owner;
        GRANT CREATE ON SCHEMA public TO pgtenant_owner;
        GRANT SELECT, REFERENCES ON ALL TABLES IN SCHEMA tenant
          TO pgtenant_app, pgtenant_owner;
        GRANT INSERT, UPDATE, DELETE ON tenant.registered_tables TO pgtenant_owner;
        GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant
          TO pgtenant_app, pgtenant_owner;
        """
    )
    db = psql("SELECT current_database();").strip()
    psql(f"GRANT CONNECT ON DATABASE {db} TO pgtenant_app, pgtenant_owner;")

    # Owner creates both tables. Appfilter has no RLS. RLS table is registered
    # (ENABLE + FORCE). Same Unix-style role that many ORMs use as "the app".
    psql(
        """
        SET ROLE pgtenant_owner;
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
        RESET ROLE;
        """
    )

    ids: dict[str, str] = {}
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

    psql(
        f"""
        INSERT INTO public.bench_orders_app (tenant_id, title)
        VALUES ('{ids["acme_t"]}', '{SECRET_TITLE}');
        """
    )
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
    ids["acme_app_order"] = psql(
        f"SELECT id FROM public.bench_orders_app WHERE title = '{SECRET_TITLE}';"
    ).strip()
    ids["acme_rls_order"] = psql(
        f"SELECT id FROM public.bench_orders_rls WHERE title = '{SECRET_TITLE}';"
    ).strip()
    return ids


def _score(tenant_ids: list[str], reader: str) -> dict:
    return {"rows": len(tenant_ids), "leaks": leak_count(tenant_ids, reader)}


def scenario_idor_read(ids: dict[str, str]) -> dict:
    """GET-by-id. WHERE exists; it is the other tenant's primary key."""
    reader = ids["beta_t"]
    app = _uuids(
        psql(
            f"""
            SET ROLE pgtenant_owner;
            SELECT tenant_id FROM public.bench_orders_app
            WHERE id = '{ids["acme_app_order"]}'::uuid;
            RESET ROLE;
            """
        )
    )
    rls = _uuids(
        psql(
            f"""
            SET ROLE pgtenant_app;
            BEGIN;
            SELECT tenant.set_context(
              '{ids["beta_t"]}'::uuid,
              '{ids["beta_w"]}'::uuid,
              '{ids["beta_p"]}'::uuid
            );
            SELECT tenant_id FROM public.bench_orders_rls
            WHERE id = '{ids["acme_rls_order"]}'::uuid;
            COMMIT;
            RESET ROLE;
            """
        )
    )
    return {
        "why": "WHERE id = $other_tenant_order_id (IDOR). Reviewers still see a filter.",
        "appfilter": _score(app, reader),
        "pgtenant": _score(rls, reader),
    }


def scenario_idor_write(ids: dict[str, str]) -> dict:
    """UPDATE-by-id of a foreign row. Same IDOR, write path."""
    reader = ids["beta_t"]
    app = _uuids(
        psql(
            f"""
            SET ROLE pgtenant_owner;
            UPDATE public.bench_orders_app
               SET title = 'hacked'
             WHERE id = '{ids["acme_app_order"]}'::uuid
            RETURNING tenant_id;
            UPDATE public.bench_orders_app
               SET title = '{SECRET_TITLE}'
             WHERE id = '{ids["acme_app_order"]}'::uuid;
            RESET ROLE;
            """
        )
    )
    rls = _uuids(
        psql(
            f"""
            SET ROLE pgtenant_app;
            BEGIN;
            SELECT tenant.set_context(
              '{ids["beta_t"]}'::uuid,
              '{ids["beta_w"]}'::uuid,
              '{ids["beta_p"]}'::uuid
            );
            UPDATE public.bench_orders_rls
               SET title = 'hacked'
             WHERE id = '{ids["acme_rls_order"]}'::uuid
            RETURNING tenant_id;
            COMMIT;
            RESET ROLE;
            """
        )
    )
    still = psql(
        f"SELECT title FROM public.bench_orders_rls WHERE id = '{ids['acme_rls_order']}'::uuid;"
    ).strip()
    return {
        "why": "UPDATE ... WHERE id = $other_tenant_order_id. Appfilter corrupts; RLS updates 0.",
        "appfilter": _score(app, reader),
        "pgtenant": _score(rls, reader),
        "pgtenant_title_after": still,
    }


def scenario_open_select(ids: dict[str, str]) -> dict:
    """Control: SELECT * with no WHERE. Tautology. Kept so the IDOR is not the only number."""
    reader = ids["beta_t"]
    app = _uuids(
        psql(
            """
            SET ROLE pgtenant_owner;
            SELECT tenant_id FROM public.bench_orders_app;
            RESET ROLE;
            """
        )
    )
    rls = _uuids(
        psql(
            f"""
            SET ROLE pgtenant_app;
            BEGIN;
            SELECT tenant.set_context(
              '{ids["beta_t"]}'::uuid,
              '{ids["beta_w"]}'::uuid,
              '{ids["beta_p"]}'::uuid
            );
            SELECT tenant_id FROM public.bench_orders_rls;
            COMMIT;
            RESET ROLE;
            """
        )
    )
    return {
        "why": "control: SELECT * with no WHERE. Obvious; not the headline.",
        "appfilter": _score(app, reader),
        "pgtenant": _score(rls, reader),
    }


def scenario_owner_scan(ids: dict[str, str]) -> dict:
    """Table owner, no set_context. DIY RLS without FORCE is a no-op for the owner."""
    reader = ids["beta_t"]
    app = _uuids(
        psql(
            """
            SET ROLE pgtenant_owner;
            SELECT tenant_id FROM public.bench_orders_app;
            RESET ROLE;
            """
        )
    )
    rls = _uuids(
        psql(
            """
            SET ROLE pgtenant_owner;
            SELECT tenant_id FROM public.bench_orders_rls;
            RESET ROLE;
            """
        )
    )
    return {
        "why": "table owner SELECT * with no context. FORCE RLS is what register_table adds.",
        "appfilter": _score(app, reader),
        "pgtenant": _score(rls, reader),
    }


def titles_appfilter_idor(ids: dict[str, str]) -> list[str]:
    out = psql(
        f"""
        SET ROLE pgtenant_owner;
        SELECT title FROM public.bench_orders_app
        WHERE id = '{ids["acme_app_order"]}'::uuid;
        RESET ROLE;
        """
    )
    return _lines(out)


def titles_pgtenant_idor(ids: dict[str, str]) -> list[str]:
    out = psql(
        f"""
        SET ROLE pgtenant_app;
        BEGIN;
        SELECT tenant.set_context(
          '{ids["beta_t"]}'::uuid,
          '{ids["beta_w"]}'::uuid,
          '{ids["beta_p"]}'::uuid
        );
        SELECT title FROM public.bench_orders_rls
        WHERE id = '{ids["acme_rls_order"]}'::uuid;
        COMMIT;
        RESET ROLE;
        """
    )
    return _lines(out)


# Back-compat names used by demo.py / record.py
def titles_appfilter_forgotten(ids: dict[str, str]) -> list[str]:
    return titles_appfilter_idor(ids)


def titles_pgtenant_forgotten(ids: dict[str, str]) -> list[str]:
    return titles_pgtenant_idor(ids)


def run() -> dict:
    ids = setup()
    scenarios = {
        "idor_read": scenario_idor_read(ids),
        "idor_write": scenario_idor_write(ids),
        "owner_scan": scenario_owner_scan(ids),
        "open_select": scenario_open_select(ids),
    }
    headline = scenarios[HEADLINE]
    return {
        "headline": HEADLINE,
        "reader_tenant_id": ids["beta_t"],
        "scenarios": scenarios,
        "appfilter": headline["appfilter"],
        "pgtenant": headline["pgtenant"],
        "ids": {
            "acme_app_order": ids["acme_app_order"],
            "acme_rls_order": ids["acme_rls_order"],
        },
    }


def _self_check_scorer() -> None:
    assert leak_count([], "a") == 0
    assert leak_count(["a", "a"], "a") == 0
    assert leak_count(["a", "b", "b"], "a") == 2
    assert leak_count(["b"], "a") == 1


def main() -> int:
    _self_check_scorer()
    result = run()
    printable = {k: v for k, v in result.items() if k != "ids"}
    print(json.dumps(printable, indent=2))
    if result["scenarios"]["idor_write"].get("pgtenant_title_after") != SECRET_TITLE:
        print("FAIL: pgtenant UPDATE-by-id changed the foreign row", file=sys.stderr)
        return 1
    bad = []
    for name, sc in result["scenarios"].items():
        if sc["pgtenant"]["leaks"] != 0:
            bad.append(f"{name}: pgtenant leaks={sc['pgtenant']['leaks']}")
        if sc["appfilter"]["leaks"] <= 0:
            bad.append(f"{name}: appfilter leaks=0")
    if bad:
        print("FAIL: " + "; ".join(bad), file=sys.stderr)
        return 1
    h = result["headline"]
    print(
        f"ok: headline={h} "
        f"appfilter={result['appfilter']['leaks']} "
        f"pgtenant={result['pgtenant']['leaks']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
