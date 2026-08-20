#!/usr/bin/env python3
"""CI: POST as Acme, GET that id as Beta → 404. Traffic through PgBouncer.

Imports recipes/psycopg/with_tenant.py via app.py. Does not reimplement it.
"""
from __future__ import annotations

import json
import os
import sys
import threading
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import app  # noqa: E402


def request(method: str, url: str, headers: dict, body: dict | None = None) -> tuple[int, dict]:
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            raw = resp.read().decode()
            return resp.status, json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        raw = exc.read().decode() if exc.fp else ""
        try:
            payload = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            payload = {"error": raw}
        return exc.code, payload


def hdr(ids: dict[str, str], who: str) -> dict:
    return {
        "Content-Type": "application/json",
        "X-Pgtenant-Tenant": ids[f"{who}_t"],
        "X-Pgtenant-Workspace": ids[f"{who}_w"],
        "X-Pgtenant-Principal": ids[f"{who}_p"],
    }


def main() -> int:
    ids = app.setup()
    try:
        app.pool_conn().execute("SELECT 1")
    except Exception as exc:
        print(f"FAIL: cannot use PGB_URL={app.pgb_url()}: {exc}", file=sys.stderr)
        return 1

    httpd = app.serve("127.0.0.1", int(os.environ.get("REQUEST_PATH_PORT", "18082")))
    thread = threading.Thread(target=httpd.serve_forever, daemon=True)
    thread.start()
    base = f"http://127.0.0.1:{httpd.server_address[1]}"
    try:
        code, created = request("POST", f"{base}/orders", hdr(ids, "acme"), {"title": "acme-secret"})
        if code != 201 or created.get("title") != "acme-secret":
            print(f"FAIL: acme POST {code} {created}", file=sys.stderr)
            return 1
        order_id = created["id"]

        code, acme_get = request("GET", f"{base}/orders/{order_id}", hdr(ids, "acme"))
        if code != 200 or acme_get.get("title") != "acme-secret":
            print(f"FAIL: acme GET own id {code} {acme_get}", file=sys.stderr)
            return 1

        # IDOR: Beta has the UUID. Query is WHERE id = $1 (a filter).
        code, beta_get = request("GET", f"{base}/orders/{order_id}", hdr(ids, "beta"))
        if code != 404:
            print(f"FAIL: beta IDOR expected 404, got {code} {beta_get}", file=sys.stderr)
            return 1

        code, beta_created = request(
            "POST", f"{base}/orders", hdr(ids, "beta"), {"title": "beta-only"}
        )
        if code != 201:
            print(f"FAIL: beta POST {code} {beta_created}", file=sys.stderr)
            return 1
        code, acme_other = request(
            "GET", f"{base}/orders/{beta_created['id']}", hdr(ids, "acme")
        )
        if code != 404:
            print(f"FAIL: acme IDOR on beta row expected 404, got {code} {acme_other}", file=sys.stderr)
            return 1

        code, acme_item = request(
            "POST",
            f"{base}/orders/{order_id}/items",
            hdr(ids, "acme"),
            {"title": "acme-line"},
        )
        if code != 201 or acme_item.get("title") != "acme-line":
            print(f"FAIL: acme POST item {code} {acme_item}", file=sys.stderr)
            return 1

        # Nested IDOR: Beta POSTs a child at Acme's order UUID. No extra SELECT.
        code, beta_item = request(
            "POST",
            f"{base}/orders/{order_id}/items",
            hdr(ids, "beta"),
            {"title": "beta-on-acme"},
        )
        if code != 404:
            print(
                f"FAIL: beta nested IDOR expected 404, got {code} {beta_item}",
                file=sys.stderr,
            )
            return 1

        print(
            f"ok: request-path IDOR 404 via PgBouncer "
            f"(acme GET 200, beta GET {order_id} → 404, "
            f"beta POST /orders/{order_id}/items → 404)"
        )
        return 0
    finally:
        httpd.shutdown()
        httpd.server_close()
        app.close_pool()


if __name__ == "__main__":
    sys.exit(main())
