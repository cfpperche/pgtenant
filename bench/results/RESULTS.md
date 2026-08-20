# Recorded leakbench

Checked-in run, not CI live output. Re-record with `make record-results`.

| | |
|---|---|
| Recorded | 2026-08-20 |
| PostgreSQL | 18.6 (Debian 18.6-1.pgdg13+2) |
| Reads | 100 |
| Fault | every 10th application `WHERE tenant_id` dropped |

## Leak counts

| Backend | Leaked rows | Rows returned |
|---|---:|---:|
| appfilter (application `WHERE` only) | **10** | 10 |
| pgtenant (`set_context` + RLS) | **0** | 0 |

The fault injector omits `WHERE tenant_id` on 10 of 100 reads. Each of those
reads returns the other tenant's order (`acme-secret`) on appfilter.
pgtenant runs the same unfiltered `SELECT` after `set_context` and returns none.

## Forgotten-filter demo (`curl`)

`GET /orders?mode=appfilter`

```json
{
  "mode": "appfilter",
  "titles": [
    "acme-secret"
  ],
  "count": 1
}
```

`GET /orders?mode=pgtenant`

```json
{
  "mode": "pgtenant",
  "titles": [],
  "count": 0
}
```

![Leakbench](leakbench.png)
