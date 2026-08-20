-- set_context refuses missing membership, cross-tenant workspaces, and tenant-wide for members.

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.acme_p', principal_id::text, false)
FROM tenant.bootstrap('Reject Co', 'user', 'owner-rej');

SELECT set_config('t.beta_t', tenant_id::text, false),
       set_config('t.beta_w', workspace_id::text, false),
       set_config('t.beta_p', principal_id::text, false)
FROM tenant.bootstrap('Other Co', 'user', 'bob-rej');

SELECT set_config('t.member_p', id::text, false)
FROM tenant.create_principal('user', 'member-rej');

SELECT tenant.add_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.member_p')::uuid,
  'member'
);
SELECT tenant.add_workspace_member(
  current_setting('t.acme_w')::uuid,
  current_setting('t.member_p')::uuid,
  'member'
);

SET ROLE pgtenant_app;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.beta_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.acme_p')::uuid
    );
    RAISE EXCEPTION 'expected cross-tenant workspace to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.beta_p')::uuid
    );
    RAISE EXCEPTION 'expected foreign principal to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      NULL,
      current_setting('t.member_p')::uuid
    );
    RAISE EXCEPTION 'expected member tenant-wide context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

RESET ROLE;
