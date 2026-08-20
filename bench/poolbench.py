#!/usr/bin/env python3
"""Poolbench: PgBouncer transaction pooling, SET vs SET LOCAL.

One server backend (default_pool_size = 1). Client A sets tenant context and
returns the connection. Client B starts a new transaction on the same backend.

- Session SET (set_config(..., false)): GUC survives; B sees A's rows.
- tenant.set_context (SET LOCAL): GUC dies at COMMIT; B sees nothing.

That is the production footgun tutorials miss. Not tautological RLS.
"""
from __future__ import annotations

import json
import os
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import leakbench  # noqa: E402

DEFAULT_PGB = "postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant"
SECRET = leakbench.SECRET_TITLE


def pgb_url() -> str:
    return os.environ.get("PGB_URL", DEFAULT_PGB)


def psql_url(url: str, sql: str) -> str:
    cmd = [
        "psql",
        url,
        "-v",
        "ON_ERROR_STOP=1",
        "--no-psqlrc",
        "-X",
        "-q",
        "-t",
        "-A",
        "-F",
        ",",
    ]
    proc = subprocess.run(
        cmd, input=sql, text=True, capture_output=True, check=False
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"psql {url} failed ({proc.returncode}): {proc.stderr or proc.stdout}"
        )
    return proc.stdout


def wait_pool(timeout: float = 25.0) -> None:
    deadline = time.time() + timeout
    last = ""
    while time.time() < deadline:
        try:
            psql_url(pgb_url(), "SELECT 1;")
            return
        except RuntimeError as exc:
            last = str(exc)
            time.sleep(0.4)
    raise RuntimeError(f"PgBouncer not reachable at {pgb_url()}: {last}")


def parse_pid_guc(out: str) -> tuple[str, str]:
    for line in out.splitlines():
        if "," in line:
            left, right = line.split(",", 1)
            return left, right
    raise RuntimeError(f"expected pid,guc line, got {out!r}")


def session_set_leak(ids: dict[str, str]) -> dict:
    """SET (session) then a new client on the same backend, no SET."""
    acme = ids["acme_t"]
    first = psql_url(
        pgb_url(),
        f"""
        SELECT pg_backend_pid(), set_config('tenant.id', '{acme}', false);
        SELECT title FROM public.bench_orders_rls;
        """,
    )
    pid1, guc1 = parse_pid_guc(first)
    titles1 = [ln for ln in first.splitlines() if ln == SECRET]
    second = psql_url(
        pgb_url(),
        """
        SELECT pg_backend_pid(), current_setting('tenant.id', true);
        SELECT title FROM public.bench_orders_rls;
        """,
    )
    pid2, guc2 = parse_pid_guc(second)
    titles2 = [ln for ln in second.splitlines() if ln == SECRET]
    return {
        "same_backend": pid1 == pid2,
        "pid_first": pid1,
        "pid_second": pid2,
        "guc_first": guc1,
        "guc_second": guc2,
        "titles_first": titles1,
        "titles_second": titles2,
        "leaks": 1 if SECRET in titles2 else 0,
    }


def set_local_isolated(ids: dict[str, str]) -> dict:
    """set_context (SET LOCAL) then a new client, no SET.

    Clear leftover session GUCs on the pooled backend first so this scenario
    is not poisoned by session_set_leak.
    """
    psql_url(
        pgb_url(),
        """
        SELECT set_config('tenant.id', '', false);
        SELECT set_config('tenant.workspace_id', '', false);
        SELECT set_config('tenant.principal_id', '', false);
        """,
    )
    first = psql_url(
        pgb_url(),
        f"""
        BEGIN;
        SELECT tenant.set_context(
          '{ids["acme_t"]}'::uuid,
          '{ids["acme_w"]}'::uuid,
          '{ids["acme_p"]}'::uuid,
          true
        );
        SELECT pg_backend_pid(), current_setting('tenant.id', true);
        SELECT title FROM public.bench_orders_rls;
        COMMIT;
        """,
    )
    pid1, guc1 = parse_pid_guc(first)
    titles1 = [ln for ln in first.splitlines() if ln == SECRET]
    second = psql_url(
        pgb_url(),
        """
        SELECT pg_backend_pid(), current_setting('tenant.id', true);
        SELECT title FROM public.bench_orders_rls;
        """,
    )
    pid2, guc2 = parse_pid_guc(second)
    titles2 = [ln for ln in second.splitlines() if ln == SECRET]
    return {
        "same_backend": pid1 == pid2,
        "pid_first": pid1,
        "pid_second": pid2,
        "guc_first": guc1,
        "guc_second": guc2,
        "titles_first": titles1,
        "titles_second": titles2,
        "leaks": 1 if SECRET in titles2 else 0,
    }


def run() -> dict:
    wait_pool()
    ids = leakbench.setup()
    local = set_local_isolated(ids)
    session = session_set_leak(ids)
    return {
        "headline": "pgbouncer_transaction_pool",
        "pool_mode": "transaction",
        "default_pool_size": 1,
        "pgb_url": pgb_url().split("@")[-1],
        "session_set": session,
        "set_local": local,
    }


def write_artifacts(result: dict, out_dir: Path) -> None:
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "poolbench.json").write_text(json.dumps(result, indent=2) + "\n")
    sess, loc = result["session_set"], result["set_local"]
    md = f"""# Recorded poolbench

PgBouncer **transaction** pooling, `default_pool_size = 1`. Same server
backend (`pid {sess["pid_first"]}` then `{sess["pid_second"]}`).

| How context is set | Same backend | Second client sees `acme-secret` |
|---|---|---|
| Session `set_config(..., false)` (`SET`) | yes | **yes (leak)** |
| `tenant.set_context` (`SET LOCAL`) | yes | **no** |

Session SET leaves `tenant.id` on the server connection. PgBouncer does not
`DISCARD ALL` between clients in transaction mode. The next checkout inherits
Acme. `SET LOCAL` dies at `COMMIT`.

```json
{json.dumps({"session_set": {"leaks": sess["leaks"], "same_backend": sess["same_backend"]}, "set_local": {"leaks": loc["leaks"], "same_backend": loc["same_backend"]}}, indent=2)}
```
"""
    (out_dir / "poolbench.md").write_text(md)
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" width="920" height="220" viewBox="0 0 920 220">
  <rect width="920" height="220" fill="#111111"/>
  <text x="40" y="40" fill="#f2f2f2" font-family="ui-monospace, Menlo, monospace" font-size="18">pgtenant poolbench — PgBouncer transaction pool</text>
  <text x="40" y="64" fill="#9a9a9a" font-family="ui-monospace, Menlo, monospace" font-size="12">one server backend · session SET vs SET LOCAL · pid {sess["pid_first"]}</text>
  <text x="40" y="110" fill="#cfcfcf" font-family="ui-monospace, Menlo, monospace" font-size="14">session SET</text>
  <text x="280" y="110" fill="#e88" font-family="ui-monospace, Menlo, monospace" font-size="16">second client leaks={sess["leaks"]}</text>
  <text x="40" y="150" fill="#cfcfcf" font-family="ui-monospace, Menlo, monospace" font-size="14">set_context SET LOCAL</text>
  <text x="280" y="150" fill="#8c8" font-family="ui-monospace, Menlo, monospace" font-size="16">second client leaks={loc["leaks"]}</text>
  <text x="40" y="196" fill="#6a6a6a" font-family="ui-monospace, Menlo, monospace" font-size="12">Transaction pooling does not DISCARD ALL. SET LOCAL is the module default.</text>
</svg>
"""
    (out_dir / "poolbench.svg").write_text(svg)


def main() -> int:
    leakbench._self_check_scorer()
    try:
        result = run()
    except RuntimeError as exc:
        print(f"FAIL: {exc}", file=sys.stderr)
        return 2
    print(json.dumps(result, indent=2))
    sess = result["session_set"]
    loc = result["set_local"]
    bad = []
    if not sess["same_backend"]:
        bad.append("session_set did not reuse the server backend (pool_size?)")
    if sess["leaks"] != 1:
        bad.append(f"session SET did not leak (leaks={sess['leaks']})")
    if loc["leaks"] != 0:
        bad.append(f"SET LOCAL leaked (leaks={loc['leaks']})")
    if loc["titles_first"] != [SECRET]:
        bad.append("SET LOCAL first checkout did not see own rows")
    if bad:
        print("FAIL: " + "; ".join(bad), file=sys.stderr)
        return 1
    print("ok: session SET leaks=1, set_context SET LOCAL leaks=0 (same backend)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
