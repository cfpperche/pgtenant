#!/usr/bin/env python3
"""HTTP demo. Headline is IDOR (GET-by-id of another tenant's row).

    DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant \\
      python3 bench/demo.py

    curl -s 'http://127.0.0.1:18080/idor?mode=appfilter'
    curl -s 'http://127.0.0.1:18080/idor?mode=pgtenant'

/orders is the obvious SELECT * (control), not the headline.
"""
from __future__ import annotations

import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

sys.path.insert(0, os.path.dirname(__file__))
import leakbench  # noqa: E402

HOST = os.environ.get("PGTENANT_DEMO_HOST", "127.0.0.1")
PORT = int(os.environ.get("PGTENANT_DEMO_PORT", "18080"))

_ids: dict[str, str] | None = None


def ensure_setup() -> dict[str, str]:
    global _ids
    if _ids is None:
        _ids = leakbench.setup()
    return _ids


def titles_open(mode: str, ids: dict[str, str]) -> list[str]:
    if mode == "appfilter":
        out = leakbench.psql(
            """
            SET ROLE pgtenant_owner;
            SELECT title FROM public.bench_orders_app;
            RESET ROLE;
            """
        )
        return leakbench._lines(out)
    out = leakbench.psql(
        f"""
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
    return leakbench._lines(out)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt: str, *args) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _send(self, code: int, payload: dict | list, *, content_type: str = "application/json") -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        path = parsed.path
        qs = parse_qs(parsed.query)
        if path in ("/", "/health"):
            self._send(
                200,
                {
                    "ok": True,
                    "idor": "/idor?mode=appfilter|pgtenant",
                    "open_select": "/orders?mode=appfilter|pgtenant",
                    "setup": "POST /setup",
                },
            )
            return
        mode = (qs.get("mode") or ["appfilter"])[0]
        if mode not in ("appfilter", "pgtenant"):
            self._send(400, {"error": "mode must be appfilter or pgtenant"})
            return
        ids = ensure_setup()
        if path == "/idor":
            titles = (
                leakbench.titles_appfilter_idor(ids)
                if mode == "appfilter"
                else leakbench.titles_pgtenant_idor(ids)
            )
            self._send(
                200,
                {
                    "scenario": "idor_read",
                    "query": "SELECT ... WHERE id = $acme_order_id",
                    "mode": mode,
                    "titles": titles,
                    "count": len(titles),
                },
            )
            return
        if path == "/orders":
            titles = titles_open(mode, ids)
            self._send(
                200,
                {
                    "scenario": "open_select",
                    "query": "SELECT * (no WHERE)",
                    "mode": mode,
                    "titles": titles,
                    "count": len(titles),
                },
            )
            return
        self._send(404, {"error": "not found"})

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path != "/setup":
            self._send(404, {"error": "not found"})
            return
        global _ids
        _ids = leakbench.setup()
        self._send(200, {"ok": True, "tenants": ["acme", "beta"]})


def main() -> int:
    ensure_setup()
    httpd = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f"pgtenant leak demo http://{HOST}:{PORT}", flush=True)
    print(f"  curl -s 'http://{HOST}:{PORT}/idor?mode=appfilter'", flush=True)
    print(f"  curl -s 'http://{HOST}:{PORT}/idor?mode=pgtenant'", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nstop", flush=True)
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
