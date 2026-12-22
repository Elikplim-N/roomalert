import { createDb } from './db.js';
import { createApp, purgeOldTelemetry, runOfflineWatchdog } from './app.js';

const PORT = parseInt(process.env.PORT || '3000', 10);
const WATCHDOG_INTERVAL_MS = 60_000;
const PURGE_INTERVAL_MS = 6 * 3600_000;
// Off (0) unless configured: deleting history must be a deliberate choice.
const RETENTION_DAYS = Math.max(0, parseInt(process.env.TELEMETRY_RETENTION_DAYS || '0', 10) || 0);

async function main() {
  const db = await createDb();
  const app = createApp(db);

  const server = app.listen(PORT, '0.0.0.0', () => {
    console.log(`[RoomAlert Cloud] Listening on port ${PORT} (db=${db.dialect})`);
  });

  // Background jobs: offline-device alerts + telemetry retention.
  // Errors are logged, never fatal, so a DB blip cannot crash the web service.
  let watchdogBusy = false;
  const watchdog = setInterval(async () => {
    if (watchdogBusy) return;
    watchdogBusy = true;
    try {
      const created = await runOfflineWatchdog(db);
      if (created > 0) console.log(`[RoomAlert Cloud] Offline watchdog raised ${created} alert(s)`);
    } catch (err) {
      console.error('[RoomAlert Cloud] Offline watchdog failed:', err);
    } finally {
      watchdogBusy = false;
    }
  }, WATCHDOG_INTERVAL_MS);

  const purge = async () => {
    if (RETENTION_DAYS <= 0) return;
    try {
      await purgeOldTelemetry(db, RETENTION_DAYS);
    } catch (err) {
      console.error('[RoomAlert Cloud] Telemetry pruning failed:', err);
    }
  };
  const purgeTimer = setInterval(purge, PURGE_INTERVAL_MS);
  setTimeout(purge, 30_000).unref();

  const shutdown = async () => {
    console.log('[RoomAlert Cloud] Shutting down...');
    clearInterval(watchdog);
    clearInterval(purgeTimer);
    server.close(async () => {
      await db.close();
      process.exit(0);
    });
    // Render sends SIGKILL after ~30 s; don't hang on keep-alive sockets.
    setTimeout(() => process.exit(0), 10_000).unref();
  };

  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((err) => {
  console.error('[RoomAlert Cloud] Fatal startup error:', err);
  process.exit(1);
});
