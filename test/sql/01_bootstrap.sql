-- Bootstrap creates tenant + default workspace + owner principal.

CREATE TEMP TABLE boot AS
  SELECT * FROM tenant.bootstrap('Acme', 'user', 'alice-bootstrap');

DO $$
DECLARE
  n int;
BEGIN
  SELECT count(*) INTO n FROM boot;
  IF n <> 1 THEN
    RAISE EXCEPTION 'bootstrap should return 1 row, got %', n;
  END IF;
  IF (SELECT tenant_id FROM boot) IS NULL
     OR (SELECT workspace_id FROM boot) IS NULL
     OR (SELECT principal_id FROM boot) IS NULL THEN
    RAISE EXCEPTION 'bootstrap returned a null id';
  END IF;
END $$;

DO $$
DECLARE
  tid uuid;
  wid uuid;
  pid uuid;
BEGIN
  SELECT tenant_id, workspace_id, principal_id INTO tid, wid, pid FROM boot;

  IF NOT EXISTS (SELECT 1 FROM tenant.tenants WHERE id = tid AND slug = 'acme') THEN
    RAISE EXCEPTION 'tenant slug should be acme';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM tenant.workspaces WHERE id = wid AND tenant_id = tid AND is_default
  ) THEN
    RAISE EXCEPTION 'default workspace missing';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM tenant.tenant_members
    WHERE tenant_id = tid AND principal_id = pid AND role = 'owner'
  ) THEN
    RAISE EXCEPTION 'owner membership missing';
  END IF;
END $$;
