# AGENTS.md (docs/)

Living documentation for pgtenant. Follows [Diátaxis](https://diataxis.fr/).

| Kind | Files |
|---|---|
| Tutorial | `tutorial.md` |
| How-to | `howto-*.md` |
| Reference | `reference.md` — must list every `CREATE FUNCTION tenant.*` |
| Explanation | `design.md` |

When `sql/pgtenant.sql` changes a public function signature or behaviour:

1. Edit `docs/reference.md` in the same PR.
2. Add a Keep a Changelog entry under `[Unreleased]` in `/CHANGELOG.md`.
3. If a tutorial/how-to example is now wrong, fix it and run `make examples`.

Do not restate the full API in `README.md`. README is the 30-second path;
this directory is the manual.

`scripts/check-docs.sh` is the gate. Do not weaken it to silence a failure.
