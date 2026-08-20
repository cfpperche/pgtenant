-- 30-second tour. Run via: make examples
-- (scripts/run-examples.sh reloads the schema first.)

SET client_min_messages TO warning;

SELECT tenant_id, workspace_id, principal_id
FROM tenant.bootstrap('Acme', 'user', 'alice');

DROP TABLE IF EXISTS orders;
CREATE TABLE orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);

SELECT rel, scope FROM tenant.register_table('orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON orders TO pgtenant_app;

-- Capture ids for the rest of the script.
SELECT set_config('ex.tenant', t.id::text, false),
       set_config('ex.workspace', w.id::text, false),
       set_config('ex.principal', p.id::text, false)
FROM tenant.tenants t
JOIN tenant.workspaces w ON w.tenant_id = t.id AND w.is_default
JOIN tenant.principals p ON p.external_id = 'alice';

-- Superuser bypasses RLS. The request path is a NOBYPASSRLS role.
SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('ex.tenant')::uuid,
  current_setting('ex.workspace')::uuid,
  current_setting('ex.principal')::uuid
);
INSERT INTO orders (title) VALUES ('first order');
SELECT title, tenant_id IS NOT NULL AS has_tenant, workspace_id IS NOT NULL AS has_workspace
FROM orders;
COMMIT;

-- After COMMIT the context is gone; RLS returns no rows.
SELECT tenant.current_tenant_id() AS context_after_commit;
SELECT count(*) AS orders_without_context FROM orders;
RESET ROLE;
