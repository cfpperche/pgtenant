-- SET LOCAL (default) must not leak across COMMIT on a reused connection.

DROP TABLE IF EXISTS public.orders;
CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.orders TO pgtenant_app;

SELECT set_config('t.tid', tenant_id::text, false),
       set_config('t.wid', workspace_id::text, false),
       set_config('t.pid', principal_id::text, false)
FROM tenant.bootstrap('Local Co', 'user', 'alice-local');

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.tid')::uuid,
  current_setting('t.wid')::uuid,
  current_setting('t.pid')::uuid
);
INSERT INTO public.orders (title) VALUES ('inside txn');
COMMIT;

DO $$
BEGIN
  IF tenant.current_tenant_id() IS NOT NULL THEN
    RAISE EXCEPTION 'context leaked past COMMIT: %', tenant.current_tenant_id();
  END IF;
END $$;

DO $$
BEGIN
  IF (SELECT count(*) FROM public.orders) <> 0 THEN
    RAISE EXCEPTION 'SELECT without context must return 0 rows, got %',
      (SELECT count(*) FROM public.orders);
  END IF;
END $$;

RESET ROLE;
DROP TABLE public.orders;
