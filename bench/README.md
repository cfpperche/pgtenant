# Leakbench

Shared scorer: `leak_count(tenant_ids, reader_tenant_id)` in `leakbench.py`.

Headline is **IDOR**, not a dropped `WHERE`.

| Scenario | Query | Why it is not a tautology |
|---|---|---|
| `idor_read` | `SELECT … WHERE id = $foreign` | Filter exists; wrong column. Passes review. |
| `idor_write` | `UPDATE … WHERE id = $foreign` | Same IDOR on writes. |
| `owner_scan` | owner `SELECT *`, no context | DIY RLS without FORCE is a no-op for the owner. |
| `open_select` | `SELECT *` | Control. Obvious. Not the headline. |

```bash
make leakbench
make demo   # then curl /orders?mode=appfilter and /orders?mode=pgtenant
make record-results   # refresh bench/results (JSON + SVG + PNG)
```

Committed run: [results/RESULTS.md](results/RESULTS.md).
