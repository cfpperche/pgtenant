-- tenant.assert_isolated: app role, two tenants, registered table.

DROP TABLE IF EXISTS public.orders;
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.orders TO pgtenant_app;

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.acme_p', principal_id::text, false)
FROM tenant.bootstrap('Assert Acme', 'user', 'alice-assert');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Assert Beta', 'user', 'bob-assert');

SET ROLE pgtenant_app;

-- No context: must fail closed.
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_isolated(
      'public.orders',
      current_setting('t.acme_t')::uuid
    );
    RAISE EXCEPTION 'expected assert_isolated without context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.orders (title) VALUES ('acme secret');

-- other_tenant_id = current tenant is a caller error, not an isolation proof.
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_isolated(
      'public.orders',
      current_setting('t.acme_t')::uuid
    );
    RAISE EXCEPTION 'expected same-tenant other_tenant_id to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;
COMMIT;

-- Isolated path: Beta must not see Acme's row.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
SELECT tenant.assert_isolated(
  'public.orders',
  current_setting('t.acme_t')::uuid
);
COMMIT;

RESET ROLE;

-- Fail path: with RLS off, the same assertion must see Acme's row and raise.
ALTER TABLE public.orders DISABLE ROW LEVEL SECURITY;

SET ROLE pgtenant_app;
BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
DO $$
BEGIN
  BEGIN
    PERFORM tenant.assert_isolated(
      'public.orders',
      current_setting('t.acme_t')::uuid
    );
    RAISE EXCEPTION 'expected assert_isolated to fail when RLS is off';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
COMMIT;
RESET ROLE;

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.orders FORCE ROW LEVEL SECURITY;

DROP TABLE public.orders;
