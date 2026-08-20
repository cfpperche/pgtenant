-- Two tenants must never see each other's rows, even on a shared table.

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
FROM tenant.bootstrap('Acme Isolation', 'user', 'alice-iso');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Beta Isolation', 'user', 'bob-iso');

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
INSERT INTO public.orders (title) VALUES ('acme secret');
DO $$
BEGIN
  IF (SELECT count(*) FROM public.orders) <> 1 THEN
    RAISE EXCEPTION 'acme should see its own order';
  END IF;
END $$;
COMMIT;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.beta_t')::uuid,
  current_setting('t.beta_w')::uuid,
  current_setting('t.beta_p')::uuid
);
DO $$
BEGIN
  IF (SELECT count(*) FROM public.orders) <> 0 THEN
    RAISE EXCEPTION 'beta leaked acme rows: %', (SELECT count(*) FROM public.orders);
  END IF;
END $$;
INSERT INTO public.orders (title) VALUES ('beta secret');
COMMIT;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);
DO $$
DECLARE
  titles text;
BEGIN
  SELECT string_agg(title, ',') INTO titles FROM public.orders;
  IF titles IS DISTINCT FROM 'acme secret' THEN
    RAISE EXCEPTION 'acme saw unexpected rows: %', titles;
  END IF;
END $$;
COMMIT;

RESET ROLE;
DROP TABLE public.orders;
