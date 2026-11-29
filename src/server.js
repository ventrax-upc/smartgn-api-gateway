import { loadConfig } from './config/env.js';
import { loadRemoteConfig } from './config/remote-config.js';
import { createApp } from './app.js';
import { startAdminRegistration } from './config/admin-registration.js';
import { createClient } from 'redis';

const remoteConfig = await loadRemoteConfig();
const config = loadConfig({ ...remoteConfig, ...process.env });
const redis = config.rateLimit.redisUrl ? createClient({
  url: config.rateLimit.redisUrl,
  disableOfflineQueue: true,
  socket: { connectTimeout: 3000 },
}) : undefined;
if (redis) {
  redis.on('error', () => console.error('Gateway rate limit Redis connection failed'));
  await redis.connect();
}
const app = createApp(config, redis);

const server = app.listen(config.port, () => {
  console.log(`SmartGN API Gateway listening on port ${config.port}`);
  for (const [name, url] of Object.entries(config.services)) {
    console.log(`  ${name} -> ${url}`);
  }
  stopAdminRegistration = startAdminRegistration(config);
});

let stopAdminRegistration = () => {};

const shutdown = (signal) => {
  console.log(`${signal} received, shutting down`);
  server.close(() => {
    if (redis?.isOpen) redis.destroy();
    process.exit(0);
  });
  stopAdminRegistration();
  setTimeout(() => process.exit(1), 5000).unref();
};
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
