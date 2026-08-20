# Leakbench

Shared scorer: `leak_count(tenant_ids, reader_tenant_id)` in `leakbench.py`.

| Backend | Read | Fault |
|---|---|---|
| `appfilter` | `SELECT … WHERE tenant_id = :beta` | every 10th read omits `WHERE` |
| `pgtenant` | `BEGIN; set_context(beta); SELECT …; COMMIT` as `pgtenant_app` | no tenant `WHERE` to drop; RLS holds |

```bash
make leakbench
make demo   # then curl /orders?mode=appfilter and /orders?mode=pgtenant
make record-results   # refresh bench/results (JSON + SVG + PNG)
```

Committed run: [results/RESULTS.md](results/RESULTS.md).
