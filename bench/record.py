#!/usr/bin/env python3
"""Record leakbench + curl demo into bench/results/ (committed living docs).

Writes JSON, Markdown, SVG, HTML, and a PNG screenshot of the HTML (Chrome).
Re-run: make record-results
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import sys
import time
import urllib.request
from datetime import date, datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(__file__))
import leakbench  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "bench" / "results"
DEMO_PORT = int(os.environ.get("PGTENANT_RECORD_PORT", "18081"))
SECRET = leakbench.SECRET_TITLE


def postgres_version() -> str:
    return leakbench.psql("SHOW server_version;").strip()


def wait_port(host: str, port: int, timeout: float = 20.0) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with socket.create_connection((host, port), timeout=0.4):
                return
        except OSError:
            time.sleep(0.1)
    raise RuntimeError(f"demo did not bind {host}:{port}")


def capture_demo(ids: dict[str, str]) -> dict:
    """Start demo.py, curl both modes, stop. Uses already-setup ids."""
    env = os.environ.copy()
    env["DATABASE_URL"] = leakbench.database_url()
    env["PGTENANT_DEMO_HOST"] = "127.0.0.1"
    env["PGTENANT_DEMO_PORT"] = str(DEMO_PORT)
    proc = subprocess.Popen(
        [sys.executable, str(ROOT / "bench" / "demo.py")],
        cwd=str(ROOT),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
    )
    try:
        wait_port("127.0.0.1", DEMO_PORT)
        # demo.py calls setup() again; that's fine — same secret title.
        def get(mode: str) -> dict:
            url = f"http://127.0.0.1:{DEMO_PORT}/orders?mode={mode}"
            with urllib.request.urlopen(url, timeout=10) as resp:
                return json.loads(resp.read().decode())

        return {"appfilter": get("appfilter"), "pgtenant": get("pgtenant")}
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


def payload(run: dict, demo: dict, pg_ver: str) -> dict:
    return {
        "recorded_at": date.today().isoformat(),
        "recorded_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "postgres_version": pg_ver,
        "reads": run["reads"],
        "fault_every": run["fault_every"],
        "secret_title": SECRET,
        "appfilter": run["appfilter"],
        "pgtenant": run["pgtenant"],
        "demo": demo,
    }


def write_markdown(data: dict) -> str:
    app = data["appfilter"]
    rls = data["pgtenant"]
    dapp = data["demo"]["appfilter"]
    drls = data["demo"]["pgtenant"]
    return f"""# Recorded leakbench

Checked-in run, not CI live output. Re-record with `make record-results`.

| | |
|---|---|
| Recorded | {data["recorded_at"]} |
| PostgreSQL | {data["postgres_version"]} |
| Reads | {data["reads"]} |
| Fault | every {data["fault_every"]}th application `WHERE tenant_id` dropped |

## Leak counts

| Backend | Leaked rows | Rows returned |
|---|---:|---:|
| appfilter (application `WHERE` only) | **{app["leaks"]}** | {app["rows"]} |
| pgtenant (`set_context` + RLS) | **{rls["leaks"]}** | {rls["rows"]} |

The fault injector omits `WHERE tenant_id` on 10 of 100 reads. Each of those
reads returns the other tenant's order (`{data["secret_title"]}`) on appfilter.
pgtenant runs the same unfiltered `SELECT` after `set_context` and returns none.

## Forgotten-filter demo (`curl`)

`GET /orders?mode=appfilter`

```json
{json.dumps(dapp, indent=2)}
```

`GET /orders?mode=pgtenant`

```json
{json.dumps(drls, indent=2)}
```

![Leakbench](leakbench.png)
"""


def write_svg(data: dict) -> str:
    app = data["appfilter"]["leaks"]
    rls = data["pgtenant"]["leaks"]
    scale = 28
    app_w = max(app * scale, 8)
    # zero leaks: still a stub so the row is visible
    rls_w = max(rls * scale, 8)
    rls_fill = "#2f6f4e" if rls == 0 else "#b33"
    return f"""<svg xmlns="http://www.w3.org/2000/svg" width="920" height="360" viewBox="0 0 920 360" role="img" aria-label="Leakbench: appfilter {app} leaks, pgtenant {rls} leaks">
  <rect width="920" height="360" fill="#111111"/>
  <text x="40" y="48" fill="#f2f2f2" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="22">pgtenant leakbench</text>
  <text x="40" y="74" fill="#9a9a9a" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="13">PostgreSQL {data["postgres_version"]} · {data["reads"]} reads · drop WHERE every {data["fault_every"]}th query · recorded {data["recorded_at"]}</text>
  <text x="40" y="130" fill="#cfcfcf" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="15">appfilter</text>
  <rect x="180" y="108" width="{app_w}" height="32" fill="#b33"/>
  <text x="{200 + app_w}" y="130" fill="#f2f2f2" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="18">{app} leaks</text>
  <text x="40" y="186" fill="#cfcfcf" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="15">pgtenant</text>
  <rect x="180" y="164" width="{rls_w}" height="32" fill="{rls_fill}"/>
  <text x="{200 + rls_w}" y="186" fill="#f2f2f2" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="18">{rls} leaks</text>
  <text x="40" y="250" fill="#9a9a9a" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="13">curl /orders?mode=appfilter → titles {json.dumps(data["demo"]["appfilter"].get("titles"))}</text>
  <text x="40" y="274" fill="#9a9a9a" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="13">curl /orders?mode=pgtenant  → titles {json.dumps(data["demo"]["pgtenant"].get("titles"))}</text>
  <text x="40" y="330" fill="#6a6a6a" font-family="ui-monospace, SFMono-Regular, Menlo, monospace" font-size="12">Same SELECT without WHERE tenant_id. Application filter leaks; RLS does not.</text>
</svg>
"""


def write_html(data: dict) -> str:
    app = data["appfilter"]
    rls = data["pgtenant"]
    dapp = json.dumps(data["demo"]["appfilter"], indent=2)
    drls = json.dumps(data["demo"]["pgtenant"], indent=2)
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<title>pgtenant leakbench</title>
<style>
  html, body {{ margin: 0; background: #111; color: #f2f2f2;
    font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }}
  main {{ width: 920px; padding: 36px 40px 28px; box-sizing: border-box; }}
  h1 {{ font-size: 22px; font-weight: 600; margin: 0 0 8px; }}
  .meta {{ color: #9a9a9a; font-size: 13px; margin-bottom: 28px; }}
  .row {{ display: flex; align-items: center; gap: 16px; margin: 14px 0; }}
  .label {{ width: 120px; color: #cfcfcf; }}
  .bar {{ height: 32px; }}
  .app {{ background: #b33; width: {max(app["leaks"] * 28, 8)}px; }}
  .rls {{ background: #2f6f4e; width: 8px; }}
  .n {{ font-size: 18px; }}
  pre {{ background: #1a1a1a; padding: 12px 14px; font-size: 12px; line-height: 1.4;
    overflow: hidden; margin: 8px 0 16px; border: 1px solid #2a2a2a; }}
  .grid {{ display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-top: 20px; }}
  h2 {{ font-size: 13px; color: #9a9a9a; font-weight: 500; margin: 0 0 6px; }}
  .foot {{ color: #6a6a6a; font-size: 12px; margin-top: 18px; }}
</style>
</head>
<body>
<main>
  <h1>pgtenant leakbench</h1>
  <div class="meta">PostgreSQL {data["postgres_version"]} · {data["reads"]} reads · drop WHERE every {data["fault_every"]}th query · recorded {data["recorded_at"]}</div>
  <div class="row"><div class="label">appfilter</div><div class="bar app"></div><div class="n">{app["leaks"]} leaks</div></div>
  <div class="row"><div class="label">pgtenant</div><div class="bar rls"></div><div class="n">{rls["leaks"]} leaks</div></div>
  <div class="grid">
    <div>
      <h2>curl /orders?mode=appfilter</h2>
      <pre>{dapp}</pre>
    </div>
    <div>
      <h2>curl /orders?mode=pgtenant</h2>
      <pre>{drls}</pre>
    </div>
  </div>
  <div class="foot">Same SELECT without WHERE tenant_id. Application filter leaks; RLS does not.</div>
</main>
</body>
</html>
"""


def screenshot_html(html_path: Path, png_path: Path) -> None:
    chrome = os.environ.get("CHROME_BIN", "google-chrome")
    html_uri = html_path.resolve().as_uri()
    cmd = [
        chrome,
        "--headless=new",
        "--disable-gpu",
        "--no-sandbox",
        "--hide-scrollbars",
        "--window-size=960,540",
        f"--screenshot={png_path.resolve()}",
        html_uri,
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True)
    if proc.returncode != 0 or not png_path.exists():
        raise RuntimeError(
            f"chrome screenshot failed ({proc.returncode}): {proc.stderr or proc.stdout}"
        )


def main() -> int:
    leakbench._self_check_scorer()
    run = leakbench.run()
    if run["pgtenant"]["leaks"] != 0 or run["appfilter"]["leaks"] <= 0:
        print("FAIL: live leakbench did not meet invariants", file=sys.stderr)
        print(json.dumps(run, indent=2), file=sys.stderr)
        return 1
    pg_ver = postgres_version()
    # Demo starts its own setup(); secret title is the invariant.
    demo = capture_demo({})
    if SECRET not in demo["appfilter"].get("titles", []):
        print("FAIL: appfilter demo missing secret", demo, file=sys.stderr)
        return 1
    if SECRET in demo["pgtenant"].get("titles", []) or demo["pgtenant"].get("count", 1) != 0:
        print("FAIL: pgtenant demo leaked", demo, file=sys.stderr)
        return 1

    data = payload(run, demo, pg_ver)
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / "latest.json").write_text(json.dumps(data, indent=2) + "\n")
    (OUT / "RESULTS.md").write_text(write_markdown(data))
    (OUT / "leakbench.svg").write_text(write_svg(data))
    (OUT / "leakbench.html").write_text(write_html(data))
    (OUT / "demo-appfilter.json").write_text(
        json.dumps(demo["appfilter"], indent=2) + "\n"
    )
    (OUT / "demo-pgtenant.json").write_text(
        json.dumps(demo["pgtenant"], indent=2) + "\n"
    )
    screenshot_html(OUT / "leakbench.html", OUT / "leakbench.png")
    print(f"wrote {OUT}")
    print(
        f"appfilter leaks={data['appfilter']['leaks']} "
        f"pgtenant leaks={data['pgtenant']['leaks']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
