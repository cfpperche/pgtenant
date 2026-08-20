package recipes

import (
	"context"
	"fmt"

	"github.com/jackc/pgx/v5"
)

// WithTenant begins a transaction, calls tenant.set_context, runs fn, then
// COMMIT. ROLLBACK if fn or set_context fails. SET LOCAL lasts for this
// transaction only (PgBouncer transaction pooling).
func WithTenant(
	ctx context.Context,
	conn *pgx.Conn,
	tenantID, workspaceID, principalID string,
	fn func(tx pgx.Tx) error,
) error {
	tx, err := conn.Begin(ctx)
	if err != nil {
		return err
	}
	defer func() { _ = tx.Rollback(ctx) }()

	if _, err := tx.Exec(ctx,
		`SELECT tenant.set_context($1::uuid, $2::uuid, $3::uuid)`,
		tenantID, workspaceID, principalID,
	); err != nil {
		return fmt.Errorf("tenant.set_context: %w", err)
	}
	if err := fn(tx); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// Usage:
//
//	err := WithTenant(ctx, conn, tenantID, workspaceID, principalID, func(tx pgx.Tx) error {
//	    _, err := tx.Exec(ctx, `INSERT INTO orders (title) VALUES ($1)`, title)
//	    return err
//	})
