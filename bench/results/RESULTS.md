# Recorded leakbench

Checked-in run, not CI live output. Re-record with `make record-results`.

The headline is **IDOR** (`WHERE id = $other_tenant_row`). That query still has
a filter; it is the wrong column. `open_select` is the tautology, kept as a
control.

| | |
|---|---|
| Recorded | 2026-08-20 |
| PostgreSQL | 18.6 (Debian 18.6-1.pgdg13+2) |
| Headline | `idor_read` |

## Scenarios

| Scenario | appfilter leaks | pgtenant leaks | Why |
|---|---:|---:|---|
| `idor_read` ← headline | 1 | 0 | WHERE id = $other_tenant_order_id (IDOR). Reviewers still see a filter. |
| `idor_write` | 1 | 0 | UPDATE ... WHERE id = $other_tenant_order_id. Appfilter corrupts; RLS updates 0. |
| `owner_scan` | 1 | 0 | table owner SELECT * with no context. FORCE RLS is what register_table adds. |
| `open_select` | 1 | 0 | control: SELECT * with no WHERE. Obvious; not the headline. |

## IDOR demo (`curl`)

`GET /idor?mode=appfilter`

```json
{
  "scenario": "idor_read",
  "query": "SELECT ... WHERE id = $acme_order_id",
  "mode": "appfilter",
  "titles": [
    "acme-secret"
  ],
  "count": 1
}
```

`GET /idor?mode=pgtenant`

```json
{
  "scenario": "idor_read",
  "query": "SELECT ... WHERE id = $acme_order_id",
  "mode": "pgtenant",
  "titles": [],
  "count": 0
}
```

![Leakbench](leakbench.png)

# Recorded poolbench

PgBouncer **transaction** pooling, `default_pool_size = 1`. Same server
backend (`pid 68` then `68`).

| How context is set | Same backend | Second client sees `acme-secret` |
|---|---|---|
| Session `set_config(..., false)` (`SET`) | yes | **yes (leak)** |
| `tenant.set_context` (`SET LOCAL`) | yes | **no** |

Session SET leaves `tenant.id` on the server connection. PgBouncer does not
`DISCARD ALL` between clients in transaction mode. The next checkout inherits
Acme. `SET LOCAL` dies at `COMMIT`.

```json
{
  "session_set": {
    "leaks": 1,
    "same_backend": true
  },
  "set_local": {
    "leaks": 0,
    "same_backend": true
  }
}
```
