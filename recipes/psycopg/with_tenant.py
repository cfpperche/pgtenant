"""Copy-paste helper for psycopg 3.

Begins a transaction, calls tenant.set_context, runs fn, then COMMIT.
ROLLBACK on error. SET LOCAL lasts for this transaction only.
"""


def with_tenant(conn, tenant_id, workspace_id, principal_id, fn):
    with conn.transaction():
        conn.execute(
            "SELECT tenant.set_context(%s::uuid, %s::uuid, %s::uuid)",
            (tenant_id, workspace_id, principal_id),
        )
        return fn(conn)


# Usage:
#
#   def insert_order(conn):
#       conn.execute("INSERT INTO orders (title) VALUES (%s)", ("first order",))
#
#   with_tenant(conn, tenant_id, workspace_id, principal_id, insert_order)
#
# conn.transaction() issues BEGIN on enter and COMMIT on a clean exit
# (ROLLBACK if fn raises).
