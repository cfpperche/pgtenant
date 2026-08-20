# Request path example

A two-route HTTP app that uses the **real** psycopg recipe
(`recipes/psycopg/with_tenant.py`) and sends queries through **PgBouncer**.

- `POST /orders` — insert in the caller's tenant
- `GET /orders/<id>` — `WHERE id = $1` (the IDOR shape)

Identity is not authenticated here. Headers stand in for a session:

`X-Pgtenant-Tenant`, `X-Pgtenant-Workspace`, `X-Pgtenant-Principal`

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
export PGB_URL=postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant
make request-path
```

The test POSTs as Acme, then GETs that id as Beta. Beta's query still has a
`WHERE`. It must be **404**.

How-to: [docs/howto-request-path.md](../../docs/howto-request-path.md).
