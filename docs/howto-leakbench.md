# How to run leakbench and the curl demo

The headline is **IDOR**: Beta runs `SELECT … WHERE id = $acme_order_id`. That
query has a WHERE. It is the wrong column. Also: UPDATE-by-id, table-owner
scan (FORCE RLS), and an open `SELECT *` kept as a labeled control.

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make leakbench
```

Every scenario: appfilter leaks = 1, pgtenant leaks = 0.

```bash
make demo
```

```bash
curl -s 'http://127.0.0.1:18080/idor?mode=appfilter'
curl -s 'http://127.0.0.1:18080/idor?mode=pgtenant'
```

`/orders` is the obvious `SELECT *` (control), not the headline.

Nested attach (`INSERT child (order_id) VALUES ($foreign)`) is not leakbench:
Postgres FK checks bypass RLS. That proof is `make request-path` and
[Parent/child FKs](howto-references.md).

Override the bind address with `PGTENANT_DEMO_HOST` and `PGTENANT_DEMO_PORT`.

## Recorded results (in git)

`make record-results` runs leakbench, curls the demo, and writes
[bench/results/](../bench/results/RESULTS.md): `latest.json`, `RESULTS.md`,
`leakbench.svg`, `leakbench.png` (Chrome headless), and the two curl JSON
bodies. CI checks the committed invariants (`pgtenant` leaks = 0, appfilter
leaks > 0, demo titles). It does not re-take the PNG.
