import pg from 'pg';
import type { PoolConfig } from 'pg';
import type { DatabaseSync as SqliteDatabaseSync } from 'node:sqlite';

export interface DbClient {
  readonly dialect: 'postgres' | 'sqlite';
  query<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params?: unknown[],
  ): Promise<T[]>;
  queryOne<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params?: unknown[],
  ): Promise<T | null>;
  exec(sql: string): Promise<void>;
  /** Column names of a table (used by additive migrations). */
  columns(table: string): Promise<string[]>;
  close(): Promise<void>;
}

const SCHEMA_STATEMENTS = [
  `CREATE TABLE IF NOT EXISTS companies (
    id SERIAL PRIMARY KEY,
    name TEXT NOT NULL,
    slug TEXT NOT NULL UNIQUE,
    plan TEXT NOT NULL DEFAULT 'standard',
    created_at TEXT NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS users (
    id SERIAL PRIMARY KEY,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    email TEXT NOT NULL UNIQUE,
    name TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'viewer',
    created_at TEXT NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS devices (
    id SERIAL PRIMARY KEY,
    device_id TEXT NOT NULL UNIQUE,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    name TEXT NOT NULL,
    location TEXT NOT NULL DEFAULT '',
    model TEXT NOT NULL DEFAULT 'roomAlert-6W',
    fw_version TEXT NOT NULL DEFAULT '',
    mac TEXT NOT NULL DEFAULT '',
    api_key_hash TEXT NOT NULL,
    api_key_prefix TEXT NOT NULL DEFAULT '',
    num_sensors INTEGER NOT NULL DEFAULT 6,
    pin_config_json TEXT NOT NULL DEFAULT '{}',
    thresholds_json TEXT NOT NULL DEFAULT '{"min":10,"max":25}',
    relay_state INTEGER NOT NULL DEFAULT 0,
    uptime_secs INTEGER NOT NULL DEFAULT 0,
    last_seen_at TEXT,
    created_at TEXT NOT NULL
  )`,
  `CREATE TABLE IF NOT EXISTS telemetry_logs (
    id SERIAL PRIMARY KEY,
    device_id TEXT NOT NULL,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    timestamp TEXT NOT NULL,
    sensors_json TEXT NOT NULL,
    relay_state INTEGER NOT NULL DEFAULT 0,
    created_at TEXT NOT NULL
  )`,
  `CREATE INDEX IF NOT EXISTS idx_telemetry_device_id ON telemetry_logs (device_id, id)`,
  `CREATE INDEX IF NOT EXISTS idx_telemetry_company_id ON telemetry_logs (company_id, id)`,
  `CREATE TABLE IF NOT EXISTS alerts (
    id SERIAL PRIMARY KEY,
    device_id TEXT NOT NULL,
    company_id INTEGER NOT NULL REFERENCES companies(id) ON DELETE CASCADE,
    port INTEGER NOT NULL,
    zone_name TEXT NOT NULL,
    temp REAL,
    threshold_type TEXT NOT NULL,
    threshold_value REAL,
    acknowledged INTEGER NOT NULL DEFAULT 0,
    acknowledged_at TEXT,
    created_at TEXT NOT NULL
  )`,
  `CREATE INDEX IF NOT EXISTS idx_alerts_company_ack ON alerts (company_id, acknowledged, id)`,
  `CREATE INDEX IF NOT EXISTS idx_alerts_device_open ON alerts (device_id, port, threshold_type, acknowledged)`,
  `CREATE TABLE IF NOT EXISTS firmware_releases (
    id SERIAL PRIMARY KEY,
    version TEXT NOT NULL UNIQUE,
    model_filter TEXT NOT NULL DEFAULT 'all',
    notes TEXT NOT NULL DEFAULT '',
    external_url TEXT,
    binary_data BYTEA,
    md5 TEXT NOT NULL,
    size_bytes INTEGER NOT NULL DEFAULT 0,
    is_active INTEGER NOT NULL DEFAULT 1,
    created_at TEXT NOT NULL
  )`,
];

/**
 * Additive, idempotent column migrations for databases created by older
 * releases. CREATE TABLE IF NOT EXISTS never alters an existing table, so new
 * columns are appended here (both dialects support ALTER TABLE ... ADD COLUMN).
 */
const COLUMN_MIGRATIONS: Array<{ table: string; column: string; ddl: string }> = [
  { table: 'companies', column: 'offline_alert_minutes', ddl: 'INTEGER NOT NULL DEFAULT 15' },
  { table: 'devices', column: 'last_sensors_json', ddl: 'TEXT' },
  { table: 'devices', column: 'last_reading_at', ddl: 'TEXT' },
  { table: 'devices', column: 'rssi', ddl: 'INTEGER' },
  { table: 'devices', column: 'last_ip', ddl: "TEXT NOT NULL DEFAULT ''" },
  { table: 'alerts', column: 'resolved_at', ddl: 'TEXT' },
];

const POST_MIGRATION_STATEMENTS = [
  `CREATE INDEX IF NOT EXISTS idx_telemetry_device_created ON telemetry_logs (device_id, created_at)`,
  `CREATE INDEX IF NOT EXISTS idx_telemetry_created ON telemetry_logs (created_at)`,
];

/**
 * Decide whether to use TLS for a Postgres URL.
 *  - DATABASE_SSL=true|require / false|disable always wins.
 *  - sslmode=disable in the URL disables it; any other sslmode enables it.
 *  - Render *external* hostnames (*.render.com) need TLS.
 *  - Localhost and Render *internal* hostnames (dpg-xxxx-a, no dots) work
 *    without it; everything else defaults to TLS in production.
 * createDb() also retries with the opposite setting if the server says the
 * first choice is unsupported, so a wrong guess never takes the service down.
 */
export function resolvePgSsl(connectionString: string, env: NodeJS.ProcessEnv = process.env): boolean {
  const flag = (env.DATABASE_SSL || '').trim().toLowerCase();
  if (['true', '1', 'require', 'on'].includes(flag)) return true;
  if (['false', '0', 'disable', 'off'].includes(flag)) return false;
  let host = '';
  let sslmode = '';
  try {
    const u = new URL(connectionString);
    host = u.hostname;
    sslmode = (u.searchParams.get('sslmode') || '').toLowerCase();
  } catch {
    /* not a URL — fall through */
  }
  if (sslmode) return sslmode !== 'disable';
  if (host === 'localhost' || host === '127.0.0.1' || host === '::1') return false;
  if (host.endsWith('.render.com')) return true;
  if (host && !host.includes('.')) return false; // Render private network host
  return env.NODE_ENV === 'production';
}

function stripSslMode(connectionString: string): string {
  // pg >= 8 maps sslmode=require to full verification, which rejects Render's
  // certificates; we pass an explicit ssl object instead.
  try {
    const u = new URL(connectionString);
    u.searchParams.delete('sslmode');
    return u.toString();
  } catch {
    return connectionString;
  }
}

function adaptSqlForSqlite(sql: string): string {
  return sql
    .replace(/\bSERIAL PRIMARY KEY\b/g, 'INTEGER PRIMARY KEY AUTOINCREMENT')
    .replace(/\bBYTEA\b/g, 'BLOB')
    .replace(/\$\d+/g, '?');
}

function normalizeSqliteParams(params: unknown[]): (string | number | Uint8Array | null)[] {
  return params.map((p) => {
    if (p === undefined || p === null) return null;
    if (typeof p === 'boolean') return p ? 1 : 0;
    if (Buffer.isBuffer(p)) return new Uint8Array(p);
    if (p instanceof Uint8Array) return p;
    if (typeof p === 'number' || typeof p === 'string') return p;
    return String(p);
  });
}

class PostgresClient implements DbClient {
  readonly dialect = 'postgres' as const;
  private pool: pg.Pool;

  constructor(connectionString: string, useSsl: boolean) {
    const config: PoolConfig = {
      connectionString: stripSslMode(connectionString),
      ssl: useSsl ? { rejectUnauthorized: false } : false,
      // Render's free Postgres allows ~97 connections; keep headroom for
      // redeploy overlap (old + new instance briefly run side by side).
      max: Math.max(2, parseInt(process.env.PG_POOL_MAX || '10', 10) || 10),
      idleTimeoutMillis: 30_000,
      connectionTimeoutMillis: 10_000,
      keepAlive: true,
    };
    this.pool = new pg.Pool(config);
    // An idle client can be dropped by the server (restart / failover). Without
    // this listener the 'error' event would crash the whole Node process.
    this.pool.on('error', (err) => {
      console.error('[db] idle Postgres client error (will reconnect):', err.message);
    });
  }

  async query<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params: unknown[] = [],
  ): Promise<T[]> {
    const res = await this.pool.query(sql, params);
    return res.rows as T[];
  }

  async queryOne<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params: unknown[] = [],
  ): Promise<T | null> {
    const rows = await this.query<T>(sql, params);
    return rows[0] ?? null;
  }

  async exec(sql: string): Promise<void> {
    await this.pool.query(sql);
  }

  async columns(table: string): Promise<string[]> {
    const rows = await this.query<{ column_name: string }>(
      'SELECT column_name FROM information_schema.columns WHERE table_name = $1',
      [table],
    );
    return rows.map((r) => r.column_name);
  }

  async close(): Promise<void> {
    await this.pool.end();
  }
}

class SqliteClient implements DbClient {
  readonly dialect = 'sqlite' as const;
  private db: SqliteDatabaseSync;

  constructor(db: SqliteDatabaseSync) {
    this.db = db;
    this.db.exec('PRAGMA foreign_keys = ON;');
  }

  async query<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params: unknown[] = [],
  ): Promise<T[]> {
    const adapted = adaptSqlForSqlite(sql);
    const stmt = this.db.prepare(adapted);
    const bound = normalizeSqliteParams(params);
    if (/^\s*(SELECT|WITH)\b/i.test(adapted) || /\bRETURNING\b/i.test(adapted)) {
      const rows = stmt.all(...bound) as Record<string, unknown>[];
      return rows.map((row) => ({ ...row })) as T[];
    }
    stmt.run(...bound);
    return [];
  }

  async queryOne<T extends Record<string, unknown> = Record<string, unknown>>(
    sql: string,
    params: unknown[] = [],
  ): Promise<T | null> {
    const rows = await this.query<T>(sql, params);
    return rows[0] ?? null;
  }

  async exec(sql: string): Promise<void> {
    this.db.exec(adaptSqlForSqlite(sql));
  }

  async columns(table: string): Promise<string[]> {
    if (!/^[a-z_]+$/.test(table)) throw new Error('invalid table name');
    const rows = this.db.prepare(`PRAGMA table_info(${table})`).all() as Array<{ name: string }>;
    return rows.map((r) => String(r.name));
  }

  async close(): Promise<void> {
    this.db.close();
  }
}

async function connectPostgres(url: string): Promise<DbClient> {
  const preferred = resolvePgSsl(url);
  let client = new PostgresClient(url, preferred);
  try {
    await client.query('SELECT 1');
    return client;
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    // Wrong TLS guess: retry once with the opposite setting.
    const sslUnsupported = /does not support SSL/i.test(msg);
    const sslRequired = /SSL\/TLS required|no encryption|pg_hba\.conf.*(SSL off|no encryption)/i.test(msg);
    if ((preferred && sslUnsupported) || (!preferred && sslRequired)) {
      console.warn(`[db] Postgres TLS=${preferred} rejected (${msg}); retrying with TLS=${!preferred}`);
      await client.close().catch(() => undefined);
      client = new PostgresClient(url, !preferred);
      await client.query('SELECT 1');
      return client;
    }
    await client.close().catch(() => undefined);
    throw err;
  }
}

export async function migrate(client: DbClient): Promise<void> {
  for (const ddl of SCHEMA_STATEMENTS) {
    await client.exec(ddl);
  }
  const cache = new Map<string, string[]>();
  for (const m of COLUMN_MIGRATIONS) {
    if (!cache.has(m.table)) cache.set(m.table, await client.columns(m.table));
    if (!cache.get(m.table)!.includes(m.column)) {
      await client.exec(`ALTER TABLE ${m.table} ADD COLUMN ${m.column} ${m.ddl}`);
      cache.get(m.table)!.push(m.column);
    }
  }
  for (const ddl of POST_MIGRATION_STATEMENTS) {
    await client.exec(ddl);
  }
}

export async function createDb(options?: {
  databaseUrl?: string;
  sqlitePath?: string;
}): Promise<DbClient> {
  const url = options?.databaseUrl ?? process.env.DATABASE_URL;
  let client: DbClient;

  if (url) {
    client = await connectPostgres(url);
  } else {
    const sqliteMod = await import('node:sqlite');
    const path = options?.sqlitePath ?? process.env.SQLITE_PATH ?? './roomalert-local.sqlite';
    const rawDb = new sqliteMod.DatabaseSync(path);
    client = new SqliteClient(rawDb);
  }

  await migrate(client);
  return client;
}
