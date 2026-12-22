import { createDb, type DbClient } from '../src/db.js';

/**
 * In-memory SQLite by default. Set TEST_DATABASE_URL to a *disposable* Postgres
 * database to run the same suite against the production dialect (all data in it
 * is wiped): TEST_DATABASE_URL=postgres://... npx vitest run --no-file-parallelism
 */
export async function createTestDb(): Promise<DbClient> {
  const databaseUrl = process.env.TEST_DATABASE_URL;
  if (!databaseUrl) return createDb({ sqlitePath: ':memory:' });
  const db = await createDb({ databaseUrl });
  await db.query('TRUNCATE alerts, telemetry_logs, firmware_releases, devices, users, companies RESTART IDENTITY CASCADE');
  return db;
}
