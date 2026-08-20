# Contributing

## Setup

PostgreSQL 16+ (Docker is enough):

```bash
docker compose up -d --wait
export DATABASE_URL=postgres://pgtenant:pgtenant@127.0.0.1:55432/pgtenant
make check
```

`psql` and `pg_dump` must be on `PATH` (client only; the server runs in Compose).

## What to change

- Behaviour: `sql/pgtenant.sql` and a new or updated file in `test/sql/`.
- Docs: see `docs/index.md`. Public functions must appear in `docs/reference.md`.
- Notable changes: `CHANGELOG.md` under `[Unreleased]`
  ([Keep a Changelog](https://keepachangelog.com/en/1.1.0/)).

Do not paste `git log` into the changelog.

## Pull requests

Use `.github/PULL_REQUEST_TEMPLATE.md`. CI runs isolation tests, upgrade,
examples, living-docs, leakbench, poolbench, and the request-path IDOR check
on Postgres 16, 17, and 18.

Agents: follow [AGENTS.md](AGENTS.md).
