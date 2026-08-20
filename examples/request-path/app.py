#!/usr/bin/env python3
"""Minimal request path: POST /orders, GET /orders/<id>, POST /orders/<id>/items.

Uses recipes/psycopg/with_tenant.py (the real helper, not a copy).
App traffic goes through PGB_URL (PgBouncer). Auth is assumed done: identity
arrives in X-Pgtenant-* headers.
"""
from __future__ import annotations

import json
import os
import sys
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import urlparse

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "recipes" / "psycopg"))
from with_tenant import with_tenant  # noqa: E402

import psycopg  # noqa: E402

DEFAULT_DIRECT = "postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant"
DEFAULT_PGB = "postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant"

_pool_conn: psycopg.Connection | None = None


def database_url() -> str:
    return os.environ.get("DATABASE_URL", DEFAULT_DIRECT)


def pgb_url() -> str:
    return os.environ.get("PGB_URL", DEFAULT_PGB)


def setup() -> dict[str, str]:
    """Schema + two tenants. Direct superuser URL. App queries use PGB_URL."""
    sql = (ROOT / "sql" / "pgtenant.sql").read_text()
    with psycopg.connect(database_url(), autocommit=True) as conn:
        conn.execute("DROP TABLE IF EXISTS public.request_order_items CASCADE")
        conn.execute("DROP TABLE IF EXISTS public.request_orders CASCADE")
        conn.execute("DROP EXTENSION IF EXISTS pgtenant CASCADE")
        conn.execute("DROP SCHEMA IF EXISTS tenant CASCADE")
        conn.execute(sql)
        conn.execute(
            """
            DO $$
            BEGIN
              IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_app') THEN
                CREATE ROLE pgtenant_app LOGIN PASSWORD 'app'
                  NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE INHERIT;
              END IF;
            END $$
            """
        )
        db = conn.execute("SELECT current_database()").fetchone()[0]
        conn.execute(f'GRANT CONNECT ON DATABASE "{db}" TO pgtenant_app')
        conn.execute("GRANT USAGE ON SCHEMA public, tenant TO pgtenant_app")
        conn.execute("GRANT SELECT ON ALL TABLES IN SCHEMA tenant TO pgtenant_app")
        conn.execute("GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA tenant TO pgtenant_app")
        conn.execute(
            """
            CREATE TABLE public.request_orders (
              id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
              title text NOT NULL
            )
            """
        )
        conn.execute("SELECT tenant.register_table('public.request_orders', 'workspace')")
        conn.execute(
            """
            CREATE TABLE public.request_order_items (
              id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
              order_id uuid NOT NULL,
              title text NOT NULL
            )
            """
        )
        conn.execute(
            "SELECT tenant.register_table('public.request_order_items', 'workspace')"
        )
        conn.execute(
            "SELECT tenant.register_reference("
            "  'public.request_order_items', 'order_id', 'public.request_orders')"
        )
        conn.execute(
            "GRANT SELECT, INSERT ON public.request_orders, "
            "public.request_order_items TO pgtenant_app"
        )

        ids: dict[str, str] = {}
        for key, name, ext in (
            ("acme", "Request Acme", "alice-req"),
            ("beta", "Request Beta", "bob-req"),
        ):
            row = conn.execute(
                "SELECT tenant_id, workspace_id, principal_id "
                "FROM tenant.bootstrap(%s, 'user', %s)",
                (name, ext),
            ).fetchone()
            ids[f"{key}_t"] = str(row[0])
            ids[f"{key}_w"] = str(row[1])
            ids[f"{key}_p"] = str(row[2])
        return ids


def pool_conn() -> psycopg.Connection:
    global _pool_conn
    if _pool_conn is None or _pool_conn.closed:
        # autocommit: with_tenant's conn.transaction() issues BEGIN/COMMIT,
        # which is what PgBouncer transaction pooling needs.
        # prepare_threshold=None: named prepared statements are a footgun
        # with transaction pooling unless max_prepared_statements is set.
        _pool_conn = psycopg.connect(
            pgb_url(), autocommit=True, prepare_threshold=None
        )
        # Clear leftover session GUCs on this backend (poolbench's SET leak).
        _pool_conn.execute(
            "SELECT pg_catalog.set_config('tenant.id', '', false),"
            "       pg_catalog.set_config('tenant.workspace_id', '', false),"
            "       pg_catalog.set_config('tenant.principal_id', '', false)"
        )
    return _pool_conn


def close_pool() -> None:
    global _pool_conn
    if _pool_conn is not None and not _pool_conn.closed:
        _pool_conn.close()
    _pool_conn = None


def identity(handler: BaseHTTPRequestHandler) -> tuple[str, str, str]:
    t = handler.headers.get("X-Pgtenant-Tenant")
    w = handler.headers.get("X-Pgtenant-Workspace")
    p = handler.headers.get("X-Pgtenant-Principal")
    if not t or not w or not p:
        raise ValueError("missing X-Pgtenant-Tenant/Workspace/Principal")
    return t, w, p


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _send(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        parts = [p for p in parsed.path.split("/") if p]
        try:
            tenant_id, workspace_id, principal_id = identity(self)
        except ValueError as exc:
            self._send(400, {"error": str(exc)})
            return
        n = int(self.headers.get("Content-Length") or "0")
        raw = self.rfile.read(n) if n else b"{}"
        try:
            payload = json.loads(raw) if raw else {}
        except json.JSONDecodeError:
            self._send(400, {"error": "invalid json"})
            return
        title = payload.get("title") if isinstance(payload, dict) else None

        if parsed.path == "/orders":
            if not title:
                self._send(400, {"error": "title required"})
                return

            def insert_order(conn):
                row = conn.execute(
                    "INSERT INTO public.request_orders (title) VALUES (%s) "
                    "RETURNING id, title",
                    (title,),
                ).fetchone()
                return {"id": str(row[0]), "title": row[1]}

            try:
                created = with_tenant(
                    pool_conn(), tenant_id, workspace_id, principal_id, insert_order
                )
            except Exception as exc:
                self._send(500, {"error": str(exc)})
                return
            self._send(201, created)
            return

        if len(parts) == 3 and parts[0] == "orders" and parts[2] == "items":
            if not title:
                self._send(400, {"error": "title required"})
                return
            order_id = parts[1]

            def insert_item(conn):
                row = conn.execute(
                    "INSERT INTO public.request_order_items (order_id, title) "
                    "VALUES (%s, %s) RETURNING id, order_id, title",
                    (order_id, title),
                ).fetchone()
                return {
                    "id": str(row[0]),
                    "order_id": str(row[1]),
                    "title": row[2],
                }

            try:
                created = with_tenant(
                    pool_conn(), tenant_id, workspace_id, principal_id, insert_item
                )
            except psycopg.errors.ForeignKeyViolation:
                # Nested IDOR: (this_tenant, $foreign_order_id) is not a parent.
                self._send(404, {"error": "not found"})
                return
            except Exception as exc:
                self._send(500, {"error": str(exc)})
                return
            self._send(201, created)
            return

        self._send(404, {"error": "not found"})

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        parts = [p for p in parsed.path.split("/") if p]
        if len(parts) != 2 or parts[0] != "orders":
            self._send(404, {"error": "not found"})
            return
        order_id = parts[1]
        try:
            tenant_id, workspace_id, principal_id = identity(self)
        except ValueError as exc:
            self._send(400, {"error": "missing X-Pgtenant-Tenant/Workspace/Principal"})
            return

        def fetch(conn):
            row = conn.execute(
                "SELECT id, title FROM public.request_orders WHERE id = %s",
                (order_id,),
            ).fetchone()
            if row is None:
                return None
            return {"id": str(row[0]), "title": row[1]}

        try:
            found = with_tenant(
                pool_conn(), tenant_id, workspace_id, principal_id, fetch
            )
        except Exception as exc:
            self._send(500, {"error": str(exc)})
            return
        if found is None:
            self._send(404, {"error": "not found"})
            return
        self._send(200, found)


def serve(host: str = "127.0.0.1", port: int = 18082) -> HTTPServer:
    return HTTPServer((host, port), Handler)
