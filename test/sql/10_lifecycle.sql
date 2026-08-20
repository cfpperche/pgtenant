-- Catalog lifecycle: revoke membership and suspend. Time is an isolation axis.
-- After remove/suspend, set_context must fail as pgtenant_app. Last owner stays.

SELECT set_config('t.acme_t', tenant_id::text, false),
       set_config('t.acme_w', workspace_id::text, false),
       set_config('t.alice_p', principal_id::text, false)
FROM tenant.bootstrap('Life Acme', 'user', 'alice-life');

SELECT set_config('t.bob_p', id::text, false)
FROM tenant.create_principal('user', 'bob-life');
SELECT tenant.add_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.bob_p')::uuid,
  'member'
);
SELECT tenant.add_workspace_member(
  current_setting('t.acme_w')::uuid,
  current_setting('t.bob_p')::uuid,
  'member'
);

SELECT set_config('t.dave_p', id::text, false)
FROM tenant.create_principal('user', 'dave-life');
SELECT set_config('t.eve_p', id::text, false)
FROM tenant.create_principal('user', 'eve-life');

SET ROLE pgtenant_app;

-- Member can set context before revoke.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.bob_p')::uuid
);
COMMIT;

SELECT tenant.remove_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.bob_p')::uuid
);

BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.bob_p')::uuid
    );
    RAISE EXCEPTION 'expected revoked member set_context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
COMMIT;

-- Owner still works.
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.alice_p')::uuid
);
COMMIT;

-- Last tenant owner cannot be removed or demoted.
DO $$
BEGIN
  BEGIN
    PERFORM tenant.remove_tenant_member(
      current_setting('t.acme_t')::uuid,
      current_setting('t.alice_p')::uuid
    );
    RAISE EXCEPTION 'expected last-owner remove to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.add_tenant_member(
      current_setting('t.acme_t')::uuid,
      current_setting('t.alice_p')::uuid,
      'member'
    );
    RAISE EXCEPTION 'expected last-owner demote to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

-- Second owner, then the first can leave.
SELECT tenant.add_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.dave_p')::uuid,
  'owner'
);
SELECT tenant.remove_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.alice_p')::uuid
);

BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.alice_p')::uuid
    );
    RAISE EXCEPTION 'expected removed owner set_context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.dave_p')::uuid
);
COMMIT;

-- Suspend: even the remaining owner cannot set_context.
SELECT tenant.set_tenant_status(
  current_setting('t.acme_t')::uuid,
  'suspended'
);

BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.dave_p')::uuid
    );
    RAISE EXCEPTION 'expected suspended tenant set_context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
COMMIT;

SELECT tenant.set_tenant_status(
  current_setting('t.acme_t')::uuid,
  'active'
);
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.dave_p')::uuid
);
COMMIT;

-- Workspace: tenant member without workspace membership cannot set workspace context.
SELECT tenant.add_tenant_member(
  current_setting('t.acme_t')::uuid,
  current_setting('t.eve_p')::uuid,
  'member'
);
SELECT tenant.add_workspace_member(
  current_setting('t.acme_w')::uuid,
  current_setting('t.eve_p')::uuid,
  'member'
);
BEGIN;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  current_setting('t.acme_w')::uuid,
  current_setting('t.eve_p')::uuid
);
COMMIT;

SELECT tenant.remove_workspace_member(
  current_setting('t.acme_w')::uuid,
  current_setting('t.eve_p')::uuid
);
BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.eve_p')::uuid
    );
    RAISE EXCEPTION 'expected revoked workspace member set_context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
COMMIT;

-- Last workspace owner (alice still listed until we try). dave is tenant owner
-- but may not be a workspace member. Remove last workspace owner must fail.
-- alice was workspace owner from bootstrap; tenant membership is gone, workspace row remains.
DO $$
BEGIN
  BEGIN
    PERFORM tenant.remove_workspace_member(
      current_setting('t.acme_w')::uuid,
      current_setting('t.alice_p')::uuid
    );
    RAISE EXCEPTION 'expected last workspace-owner remove to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;

-- Suspend workspace: owner/admin tenant-wide context still works; that workspace does not.
SELECT tenant.set_workspace_status(
  current_setting('t.acme_w')::uuid,
  'suspended'
);
BEGIN;
DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_context(
      current_setting('t.acme_t')::uuid,
      current_setting('t.acme_w')::uuid,
      current_setting('t.dave_p')::uuid
    );
    RAISE EXCEPTION 'expected suspended workspace set_context to fail';
  EXCEPTION
    WHEN insufficient_privilege THEN NULL;
  END;
END $$;
SELECT tenant.set_context(
  current_setting('t.acme_t')::uuid,
  NULL,
  current_setting('t.dave_p')::uuid
);
COMMIT;

SELECT tenant.set_workspace_status(
  current_setting('t.acme_w')::uuid,
  'active'
);

DO $$
BEGIN
  BEGIN
    PERFORM tenant.set_tenant_status(
      current_setting('t.acme_t')::uuid,
      'nope'
    );
    RAISE EXCEPTION 'expected invalid status to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;

DO $$
BEGIN
  BEGIN
    PERFORM tenant.remove_tenant_member(
      current_setting('t.acme_t')::uuid,
      current_setting('t.bob_p')::uuid
    );
    RAISE EXCEPTION 'expected remove of non-member to fail';
  EXCEPTION
    WHEN invalid_parameter_value THEN NULL;
  END;
END $$;

RESET ROLE;
