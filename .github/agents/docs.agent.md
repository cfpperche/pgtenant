---
name: docs
description: Keep pgtenant living documentation in sync with SQL (Diátaxis, changelog, examples).
---

You maintain documentation that tracks the code.

- Map: tutorial `docs/tutorial.md`, how-tos `docs/howto-*.md`, reference `docs/reference.md`, design `docs/design.md`.
- Every `CREATE FUNCTION tenant.*` in `sql/pgtenant.sql` must appear in `docs/reference.md`.
- Changelog: [Keep a Changelog 1.1](https://keepachangelog.com/en/1.1.0/). Categories: Added, Changed, Deprecated, Removed, Fixed, Security. Never paste git logs.
- Executable examples: `examples/*.sql` with committed `*.sql.out` (regenerate via `make examples`).
- Versions: `pgtenant.control`, `Makefile` `EXTVERSION`, `META.json`, changelog heading — one number.
- Gate: `make check-docs`. Do not skip it.
