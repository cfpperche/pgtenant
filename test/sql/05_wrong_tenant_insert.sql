-- INSERT that names another tenant_id must fail (trigger + WITH CHECK).

DROP TABLE IF EXISTS public.invoices;
CREATE TABLE public.invoices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  amount int NOT NULL
);
SELECT tenant.register_table('public.invoices', 'workspace');
GRANT SELECT, INSERT, UPDATE, DELETE ON public.invoices TO pgtenant_app;

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.acme_p', principal_id::text, false)
FROM tenant.bootstrap('Invoice Acme', 'user', 'alice-inv');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Invoice Beta', 'user', 'bob-inv');

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.acme_p')::uuid
);

DO $$
BEGIN
  BEGIN
    INSERT INTO public.invoices (amount, tenant_id, workspace_id)
    VALUES (
      1,
      current_setting('t.beta_t')::uuid,
      current_setting('t.beta_w')::uuid
    );
    RAISE EXCEPTION 'insert of foreign tenant_id should have failed';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

INSERT INTO public.invoices (amount) VALUES (9);
DO $$
BEGIN
  IF (SELECT count(*) FROM public.invoices) <> 1 THEN
    RAISE EXCEPTION 'own insert should succeed';
  END IF;
  IF (SELECT tenant_id FROM public.invoices)
       IS DISTINCT FROM current_setting('t.acme_t')::uuid THEN
    RAISE EXCEPTION 'trigger did not fill tenant_id';
  END IF;
END $$;
COMMIT;

RESET ROLE;
DROP TABLE public.invoices;
