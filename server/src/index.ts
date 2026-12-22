import { createDb } from './db.js';
import { createApp } from './app.js';

const PORT = parseInt(process.env.PORT || '3000', 10);

async function main() {
  const db = await createDb();
  const app = createApp(db);

  const server = app.listen(PORT, '0.0.0.0', () => {
    console.log(`[RoomAlert Cloud] Listening on port ${PORT} (db=${db.dialect})`);
  });

  const shutdown = async () => {
    console.log('[RoomAlert Cloud] Shutting down...');
    server.close(async () => {
      await db.close();
      process.exit(0);
    });
  };

  process.on('SIGINT', shutdown);
  process.on('SIGTERM', shutdown);
}

main().catch((err) => {
  console.error('[RoomAlert Cloud] Fatal startup error:', err);
  process.exit(1);
});
