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
        def get(path: str, mode: str) -> dict:
            url = f"http://127.0.0.1:{DEMO_PORT}{path}?mode={mode}"
            with urllib.request.urlopen(url, timeout=10) as resp:
                return json.loads(resp.read().decode())

        return {
            "appfilter": get("/idor", "appfilter"),
            "pgtenant": get("/idor", "pgtenant"),
        }
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()


def payload(run: dict, demo: dict, pg_ver: str) -> dict:
    scenarios = {}
    for name, sc in run["scenarios"].items():
        scenarios[name] = {
            "why": sc["why"],
            "appfilter": sc["appfilter"],
            "pgtenant": sc["pgtenant"],
        }
    return {
        "recorded_at": date.today().isoformat(),
        "recorded_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "postgres_version": pg_ver,
        "headline": run["headline"],
        "secret_title": SECRET,
        "appfilter": run["appfilter"],
        "pgtenant": run["pgtenant"],
        "scenarios": scenarios,
        "demo": demo,
    }


def write_markdown(data: dict) -> str:
    rows = []
    for name, sc in data["scenarios"].items():
        mark = " ← headline" if name == data["headline"] else ""
        rows.append(
            f"| `{name}`{mark} | {sc['appfilter']['leaks']} | {sc['pgtenant']['leaks']} | {sc['why']} |"
        )
    table = "\n".join(rows)
    dapp = data["demo"]["appfilter"]
    drls = data["demo"]["pgtenant"]
    return f"""# Recorded leakbench

Checked-in run, not CI live output. Re-record with `make record-results`.

The headline is **IDOR** (`WHERE id = $other_tenant_row`). That query still has
a filter; it is the wrong column. `open_select` is the tautology, kept as a
control.

| | |
|---|---|
| Recorded | {data["recorded_at"]} |
| PostgreSQL | {data["postgres_version"]} |
| Headline | `{data["headline"]}` |

## Scenarios

| Scenario | appfilter leaks | pgtenant leaks | Why |
|---|---:|---:|---|
{table}

## IDOR demo (`curl`)

`GET /idor?mode=appfilter`

```json
{json.dumps(dapp, indent=2)}
```

`GET /idor?mode=pgtenant`

```json
{json.dumps(drls, indent=2)}
```

![Leakbench](leakbench.png)
"""


def write_svg(data: dict) -> str:
    names = list(data["scenarios"])
    row_h = 52
    height = 120 + row_h * len(names) + 70
    lines = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="920" height="{height}" viewBox="0 0 920 {height}" role="img">',
        '<rect width="920" height="{0}" fill="#111111"/>'.format(height),
        '<text x="40" y="42" fill="#f2f2f2" font-family="ui-monospace, Menlo, monospace" font-size="20">pgtenant leakbench — IDOR, not a dropped WHERE</text>',
        f'<text x="40" y="64" fill="#9a9a9a" font-family="ui-monospace, Menlo, monospace" font-size="12">PostgreSQL {data["postgres_version"]} · recorded {data["recorded_at"]} · headline {data["headline"]}</text>',
    ]
    y = 100
    for name, sc in data["scenarios"].items():
        app = sc["appfilter"]["leaks"]
        rls = sc["pgtenant"]["leaks"]
        star = " *" if name == data["headline"] else ""
        lines.append(
            f'<text x="40" y="{y}" fill="#cfcfcf" font-family="ui-monospace, Menlo, monospace" font-size="14">{name}{star}</text>'
        )
        lines.append(
            f'<rect x="220" y="{y - 16}" width="{max(app * 36, 8)}" height="20" fill="#b33"/>'
        )
        lines.append(
            f'<text x="{236 + max(app * 36, 8)}" y="{y}" fill="#f2f2f2" font-family="ui-monospace, Menlo, monospace" font-size="13">app {app}</text>'
        )
        lines.append(
            f'<rect x="420" y="{y - 16}" width="{max(rls * 36, 8)}" height="20" fill="#2f6f4e"/>'
        )
        lines.append(
            f'<text x="{436 + max(rls * 36, 8)}" y="{y}" fill="#f2f2f2" font-family="ui-monospace, Menlo, monospace" font-size="13">pgtenant {rls}</text>'
        )
        y += row_h
    lines.append(
        f'<text x="40" y="{height - 36}" fill="#9a9a9a" font-family="ui-monospace, Menlo, monospace" font-size="12">curl /idor?mode=appfilter → {json.dumps(data["demo"]["appfilter"].get("titles"))}</text>'
    )
    lines.append(
        f'<text x="40" y="{height - 16}" fill="#9a9a9a" font-family="ui-monospace, Menlo, monospace" font-size="12">curl /idor?mode=pgtenant  → {json.dumps(data["demo"]["pgtenant"].get("titles"))}</text>'
    )
    lines.append("</svg>\n")
    return "\n".join(lines)


def write_html(data: dict) -> str:
    dapp = json.dumps(data["demo"]["appfilter"], indent=2)
    drls = json.dumps(data["demo"]["pgtenant"], indent=2)
    rows_html = []
    for name, sc in data["scenarios"].items():
        star = " *" if name == data["headline"] else ""
        rows_html.append(
            f'<div class="row"><div class="label">{name}{star}</div>'
            f'<div class="pair"><span class="app">app {sc["appfilter"]["leaks"]}</span>'
            f'<span class="rls">pgtenant {sc["pgtenant"]["leaks"]}</span></div>'
            f'<div class="why">{sc["why"]}</div></div>'
        )
    rows = "\n".join(rows_html)
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8"/>
<title>pgtenant leakbench</title>
<style>
  html, body {{ margin: 0; background: #111; color: #f2f2f2;
    font-family: ui-monospace, SFMono-Regular, Menlo, Consolas, monospace; }}
  main {{ width: 920px; padding: 32px 40px 24px; box-sizing: border-box; }}
  h1 {{ font-size: 20px; font-weight: 600; margin: 0 0 8px; }}
  .meta {{ color: #9a9a9a; font-size: 12px; margin-bottom: 22px; }}
  .row {{ margin: 0 0 16px; }}
  .label {{ color: #eee; font-size: 14px; }}
  .pair {{ margin: 6px 0; }}
  .app {{ color: #e88; margin-right: 18px; }}
  .rls {{ color: #8c8; }}
  .why {{ color: #888; font-size: 12px; }}
  pre {{ background: #1a1a1a; padding: 10px 12px; font-size: 11px; line-height: 1.35;
    overflow: hidden; margin: 8px 0 12px; border: 1px solid #2a2a2a; }}
  .grid {{ display: grid; grid-template-columns: 1fr 1fr; gap: 16px; margin-top: 12px; }}
  h2 {{ font-size: 12px; color: #9a9a9a; font-weight: 500; margin: 0 0 6px; }}
  .foot {{ color: #6a6a6a; font-size: 12px; margin-top: 8px; }}
</style>
</head>
<body>
<main>
  <h1>pgtenant leakbench — IDOR, not a dropped WHERE</h1>
  <div class="meta">PostgreSQL {data["postgres_version"]} · recorded {data["recorded_at"]} · * headline</div>
  {rows}
  <div class="grid">
    <div>
      <h2>curl /idor?mode=appfilter</h2>
      <pre>{dapp}</pre>
    </div>
    <div>
      <h2>curl /idor?mode=pgtenant</h2>
      <pre>{drls}</pre>
    </div>
  </div>
  <div class="foot">Beta fetches Acme's order UUID. Appfilter returns it. pgtenant returns [].</div>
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
        "--window-size=960,640",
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

    import poolbench  # noqa: E402

    pool = poolbench.run()
    if pool["session_set"]["leaks"] != 1 or pool["set_local"]["leaks"] != 0:
        print("FAIL: poolbench invariants", json.dumps(pool, indent=2), file=sys.stderr)
        return 1
    poolbench.write_artifacts(pool, OUT)
    results_md = (OUT / "RESULTS.md").read_text()
    results_md += "\n" + (OUT / "poolbench.md").read_text()
    (OUT / "RESULTS.md").write_text(results_md)

    print(f"wrote {OUT}")
    print(
        f"appfilter leaks={data['appfilter']['leaks']} "
        f"pgtenant leaks={data['pgtenant']['leaks']}"
    )
    print(
        f"poolbench session SET leaks={pool['session_set']['leaks']} "
        f"SET LOCAL leaks={pool['set_local']['leaks']}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
