# Driver recipes

Copy-paste transaction helpers. They are not published packages.

Each wrapper opens a transaction, calls `tenant.set_context`, runs your
callback, then commits. That is the request path the module requires
(PgBouncer transaction pooling / `SET LOCAL`).

| Driver | File |
|---|---|
| [jackc/pgx](https://github.com/jackc/pgx) (Go) | [pgx/with_tenant.go](pgx/with_tenant.go) |
| [psycopg 3](https://www.psycopg.org/) (Python) | [psycopg/with_tenant.py](psycopg/with_tenant.py) |
| [node-postgres](https://node-postgres.com/) (`pg`) | [node-pg/with_tenant.js](node-pg/with_tenant.js) |

The application still authenticates and supplies `tenant_id`, `workspace_id`,
and `principal_id`. These helpers only bind that identity to the transaction.

The psycopg helper is imported (not copied) by
[examples/request-path](../examples/request-path/), which POSTs an order as
Acme and GETs that id as Beta through PgBouncer. Beta must see 404.
`make request-path`.
