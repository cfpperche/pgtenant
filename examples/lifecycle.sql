-- Offboard: revoke a member, refuse the last owner, suspend the tenant.
-- Run via: make examples

SET client_min_messages TO warning;

SELECT set_config('ex.t', tenant_id::text, false),
       set_config('ex.w', workspace_id::text, false),
       set_config('ex.owner', principal_id::text, false)
FROM tenant.bootstrap('Life Acme', 'user', 'alice-life');

SELECT set_config('ex.member', id::text, false)
FROM tenant.create_principal('user', 'bob-life');
SELECT role FROM tenant.add_tenant_member(
  current_setting('ex.t')::uuid,
  current_setting('ex.member')::uuid,
  'member'
);
SELECT role FROM tenant.add_workspace_member(
  current_setting('ex.w')::uuid,
  current_setting('ex.member')::uuid,
  'member'
);

SET ROLE pgtenant_app;

BEGIN;
SELECT tenant.set_context(
  current_setting('ex.t')::uuid,
  current_setting('ex.w')::uuid,
  current_setting('ex.member')::uuid
);
SELECT tenant.has_context() AS member_before_revoke;
COMMIT;

SELECT tenant.remove_tenant_member(
  current_setting('ex.t')::uuid,
  current_setting('ex.member')::uuid
);

BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('ex.t')::uuid,
      current_setting('ex.w')::uuid,
      current_setting('ex.member')::uuid
    );
    RAISE EXCEPTION 'expected revoke to fail set_context';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT tenant.has_context() AS member_after_revoke;
COMMIT;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.remove_tenant_member(
      current_setting('ex.t')::uuid,
      current_setting('ex.owner')::uuid
    );
    RAISE EXCEPTION 'expected last-owner remove to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT 'last_owner_kept' AS last_owner;

SELECT status FROM tenant.set_tenant_status(
  current_setting('ex.t')::uuid,
  'suspended'
);

BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('ex.t')::uuid,
      current_setting('ex.w')::uuid,
      current_setting('ex.owner')::uuid
    );
    RAISE EXCEPTION 'expected suspend to fail set_context';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
COMMIT;

SELECT status FROM tenant.set_tenant_status(
  current_setting('ex.t')::uuid,
  'active'
);

BEGIN;
SELECT tenant.set_context(
  current_setting('ex.t')::uuid,
  current_setting('ex.w')::uuid,
  current_setting('ex.owner')::uuid
);
SELECT tenant.has_context() AS owner_after_reactivate;
COMMIT;

RESET ROLE;
