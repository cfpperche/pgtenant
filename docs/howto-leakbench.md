# How to run leakbench and the curl demo

Same two backends: application `WHERE tenant_id` with RLS off, versus
`tenant.set_context` + RLS. A fault injector drops the application predicate
on every tenth read.

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make leakbench
```

`appfilter leaks` is greater than zero. `pgtenant leaks` is zero.

```bash
make demo
```

In another shell:

```bash
curl -s 'http://127.0.0.1:18080/orders?mode=appfilter'
curl -s 'http://127.0.0.1:18080/orders?mode=pgtenant'
```

The first JSON `titles` array contains `acme-secret`. The second is empty:
Beta's request never sent a tenant filter; RLS still hid Acme's row.

Override the bind address with `PGTENANT_DEMO_HOST` and `PGTENANT_DEMO_PORT`.

## Recorded results (in git)

`make record-results` runs leakbench, curls the demo, and writes
[bench/results/](../bench/results/RESULTS.md): `latest.json`, `RESULTS.md`,
`leakbench.svg`, `leakbench.png` (Chrome headless), and the two curl JSON
bodies. CI checks the committed invariants (`pgtenant` leaks = 0, appfilter
leaks > 0, demo titles). It does not re-take the PNG.
