import { Pool } from 'pg';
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
  private pool: Pool;

  constructor(connectionString: string) {
    const needsSsl =
      process.env.DATABASE_SSL === 'true' ||
      connectionString.includes('render.com') ||
      process.env.NODE_ENV === 'production';
    this.pool = new Pool({
      connectionString,
      ssl: needsSsl ? { rejectUnauthorized: false } : undefined,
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

  async close(): Promise<void> {
    this.db.close();
  }
}

export async function createDb(options?: {
  databaseUrl?: string;
  sqlitePath?: string;
}): Promise<DbClient> {
  const url = options?.databaseUrl ?? process.env.DATABASE_URL;
  let client: DbClient;

  if (url) {
    client = new PostgresClient(url);
  } else {
    const sqliteMod = await import('node:sqlite');
    const path = options?.sqlitePath ?? process.env.SQLITE_PATH ?? './roomalert-local.sqlite';
    const rawDb = new sqliteMod.DatabaseSync(path);
    client = new SqliteClient(rawDb);
  }

  for (const ddl of SCHEMA_STATEMENTS) {
    await client.exec(ddl);
  }

  return client;
}
