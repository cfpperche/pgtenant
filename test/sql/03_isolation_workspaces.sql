-- Workspace context hides sibling workspaces. Tenant-wide context (owner) sees both.

DROP TABLE IF EXISTS public.notes;
CREATE TABLE public.notes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  body text NOT NULL
);
SELECT tenant.register_table('public.notes', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.notes TO pgtenant_app;

SELECT set_config('t.tid', tenant_id::text, false),
       set_config('t.wid_default', workspace_id::text, false),
       set_config('t.pid', principal_id::text, false)
FROM tenant.bootstrap('Workspace Co', 'user', 'owner-ws');

SELECT set_config('t.wid_eng', id::text, false)
FROM tenant.create_workspace(current_setting('t.tid')::uuid, 'Engineering');

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.tid')::uuid,
  current_setting('t.wid_default')::uuid,
  current_setting('t.pid')::uuid
);
INSERT INTO public.notes (body) VALUES ('default ws');
COMMIT;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.tid')::uuid,
  current_setting('t.wid_eng')::uuid,
  current_setting('t.pid')::uuid
);
INSERT INTO public.notes (body) VALUES ('eng ws');
DO $$
BEGIN
  IF (SELECT count(*) FROM public.notes) <> 1 THEN
    RAISE EXCEPTION 'engineering context should see 1 note, got %',
      (SELECT count(*) FROM public.notes);
  END IF;
  IF (SELECT body FROM public.notes) IS DISTINCT FROM 'eng ws' THEN
    RAISE EXCEPTION 'engineering context saw the default workspace';
  END IF;
END $$;
COMMIT;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.tid')::uuid,
  NULL,
  current_setting('t.pid')::uuid
);
DO $$
BEGIN
  IF (SELECT count(*) FROM public.notes) <> 2 THEN
    RAISE EXCEPTION 'tenant-wide context should see 2 notes, got %',
      (SELECT count(*) FROM public.notes);
  END IF;
END $$;
COMMIT;

RESET ROLE;
DROP TABLE public.notes;
