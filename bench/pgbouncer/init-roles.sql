-- Runs on first initdb only. leakbench/poolbench also CREATE ROLE IF NOT EXISTS.
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'pgtenant_app') THEN
    CREATE ROLE pgtenant_app LOGIN PASSWORD 'app'
      NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE INHERIT;
  END IF;
END $$;
GRANT CONNECT ON DATABASE pgtenant TO pgtenant_app;
GRANT USAGE ON SCHEMA public TO pgtenant_app;
