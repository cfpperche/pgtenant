# pgtenant documentation

Docs follow [Diátaxis](https://diataxis.fr/): a tutorial to learn, how-tos to
accomplish a task, a reference to look up, an explanation to understand.

| Kind | Page |
|---|---|
| Tutorial | [Tutorial](tutorial.md) |
| How-to | [Install](howto-install.md) · [App role](howto-app-role.md) · [Connection pooling](howto-connection-pooling.md) · [Request path](howto-request-path.md) · [Parent/child FKs](howto-references.md) · [Suspend and revoke](howto-lifecycle.md) · [Schema CI](howto-schema-isolated.md) · [Leakbench and demo](howto-leakbench.md) |
| Reference | [SQL API](reference.md) |
| Explanation | [Design](design.md) |

The implementation is `sql/pgtenant.sql`. If the SQL public API changes, the
same PR updates `docs/reference.md` and `CHANGELOG.md` `[Unreleased]`.
`scripts/check-docs.sh` enforces that.

Examples in `examples/*.sql` are executable. Their output is committed as
`*.sql.out` (same idea as pgledger and Postgres `pg_regress`). Leakbench
prints live in `bench/results/` (`make record-results`).
