import 'dotenv/config';

const integer = (env, key, fallback, max = 2147483647) => {
  const raw = env[key] ?? String(fallback);
  if (!/^\d+$/.test(raw) || Number(raw) < 1 || Number(raw) > max) {
    throw new Error(`${key} must be a positive integer up to ${max}`);
  }
  return Number(raw);
};

function providerReceiptConfig(env) {
  const resendSecret = env.RESEND_WEBHOOK_SECRET || '';
  const twilioToken = env.TWILIO_RECEIPTS_AUTH_TOKEN || '';
  const user = env.INFOBIP_RECEIPTS_USER || '';
  const password = env.INFOBIP_RECEIPTS_PASSWORD || '';
  let origin;
  if (resendSecret && !/^whsec_[A-Za-z0-9+/]{22,}=*$/.test(resendSecret)) {
    throw new Error('RESEND_WEBHOOK_SECRET must be a Resend webhook signing key');
  }
  if (twilioToken) {
    try {
      const url = new URL(env.PROVIDER_RECEIPTS_ORIGIN);
      if (url.protocol !== 'https:' || url.username || url.password ||
          url.pathname !== '/' || url.search || url.hash) throw new Error();
      origin = url.origin;
    } catch {
      throw new Error('PROVIDER_RECEIPTS_ORIGIN must be the public HTTPS Gateway origin');
    }
  }
  if ((user || password) && (!/^[A-Za-z0-9_-]+$/.test(user) || Buffer.byteLength(password) < 32)) {
    throw new Error('Infobip receipt authentication requires a username and a password of at least 32 bytes');
  }
  return {
    origin,
    resendSecret,
    twilioToken,
    infobipAuthorization: user ? `Basic ${Buffer.from(`${user}:${password}`).toString('base64')}` : '',
  };
}

export function loadConfig(env = process.env) {
  if (!env.JWT_SECRET || Buffer.byteLength(env.JWT_SECRET) < 32 ||
      /^(change-me|replace-)/i.test(env.JWT_SECRET)) {
    throw new Error('JWT_SECRET must contain at least 32 bytes and match IAM');
  }
  const services = {};
  const redisUrl = env.RATE_LIMIT_REDIS_URL || '';
  if (redisUrl) {
    let endpoint;
    try {
      endpoint = new URL(redisUrl);
    } catch {
      throw new Error('RATE_LIMIT_REDIS_URL must be a Redis endpoint');
    }
    if (!['redis:', 'rediss:'].includes(endpoint.protocol) || !endpoint.hostname ||
        endpoint.search || endpoint.hash) {
      throw new Error('RATE_LIMIT_REDIS_URL must be a Redis endpoint');
    }
  } else if (env.NODE_ENV === 'production') {
    throw new Error('RATE_LIMIT_REDIS_URL is required in production');
  }
  const trustProxyHops = env.TRUST_PROXY_HOPS === '0' || !env.TRUST_PROXY_HOPS
    ? 0 : integer(env, 'TRUST_PROXY_HOPS', 1, 10);
  for (const [name, key, port] of [
    ['iam', 'IAM_URL', 8080], ['installation', 'INSTALLATION_URL', 8081],
    ['support', 'SUPPORT_URL', 8082], ['payments', 'PAYMENTS_URL', 8083],
    ['alerting', 'ALERTING_URL', 8086], ['monitoring', 'MONITORING_URL', 8084],
  ]) {
    const url = new URL(env[key] || `http://localhost:${port}`);
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password ||
        url.pathname !== '/' || url.search || url.hash) {
      throw new Error(`${key} must be an HTTP(S) service origin without credentials`);
    }
    services[name] = url.origin;
  }
  return {
    port: integer(env, 'API_PORT', 8000, 65535),
    corsOrigins: (env.CORS_ORIGINS ?? '').split(',').map((v) => v.trim()).filter(Boolean),
    trustProxyHops,
    rateLimit: {
      redisUrl,
      windowMs: integer(env, 'RATE_LIMIT_WINDOW_MS', 60000),
      max: integer(env, 'RATE_LIMIT_MAX', 100),
      signInMax: integer(env, 'RATE_LIMIT_SIGN_IN_MAX', 10),
    },
    proxyTimeoutMs: integer(env, 'PROXY_TIMEOUT_MS', 10000),
    providerReceipts: providerReceiptConfig(env),
    jwt: {
      secret: env.JWT_SECRET,
      issuer: env.JWT_ISSUER || 'smartgn-iam-service',
      audience: env.JWT_AUDIENCE || 'smartgn-api',
      internalServiceToken: env.INTERNAL_SERVICE_TOKEN || '',
    },
    services,
  };
}
