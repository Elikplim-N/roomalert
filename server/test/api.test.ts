import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import request from 'supertest';
import crypto from 'node:crypto';
import { type DbClient } from '../src/db.js';
import { createTestDb } from './helpers.js';
import { createApp } from '../src/app.js';

describe('RoomAlert Render Cloud Multi-Tenant API', () => {
  let db: DbClient;
  let app: ReturnType<typeof createApp>;

  beforeEach(async () => {
    process.env.ALLOW_UNCLAIMED_INGEST = 'false';
    db = await createTestDb();
    app = createApp(db);
  });

  afterEach(async () => {
    await db.close();
  });

  it('bootstraps first superadmin, isolates companies, ingests telemetry, raises alerts, and serves OTA', async () => {
    // 1. Health & initial setup check
    const health = await request(app).get('/health');
    expect(health.status).toBe(200);
    expect(health.body.status).toBe('ok');

    const statusBefore = await request(app).get('/api/auth/status');
    expect(statusBefore.body.needsSetup).toBe(true);

    // 2. First-time setup
    const setup = await request(app).post('/api/auth/setup').send({
      companyName: 'R-Tech HQ',
      name: 'Super Admin',
      email: 'admin@rtech.test',
      password: 'password123',
    });
    expect(setup.status).toBe(201);
    const superToken = setup.body.token as string;
    expect(superToken).toBeTruthy();

    // Second setup attempt must fail
    const setupAgain = await request(app).post('/api/auth/setup').send({
      companyName: 'Other',
      name: 'Hacker',
      email: 'h@x.com',
      password: 'password123',
    });
    expect(setupAgain.status).toBe(409);

    // 3. Create two client companies + company users
    const compA = await request(app)
      .post('/api/companies')
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Acme Cold Storage', plan: 'pro' });
    expect(compA.status).toBe(201);
    const compAId = compA.body.company.id;

    const compB = await request(app)
      .post('/api/companies')
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Beta Pharma', plan: 'standard' });
    expect(compB.status).toBe(201);
    const compBId = compB.body.company.id;

    await request(app)
      .post(`/api/companies/${compAId}/users`)
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Alice', email: 'alice@acme.test', password: 'password123', role: 'company_admin' });

    await request(app)
      .post(`/api/companies/${compBId}/users`)
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Bob', email: 'bob@beta.test', password: 'password123', role: 'viewer' });

    const aliceLogin = await request(app)
      .post('/api/auth/login')
      .send({ email: 'alice@acme.test', password: 'password123' });
    const aliceToken = aliceLogin.body.token as string;

    const bobLogin = await request(app)
      .post('/api/auth/login')
      .send({ email: 'bob@beta.test', password: 'password123' });
    const bobToken = bobLogin.body.token as string;

    // 4. Alice registers a 2W device under Acme
    const reg = await request(app)
      .post('/api/devices')
      .set('Authorization', `Bearer ${aliceToken}`)
      .send({ deviceId: 'roomAlert-2W-01', name: 'Freezer 1', location: 'Accra', numSensors: 2 });
    expect(reg.status).toBe(201);
    const deviceKey = reg.body.deviceKey as string;
    expect(deviceKey.startsWith('ra_live_')).toBe(true);

    // 5. Reject telemetry without valid device key
    const badIngest = await request(app).post('/api/telemetry').send({
      deviceId: 'roomAlert-2W-01',
      sensors: [{ temp: 4.2, conn: true }],
    });
    expect(badIngest.status).toBe(401);

    // 6. Accept telemetry with valid X-Device-Key & trigger high-temp alert (> 25C)
    const goodIngest = await request(app)
      .post('/api/telemetry')
      .set('X-Device-Key', deviceKey)
      .send({
        deviceId: 'roomAlert-2W-01',
        mac: 'AA:BB:CC:DD:EE:FF',
        fw: '1.2.0',
        model: 'roomAlert-2W',
        relay: true,
        uptime: 120,
        thresholds: { min: 2, max: 8 },
        timestamp: '2026-12-22T15:00:00Z',
        sensors: [
          { port: 1, name: 'Freezer Core', temp: 12.5, conn: true },
          { port: 2, name: 'Door', temp: null, conn: false },
        ],
      });
    expect(goodIngest.status).toBe(200);
    expect(goodIngest.body.success).toBe(true);

    // 7. Tenant isolation: Alice sees device + telemetry + alert; Bob (Beta Pharma) CANNOT
    const aliceTel = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-2W-01')
      .set('Authorization', `Bearer ${aliceToken}`);
    expect(aliceTel.status).toBe(200);
    expect(aliceTel.body.count).toBe(1);
    expect(aliceTel.body.readings[0].sensors[0].temp).toBe(12.5);

    const bobTel = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-2W-01')
      .set('Authorization', `Bearer ${bobToken}`);
    expect(bobTel.status).toBe(403);

    const aliceAlerts = await request(app)
      .get('/api/alerts?unacknowledged=1')
      .set('Authorization', `Bearer ${aliceToken}`);
    expect(aliceAlerts.body.alerts.length).toBe(1);
    expect(aliceAlerts.body.alerts[0].threshold_type).toBe('high');

    // Acknowledge alert
    const ackRes = await request(app)
      .post(`/api/alerts/${aliceAlerts.body.alerts[0].id}/ack`)
      .set('Authorization', `Bearer ${aliceToken}`);
    expect(ackRes.status).toBe(200);

    // 8. OTA Firmware release upload + ESP32 /api/firmware/latest + binary download
    // Minimal stand-in for an ESP32 app image: 0xE9 magic byte + padding.
    const fakeBin = Buffer.concat([Buffer.from([0xe9]), Buffer.from('ESP32-FIRMWARE-BINARY-DATA-v1.3.0'), Buffer.alloc(2048, 0xff)]);
    const expectedMd5 = crypto.createHash('md5').update(fakeBin).digest('hex');

    const uploadRes = await request(app)
      .post('/api/firmware/releases')
      .set('Authorization', `Bearer ${superToken}`)
      .field('version', '1.3.0')
      .field('modelFilter', 'all')
      .field('notes', 'Unified runtime pin config')
      .attach('firmware', fakeBin, 'roomalert-1.3.0.bin');
    expect(uploadRes.status).toBe(201);
    expect(uploadRes.body.release.md5).toBe(expectedMd5);

    const latestRes = await request(app)
      .get('/api/firmware/latest?deviceId=roomAlert-2W-01&model=roomAlert-2W&fw=1.2.0')
      .set('X-Device-Key', deviceKey);
    expect(latestRes.status).toBe(200);
    expect(latestRes.body.version).toBe('1.3.0');
    expect(latestRes.body.md5).toBe(expectedMd5);
    expect(latestRes.body.url).toContain('/api/firmware/download/');

    const dlPath = new URL(latestRes.body.url).pathname;
    const dlRes = await request(app).get(dlPath);
    expect(dlRes.status).toBe(200);
    expect(Buffer.from(dlRes.body).equals(fakeBin)).toBe(true);
  });
});
