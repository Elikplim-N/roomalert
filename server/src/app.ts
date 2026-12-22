import crypto from 'node:crypto';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import express from 'express';
import cors from 'cors';
import helmet from 'helmet';
import multer from 'multer';
import type { DbClient } from './db.js';
import {
  generateDeviceKey,
  hashDeviceKey,
  hashPassword,
  requireAuth,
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

const upload = multer({
  storage: multer.memoryStorage(),
  limits: { fileSize: 4 * 1024 * 1024 }, // 4 MB ESP32 firmware limit
});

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
    const row = await db.queryOne<{ cnt: number | string }>('SELECT COUNT(*) AS cnt FROM users');
    if (Number(row?.cnt ?? 0) > 0) {
      res.status(409).json({ error: 'System is already initialized. Please sign in.' });
      return;
    }
    const { companyName, name, email, password } = req.body ?? {};
    if (!companyName || !name || !email || !password || String(password).length < 6) {
      res.status(400).json({
        error: 'companyName, name, email, and password (min 6 chars) are required.',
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
    const company = await db.queryOne<{ id: number; name: string; slug: string; plan: string }>(
      'SELECT id, name, slug, plan FROM companies WHERE id = $1',
      [req.user!.companyId],
    );
    res.json({ user: req.user, company });
  });

  // -------------------------------------------------------------------------
  // Companies & Users (Multi-tenant management)
  // -------------------------------------------------------------------------
  app.get('/api/companies', requireAuth, async (req: AuthedRequest, res) => {
    const isSuper = req.user!.role === 'superadmin';
    const companies = isSuper
      ? await db.query(
          `SELECT c.id, c.name, c.slug, c.plan, c.created_at,
                  (SELECT COUNT(*) FROM devices d WHERE d.company_id = c.id) AS device_count,
                  (SELECT COUNT(*) FROM users u WHERE u.company_id = c.id) AS user_count
           FROM companies c ORDER BY c.id ASC`,
        )
      : await db.query(
          `SELECT c.id, c.name, c.slug, c.plan, c.created_at,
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
      if (!email || !name || !password || String(password).length < 6) {
        res.status(400).json({ error: 'email, name, and password (min 6 chars) are required' });
        return;
      }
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
            `SELECT d.*, c.name AS company_name
             FROM devices d JOIN companies c ON c.id = d.company_id
             ORDER BY d.id DESC`,
          )
        : await db.query(
            `SELECT d.*, c.name AS company_name
             FROM devices d JOIN companies c ON c.id = d.company_id
             WHERE d.company_id = $1
             ORDER BY d.id DESC`,
            [isSuper && companyFilter ? companyFilter : req.user!.companyId],
          );

    const nowMs = Date.now();
    const devices = await Promise.all(
      rows.map(async (d) => {
        const latest = await db.queryOne<{ timestamp: string; sensors_json: string }>(
          'SELECT timestamp, sensors_json FROM telemetry_logs WHERE device_id = $1 ORDER BY id DESC LIMIT 1',
          [d.device_id],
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
      if (!cleanId) {
        res.status(400).json({ error: 'deviceId is required (e.g. roomAlert-A1B2C3)' });
        return;
      }
      const targetCompanyId =
        req.user!.role === 'superadmin' && companyId
          ? parseInt(String(companyId), 10)
          : req.user!.companyId;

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
          JSON.stringify(thresholds ?? { min: 10, max: 25 }),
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
      if (thresholds !== undefined) add('thresholds_json', JSON.stringify(thresholds));
      if (companyId !== undefined && req.user!.role === 'superadmin') {
        add('company_id', parseInt(String(companyId), 10));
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
      res.json({ deviceId: targetId, deviceKey: key.raw, apiKeyPrefix: key.prefix });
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
    } else if (!allowUnclaimed) {
      if (!deviceKey || hashDeviceKey(deviceKey) !== device.api_key_hash) {
        res.status(401).json({ error: 'Invalid or missing X-Device-Key' });
        return;
      }
    }

    const rawSensors: IncomingSensor[] = Array.isArray(body.sensors) ? body.sensors.slice(0, MAX_PORTS) : [];
    const sensors: NormalizedSensor[] = rawSensors.map((s, idx) => {
      const conn = Boolean(s?.conn);
      const rawTemp = s?.temp;
      const temp =
        conn && rawTemp !== null && rawTemp !== undefined && Number.isFinite(Number(rawTemp))
          ? Number(rawTemp)
          : null;
      return {
        port: Number(s?.port) || idx + 1,
        name: String(s?.name || `Zone ${idx + 1}`),
        temp,
        conn,
      };
    });

    const now = new Date().toISOString();
    const timestamp =
      typeof body.timestamp === 'string' && body.timestamp.length >= 10 && !body.timestamp.startsWith('1970')
        ? body.timestamp
        : now;
    const relayState = body.relay ? 1 : 0;

    await db.query(
      `INSERT INTO telemetry_logs (device_id, company_id, timestamp, sensors_json, relay_state, created_at)
       VALUES ($1, $2, $3, $4, $5, $6)`,
      [deviceId, device.company_id, timestamp, JSON.stringify(sensors), relayState, now],
    );

    const thresholds = body.thresholds
      ? {
          min: Number(body.thresholds.min ?? 10),
          max: Number(body.thresholds.max ?? 25),
        }
      : safeJsonParse(device.thresholds_json, { min: 10, max: 25 });

    await db.query(
      `UPDATE devices
       SET last_seen_at = $1,
           fw_version = COALESCE(NULLIF($2, ''), fw_version),
           model = COALESCE(NULLIF($3, ''), model),
           mac = COALESCE(NULLIF($4, ''), mac),
           relay_state = $5,
           uptime_secs = COALESCE($6, uptime_secs),
           num_sensors = $7,
           thresholds_json = $8
       WHERE id = $9`,
      [
        now,
        String(body.fw || ''),
        String(body.model || ''),
        String(body.mac || ''),
        relayState,
        body.uptime !== undefined ? Number(body.uptime) : null,
        sensors.length || 6,
        JSON.stringify(thresholds),
        device.id,
      ],
    );

    // Evaluate threshold breaches and record unacknowledged alerts (deduped per device/port)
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
           WHERE device_id = $1 AND port = $2 AND threshold_type = $3 AND acknowledged = 0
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
    }

    res.json({ success: true, deviceId, received: sensors.length });
  });

  // -------------------------------------------------------------------------
  // Telemetry Read (App / Portal -> Render Cloud)
  // Matches the shared monorepo contract: { deviceId, count, readings: [...] }
  // -------------------------------------------------------------------------
  app.get('/api/telemetry', requireAuth, async (req: AuthedRequest, res) => {
    const deviceId = req.query.deviceId ? String(req.query.deviceId).trim() : null;
    const rawLimit = parseInt(String(req.query.limit ?? ''), 10);
    const limit = Number.isFinite(rawLimit)
      ? Math.min(Math.max(rawLimit, 1), MAX_LIMIT)
      : DEFAULT_LIMIT;

    const isSuper = req.user!.role === 'superadmin';
    let rows;
    if (deviceId) {
      if (!isSuper) {
        const owns = await db.queryOne(
          'SELECT id FROM devices WHERE device_id = $1 AND company_id = $2',
          [deviceId, req.user!.companyId],
        );
        if (!owns) {
          res.status(403).json({ error: 'Device does not belong to your company' });
          return;
        }
      }
      rows = await db.query(
        'SELECT * FROM telemetry_logs WHERE device_id = $1 ORDER BY id DESC LIMIT $2',
        [deviceId, limit],
      );
    } else if (isSuper) {
      rows = await db.query('SELECT * FROM telemetry_logs ORDER BY id DESC LIMIT $1', [limit]);
    } else {
      rows = await db.query(
        'SELECT * FROM telemetry_logs WHERE company_id = $1 ORDER BY id DESC LIMIT $2',
        [req.user!.companyId, limit],
      );
    }

    const readings = rows.map((r) => ({
      id: Number(r.id),
      deviceId: String(r.device_id),
      timestamp: String(r.timestamp),
      createdAt: String(r.created_at),
      relay: Number(r.relay_state) === 1,
      sensors: safeJsonParse<NormalizedSensor[]>(r.sensors_json, []),
    }));

    res.json({ deviceId, count: readings.length, readings });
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
      `SELECT a.*, c.name AS company_name
       FROM alerts a JOIN companies c ON c.id = a.company_id
       ${where}
       ORDER BY a.id DESC LIMIT 200`,
      params,
    );
    res.json({ alerts });
  });

  app.post('/api/alerts/:id/ack', requireAuth, async (req: AuthedRequest, res) => {
    const id = parseInt(String(req.params.id), 10);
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

      if (!version) {
        res.status(400).json({ error: 'version is required (e.g. 1.2.0)' });
        return;
      }

      let binaryData: Buffer | null = null;
      let md5 = String(req.body?.md5 || '').trim().toLowerCase();
      let sizeBytes = 0;

      if (req.file) {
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
  app.use(express.static(PUBLIC_DIR));
  app.get('/{*splat}', (req, res, next) => {
    if (req.path.startsWith('/api/')) {
      res.status(404).json({ error: 'API route not found' });
      return;
    }
    res.sendFile(path.join(PUBLIC_DIR, 'index.html'), (err) => {
      if (err) next();
    });
  });

  return app;
}
