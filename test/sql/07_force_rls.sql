-- FORCE ROW LEVEL SECURITY applies to a non-superuser table owner.

DROP TABLE IF EXISTS public.orders;

SET ROLE pgtenant_owner;

CREATE TABLE public.orders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL
);
SELECT tenant.register_table('public.orders', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.orders TO pgtenant_app;

RESET ROLE;

SELECT set_config('t.tid', tenant_id::text, false),
       set_config('t.wid', workspace_id::text, false),
       set_config('t.pid', principal_id::text, false)
FROM tenant.bootstrap('Force Co', 'user', 'alice-force');

SET ROLE pgtenant_app;
BEGIN;
SELECT tenant.set_context(
  current_setting('t.tid')::uuid,
  current_setting('t.wid')::uuid,
  current_setting('t.pid')::uuid
);
INSERT INTO public.orders (title) VALUES ('owned');
COMMIT;
RESET ROLE;

SET ROLE pgtenant_owner;
DO $$
BEGIN
  IF (SELECT count(*) FROM public.orders) <> 0 THEN
    RAISE EXCEPTION 'table owner bypassed FORCE RLS (saw % rows)',
      (SELECT count(*) FROM public.orders);
  END IF;
END $$;
RESET ROLE;

SET ROLE pgtenant_owner;
DROP TABLE public.orders;
RESET ROLE;
