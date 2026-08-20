EXTENSION  = pgtenant
EXTVERSION = 0.6.0
PG_CONFIG ?= pg_config

# Matches docker-compose.yml (host ports 55432 / 56432).
DATABASE_URL ?= postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
PGB_URL      ?= postgres://pgtenant_app:app@127.0.0.1:56432/pgtenant

.PHONY: all help sql-script install test test-upgrade test-dump examples check-docs leakbench poolbench demo request-path record-results check

all: help

help:
	@printf '%s\n' \
		'make sql-script   # build sql/$(EXTENSION)--$(EXTVERSION).sql for CREATE EXTENSION' \
		'make install      # copy control + script into $$SHAREDIR/extension (needs pg_config)' \
		'make test         # isolation tests against DATABASE_URL' \
		'make test-upgrade # 0.1.0 → 0.6.0 (SQL-only; CREATE EXTENSION if compose is up)' \
		'make test-dump    # pg_dump / restore catalog + registered table' \
		'make examples     # refresh examples/*.sql.out from live SQL' \
		'make check-docs   # living-docs gate: versions, changelog, reference' \
		'make leakbench    # IDOR / owner FORCE / open SELECT' \
		'make poolbench    # PgBouncer transaction pool: SET vs SET LOCAL' \
		'make demo         # HTTP IDOR demo on :18080' \
		'make request-path # HTTP POST/GET via recipe + PgBouncer; IDOR → 404' \
		'make record-results  # write bench/results (JSON, SVG, PNG, RESULTS.md)' \
		'make check        # test + test-upgrade + test-dump + examples + check-docs + leakbench + poolbench + request-path'

sql-script: sql/$(EXTENSION)--$(EXTVERSION).sql

sql/$(EXTENSION)--$(EXTVERSION).sql: sql/$(EXTENSION).sql
	@printf '%s\n' \
		'-- complain if script is sourced in psql, rather than via CREATE EXTENSION' \
		'\echo Use "CREATE EXTENSION pgtenant" to load this file. \quit' \
		'' > $@
	@sed '/^CREATE SCHEMA IF NOT EXISTS tenant;/d' sql/$(EXTENSION).sql >> $@

install: sql-script
	@dir="$$($(PG_CONFIG) --sharedir)/extension"; \
	  cp pgtenant.control "$$dir/"; \
	  cp sql/$(EXTENSION)--*.sql "$$dir/"; \
	  echo "installed $(EXTENSION) $(EXTVERSION) -> $$dir"

test:
	DATABASE_URL='$(DATABASE_URL)' bash scripts/test.sh

test-upgrade:
	DATABASE_URL='$(DATABASE_URL)' bash scripts/test-upgrade.sh

test-dump:
	DATABASE_URL='$(DATABASE_URL)' bash scripts/test-dump.sh

examples:
	DATABASE_URL='$(DATABASE_URL)' bash scripts/run-examples.sh

check-docs:
	bash scripts/check-docs.sh

leakbench:
	DATABASE_URL='$(DATABASE_URL)' python3 bench/leakbench.py

poolbench:
	DATABASE_URL='$(DATABASE_URL)' python3 bench/poolbench.py

demo:
	DATABASE_URL='$(DATABASE_URL)' python3 bench/demo.py

request-path:
	DATABASE_URL='$(DATABASE_URL)' PGB_URL='$(PGB_URL)' bash scripts/test-request-path.sh

record-results:
	DATABASE_URL='$(DATABASE_URL)' python3 bench/record.py

check: test test-upgrade test-dump examples check-docs leakbench poolbench request-path
