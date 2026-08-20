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
