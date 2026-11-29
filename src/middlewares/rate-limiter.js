import rateLimit from 'express-rate-limit';
import { RedisStore } from 'rate-limit-redis';
import { sendError } from './http-errors.js';

const handler = (req, res) => sendError(req, res, 429, 'Too many requests, try again later');

export function createRateLimiters({ rateLimit: cfg }, redis) {
  if (cfg.redisUrl && !redis) throw new Error('Redis rate limit store is missing');
  const common = {
    windowMs: cfg.windowMs,
    standardHeaders: true,
    legacyHeaders: false,
    handler,
  };

  const limiter = (namespace, options) => rateLimit({
    ...common,
    ...options,
    ...(redis && { store: new RedisStore({
      prefix: `smartgn:gateway:limit:${namespace}:`,
      sendCommand: (...args) => redis.sendCommand(args, { abortSignal: AbortSignal.timeout(2000) }),
    }) }),
  });
  const general = limiter('general', {
    limit: cfg.max,
    skip: (req) => req.method === 'OPTIONS' || ['/health', '/ready'].includes(req.path),
  });

  // Stricter limit against credential stuffing / brute force.
  const signIn = limiter('signin', { limit: cfg.signInMax });
  const checkoutEmail = limiter('checkout-email', { limit: cfg.signInMax });
  const recoveryEmail = limiter('recovery-email', { limit: cfg.signInMax });

  return { general, signIn, checkoutEmail, recoveryEmail };
}
