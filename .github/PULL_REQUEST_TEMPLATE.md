## What

## Living docs

- [ ] `CHANGELOG.md` `[Unreleased]` updated (Keep a Changelog: Added / Changed / Deprecated / Removed / Fixed / Security)
- [ ] `docs/reference.md` updated if `sql/pgtenant.sql` public functions changed
- [ ] `examples/*.sql.out` regenerated (`make examples`) if user-visible SQL behaviour changed
- [ ] Versions still match (`pgtenant.control` / `Makefile` / `META.json`) if this is a release

## Tests

- [ ] `make test` (or CI) green on Postgres 16+
