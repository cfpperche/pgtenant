-- Nested IDOR: child.order_id = $foreign. Postgres FK checks bypass RLS.
-- register_reference adds FOREIGN KEY (tenant_id, workspace_id, order_id).
-- Control: a simple REFERENCES orders(id) still attaches across tenants.

DROP TABLE IF EXISTS public.order_items, public.order_items_plain, public.orders CASCADE;
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
CREATE TABLE public.order_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL,
  title text NOT NULL
);
CREATE TABLE public.order_items_plain (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id),
  title text NOT NULL
);

SELECT tenant.register_table('public.orders', 'workspace');
SELECT tenant.register_table('public.order_items', 'workspace');
SELECT tenant.register_table('public.order_items_plain', 'workspace');
SELECT tenant.register_reference('public.order_items', 'order_id', 'public.orders');

GRANT SELECT, INSERT, UPDATE, DELETE
  ON public.orders, public.order_items, public.order_items_plain TO pgtenant_app;

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.acme_p', principal_id::text, false)
FROM tenant.bootstrap('Ref Acme', 'user', 'alice-ref');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Ref Beta', 'user', 'bob-ref');

SELECT set_config('t.acme_w2', id::text, false)
FROM tenant.create_workspace(
  current_setting('t.acme_t')::uuid, 'Second', 'second'
);

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.orders (title) VALUES ('acme order');
SELECT set_config('t.acme_oid', id::text, false)
FROM public.orders WHERE title = 'acme order';
INSERT INTO public.order_items (order_id, title)
  VALUES (current_setting('t.acme_oid')::uuid, 'acme line');
COMMIT;

-- Control: simple REFERENCES orders(id) sees Acme's row (FK bypasses RLS).
BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
INSERT INTO public.order_items_plain (order_id, title)
  VALUES (current_setting('t.acme_oid')::uuid, 'leaked attach');
DO $$
BEGIN
  IF (SELECT count(*) FROM public.order_items_plain
      WHERE title = 'leaked attach') <> 1 THEN
    RAISE EXCEPTION 'control: simple FK should attach Beta child to Acme parent';
  END IF;
END $$;
COMMIT;

-- Headline: composite FK rejects the same attach.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
DO $$
BEGIN
  BEGIN
    INSERT INTO public.order_items (order_id, title)
      VALUES (current_setting('t.acme_oid')::uuid, 'beta on acme');
    RAISE EXCEPTION 'expected composite FK to reject cross-tenant parent';
  EXCEPTION
    WHEN foreign_key_violation THEN NULL;
  END;
END $$;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.order_items) <> 0 THEN
    RAISE EXCEPTION 'beta should see 0 items, got %',
      (SELECT count(*) FROM public.order_items);
  END IF;
END $$;
COMMIT;

-- Same tenant, same workspace: attach is allowed.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.order_items (order_id, title)
  VALUES (current_setting('t.acme_oid')::uuid, 'second line');
DO $$
BEGIN
  IF (SELECT count(*) FROM public.order_items) <> 2 THEN
    RAISE EXCEPTION 'acme should see 2 items, got %',
      (SELECT count(*) FROM public.order_items);
  END IF;
END $$;
COMMIT;

-- Same tenant, other workspace: workspace_id is in the FK.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w2')::uuid,
  current_setting('t.acme_p')::uuid
);
DO $$
BEGIN
  BEGIN
    INSERT INTO public.order_items (order_id, title)
      VALUES (current_setting('t.acme_oid')::uuid, 'ws2 on ws1');
    RAISE EXCEPTION 'expected composite FK to reject cross-workspace parent';
  EXCEPTION
    WHEN foreign_key_violation THEN NULL;
  END;
END $$;
COMMIT;

RESET ROLE;

DROP TABLE IF EXISTS public.not_registered;
CREATE TABLE public.not_registered (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid()
);
DO $$
BEGIN
  BEGIN
    PERFORM tenant.register_reference(
      'public.order_items', 'order_id', 'public.not_registered'
    );
    RAISE EXCEPTION 'expected unregistered parent to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;
DROP TABLE public.not_registered;

DROP TABLE public.order_items, public.order_items_plain, public.orders CASCADE;
