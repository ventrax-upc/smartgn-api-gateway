import { after, before, test } from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { createHmac } from 'node:crypto';
import { createApp } from '../src/app.js';
import { loadConfig } from '../src/config/env.js';

const origin = 'https://api.smartgn.example';
const callback = '/api/v1/provider-receipts';
const resendKey = Buffer.alloc(32, 42);
const twilioToken = 'test-twilio-account-token';
const serviceToken = 'test-internal-service-token';
const profileUser = 'test-whatsapp-receipts';
const profilePassword = 'test-profile-password-32-bytes-long';
const listen = (server) => new Promise(resolve =>
  server.listen(0, '127.0.0.1', () => resolve(`http://127.0.0.1:${server.address().port}`)));
const seen = [];
let gateway, backend, address;

before(async () => {
  backend = http.createServer(async (req, res) => {
    let body = '';
    for await (const chunk of req) body += chunk;
    const receipt = JSON.parse(body);
    seen.push({ url: req.url, authorization: req.headers.authorization, receipt });
    res.writeHead(receipt.providerMessageId === 'pending' ? 404 : 200);
    res.end('{}');
  });
  const config = loadConfig({
    JWT_SECRET: 'test-secret-of-at-least-32-bytes-long',
    INTERNAL_SERVICE_TOKEN: serviceToken,
    ALERTING_URL: await listen(backend),
    PROVIDER_RECEIPTS_ORIGIN: origin,
    RESEND_WEBHOOK_SECRET: 'whsec_' + resendKey.toString('base64'),
    TWILIO_RECEIPTS_AUTH_TOKEN: twilioToken,
    INFOBIP_RECEIPTS_USER: profileUser,
    INFOBIP_RECEIPTS_PASSWORD: profilePassword,
  });
  gateway = http.createServer(createApp(config));
  address = await listen(gateway);
});

after(() => {
  for (const server of [gateway, backend]) {
    server?.closeAllConnections();
    server?.close();
  }
});

function resend(body, ts = Math.floor(Date.now() / 1000)) {
  const id = 'msg_fixture';
  const signature = createHmac('sha256', resendKey).update(`${id}.${ts}.${body}`).digest('base64');
  return {
    'content-type': 'application/json',
    'svix-id': id,
    'svix-timestamp': String(ts),
    'svix-signature': 'v1,' + signature,
  };
}

const post = (provider, headers, body) =>
  fetch(`${address}${callback}/${provider}`, { method: 'POST', headers, body });

test('Resend authenticates exact bytes and a fresh timestamp before forwarding delivery', async () => {
  const payload = '{ "type":"email.delivered", "data":{"email_id":"resend-id"} }';
  const header = resend(payload);
  assert.equal((await post('resend', header, payload + ' ')).status, 403);
  assert.equal((await post('resend', resend(payload, 1234567890), payload)).status, 403);
  assert.equal(seen.length, 0);

  assert.equal((await post('resend', header, payload)).status, 200);
  assert.deepEqual(seen.pop(), {
    url: '/internal/v1/notification-receipts',
    authorization: 'Bearer ' + serviceToken,
    receipt: { channel: 'EMAIL', providerMessageId: 'resend-id', status: 'DELIVERED' },
  });
});

test('Resend retries tagged receipts without a committed notification and ignores unrelated IDs', async () => {
  const event = { type: 'email.failed', data: { email_id: 'pending' } };
  const untagged = JSON.stringify(event);
  assert.equal((await post('resend', resend(untagged), untagged)).status, 200);
  event.data.tags = { smartgn_source: 'alerting' };
  const tagged = JSON.stringify(event);
  assert.equal((await post('resend', resend(tagged), tagged)).status, 503);
  assert.equal(seen.pop().receipt.status, 'FAILED');
  seen.length = 0;
});

test('Twilio authenticates canonical public HTTPS URL and all signed form fields', async () => {
  const sid = 'SM' + 'a'.repeat(32);
  const value = new URLSearchParams({
    MessageStatus: 'undelivered', MessageSid: sid, ErrorCode: '30003', To: '+51955555555',
  });
  const signature = createHmac('sha1', twilioToken)
    .update(origin + callback + '/twilio' + 'ErrorCode30003MessageSid' + sid +
      'MessageStatusundeliveredTo+51955555555').digest('base64');
  const header = { 'content-type': 'application/x-www-form-urlencoded', 'x-twilio-signature': signature };
  const forged = new URLSearchParams(value);
  forged.set('MessageStatus', 'delivered');
  assert.equal((await post('twilio', header, forged.toString())).status, 403);
  assert.equal((await post('twilio', header, value.toString())).status, 200);
  assert.deepEqual(seen.pop().receipt, {
    channel: 'SMS', providerMessageId: sid, status: 'FAILED',
    errorCode: 'TWILIO_30003', errorMessage: 'Provider reported TWILIO_30003',
  });
});

test('Infobip uses its profile Basic credential and only commits terminal WhatsApp states', async () => {
  const payload = JSON.stringify({
    results: [
      { messageId: 'operator', status: { groupId: 3, name: 'DELIVERED_TO_OPERATOR' } },
      { messageId: 'handset', status: { groupId: 3, name: 'DELIVERED_TO_HANDSET' } },
      { messageId: 'rejected', status: { groupId: 5 }, error: { name: 'ERROR_REJECTED' } },
    ],
  });
  const header = { 'content-type': 'application/json' };
  assert.equal((await post('infobip', header, payload)).status, 403);
  header.authorization = 'Basic ' + Buffer.from(`${profileUser}:${profilePassword}`).toString('base64');
  assert.equal((await post('infobip', header, payload)).status, 200);
  assert.deepEqual(Object.fromEntries(seen.splice(0).map(({ receipt }) =>
    [receipt.providerMessageId, [receipt.channel, receipt.status]])), {
    handset: ['WHATSAPP', 'DELIVERED'],
    rejected: ['WHATSAPP', 'FAILED'],
  });
});
