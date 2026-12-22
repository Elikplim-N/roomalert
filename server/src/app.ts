import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import express from 'express';
import cors from 'cors';
import helmet from 'helmet';
import multer from 'multer';
import type { DbClient } from './db.js';
import {
  createRateLimiter,
  deviceKeyMatches,
  generateDeviceKey,
  hashDeviceKey,
  hashPassword,
  requireAuth as verifyJwt,
  requireRole,
  signToken,
  verifyPassword,
  type AuthedRequest,
  type UserRole,
} from './auth.js';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const PUBLIC_DIR = path.resolve(__dirname, '..', 'public');

const MAX_PORTS = 6;
const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 500;
const ONLINE_WINDOW_MS = 5 * 60 * 1000; // 5 minutes
const DEFAULT_OFFLINE_ALERT_MINUTES = 15;
const EXPORT_MAX_ROWS = 50_000;
/** Hysteresis: an alert only "recovers" once the reading is this far back inside the band. */
const RECOVERY_MARGIN_C = 0.5;
const DEVICE_ID_RE = /^[A-Za-z0-9._:-]{3,64}$/;
const SEMVER_RE = /^v?\d+\.\d+\.\d+([-+][0-9A-Za-z.-]+)?$/;

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 4 * 1024 * 1024 }, // 4 MB ESP32 firmware limit
});

/** Thrown inside handlers to produce a clean JSON error response. */
class HttpError extends Error {
  constructor(
    readonly status: number,
    message: string,
  ) {
    super(message);
  }
}

function parseDateParam(raw: unknown, name: string): string | null {
  if (raw === undefined || raw === null || raw === '') return null;
  const ms = Date.parse(String(raw));
  if (Number.isNaN(ms)) throw new HttpError(400, `${name} must be an ISO date (e.g. 2026-01-31 or 2026-01-31T12:00:00Z)`);
  return new Date(ms).toISOString();
}

function csvCell(v: unknown): string {
  if (v === null || v === undefined) return '';
  let s = String(v);
  // Neutralise spreadsheet formula injection from device-supplied zone names.
  if (/^[=+\-@\t\r]/.test(s) && Number.isNaN(Number(s))) s = `'${s}`;
  return /[",\n\r]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
}

function finiteOr(v: unknown, fallback: number): number {
  const n = Number(v);
  return v !== null && v !== undefined && v !== '' && Number.isFinite(n) ? n : fallback;
}

function validThresholds(t: unknown): { min: number; max: number } {
  const o = (t ?? {}) as { min?: unknown; max?: unknown };
  const min = Number(o.min);
  const max = Number(o.max);
  if (o.min === null || o.max === null || !Number.isFinite(min) || !Number.isFinite(max) || min >= max) {
    throw new HttpError(400, 'thresholds must be { min, max } numbers with min < max');
  }
  return { min, max };
}

function clientIp(req: express.Request): string {
  return req.ip || req.socket.remoteAddress || 'unknown';
}

/**
 * Raise "device offline" alerts for devices whose last upload is older than
 * their company's offline_alert_minutes (0 disables), and is exported so tests
 * (and index.ts' interval timer) can run it deterministically.
 */
export async function runOfflineWatchdog(db: DbClient, now: Date = new Date()): Promise<number> {
  const rows = await db.query<{
    device_id: string;
    company_id: number;
    name: string;
    last_seen_at: string | null;
    offline_alert_minutes: number | null;
  }>(
    `SELECT d.device_id, d.company_id, d.name, d.last_seen_at, c.offline_alert_minutes
     FROM devices d JOIN companies c ON c.id = d.company_id
     WHERE d.last_seen_at IS NOT NULL`,
  );
  let raised = 0;
  for (const d of rows) {
    const minutes = Number(d.offline_alert_minutes ?? DEFAULT_OFFLINE_ALERT_MINUTES);
    if (!minutes || minutes <= 0) continue;
    const lastSeen = Date.parse(String(d.last_seen_at));
    if (Number.isNaN(lastSeen) || now.getTime() - lastSeen < minutes * 60_000) continue;
    const open = await db.queryOne(
      `SELECT id FROM alerts WHERE device_id = $1 AND threshold_type = 'offline'
       AND resolved_at IS NULL LIMIT 1`,
      [d.device_id],
    );
    if (open) continue;
    await db.query(
      `INSERT INTO alerts (device_id, company_id, port, zone_name, temp, threshold_type, threshold_value, created_at)
       VALUES ($1, $2, 0, $3, NULL, 'offline', $4, $5)`,
      [d.device_id, d.company_id, `${d.name} stopped reporting`, minutes, now.toISOString()],
    );
    raised += 1;
  }
  return raised;
}

/** Delete telemetry older than `days` (keeps Render Postgres within its storage plan). */
export async function purgeOldTelemetry(db: DbClient, days: number, now: Date = new Date()): Promise<void> {
  if (!Number.isFinite(days) || days <= 0) return;
  const cutoff = new Date(now.getTime() - days * 86_400_000).toISOString();
  await db.query('DELETE FROM telemetry_logs WHERE created_at < $1', [cutoff]);
}

interface IncomingSensor {
  port?: number;
  name?: string;
  temp?: number | null;
  conn?: boolean;
}

interface NormalizedSensor {
  port: number;
  name: string;
  temp: number | null;
  conn: boolean;
}

function slugify(name: string): string {
  return (
    name
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, '-')
      .replace(/^-|-$/g, '') || `company-${Date.now()}`
  );
}

function compareVersions(a: string, b: string): number {
  const clean = (v: string) =>
    v
      .trim()
      .replace(/^v/i, '')
      .split('.')
      .map((n) => parseInt(n, 10) || 0);
  const pa = clean(a);
  const pb = clean(b);
  for (let i = 0; i < 3; i++) {
    const va = pa[i] ?? 0;
    const vb = pb[i] ?? 0;
    if (va !== vb) return va < vb ? -1 : 1;
  }
  return 0;
}

function safeJsonParse<T>(raw: unknown, fallback: T): T {
  if (typeof raw !== 'string') return fallback;
  try {
    return JSON.parse(raw) as T;
  } catch {
    return fallback;
  }
}

function getBaseUrl(req: express.Request): string {
  const configured = process.env.PUBLIC_BASE_URL?.trim();
  if (configured) return configured.replace(/\/+$/, '');
  const proto = (req.headers['x-forwarded-proto'] as string)?.split(',')[0]?.trim() || req.protocol;
  const host = (req.headers['x-forwarded-host'] as string)?.split(',')[0]?.trim() || req.get('host');
  return `${proto}://${host}`;
}

export function createApp(db: DbClient) {
  const app = express();
  const loginLimiter = createRateLimiter(10, 15 * 60 * 1000); // 10 attempts / 15 min per IP+email
  const setupLimiter = createRateLimiter(20, 15 * 60 * 1000);

  async function assertCompanyExists(companyId: number): Promise<void> {
    if (!Number.isFinite(companyId)) throw new HttpError(400, 'Invalid companyId');
    const c = await db.queryOne('SELECT id FROM companies WHERE id = $1', [companyId]);
    if (!c) throw new HttpError(400, `Company ${companyId} does not exist`);
  }

  // Valid JWT *and* the account still exists. Role/company come from the database,
  // so removing or demoting a user takes effect at once, not when the token expires.
  const requireAuth = (req: AuthedRequest, res: express.Response, next: express.NextFunction): void => {
    verifyJwt(req, res, () => {
      db.queryOne<{ role: UserRole; company_id: number }>('SELECT role, company_id FROM users WHERE id = $1', [
        req.user!.userId,
      ])
        .then((row) => {
          if (!row) {
            res.status(401).json({ error: 'Account no longer exists' });
            return;
          }
          req.user = { ...req.user!, role: row.role, companyId: Number(row.company_id) };
          next();
        })
        .catch(next);
    });
  };

  app.set('trust proxy', 1);

  app.use(
    helmet({
      contentSecurityPolicy: false,
    }),
  );
  app.use(cors());
  app.use(express.json({ limit: '1mb' }));

  // -------------------------------------------------------------------------
  // Health Check (used by Render)
  // -------------------------------------------------------------------------
  app.get('/health', async (_req, res) => {
    try {
      await db.query('SELECT 1 AS ok');
      res.json({ status: 'ok', service: 'roomalert-cloud', dialect: db.dialect });
    } catch (err) {
      res.status(500).json({ status: 'error', message: String(err) });
    }
  });

  // -------------------------------------------------------------------------
  // Auth & First-Time Setup
  // -------------------------------------------------------------------------
  app.get('/api/auth/status', async (_req, res) => {
    const row = await db.queryOne<{ cnt: number | string }>('SELECT COUNT(*) AS cnt FROM users');
    const count = Number(row?.cnt ?? 0);
    res.json({ needsSetup: count === 0 });
  });

  app.post('/api/auth/setup', async (req, res) => {
    const wait = setupLimiter.hit(clientIp(req));
    if (wait > 0) {
      res.setHeader('Retry-After', String(wait));
      res.status(429).json({ error: `Too many attempts. Try again in ${wait}s.` });
      return;
    }
    const row = await db.queryOne<{ cnt: number | string }>('SELECT COUNT(*) AS cnt FROM users');
    if (Number(row?.cnt ?? 0) > 0) {
      res.status(409).json({ error: 'System is already initialized. Please sign in.' });
      return;
    }
    const { companyName, name, email, password } = req.body ?? {};
    if (!companyName || !name || !email || !password || String(password).length < 8) {
      res.status(400).json({
        error: 'companyName, name, email, and password (min 8 chars) are required.',
      });
      return;
    }

    const now = new Date().toISOString();
    const company = await db.queryOne<{ id: number }>(
      'INSERT INTO companies (name, slug, plan, created_at) VALUES ($1, $2, $3, $4) RETURNING id',
      [String(companyName).trim(), slugify(String(companyName)), 'enterprise', now],
    );
    const companyId = Number(company!.id);

    const user = await db.queryOne<{ id: number }>(
      'INSERT INTO users (company_id, email, name, password_hash, role, created_at) VALUES ($1, $2, $3, $4, $5, $6) RETURNING id',
      [
        companyId,
        String(email).trim().toLowerCase(),
        String(name).trim(),
        hashPassword(String(password)),
        'superadmin',
        now,
      ],
    );

    const payload = {
      userId: Number(user!.id),
      companyId,
      email: String(email).trim().toLowerCase(),
      name: String(name).trim(),
      role: 'superadmin' as UserRole,
    };
    const token = signToken(payload);
    res.status(201).json({ token, user: payload });
  });

  app.post('/api/auth/login', async (req, res) => {
    const { email, password } = req.body ?? {};
    if (!email || !password) {
      res.status(400).json({ error: 'Email and password are required' });
      return;
    }
    const limitKey = `${clientIp(req)}|${String(email).trim().toLowerCase()}`;
    const wait = loginLimiter.hit(limitKey);
    if (wait > 0) {
      res.setHeader('Retry-After', String(wait));
      res.status(429).json({ error: `Too many sign-in attempts. Try again in ${Math.ceil(wait / 60)} min.` });
      return;
    }
    const user = await db.queryOne<{
      id: number;
      company_id: number;
      email: string;
      name: string;
      password_hash: string;
      role: UserRole;
    }>('SELECT * FROM users WHERE email = $1', [String(email).trim().toLowerCase()]);

    if (!user || !verifyPassword(String(password), user.password_hash)) {
      res.status(401).json({ error: 'Invalid email or password' });
      return;
    }

    loginLimiter.reset(limitKey);
    const company = await db.queryOne<{ name: string; slug: string }>(
      'SELECT name, slug FROM companies WHERE id = $1',
      [user.company_id],
    );

    const payload = {
      userId: Number(user.id),
      companyId: Number(user.company_id),
      email: user.email,
      name: user.name,
      role: user.role,
    };
    const token = signToken(payload);
    res.json({
      token,
      user: { ...payload, companyName: company?.name ?? '' },
    });
  });

  app.get('/api/auth/me', requireAuth, async (req: AuthedRequest, res) => {
    // Re-read the user so deleted accounts / role changes take effect before the JWT expires.
    const row = await db.queryOne<{ id: number; role: UserRole; name: string }>(
      'SELECT id, role, name FROM users WHERE id = $1',
      [req.user!.userId],
    );
    if (!row) {
      res.status(401).json({ error: 'Account no longer exists' });
      return;
    }
    const company = await db.queryOne<{ id: number; name: string; slug: string; plan: string; offline_alert_minutes: number }>(
      'SELECT id, name, slug, plan, offline_alert_minutes FROM companies WHERE id = $1',
      [req.user!.companyId],
    );
    res.json({ user: { ...req.user, role: row.role, name: row.name }, company });
  });

  app.post('/api/auth/password', requireAuth, async (req: AuthedRequest, res) => {
    const { currentPassword, newPassword } = req.body ?? {};
    if (!currentPassword || !newPassword || String(newPassword).length < 8) {
      res.status(400).json({ error: 'currentPassword and newPassword (min 8 chars) are required' });
      return;
    }
    const user = await db.queryOne<{ password_hash: string }>('SELECT password_hash FROM users WHERE id = $1', [
      req.user!.userId,
    ]);
    if (!user || !verifyPassword(String(currentPassword), user.password_hash)) {
      // 403, not 401: clients treat 401 as "session expired" and would sign the user out.
      res.status(403).json({ error: 'Current password is incorrect' });
      return;
    }
    await db.query('UPDATE users SET password_hash = $1 WHERE id = $2', [
      hashPassword(String(newPassword)),
      req.user!.userId,
    ]);
    res.json({ success: true });
  });

  // -------------------------------------------------------------------------
  // Companies & Users (Multi-tenant management)
  // -------------------------------------------------------------------------
  app.get('/api/companies', requireAuth, async (req: AuthedRequest, res) => {
    const isSuper = req.user!.role === 'superadmin';
    const companies = isSuper
      ? await db.query(
          `SELECT c.id, c.name, c.slug, c.plan, c.created_at, c.offline_alert_minutes,
                  (SELECT COUNT(*) FROM devices d WHERE d.company_id = c.id) AS device_count,
                  (SELECT COUNT(*) FROM users u WHERE u.company_id = c.id) AS user_count
           FROM companies c ORDER BY c.id ASC`,
        )
      : await db.query(
          `SELECT c.id, c.name, c.slug, c.plan, c.created_at, c.offline_alert_minutes,
                  (SELECT COUNT(*) FROM devices d WHERE d.company_id = c.id) AS device_count,
                  (SELECT COUNT(*) FROM users u WHERE u.company_id = c.id) AS user_count
           FROM companies c WHERE c.id = $1`,
          [req.user!.companyId],
        );
    res.json({ companies });
  });

  app.post('/api/companies', requireAuth, requireRole('superadmin'), async (req: AuthedRequest, res) => {
    const { name, plan } = req.body ?? {};
    if (!name || !String(name).trim()) {
      res.status(400).json({ error: 'Company name is required' });
      return;
    }
    const cleanName = String(name).trim();
    const slug = slugify(cleanName);
    const existing = await db.queryOne('SELECT id FROM companies WHERE slug = $1', [slug]);
    if (existing) {
      res.status(409).json({ error: 'A company with that name already exists' });
      return;
    }
    const now = new Date().toISOString();
    const inserted = await db.queryOne<{ id: number }>(
      'INSERT INTO companies (name, slug, plan, created_at) VALUES ($1, $2, $3, $4) RETURNING id',
      [cleanName, slug, String(plan || 'standard'), now],
    );
    res.status(201).json({
      company: {
        id: Number(inserted!.id),
        name: cleanName,
        slug,
        plan: String(plan || 'standard'),
        created_at: now,
      },
    });
  });

  app.patch('/api/companies/:id', requireAuth, requireRole('superadmin', 'company_admin'), async (req: AuthedRequest, res) => {
    const id = parseInt(String(req.params.id), 10);
    if (req.user!.role !== 'superadmin' && id !== req.user!.companyId) {
      res.status(403).json({ error: 'Cannot modify another company' });
      return;
    }
    await assertCompanyExists(id);
    const { name, plan, offlineAlertMinutes } = req.body ?? {};
    const updates: string[] = [];
    const params: unknown[] = [];
    const add = (col: string, val: unknown) => {
      params.push(val);
      updates.push(`${col} = $${params.length}`);
    };
    if (name !== undefined) {
      if (!String(name).trim()) throw new HttpError(400, 'Company name cannot be empty');
      add('name', String(name).trim());
    }
    if (plan !== undefined && req.user!.role === 'superadmin') add('plan', String(plan));
    if (offlineAlertMinutes !== undefined) {
      const m = parseInt(String(offlineAlertMinutes), 10);
      if (!Number.isFinite(m) || m < 0 || m > 7 * 24 * 60) {
        throw new HttpError(400, 'offlineAlertMinutes must be 0 (off) to 10080');
      }
      add('offline_alert_minutes', m);
    }
    if (updates.length) {
      params.push(id);
      await db.query(`UPDATE companies SET ${updates.join(', ')} WHERE id = $${params.length}`, params);
    }
    res.json({ success: true });
  });

  app.delete('/api/users/:id', requireAuth, requireRole('superadmin', 'company_admin'), async (req: AuthedRequest, res) => {
    const id = parseInt(String(req.params.id), 10);
    if (id === req.user!.userId) {
      res.status(400).json({ error: 'You cannot delete your own account' });
      return;
    }
    const target = await db.queryOne<{ company_id: number; role: UserRole }>(
      'SELECT company_id, role FROM users WHERE id = $1',
      [id],
    );
    if (!target) {
      res.status(404).json({ error: 'User not found' });
      return;
    }
    if (req.user!.role !== 'superadmin' && (Number(target.company_id) !== req.user!.companyId || target.role === 'superadmin')) {
      res.status(403).json({ error: 'Access denied' });
      return;
    }
    await db.query('DELETE FROM users WHERE id = $1', [id]);
    res.json({ success: true });
  });

  app.get('/api/users', requireAuth, requireRole('superadmin', 'company_admin'), async (req: AuthedRequest, res) => {
    const isSuper = req.user!.role === 'superadmin';
    const users = isSuper
      ? await db.query(
          `SELECT u.id, u.company_id, c.name AS company_name, u.email, u.name, u.role, u.created_at
           FROM users u JOIN companies c ON c.id = u.company_id ORDER BY u.id ASC`,
        )
      : await db.query(
          `SELECT u.id, u.company_id, c.name AS company_name, u.email, u.name, u.role, u.created_at
           FROM users u JOIN companies c ON c.id = u.company_id WHERE u.company_id = $1 ORDER BY u.id ASC`,
          [req.user!.companyId],
        );
    res.json({ users });
  });

  app.post(
    '/api/companies/:companyId/users',
    requireAuth,
    requireRole('superadmin', 'company_admin'),
    async (req: AuthedRequest, res) => {
      const targetCompanyId = parseInt(String(req.params.companyId), 10);
      if (!Number.isFinite(targetCompanyId)) {
        res.status(400).json({ error: 'Invalid companyId' });
        return;
      }
      if (req.user!.role !== 'superadmin' && targetCompanyId !== req.user!.companyId) {
        res.status(403).json({ error: 'Cannot add users to another company' });
        return;
      }
      const { email, name, password, role } = req.body ?? {};
      if (!email || !name || !password || String(password).length < 8) {
        res.status(400).json({ error: 'email, name, and password (min 8 chars) are required' });
        return;
      }
      await assertCompanyExists(targetCompanyId);
      const allowedRoles: UserRole[] =
        req.user!.role === 'superadmin'
          ? ['superadmin', 'company_admin', 'viewer']
          : ['company_admin', 'viewer'];
      const targetRole: UserRole = allowedRoles.includes(role) ? role : 'viewer';

      const cleanEmail = String(email).trim().toLowerCase();
      const exists = await db.queryOne('SELECT id FROM users WHERE email = $1', [cleanEmail]);
      if (exists) {
        res.status(409).json({ error: 'A user with that email already exists' });
        return;
      }
      const now = new Date().toISOString();
      const created = await db.queryOne<{ id: number }>(
        'INSERT INTO users (company_id, email, name, password_hash, role, created_at) VALUES ($1, $2, $3, $4, $5, $6) RETURNING id',
        [targetCompanyId, cleanEmail, String(name).trim(), hashPassword(String(password)), targetRole, now],
      );
      res.status(201).json({
        user: {
          id: Number(created!.id),
          companyId: targetCompanyId,
          email: cleanEmail,
          name: String(name).trim(),
          role: targetRole,
          created_at: now,
        },
      });
    },
  );

  // -------------------------------------------------------------------------
  // Devices (Company-scoped fleet management)
  // -------------------------------------------------------------------------
  app.get('/api/devices', requireAuth, async (req: AuthedRequest, res) => {
    const isSuper = req.user!.role === 'superadmin';
    const companyFilter = req.query.companyId ? parseInt(String(req.query.companyId), 10) : null;

    const rows =
      isSuper && !companyFilter
        ? await db.query(
            `SELECT d.*, c.name AS company_name, c.offline_alert_minutes
             FROM devices d JOIN companies c ON c.id = d.company_id
             ORDER BY d.id DESC`,
          )
        : await db.query(
            `SELECT d.*, c.name AS company_name, c.offline_alert_minutes
             FROM devices d JOIN companies c ON c.id = d.company_id
             WHERE d.company_id = $1
             ORDER BY d.id DESC`,
            [isSuper && companyFilter ? companyFilter : req.user!.companyId],
          );

    const nowMs = Date.now();
    const devices = await Promise.all(
      rows.map(async (d) => {
        // v1.3+: the latest reading is cached on the device row at ingest time
        // (avoids one query per device); older rows fall back to telemetry_logs.
        const latest = d.last_sensors_json
          ? { timestamp: String(d.last_reading_at ?? d.last_seen_at ?? ''), sensors_json: String(d.last_sensors_json) }
          : await db.queryOne<{ timestamp: string; sensors_json: string }>(
              'SELECT timestamp, sensors_json FROM telemetry_logs WHERE device_id = $1 AND company_id = $2 ORDER BY id DESC LIMIT 1',
              [d.device_id, d.company_id],
            );
        const lastSeenMs = d.last_seen_at ? Date.parse(String(d.last_seen_at)) : 0;
        const online = lastSeenMs > 0 && nowMs - lastSeenMs < ONLINE_WINDOW_MS;
        return {
          id: Number(d.id),
          deviceId: String(d.device_id),
          companyId: Number(d.company_id),
          companyName: String(d.company_name ?? ''),
          name: String(d.name),
          location: String(d.location ?? ''),
          model: String(d.model ?? ''),
          fwVersion: String(d.fw_version ?? ''),
          mac: String(d.mac ?? ''),
          apiKeyPrefix: String(d.api_key_prefix ?? ''),
          numSensors: Number(d.num_sensors ?? 6),
          pinConfig: safeJsonParse(d.pin_config_json, {}),
          thresholds: safeJsonParse(d.thresholds_json, { min: 10, max: 25 }),
          relayState: Number(d.relay_state) === 1,
          uptimeSecs: Number(d.uptime_secs ?? 0),
          lastSeenAt: d.last_seen_at ? String(d.last_seen_at) : null,
          online,
          offlineAlertMinutes: Number(d.offline_alert_minutes ?? DEFAULT_OFFLINE_ALERT_MINUTES),
          rssi: d.rssi === null || d.rssi === undefined ? null : Number(d.rssi),
          lastIp: String(d.last_ip ?? ''),
          latestReading: latest
            ? {
                timestamp: latest.timestamp,
                sensors: safeJsonParse<NormalizedSensor[]>(latest.sensors_json, []),
              }
            : null,
        };
      }),
    );

    res.json({ devices });
  });

  app.post(
    '/api/devices',
    requireAuth,
    requireRole('superadmin', 'company_admin'),
    async (req: AuthedRequest, res) => {
      const { deviceId, name, location, model, companyId, numSensors, pinConfig, thresholds } =
        req.body ?? {};
      const cleanId = String(deviceId || '').trim();
      if (!DEVICE_ID_RE.test(cleanId)) {
        res.status(400).json({
          error: 'deviceId is required: 3-64 letters, digits, ".", "_", ":" or "-" (e.g. roomAlert-A1B2C3)',
        });
        return;
      }
      const targetCompanyId =
        req.user!.role === 'superadmin' && companyId
          ? parseInt(String(companyId), 10)
          : req.user!.companyId;
      await assertCompanyExists(targetCompanyId);

      const exists = await db.queryOne('SELECT id FROM devices WHERE device_id = $1', [cleanId]);
      if (exists) {
        res.status(409).json({ error: `Device ${cleanId} is already registered` });
        return;
      }

      const key = generateDeviceKey();
      const now = new Date().toISOString();
      const sensors = Math.min(Math.max(parseInt(String(numSensors ?? 6), 10) || 6, 1), MAX_PORTS);

      const inserted = await db.queryOne<{ id: number }>(
        `INSERT INTO devices
          (device_id, company_id, name, location, model, api_key_hash, api_key_prefix, num_sensors, pin_config_json, thresholds_json, created_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11)
         RETURNING id`,
        [
          cleanId,
          targetCompanyId,
          String(name || cleanId).trim(),
          String(location || '').trim(),
          String(model || `roomAlert-${sensors}W`),
          key.hash,
          key.prefix,
          sensors,
          JSON.stringify(pinConfig ?? {}),
          JSON.stringify(thresholds === undefined ? { min: 10, max: 25 } : validThresholds(thresholds)),
          now,
        ],
      );

      res.status(201).json({
        device: {
          id: Number(inserted!.id),
          deviceId: cleanId,
          companyId: targetCompanyId,
          name: String(name || cleanId).trim(),
          location: String(location || '').trim(),
          model: String(model || `roomAlert-${sensors}W`),
          numSensors: sensors,
          apiKeyPrefix: key.prefix,
        },
        // One-time plaintext key to save into the ESP32 via the T-Sense app
        deviceKey: key.raw,
        ingestUrl: `${getBaseUrl(req)}/api/telemetry`,
      });
    },
  );

  app.patch(
    '/api/devices/:deviceId',
    requireAuth,
    requireRole('superadmin', 'company_admin'),
    async (req: AuthedRequest, res) => {
      const targetId = String(req.params.deviceId);
      const dev = await db.queryOne<{ id: number; company_id: number }>(
        'SELECT id, company_id FROM devices WHERE device_id = $1',
        [targetId],
      );
      if (!dev) {
        res.status(404).json({ error: 'Device not found' });
        return;
      }
      if (req.user!.role !== 'superadmin' && Number(dev.company_id) !== req.user!.companyId) {
        res.status(403).json({ error: 'Access denied' });
        return;
      }

      const { name, location, model, numSensors, pinConfig, thresholds, companyId } = req.body ?? {};
      const updates: string[] = [];
      const params: unknown[] = [];
      const add = (col: string, val: unknown) => {
        params.push(val);
        updates.push(`${col} = $${params.length}`);
      };

      if (name !== undefined) add('name', String(name).trim());
      if (location !== undefined) add('location', String(location).trim());
      if (model !== undefined) add('model', String(model).trim());
      if (numSensors !== undefined) {
        add('num_sensors', Math.min(Math.max(parseInt(String(numSensors), 10) || 6, 1), MAX_PORTS));
      }
      if (pinConfig !== undefined) add('pin_config_json', JSON.stringify(pinConfig));
      if (thresholds !== undefined) add('thresholds_json', JSON.stringify(validThresholds(thresholds)));
      if (companyId !== undefined && req.user!.role === 'superadmin') {
        const cid = parseInt(String(companyId), 10);
        await assertCompanyExists(cid);
        add('company_id', cid);
      }

      if (updates.length > 0) {
        params.push(targetId);
        await db.query(`UPDATE devices SET ${updates.join(', ')} WHERE device_id = $${params.length}`, params);
      }

      res.json({ success: true });
    },
  );

  app.post(
    '/api/devices/:deviceId/rotate-key',
    requireAuth,
    requireRole('superadmin', 'company_admin'),
    async (req: AuthedRequest, res) => {
      const targetId = String(req.params.deviceId);
      const dev = await db.queryOne<{ id: number; company_id: number }>(
        'SELECT id, company_id FROM devices WHERE device_id = $1',
        [targetId],
      );
      if (!dev) {
        res.status(404).json({ error: 'Device not found' });
        return;
      }
      if (req.user!.role !== 'superadmin' && Number(dev.company_id) !== req.user!.companyId) {
        res.status(403).json({ error: 'Access denied' });
        return;
      }
      const key = generateDeviceKey();
      await db.query(
        'UPDATE devices SET api_key_hash = $1, api_key_prefix = $2 WHERE device_id = $3',
        [key.hash, key.prefix, targetId],
      );
      res.json({
        deviceId: targetId,
        deviceKey: key.raw,
        apiKeyPrefix: key.prefix,
        ingestUrl: `${getBaseUrl(req)}/api/telemetry`,
      });
    },
  );

  app.delete(
    '/api/devices/:deviceId',
    requireAuth,
    requireRole('superadmin', 'company_admin'),
    async (req: AuthedRequest, res) => {
      const targetId = String(req.params.deviceId);
      const dev = await db.queryOne<{ id: number; company_id: number }>(
        'SELECT id, company_id FROM devices WHERE device_id = $1',
        [targetId],
      );
      if (!dev) {
        res.status(404).json({ error: 'Device not found' });
        return;
      }
      if (req.user!.role !== 'superadmin' && Number(dev.company_id) !== req.user!.companyId) {
        res.status(403).json({ error: 'Access denied' });
        return;
      }
      await db.query('DELETE FROM devices WHERE device_id = $1', [targetId]);
      res.json({ success: true });
    },
  );

  // -------------------------------------------------------------------------
  // Telemetry Ingest (ESP32 -> Render Cloud)
  // -------------------------------------------------------------------------
  app.post('/api/telemetry', async (req, res) => {
    const body = req.body ?? {};
    const deviceId = String(body.deviceId || '').trim();
    if (!deviceId) {
      res.status(400).json({ error: 'deviceId is required' });
      return;
    }

    const deviceKey = String(req.headers['x-device-key'] || body.deviceKey || '').trim();
    const allowUnclaimed = process.env.ALLOW_UNCLAIMED_INGEST === 'true';

    let device = await db.queryOne<{
      id: number;
      company_id: number;
      api_key_hash: string;
      thresholds_json: string;
    }>('SELECT id, company_id, api_key_hash, thresholds_json FROM devices WHERE device_id = $1', [
      deviceId,
    ]);

    if (!device) {
      if (!allowUnclaimed) {
        res.status(401).json({ error: 'Unknown device. Register it in the portal first.' });
        return;
      }
      // Auto-register under first company when migration mode is explicitly enabled
      const firstCompany = await db.queryOne<{ id: number }>('SELECT id FROM companies ORDER BY id ASC LIMIT 1');
      if (!firstCompany) {
        res.status(503).json({ error: 'System not initialized yet' });
        return;
      }
      const key = generateDeviceKey();
      const now = new Date().toISOString();
      const inserted = await db.queryOne<{ id: number }>(
        `INSERT INTO devices (device_id, company_id, name, model, api_key_hash, api_key_prefix, created_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7) RETURNING id`,
        [deviceId, firstCompany.id, deviceId, String(body.model || 'roomAlert-6W'), key.hash, key.prefix, now],
      );
      device = {
        id: Number(inserted!.id),
        company_id: Number(firstCompany.id),
        api_key_hash: key.hash,
        thresholds_json: '{"min":10,"max":25}',
      };
    } else if (!allowUnclaimed || deviceKey) {
      // Migration mode (ALLOW_UNCLAIMED_INGEST) tolerates legacy devices that send
      // no key at all, but a key that is present must still be correct.
      if (!deviceKeyMatches(deviceKey, device.api_key_hash)) {
        res.status(401).json({ error: 'Invalid or missing X-Device-Key' });
        return;
      }
    }

    const rawSensors: IncomingSensor[] = Array.isArray(body.sensors) ? body.sensors.slice(0, MAX_PORTS) : [];
    const sensors: NormalizedSensor[] = rawSensors.map((s, idx) => {
      const conn = Boolean(s?.conn);
      const rawTemp = s?.temp;
      const n = Number(rawTemp);
      // DS18B20 range is -55..125 C; anything else is a glitch, not a reading.
      const temp = conn && rawTemp !== null && rawTemp !== undefined && Number.isFinite(n) && n >= -60 && n <= 130 ? n : null;
      const port = Math.trunc(Number(s?.port));
      return {
        port: port >= 1 && port <= MAX_PORTS ? port : idx + 1,
        name: String(s?.name || `Zone ${idx + 1}`).slice(0, 64),
        temp,
        conn: conn && temp !== null,
      };
    });

    const nowDate = new Date();
    const now = nowDate.toISOString();
    // Trust the device clock only when it is sane (RTC/NTP synced, within 24 h).
    const deviceTs = typeof body.timestamp === 'string' ? Date.parse(body.timestamp) : NaN;
    const timestamp =
      Number.isFinite(deviceTs) && Math.abs(deviceTs - nowDate.getTime()) < 24 * 3600 * 1000
        ? new Date(deviceTs).toISOString()
        : now;
    const relayState = body.relay ? 1 : 0;

    await db.query(
      `INSERT INTO telemetry_logs (device_id, company_id, timestamp, sensors_json, relay_state, created_at)
       VALUES ($1, $2, $3, $4, $5, $6)`,
      [deviceId, device.company_id, timestamp, JSON.stringify(sensors), relayState, now],
    );

    // The device's own thresholds win (they drive its LEDs); fall back to the
    // portal-configured ones when absent or nonsensical.
    const stored = safeJsonParse(device.thresholds_json, { min: 10, max: 25 });
    let thresholds = {
      min: finiteOr(body.thresholds?.min, stored.min),
      max: finiteOr(body.thresholds?.max, stored.max),
    };
    if (!(thresholds.min < thresholds.max)) thresholds = stored;

    const uptime = finiteOr(body.uptime, NaN);
    const rssi = finiteOr(body.rssi, NaN);
    await db.query(
      `UPDATE devices
       SET last_seen_at = $1,
           fw_version = COALESCE(NULLIF($2, ''), fw_version),
           model = COALESCE(NULLIF($3, ''), model),
           mac = COALESCE(NULLIF($4, ''), mac),
           relay_state = $5,
           uptime_secs = COALESCE($6, uptime_secs),
           num_sensors = $7,
           thresholds_json = $8,
           last_sensors_json = $9,
           last_reading_at = $10,
           rssi = COALESCE($11, rssi),
           last_ip = COALESCE(NULLIF($12, ''), last_ip)
       WHERE id = $13`,
      [
        now,
        String(body.fw || '').slice(0, 32),
        String(body.model || '').slice(0, 64),
        String(body.mac || '').slice(0, 32),
        relayState,
        Number.isFinite(uptime) ? Math.trunc(uptime) : null,
        sensors.length || 6,
        JSON.stringify(thresholds),
        JSON.stringify(sensors),
        timestamp,
        Number.isFinite(rssi) ? Math.trunc(rssi) : null,
        String(body.ip || '').slice(0, 64),
        device.id,
      ],
    );

    // The device is reporting again: close any open "offline" alert.
    await db.query(
      `UPDATE alerts SET resolved_at = $1
       WHERE device_id = $2 AND threshold_type = 'offline' AND resolved_at IS NULL`,
      [now, deviceId],
    );

    // Evaluate threshold breaches. One open (unresolved) alert per
    // device/port/type — acknowledging it does not re-raise it every upload;
    // it is marked resolved once the reading is back inside the band by
    // RECOVERY_MARGIN_C (hysteresis avoids flapping), and a later excursion
    // then raises a fresh alert.
    for (const s of sensors) {
      if (!s.conn || s.temp === null) continue;
      let breachType: 'high' | 'low' | null = null;
      let breachLimit: number | null = null;
      if (s.temp > thresholds.max) {
        breachType = 'high';
        breachLimit = thresholds.max;
      } else if (s.temp < thresholds.min) {
        breachType = 'low';
        breachLimit = thresholds.min;
      }
      if (breachType) {
        const openAlert = await db.queryOne(
          `SELECT id FROM alerts
           WHERE device_id = $1 AND port = $2 AND threshold_type = $3 AND resolved_at IS NULL
           ORDER BY id DESC LIMIT 1`,
          [deviceId, s.port, breachType],
        );
        if (!openAlert) {
          await db.query(
            `INSERT INTO alerts (device_id, company_id, port, zone_name, temp, threshold_type, threshold_value, created_at)
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8)`,
            [deviceId, device.company_id, s.port, s.name, s.temp, breachType, breachLimit, now],
          );
        }
      }
      if (s.temp <= thresholds.max - RECOVERY_MARGIN_C) {
        await db.query(
          `UPDATE alerts SET resolved_at = $1
           WHERE device_id = $2 AND port = $3 AND threshold_type = 'high' AND resolved_at IS NULL`,
          [now, deviceId, s.port],
        );
      }
      if (s.temp >= thresholds.min + RECOVERY_MARGIN_C) {
        await db.query(
          `UPDATE alerts SET resolved_at = $1
           WHERE device_id = $2 AND port = $3 AND threshold_type = 'low' AND resolved_at IS NULL`,
          [now, deviceId, s.port],
        );
      }
    }

    res.json({ success: true, deviceId, received: sensors.length });
  });

  // -------------------------------------------------------------------------
  // Telemetry Read (App / Portal -> Render Cloud)
  // Matches the shared monorepo contract: { deviceId, count, readings: [...] }
  // -------------------------------------------------------------------------
  /** Company-scope check shared by telemetry read + export. */
  async function assertDeviceAccess(req: AuthedRequest, deviceId: string): Promise<void> {
    if (req.user!.role === 'superadmin') return;
    const owns = await db.queryOne('SELECT id FROM devices WHERE device_id = $1 AND company_id = $2', [
      deviceId,
      req.user!.companyId,
    ]);
    if (!owns) throw new HttpError(403, 'Device does not belong to your company');
  }

  // Optional ?from=&to= (ISO dates, matched against server receive time).
  app.get('/api/telemetry', requireAuth, async (req: AuthedRequest, res) => {
    const deviceId = req.query.deviceId ? String(req.query.deviceId).trim() : null;
    const rawLimit = parseInt(String(req.query.limit ?? ''), 10);
    const limit = Number.isFinite(rawLimit)
      ? Math.min(Math.max(rawLimit, 1), MAX_LIMIT)
      : DEFAULT_LIMIT;
    const from = parseDateParam(req.query.from, 'from');
    const to = parseDateParam(req.query.to, 'to');

    const isSuper = req.user!.role === 'superadmin';
    const clauses: string[] = [];
    const params: unknown[] = [];
    if (deviceId) {
      await assertDeviceAccess(req, deviceId);
      params.push(deviceId);
      clauses.push(`device_id = $${params.length}`);
    }
    // Always scope by the company that recorded the reading: a device ID can be
    // deleted/moved and re-registered elsewhere, and must not carry history along.
    if (!isSuper) {
      params.push(req.user!.companyId);
      clauses.push(`company_id = $${params.length}`);
    }
    if (from) {
      params.push(from);
      clauses.push(`created_at >= $${params.length}`);
    }
    if (to) {
      params.push(to);
      clauses.push(`created_at <= $${params.length}`);
    }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    // ?sample=1 spreads up to `limit` readings evenly over the whole range (for
    // charts) instead of returning only the newest `limit` ones.
    let stride = 1;
    if (req.query.sample === '1') {
      const total = await db.queryOne<{ cnt: number | string }>(`SELECT COUNT(*) AS cnt FROM telemetry_logs ${where}`, params);
      stride = Math.max(1, Math.ceil(Number(total?.cnt ?? 0) / limit));
    }
    params.push(limit);
    const rows =
      stride === 1
        ? await db.query(`SELECT * FROM telemetry_logs ${where} ORDER BY id DESC LIMIT $${params.length}`, params)
        : await db.query(
            `SELECT * FROM (
               SELECT *, ROW_NUMBER() OVER (ORDER BY id DESC) AS rn FROM telemetry_logs ${where}
             ) t WHERE (rn - 1) % ${stride} = 0 ORDER BY id DESC LIMIT $${params.length}`,
            params,
          );

    const readings = rows.map((r) => ({
      id: Number(r.id),
      deviceId: String(r.device_id),
      timestamp: String(r.timestamp),
      createdAt: String(r.created_at),
      relay: Number(r.relay_state) === 1,
      sensors: safeJsonParse<NormalizedSensor[]>(r.sensors_json, []),
    }));

    res.json({ deviceId, count: readings.length, stride, readings });
  });

  // CSV export: GET /api/telemetry/export?deviceId=..&from=..&to=..
  // One row per reading, one column per probe port (named from the latest zone names).
  app.get('/api/telemetry/export', requireAuth, async (req: AuthedRequest, res) => {
    const deviceId = String(req.query.deviceId || '').trim();
    if (!deviceId) throw new HttpError(400, 'deviceId is required');
    await assertDeviceAccess(req, deviceId);
    const from = parseDateParam(req.query.from, 'from');
    const to = parseDateParam(req.query.to, 'to');
    const params: unknown[] = [deviceId];
    let where = 'WHERE device_id = $1';
    if (req.user!.role !== 'superadmin') {
      params.push(req.user!.companyId);
      where += ` AND company_id = $${params.length}`;
    }
    if (from) {
      params.push(from);
      where += ` AND created_at >= $${params.length}`;
    }
    if (to) {
      params.push(to);
      where += ` AND created_at <= $${params.length}`;
    }
    params.push(EXPORT_MAX_ROWS);
    const rows = await db.query<{ timestamp: string; created_at: string; sensors_json: string; relay_state: number }>(
      `SELECT timestamp, created_at, sensors_json, relay_state FROM telemetry_logs ${where}
       ORDER BY id ASC LIMIT $${params.length}`,
      params,
    );
    const parsed = rows.map((r) => ({ ...r, sensors: safeJsonParse<NormalizedSensor[]>(r.sensors_json, []) }));
    const portNames = new Map<number, string>();
    for (const r of parsed) for (const s of r.sensors) portNames.set(s.port, s.name || `Port ${s.port}`);
    const ports = [...portNames.keys()].sort((a, b) => a - b);

    const header = ['timestamp_utc', 'received_utc', ...ports.map((p) => `P${p} ${portNames.get(p)} (C)`), 'relay'];
    const lines = [header.map(csvCell).join(',')];
    for (const r of parsed) {
      const byPort = new Map(r.sensors.map((s) => [s.port, s]));
      lines.push(
        [
          r.timestamp,
          r.created_at,
          ...ports.map((p) => {
            const s = byPort.get(p);
            return s && s.conn && s.temp !== null ? Number(s.temp).toFixed(2) : '';
          }),
          Number(r.relay_state) === 1 ? 'on' : 'off',
        ]
          .map(csvCell)
          .join(','),
      );
    }
    const safeId = deviceId.replace(/[^A-Za-z0-9._-]/g, '_');
    const day = new Date().toISOString().slice(0, 10);
    res.setHeader('Content-Type', 'text/csv; charset=utf-8');
    res.setHeader('Content-Disposition', `attachment; filename="${safeId}_${day}.csv"`);
    if (rows.length >= EXPORT_MAX_ROWS) res.setHeader('X-Export-Truncated', String(EXPORT_MAX_ROWS));
    res.send(`\uFEFF${lines.join('\r\n')}\r\n`); // BOM so Excel opens UTF-8 zone names correctly
  });

  // -------------------------------------------------------------------------
  // Alerts
  // -------------------------------------------------------------------------
  app.get('/api/alerts', requireAuth, async (req: AuthedRequest, res) => {
    const onlyOpen = req.query.unacknowledged === '1' || req.query.unacknowledged === 'true';
    const isSuper = req.user!.role === 'superadmin';

    const clauses: string[] = [];
    const params: unknown[] = [];
    if (!isSuper) {
      params.push(req.user!.companyId);
      clauses.push(`a.company_id = $${params.length}`);
    }
    if (onlyOpen) {
      clauses.push('a.acknowledged = 0');
    }
    const where = clauses.length ? `WHERE ${clauses.join(' AND ')}` : '';
    const alerts = await db.query(
      `SELECT a.*, c.name AS company_name, d.name AS device_name
       FROM alerts a JOIN companies c ON c.id = a.company_id
       LEFT JOIN devices d ON d.device_id = a.device_id
       ${where}
       ORDER BY a.id DESC LIMIT 200`,
      params,
    );
    res.json({ alerts });
  });

  app.post('/api/alerts/:id/ack', requireAuth, async (req: AuthedRequest, res) => {
    const id = parseInt(String(req.params.id), 10);
    if (req.user!.role === 'viewer') {
      res.status(403).json({ error: 'Viewers cannot acknowledge alerts' });
      return;
    }
    const alert = await db.queryOne<{ company_id: number }>('SELECT company_id FROM alerts WHERE id = $1', [id]);
    if (!alert) {
      res.status(404).json({ error: 'Alert not found' });
      return;
    }
    if (req.user!.role !== 'superadmin' && Number(alert.company_id) !== req.user!.companyId) {
      res.status(403).json({ error: 'Access denied' });
      return;
    }
    await db.query('UPDATE alerts SET acknowledged = 1, acknowledged_at = $1 WHERE id = $2', [
      new Date().toISOString(),
      id,
    ]);
    res.json({ success: true });
  });

  // -------------------------------------------------------------------------
  // OTA Firmware Releases & ESP32 Pull-Update Endpoints
  // -------------------------------------------------------------------------
  // Called by ESP32 checkForUpdate():
  //   GET /api/firmware/latest?deviceId=..&model=..&fw=..&mac=..
  //   -> { version, url, md5, notes, sizeBytes }
  app.get('/api/firmware/latest', async (req, res) => {
    const model = String(req.query.model || '').trim().toLowerCase();
    const deviceId = String(req.query.deviceId || '').trim();
    const fw = String(req.query.fw || '').trim();

    // Update last-known fw version if deviceId is registered and key matches
    if (deviceId && fw) {
      const key = String(req.headers['x-device-key'] || '').trim();
      if (key) {
        await db.query(
          'UPDATE devices SET fw_version = $1, last_seen_at = $2 WHERE device_id = $3 AND api_key_hash = $4',
          [fw, new Date().toISOString(), deviceId, hashDeviceKey(key)],
        );
      }
    }

    const releases = await db.query<{
      id: number;
      version: string;
      model_filter: string;
      notes: string;
      external_url: string | null;
      md5: string;
      size_bytes: number;
    }>(
      `SELECT id, version, model_filter, notes, external_url, md5, size_bytes
       FROM firmware_releases WHERE is_active = 1`,
    );

    const matching = releases.filter((r) => {
      const f = r.model_filter.trim().toLowerCase();
      return f === 'all' || f === '*' || (model && f === model);
    });

    if (matching.length === 0) {
      res.status(404).json({ error: 'No active firmware release found' });
      return;
    }

    matching.sort((a, b) => compareVersions(b.version, a.version));
    const latest = matching[0];
    const url = latest.external_url || `${getBaseUrl(req)}/api/firmware/download/${latest.id}`;

    res.json({
      id: Number(latest.id),
      version: latest.version,
      url,
      md5: latest.md5,
      notes: latest.notes,
      sizeBytes: Number(latest.size_bytes),
    });
  });

  app.get('/api/firmware/download/:id', async (req, res) => {
    const id = parseInt(String(req.params.id), 10);
    const rel = await db.queryOne<{
      version: string;
      binary_data: Buffer | Uint8Array | null;
      md5: string;
    }>('SELECT version, binary_data, md5 FROM firmware_releases WHERE id = $1', [id]);

    if (!rel || !rel.binary_data) {
      res.status(404).json({ error: 'Firmware binary not found' });
      return;
    }
    const buf = Buffer.from(rel.binary_data);
    res.setHeader('Content-Type', 'application/octet-stream');
    res.setHeader('Content-Disposition', `attachment; filename="roomalert-${rel.version}.bin"`);
    res.setHeader('Content-Length', String(buf.length));
    res.setHeader('ETag', `"${rel.md5}"`);
    res.send(buf);
  });

  app.get('/api/firmware/releases', requireAuth, async (_req, res) => {
    const releases = await db.query(
      `SELECT id, version, model_filter, notes, external_url, md5, size_bytes, is_active, created_at
       FROM firmware_releases ORDER BY id DESC`,
    );
    res.json({ releases });
  });

  app.post(
    '/api/firmware/releases',
    requireAuth,
    requireRole('superadmin'),
    upload.single('firmware'),
    async (req: AuthedRequest, res) => {
      const version = String(req.body?.version || '').trim();
      const modelFilter = String(req.body?.modelFilter || 'all').trim();
      const notes = String(req.body?.notes || '').trim();
      const externalUrl = req.body?.externalUrl ? String(req.body.externalUrl).trim() : null;

      if (!SEMVER_RE.test(version)) {
        res.status(400).json({ error: 'version must look like 1.3.0' });
        return;
      }

      let binaryData: Buffer | null = null;
      let md5 = String(req.body?.md5 || '').trim().toLowerCase();
      let sizeBytes = 0;

      if (req.file) {
        // ESP32 app images start with magic byte 0xE9 — catch wrong files
        // (e.g. a .bootloader.bin, .partitions.bin or a ZIP) before devices try them.
        if (req.file.buffer.length < 1024 || req.file.buffer[0] !== 0xe9) {
          res.status(400).json({ error: 'That file is not an ESP32 application image (.ino.bin expected)' });
          return;
        }
        binaryData = req.file.buffer;
        sizeBytes = binaryData.length;
        md5 = crypto.createHash('md5').update(binaryData).digest('hex');
      } else if (externalUrl) {
        if (!externalUrl.startsWith('https://')) {
          res.status(400).json({ error: 'externalUrl must start with https://' });
          return;
        }
        if (!/^[a-f0-9]{32}$/.test(md5)) {
          res.status(400).json({ error: 'A 32-character hex md5 is required for external URLs' });
          return;
        }
      } else {
        res.status(400).json({ error: 'Upload a .bin file (field "firmware") or provide externalUrl + md5' });
        return;
      }

      const existing = await db.queryOne('SELECT id FROM firmware_releases WHERE version = $1', [version]);
      if (existing) {
        res.status(409).json({ error: `Version ${version} already exists` });
        return;
      }

      const now = new Date().toISOString();
      const inserted = await db.queryOne<{ id: number }>(
        `INSERT INTO firmware_releases
          (version, model_filter, notes, external_url, binary_data, md5, size_bytes, is_active, created_at)
         VALUES ($1, $2, $3, $4, $5, $6, $7, 1, $8) RETURNING id`,
        [version, modelFilter, notes, externalUrl, binaryData, md5, sizeBytes, now],
      );

      const id = Number(inserted!.id);
      res.status(201).json({
        release: {
          id,
          version,
          modelFilter,
          notes,
          url: externalUrl || `${getBaseUrl(req)}/api/firmware/download/${id}`,
          md5,
          sizeBytes,
          isActive: true,
          createdAt: now,
        },
      });
    },
  );

  app.patch(
    '/api/firmware/releases/:id',
    requireAuth,
    requireRole('superadmin'),
    async (req, res) => {
      const id = parseInt(String(req.params.id), 10);
      const isActive = req.body?.isActive ? 1 : 0;
      await db.query('UPDATE firmware_releases SET is_active = $1 WHERE id = $2', [isActive, id]);
      res.json({ success: true });
    },
  );

  app.delete(
    '/api/firmware/releases/:id',
    requireAuth,
    requireRole('superadmin'),
    async (req, res) => {
      const id = parseInt(String(req.params.id), 10);
      await db.query('DELETE FROM firmware_releases WHERE id = $1', [id]);
      res.json({ success: true });
    },
  );

  // -------------------------------------------------------------------------
  // Static Web Portal (served from server/public/)
  // -------------------------------------------------------------------------
  app.use('/api', (_req, res) => {
    res.status(404).json({ error: 'API route not found' });
  });
  app.use(
    express.static(PUBLIC_DIR, {
      // Always revalidate (cheap ETag 304s) so HTML and JS never mismatch after a deploy.
      setHeaders: (res) => {
        res.setHeader('Cache-Control', 'no-cache');
      },
    }),
  );
  app.get('/{*splat}', (req, res, next) => {
    if (req.path.startsWith('/api/')) {
      res.status(404).json({ error: 'API route not found' });
      return;
    }
    res.sendFile(path.join(PUBLIC_DIR, 'index.html'), (err) => {
      if (err) next();
    });
  });

  // JSON errors everywhere (Express 5 forwards rejected async handlers here).
  app.use((err: unknown, _req: express.Request, res: express.Response, _next: express.NextFunction) => {
    if (err instanceof HttpError) {
      res.status(err.status).json({ error: err.message });
      return;
    }
    const e = err as { status?: number; statusCode?: number; type?: string; code?: string; message?: string };
    if (e?.code === 'LIMIT_FILE_SIZE') {
      res.status(413).json({ error: 'Firmware file is too large (max 4 MB)' });
      return;
    }
    const status = e?.status || e?.statusCode;
    if (status && status >= 400 && status < 500) {
      res.status(status).json({ error: e.type === 'entity.parse.failed' ? 'Malformed JSON body' : e.message || 'Bad request' });
      return;
    }
    console.error('[api] Unhandled error:', err);
    res.status(500).json({ error: 'Internal server error' });
  });

  return app;
}
