import { createHmac, timingSafeEqual } from 'node:crypto';
import express from 'express';
import { sendError } from '../middlewares/http-errors.js';

const PATH = '/api/v1/provider-receipts';
const body = express.raw({
  type: ['application/json', 'application/x-www-form-urlencoded'],
  limit: '128kb',
  inflate: false,
});
const identifier = (value) => typeof value === 'string' && /^[A-Za-z0-9_-]{1,200}$/.test(value);

function matches(actual, expected) {
  const value = Buffer.from(actual ?? '');
  return value.length === expected.length && timingSafeEqual(value, expected);
}

function resendSignature(req, secret) {
  const id = req.get('svix-id');
  const timestamp = req.get('svix-timestamp');
  if (!identifier(id) || !/^\d{10}$/.test(timestamp ?? '') ||
      Math.abs(Date.now() / 1000 - Number(timestamp)) > 300) return false;
  const key = Buffer.from(secret.slice('whsec_'.length), 'base64');
  const signature = createHmac('sha256', key).update(`${id}.${timestamp}.`)
    .update(req.body).digest('base64');
  return (req.get('svix-signature') ?? '').split(' ').some(value =>
    matches(value, Buffer.from(`v1,${signature}`)));
}

function twilioParameters(req, config) {
  if (req.originalUrl !== `${PATH}/twilio`) return null;
  const params = new URLSearchParams(req.body.toString('utf8'));
  // Provider status callbacks use one value per form key. Reject ambiguous inputs.
  if (new Set(params.keys()).size !== params.size) return null;
  const fields = [...params.keys()].sort().map(key => key + params.get(key)).join('');
  const signature = createHmac('sha1', config.twilioToken)
    .update(config.origin + req.originalUrl + fields).digest('base64');
  return matches(req.get('x-twilio-signature'), Buffer.from(signature)) ? params : null;
}

function receipt(channel, id, status, errorCode, identified = true) {
  if (!identifier(id)) throw new Error('Invalid provider message ID');
  return {
    identified,
    data: {
      channel, providerMessageId: id, status, errorCode,
      errorMessage: errorCode ? `Provider reported ${errorCode}` : undefined,
    },
  };
}

function resendReceipts(req, config) {
  if (!req.is('application/json') || !resendSignature(req, config.resendSecret)) return null;
  const event = JSON.parse(req.body.toString('utf8'));
  const tagged = event?.data?.tags?.smartgn_source === 'alerting';
  if (event?.type === 'email.delivered') {
    return [receipt('EMAIL', event.data?.email_id, 'DELIVERED', undefined, tagged)];
  }
  if (event?.type === 'email.bounced' && event.data?.bounce?.type === 'Transient') return [];
  if (['email.bounced', 'email.failed', 'email.suppressed'].includes(event?.type)) {
    return [receipt('EMAIL', event.data?.email_id, 'FAILED', event.type, tagged)];
  }
  return [];
}

function twilioReceipts(req, config) {
  if (!req.is('application/x-www-form-urlencoded')) return null;
  const params = twilioParameters(req, config);
  if (!params) return null;
  const id = params.get('MessageSid');
  if (!/^(SM|MM)[0-9a-fA-F]{32}$/.test(id ?? '')) throw new Error('Invalid Twilio SID');
  const status = params.get('MessageStatus');
  if (status === 'delivered') return [receipt('SMS', id, 'DELIVERED')];
  if (['failed', 'undelivered', 'canceled'].includes(status)) {
    const code = params.get('ErrorCode');
    const error = /^\d{1,10}$/.test(code ?? '') ? code : status;
    return [receipt('SMS', id, 'FAILED', `TWILIO_${error}`)];
  }
  return [];
}

function infobipReceipts(req, config) {
  if (!req.is('application/json') ||
      !matches(req.get('authorization'), Buffer.from(config.infobipAuthorization))) return null;
  const payload = JSON.parse(req.body.toString('utf8'));
  if (!Array.isArray(payload?.results) || payload.results.length > 100) {
    throw new Error('Invalid Infobip delivery reports');
  }
  const reports = [];
  for (const result of payload.results) {
    const status = result?.status;
    if (!status) continue;
    const tagged = result.callbackData === 'smartgn-alerting';
    if (status.name === 'DELIVERED_TO_HANDSET' && status.groupId === 3) {
      reports.push(receipt('WHATSAPP', result.messageId, 'DELIVERED', undefined, tagged));
    } else if ([2, 4, 5].includes(status.groupId)) {
      const errorCode = /^[A-Z0-9_]{1,60}$/.test(result.error?.name ?? '')
        ? result.error.name : String(status.groupId);
      reports.push(receipt('WHATSAPP', result.messageId, 'FAILED', `INFOBIP_${errorCode}`, tagged));
    }
  }
  return reports;
}

export function mountProviderReceipts(app, config) {
  const settings = config.providerReceipts;
  if (!settings) return;
  const providers = [
    ['resend', settings.resendSecret, resendReceipts],
    ['twilio', settings.twilioToken, twilioReceipts],
    ['infobip', settings.infobipAuthorization, infobipReceipts],
  ];
  for (const [provider, enabled, parse] of providers) {
    if (!enabled) continue;
    app.post(`${PATH}/${provider}`, (req, res, next) => {
      body(req, res, error => error
        ? sendError(req, res, error.status ?? 400, 'Invalid receipt request')
        : next());
    }, async (req, res) => {
      if (!Buffer.isBuffer(req.body)) return sendError(req, res, 400, 'Invalid receipt request');
      let receipts;
      try {
        receipts = parse(req, settings);
      } catch {
        return sendError(req, res, 400, 'Invalid provider receipt');
      }
      if (!receipts) return sendError(req, res, 403, 'Invalid provider authentication');
      const token = config.jwt.internalServiceToken;
      if (!token) return sendError(req, res, 503, 'Receipt service unavailable');
      const timeout = AbortSignal.timeout(Math.min(config.proxyTimeoutMs, 5000));
      try {
        for (let index = 0; index < receipts.length; index += 8) {
          await Promise.all(receipts.slice(index, index + 8).map(async ({ data, identified }) => {
            const upstream = await fetch(`${config.services.alerting}/internal/v1/notification-receipts`, {
              method: 'POST',
              redirect: 'error',
              signal: timeout,
              headers: {
                authorization: `Bearer ${token}`,
                'content-type': 'application/json',
                'x-correlation-id': req.id,
              },
              body: JSON.stringify(data),
            });
            await upstream.body?.cancel();
            // Untagged account-level activity may belong to other services.
            if (!upstream.ok && (identified || upstream.status !== 404)) {
              throw new Error('Receipt service did not persist the receipt');
            }
          }));
        }
        res.status(200).json({ received: true });
      } catch {
        sendError(req, res, 503, 'Receipt service unavailable');
      }
    });
  }
}
