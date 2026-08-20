# How to bind identity on the request path

pgtenant is not auth. After the application already knows `tenant_id`,
`workspace_id`, and `principal_id`, every request that touches a registered
table is one transaction:

```sql
BEGIN;
SELECT tenant.set_context($tenant, $workspace, $principal);
-- DML
COMMIT;
```

Copy-paste helpers: [recipes/](../recipes/README.md). Do not reimplement
`set_context` around the query.

## Example

[examples/request-path](../examples/request-path/) is a two-route HTTP app
that **imports** `recipes/psycopg/with_tenant.py` and sends queries through
**PgBouncer** (transaction pooling).

| | |
|---|---|
| `POST /orders` | insert in the caller's tenant |
| `GET /orders/<id>` | `WHERE id = $1` — the IDOR shape |
| `POST /orders/<id>/items` | nested IDOR: child points at a parent UUID |

Headers stand in for a session: `X-Pgtenant-Tenant`,
`X-Pgtenant-Workspace`, `X-Pgtenant-Principal`.

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
export PGB_URL=postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant
make request-path
```

The test POSTs as Acme, GETs that id as Acme (200), then GETs the same id as
Beta. Beta's query still has a `WHERE`. It must be **404**. Beta then
`POST /orders/<id>/items` with that UUID (no extra lookup). That must also
be **404** — see [Parent/child FKs](howto-references.md).

CI runs the same script after poolbench, on Postgres 16/17/18.

## Why this is not the leakbench demo

`make demo` is two query shapes on one process (`/idor?mode=`). The request
path is a handler that a real app would write: it uses the recipe, a
`NOBYPASSRLS` role, and the pooler. A 404 here is RLS, not a missing route.
