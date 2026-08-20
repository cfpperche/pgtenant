// Copy-paste helper for node-postgres (`pg`).
// BEGIN → tenant.set_context → fn → COMMIT. ROLLBACK on error.
// SET LOCAL lasts for this transaction only (PgBouncer transaction pooling).

async function withTenant(client, { tenantId, workspaceId, principalId }, fn) {
  await client.query("BEGIN");
  try {
    await client.query("SELECT tenant.set_context($1::uuid, $2::uuid, $3::uuid)", [
      tenantId,
      workspaceId,
      principalId,
    ]);
    const result = await fn(client);
    await client.query("COMMIT");
    return result;
  } catch (err) {
    await client.query("ROLLBACK");
    throw err;
  }
}

module.exports = { withTenant };

// Usage:
//
//   const { Client } = require("pg");
//   const client = new Client({ connectionString: process.env.DATABASE_URL });
//   await client.connect();
//   await withTenant(
//     client,
//     { tenantId, workspaceId, principalId },
//     async (c) => {
//       await c.query("INSERT INTO orders (title) VALUES ($1)", ["first order"]);
//     },
//   );
