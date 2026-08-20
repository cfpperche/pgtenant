#!/usr/bin/env python3
"""HTTP demo of forgotten-filter reads: appfilter leaks, pgtenant does not.

Same two backends as leakbench.py. Start:

    DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant \\
      python3 bench/demo.py

Then:

    curl -s 'http://127.0.0.1:18080/orders?mode=appfilter'
    curl -s 'http://127.0.0.1:18080/orders?mode=pgtenant'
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
                    "orders": "/orders?mode=appfilter|pgtenant",
                    "setup": "POST /setup",
                },
            )
            return
        if path != "/orders":
            self._send(404, {"error": "not found"})
            return
        mode = (qs.get("mode") or ["appfilter"])[0]
        ids = ensure_setup()
        if mode == "appfilter":
            titles = leakbench.titles_appfilter_forgotten(ids)
        elif mode == "pgtenant":
            titles = leakbench.titles_pgtenant_forgotten(ids)
        else:
            self._send(400, {"error": "mode must be appfilter or pgtenant"})
            return
        self._send(200, {"mode": mode, "titles": titles, "count": len(titles)})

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
    print(f"  curl -s 'http://{HOST}:{PORT}/orders?mode=appfilter'", flush=True)
    print(f"  curl -s 'http://{HOST}:{PORT}/orders?mode=pgtenant'", flush=True)
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nstop", flush=True)
    finally:
        httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
