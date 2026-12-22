import { describe, it, expect, beforeEach, afterEach } from 'vitest';
import request from 'supertest';
import { resolvePgSsl, type DbClient } from '../src/db.js';
import { createTestDb } from './helpers.js';
import { createApp, purgeOldTelemetry, runOfflineWatchdog } from '../src/app.js';

type App = ReturnType<typeof createApp>;

async function bootstrap(app: App) {
  const setup = await request(app).post('/api/auth/setup').send({
    companyName: 'Ops HQ',
    name: 'Root',
    email: 'root@ops.test',
    password: 'password123',
  });
  expect(setup.status).toBe(201);
  const superToken = setup.body.token as string;
  const comp = await request(app)
    .post('/api/companies')
    .set('Authorization', `Bearer ${superToken}`)
    .send({ name: 'Cold Chain Ltd' });
  const companyId = comp.body.company.id as number;
  await request(app)
    .post(`/api/companies/${companyId}/users`)
    .set('Authorization', `Bearer ${superToken}`)
    .send({ name: 'Ada', email: 'ada@cold.test', password: 'password123', role: 'company_admin' });
  await request(app)
    .post(`/api/companies/${companyId}/users`)
    .set('Authorization', `Bearer ${superToken}`)
    .send({ name: 'Vic', email: 'vic@cold.test', password: 'password123', role: 'viewer' });
  const adminToken = (await request(app).post('/api/auth/login').send({ email: 'ada@cold.test', password: 'password123' }))
    .body.token as string;
  const viewerToken = (await request(app).post('/api/auth/login').send({ email: 'vic@cold.test', password: 'password123' }))
    .body.token as string;
  const dev = await request(app)
    .post('/api/devices')
    .set('Authorization', `Bearer ${adminToken}`)
    .send({ deviceId: 'roomAlert-4W-77', name: 'Pharmacy', numSensors: 4, thresholds: { min: 2, max: 8 } });
  expect(dev.status).toBe(201);
  return { superToken, adminToken, viewerToken, companyId, deviceKey: dev.body.deviceKey as string };
}

function ingest(app: App, key: string, temps: Array<number | null>, extra: Record<string, unknown> = {}) {
  return request(app)
    .post('/api/telemetry')
    .set('X-Device-Key', key)
    .send({
      deviceId: 'roomAlert-4W-77',
      fw: '1.3.0',
      thresholds: { min: 2, max: 8 },
      sensors: temps.map((t, i) => ({ port: i + 1, name: i === 0 ? '=HYPERLINK("x")' : `Shelf ${i + 1}`, temp: t, conn: t !== null })),
      ...extra,
    });
}

describe('RoomAlert cloud: v1.3 features & edge cases', () => {
  let db: DbClient;
  let app: App;

  beforeEach(async () => {
    process.env.ALLOW_UNCLAIMED_INGEST = 'false';
    db = await createTestDb();
    app = createApp(db);
  });

  afterEach(async () => {
    await db.close();
  });

  it('validates device registration input and exposes cached latest readings', async () => {
    const { adminToken, deviceKey } = await bootstrap(app);
    const bad = await request(app)
      .post('/api/devices')
      .set('Authorization', `Bearer ${adminToken}`)
      .send({ deviceId: 'bad id with spaces' });
    expect(bad.status).toBe(400);
    const badThr = await request(app)
      .post('/api/devices')
      .set('Authorization', `Bearer ${adminToken}`)
      .send({ deviceId: 'roomAlert-X1', thresholds: { min: 9, max: 3 } });
    expect(badThr.status).toBe(400);
    const patchThr = await request(app)
      .patch('/api/devices/roomAlert-4W-77')
      .set('Authorization', `Bearer ${adminToken}`)
      .send({ thresholds: { min: 'cold', max: 5 } });
    expect(patchThr.status).toBe(400);

    expect((await ingest(app, deviceKey, [4.5, 5.25, null, 6], { rssi: -61, ip: '10.0.0.7' })).status).toBe(200);
    const list = await request(app).get('/api/devices').set('Authorization', `Bearer ${adminToken}`);
    const d = list.body.devices[0];
    expect(d.online).toBe(true);
    expect(d.rssi).toBe(-61);
    expect(d.lastIp).toBe('10.0.0.7');
    expect(d.offlineAlertMinutes).toBe(15);
    expect(d.latestReading.sensors).toHaveLength(4);
    expect(d.latestReading.sensors[1].temp).toBe(5.25);
  });

  it('rejects wrong device keys, sanitises timestamps and out-of-range readings', async () => {
    const { adminToken, deviceKey } = await bootstrap(app);
    expect((await ingest(app, 'ra_live_wrong', [5])).status).toBe(401);
    expect((await ingest(app, deviceKey.slice(0, -1), [5])).status).toBe(401);

    const res = await ingest(app, deviceKey, [5, 85.0 + 100, -127], { timestamp: '1970-01-01T00:00:10Z' });
    expect(res.status).toBe(200);
    const tel = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-4W-77')
      .set('Authorization', `Bearer ${adminToken}`);
    const r = tel.body.readings[0];
    expect(Math.abs(Date.parse(r.timestamp) - Date.now())).toBeLessThan(60_000);
    expect(r.sensors[1]).toMatchObject({ temp: null, conn: false });
    expect(r.sensors[2]).toMatchObject({ temp: null, conn: false });
  });

  it('dedupes breach alerts, keeps acknowledged ones quiet and resolves them with hysteresis', async () => {
    const { adminToken, viewerToken, deviceKey } = await bootstrap(app);
    const alerts = async () =>
      (await request(app).get('/api/alerts').set('Authorization', `Bearer ${adminToken}`)).body.alerts as Array<{
        id: number;
        threshold_type: string;
        resolved_at: string | null;
        acknowledged: number;
        device_name: string;
      }>;

    await ingest(app, deviceKey, [9.5]);
    await ingest(app, deviceKey, [10]);
    let list = await alerts();
    expect(list).toHaveLength(1);
    expect(list[0].device_name).toBe('Pharmacy');

    // Viewers can read but not acknowledge.
    expect((await request(app).post(`/api/alerts/${list[0].id}/ack`).set('Authorization', `Bearer ${viewerToken}`)).status).toBe(403);
    expect((await request(app).post(`/api/alerts/${list[0].id}/ack`).set('Authorization', `Bearer ${adminToken}`)).status).toBe(200);

    // Still breaching after the ack: no new alert every upload.
    await ingest(app, deviceKey, [9.9]);
    expect(await alerts()).toHaveLength(1);

    // Back to 7.8 C (inside band but within the 0.5 C margin) -> still open.
    await ingest(app, deviceKey, [7.8]);
    expect((await alerts())[0].resolved_at).toBeNull();
    // 7.4 C -> resolved.
    await ingest(app, deviceKey, [7.4]);
    expect((await alerts())[0].resolved_at).toBeTruthy();

    // A new excursion raises a fresh alert; a low breach is tracked separately.
    await ingest(app, deviceKey, [8.6]);
    await ingest(app, deviceKey, [1.0]);
    list = await alerts();
    expect(list.map((a) => a.threshold_type)).toEqual(['low', 'high', 'high']);
  });

  it('raises and auto-resolves device-offline alerts per company setting', async () => {
    const { adminToken, companyId, deviceKey } = await bootstrap(app);
    await ingest(app, deviceKey, [5]);
    const now = Date.now();

    expect(await runOfflineWatchdog(db, new Date(now + 5 * 60_000))).toBe(0);
    expect(await runOfflineWatchdog(db, new Date(now + 16 * 60_000))).toBe(1);
    expect(await runOfflineWatchdog(db, new Date(now + 30 * 60_000))).toBe(0); // deduped

    let list = (await request(app).get('/api/alerts').set('Authorization', `Bearer ${adminToken}`)).body.alerts;
    expect(list[0]).toMatchObject({ threshold_type: 'offline', port: 0, threshold_value: 15 });
    // Acknowledging does not cause a re-raise while the device is still down.
    await request(app).post(`/api/alerts/${list[0].id}/ack`).set('Authorization', `Bearer ${adminToken}`);
    expect(await runOfflineWatchdog(db, new Date(now + 40 * 60_000))).toBe(0);

    await ingest(app, deviceKey, [5]);
    list = (await request(app).get('/api/alerts').set('Authorization', `Bearer ${adminToken}`)).body.alerts;
    expect(list[0].resolved_at).toBeTruthy();

    // Company admin can disable offline alerts (0) or reject silly values.
    expect(
      (await request(app).patch(`/api/companies/${companyId}`).set('Authorization', `Bearer ${adminToken}`).send({ offlineAlertMinutes: -5 }))
        .status,
    ).toBe(400);
    expect(
      (await request(app).patch(`/api/companies/${companyId}`).set('Authorization', `Bearer ${adminToken}`).send({ offlineAlertMinutes: 0 }))
        .status,
    ).toBe(200);
    expect(await runOfflineWatchdog(db, new Date(now + 24 * 3600_000))).toBe(0);
    // ...but cannot edit someone else's company.
    expect(
      (await request(app).patch(`/api/companies/1`).set('Authorization', `Bearer ${adminToken}`).send({ name: 'Mine now' })).status,
    ).toBe(403);
  });

  it('exports telemetry as CSV with per-port columns, date filters and tenant isolation', async () => {
    const { adminToken, superToken, deviceKey } = await bootstrap(app);
    await ingest(app, deviceKey, [4.5, 5, null]);
    await ingest(app, deviceKey, [4.75, 5.5, 6.125]);

    const csv = await request(app)
      .get('/api/telemetry/export?deviceId=roomAlert-4W-77')
      .set('Authorization', `Bearer ${adminToken}`);
    expect(csv.status).toBe(200);
    expect(csv.headers['content-type']).toContain('text/csv');
    expect(csv.headers['content-disposition']).toMatch(/attachment; filename="roomAlert-4W-77_\d{4}-\d{2}-\d{2}\.csv"/);
    const lines = csv.text.replace(/^\uFEFF/, '').trim().split('\r\n');
    expect(lines).toHaveLength(3);
    expect(lines[0]).toBe(`timestamp_utc,received_utc,"P1 =HYPERLINK(""x"") (C)",P2 Shelf 2 (C),P3 Shelf 3 (C),relay`);
    expect(lines[1].endsWith(',4.50,5.00,,off')).toBe(true);
    expect(lines[2].endsWith(',4.75,5.50,6.13,off')).toBe(true);

    const future = await request(app)
      .get(`/api/telemetry/export?deviceId=roomAlert-4W-77&from=${new Date(Date.now() + 3600_000).toISOString()}`)
      .set('Authorization', `Bearer ${adminToken}`);
    expect(future.text.replace(/^\uFEFF/, '').trim().split('\r\n')).toHaveLength(1);

    expect(
      (await request(app).get('/api/telemetry/export?deviceId=roomAlert-4W-77&from=yesterday-ish').set('Authorization', `Bearer ${adminToken}`))
        .status,
    ).toBe(400);
    expect((await request(app).get('/api/telemetry/export').set('Authorization', `Bearer ${adminToken}`)).status).toBe(400);

    // Another company's admin cannot export it.
    const other = await request(app).post('/api/companies').set('Authorization', `Bearer ${superToken}`).send({ name: 'Rival' });
    await request(app)
      .post(`/api/companies/${other.body.company.id}/users`)
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Eve', email: 'eve@rival.test', password: 'password123', role: 'company_admin' });
    const eve = (await request(app).post('/api/auth/login').send({ email: 'eve@rival.test', password: 'password123' })).body.token;
    expect((await request(app).get('/api/telemetry/export?deviceId=roomAlert-4W-77').set('Authorization', `Bearer ${eve}`)).status).toBe(403);
  });

  it('never exposes a previous owner\'s history when a device ID is re-registered by another company', async () => {
    const { adminToken, superToken, deviceKey } = await bootstrap(app);
    await ingest(app, deviceKey, [5]);
    await request(app).delete('/api/devices/roomAlert-4W-77').set('Authorization', `Bearer ${adminToken}`);
    const other = await request(app).post('/api/companies').set('Authorization', `Bearer ${superToken}`).send({ name: 'Rival' });
    await request(app)
      .post(`/api/companies/${other.body.company.id}/users`)
      .set('Authorization', `Bearer ${superToken}`)
      .send({ name: 'Eve', email: 'eve@rival.test', password: 'password123', role: 'company_admin' });
    const eve = (await request(app).post('/api/auth/login').send({ email: 'eve@rival.test', password: 'password123' })).body.token;
    const reg = await request(app).post('/api/devices').set('Authorization', `Bearer ${eve}`).send({ deviceId: 'roomAlert-4W-77' });
    expect(reg.status).toBe(201);
    const tel = await request(app).get('/api/telemetry?deviceId=roomAlert-4W-77').set('Authorization', `Bearer ${eve}`);
    expect(tel.body.count).toBe(0);
    const csv = await request(app).get('/api/telemetry/export?deviceId=roomAlert-4W-77').set('Authorization', `Bearer ${eve}`);
    expect(csv.text.trim().split('\r\n')).toHaveLength(1);
    const devices = await request(app).get('/api/devices').set('Authorization', `Bearer ${eve}`);
    expect(devices.body.devices[0].latestReading).toBeNull();
  });

  it('filters telemetry history by date range and purges old rows', async () => {
    const { adminToken, deviceKey } = await bootstrap(app);
    await ingest(app, deviceKey, [5]);
    await db.query(`UPDATE telemetry_logs SET created_at = $1`, ['2020-01-01T00:00:00.000Z']);
    await ingest(app, deviceKey, [6]);

    const recent = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-4W-77&from=2025-01-01')
      .set('Authorization', `Bearer ${adminToken}`);
    expect(recent.body.count).toBe(1);
    const old = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-4W-77&to=2021-01-01')
      .set('Authorization', `Bearer ${adminToken}`);
    expect(old.body.count).toBe(1);

    // sample=1 spreads the points over the whole range instead of newest-only.
    for (let i = 0; i < 8; i++) await ingest(app, deviceKey, [3 + i * 0.1]);
    const sampled = await request(app)
      .get('/api/telemetry?deviceId=roomAlert-4W-77&limit=5&sample=1')
      .set('Authorization', `Bearer ${adminToken}`);
    expect(sampled.body.stride).toBe(2);
    expect(sampled.body.readings.map((r: { sensors: Array<{ temp: number }> }) => r.sensors[0].temp)).toEqual([3.7, 3.5, 3.3, 3.1, 6]);
    await db.query('DELETE FROM telemetry_logs WHERE id > 2');

    await purgeOldTelemetry(db, 90);
    const all = await request(app).get('/api/telemetry?deviceId=roomAlert-4W-77').set('Authorization', `Bearer ${adminToken}`);
    expect(all.body.count).toBe(1);
    expect(all.body.readings[0].sensors[0].temp).toBe(6);
  });

  it('rate-limits login, supports password change and user deletion rules', async () => {
    const { adminToken, superToken } = await bootstrap(app);
    for (let i = 0; i < 10; i++) {
      const r = await request(app).post('/api/auth/login').send({ email: 'ada@cold.test', password: 'nope-nope' });
      expect(r.status).toBe(401);
    }
    const blocked = await request(app).post('/api/auth/login').send({ email: 'ada@cold.test', password: 'password123' });
    expect(blocked.status).toBe(429);
    expect(Number(blocked.headers['retry-after'])).toBeGreaterThan(0);

    expect(
      (await request(app).post('/api/auth/password').set('Authorization', `Bearer ${adminToken}`).send({ currentPassword: 'bad', newPassword: 'newpassword1' }))
        .status,
    ).toBe(403);
    expect(
      (await request(app).post('/api/auth/password').set('Authorization', `Bearer ${adminToken}`).send({ currentPassword: 'password123', newPassword: 'short' }))
        .status,
    ).toBe(400);
    expect(
      (await request(app).post('/api/auth/password').set('Authorization', `Bearer ${adminToken}`).send({ currentPassword: 'password123', newPassword: 'newpassword1' }))
        .status,
    ).toBe(200);

    const users = (await request(app).get('/api/users').set('Authorization', `Bearer ${superToken}`)).body.users as Array<{
      id: number;
      email: string;
    }>;
    const root = users.find((u) => u.email === 'root@ops.test')!;
    const vic = users.find((u) => u.email === 'vic@cold.test')!;
    const ada = users.find((u) => u.email === 'ada@cold.test')!;
    // Company admins can't remove superadmins or themselves.
    expect((await request(app).delete(`/api/users/${root.id}`).set('Authorization', `Bearer ${adminToken}`)).status).toBe(403);
    expect((await request(app).delete(`/api/users/${ada.id}`).set('Authorization', `Bearer ${adminToken}`)).status).toBe(400);
    expect((await request(app).delete(`/api/users/${vic.id}`).set('Authorization', `Bearer ${adminToken}`)).status).toBe(200);
    expect((await request(app).delete(`/api/users/99999`).set('Authorization', `Bearer ${adminToken}`)).status).toBe(404);

    // A deleted user's still-valid JWT stops working everywhere.
    await request(app).delete(`/api/users/${ada.id}`).set('Authorization', `Bearer ${superToken}`);
    for (const path of ['/api/auth/me', '/api/devices', '/api/telemetry', '/api/alerts']) {
      expect((await request(app).get(path).set('Authorization', `Bearer ${adminToken}`)).status).toBe(401);
    }
  });

  it('rejects non-ESP32 firmware files and bad versions; returns JSON errors', async () => {
    const { superToken } = await bootstrap(app);
    const notImage = await request(app)
      .post('/api/firmware/releases')
      .set('Authorization', `Bearer ${superToken}`)
      .field('version', '1.3.1')
      .attach('firmware', Buffer.alloc(4096, 0x50), 'firmware.zip');
    expect(notImage.status).toBe(400);
    const badVersion = await request(app)
      .post('/api/firmware/releases')
      .set('Authorization', `Bearer ${superToken}`)
      .field('version', 'latest')
      .attach('firmware', Buffer.concat([Buffer.from([0xe9]), Buffer.alloc(4096)]), 'fw.bin');
    expect(badVersion.status).toBe(400);

    const unknown = await request(app).post('/api/does-not-exist').send({});
    expect(unknown.status).toBe(404);
    expect(unknown.body.error).toBeTruthy();
    const malformed = await request(app)
      .post('/api/auth/login')
      .set('Content-Type', 'application/json')
      .send('{"email":');
    expect(malformed.status).toBe(400);
    expect(malformed.body.error).toBe('Malformed JSON body');
  });

  it('allows legacy key-less devices only in unclaimed mode, never with a wrong key', async () => {
    process.env.ALLOW_UNCLAIMED_INGEST = 'true';
    const legacyApp = createApp(db);
    const { deviceKey } = await bootstrap(legacyApp);
    const noKey = await request(legacyApp)
      .post('/api/telemetry')
      .send({ deviceId: 'roomAlert-4W-77', sensors: [{ port: 1, temp: 4, conn: true }] });
    expect(noKey.status).toBe(200);
    expect((await ingest(legacyApp, 'ra_live_wrong', [4])).status).toBe(401);
    expect((await ingest(legacyApp, deviceKey, [4])).status).toBe(200);
  });
});

describe('resolvePgSsl', () => {
  it('chooses SSL sensibly for Render, localhost and explicit overrides', () => {
    expect(resolvePgSsl('postgres://u:p@localhost:5432/db', {})).toBe(false);
    expect(resolvePgSsl('postgres://u:p@dpg-abc.oregon-postgres.render.com/db', {})).toBe(true);
    expect(resolvePgSsl('postgres://u:p@dpg-abc-a/db', { NODE_ENV: 'production' })).toBe(false);
    expect(resolvePgSsl('postgres://u:p@db.example.com/db', { NODE_ENV: 'production' })).toBe(true);
    expect(resolvePgSsl('postgres://u:p@db.example.com/db?sslmode=disable', { NODE_ENV: 'production' })).toBe(false);
    expect(resolvePgSsl('postgres://u:p@localhost/db?sslmode=require', {})).toBe(true);
    expect(resolvePgSsl('postgres://u:p@dpg-abc.oregon-postgres.render.com/db', { DATABASE_SSL: 'false' })).toBe(false);
  });
});
