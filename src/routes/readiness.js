export async function readiness(config, req, res, redis) {
  const dependencies = Object.fromEntries(await Promise.all(
    Object.entries(config.services).map(async ([name, origin]) => {
      try {
        const path = name === 'monitoring' ? '/ready' : '/actuator/health';
        const response = await fetch(`${origin}${path}`, {
          signal: AbortSignal.timeout(Math.min(config.proxyTimeoutMs, 2000)),
        });
        const body = await response.json();
        return [name, response.ok && body.status === 'UP' ? 'UP' : 'DOWN'];
      } catch { return [name, 'DOWN']; }
    }),
  ));
  if (redis) {
    try {
      const pong = await redis.sendCommand(['PING'], { abortSignal: AbortSignal.timeout(2000) });
      dependencies.rateLimit = pong === 'PONG' ? 'UP' : 'DOWN';
    } catch {
      dependencies.rateLimit = 'DOWN';
    }
  }
  const up = Object.values(dependencies).every((status) => status === 'UP');
  res.status(up ? 200 : 503).json({ status: up ? 'UP' : 'DOWN', dependencies });
}
