-- Nested resource: composite FK so child.order_id cannot point at another tenant.
-- Run via: make examples

SET client_min_messages TO warning;

SELECT set_config('ex.acme_t', tenant_id::text, false),
       set_config('ex.acme_w', workspace_id::text, false),
       set_config('ex.acme_p', principal_id::text, false)
FROM tenant.bootstrap('Items Acme', 'user', 'alice-items');

DROP TABLE IF EXISTS order_items, orders;
CREATE TABLE orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
CREATE TABLE order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL,
  title text NOT NULL
);

SELECT rel, scope FROM tenant.register_table('orders', 'workspace');
SELECT rel, scope FROM tenant.register_table('order_items', 'workspace');
SELECT child_column, parent_column
FROM tenant.register_reference('order_items', 'order_id', 'orders');

GRANT SELECT, INSERT ON orders, order_items TO pgtenant_app;

SELECT set_config('ex.beta_t', tenant_id::text, false),
       set_config('ex.beta_w', workspace_id::text, false),
       set_config('ex.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Items Beta', 'user', 'bob-items');

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('ex.acme_t')::uuid,
  current_setting('ex.acme_w')::uuid,
  current_setting('ex.acme_p')::uuid
);
INSERT INTO orders (title) VALUES ('acme order');
SELECT set_config('ex.oid', id::text, false) FROM orders;
INSERT INTO order_items (order_id, title)
  VALUES (current_setting('ex.oid')::uuid, 'acme line');
SELECT count(*) AS acme_items FROM order_items;
COMMIT;

BEGIN;
SELECT tenant.set_context(
  current_setting('ex.beta_t')::uuid,
  current_setting('ex.beta_w')::uuid,
  current_setting('ex.beta_p')::uuid
);
-- Beta has the UUID. INSERT still names a parent. FK includes tenant_id.
DO $$
BEGIN
  BEGIN
    INSERT INTO order_items (order_id, title)
      VALUES (current_setting('ex.oid')::uuid, 'beta on acme');
    RAISE EXCEPTION 'expected foreign_key_violation';
  EXCEPTION
    WHEN foreign_key_violation THEN NULL;
  END;
END $$;
SELECT count(*) AS beta_items FROM order_items;
COMMIT;

RESET ROLE;
