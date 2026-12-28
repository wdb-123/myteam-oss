#!/usr/bin/env node
// 手机遥控联调：本地起一个转发服务器，这个脚本扮演手机（用浏览器同款的 WebCrypto），
// MyteamSmokeTests --remote-live 扮演 Mac。走完登记、配对、派任务、收回复。
// 用临时数据库，不连线上，不动应用的登录状态。
//   swift build --product MyteamSmokeTests && node scripts/check-remote-e2e.mjs
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'myteam-remote-'));
Object.assign(process.env, { DB_PATH: path.join(dir, 'e2e.db'), ADMIN_TOKEN: 'e2e', MAIL_PROVIDER: 'console', GITHUB_REPO: '' });
const log = console.log;
console.log = () => {};
const { server } = await import(path.join(root, 'website/server/server.mjs'));
await new Promise((r) => server.listen(0, '127.0.0.1', r));
console.log = log;
const base = `http://127.0.0.1:${server.address().port}`;
const db = new DatabaseSync(process.env.DB_PATH);
const email = 'e2e@example.com';

const call = async (method, p, headers, body) => {
  const r = await fetch(base + p, { method, headers: { 'Content-Type': 'application/json', ...headers }, body: body && JSON.stringify(body) });
  return { status: r.status, cookie: r.headers.get('set-cookie'), ...(await r.json()) };
};
async function login(client) {
  db.prepare('UPDATE login_codes SET created_at = created_at - 120000 WHERE email = ?').run(email);
  const { devCode } = await call('POST', '/api/auth/code', {}, { email });
  const r = await call('POST', '/api/auth/verify', {}, { email, code: devCode, client });
  assert.equal(r.status, 200);
  return client === 'app' ? r.token : { cookie: r.cookie.split(';')[0] };
}

// ---- 手机端的加密：和 Sources/MyteamCore/RemoteRelay.swift 是同一套算法 ----
const { subtle } = globalThis.crypto;
const enc = new TextEncoder(), dec = new TextDecoder();
const b64 = (u) => Buffer.from(u).toString('base64');
const raw = (s) => new Uint8Array(Buffer.from(s, 'base64'));
async function sharedKey(mine, peerKey, macId, phoneId) {
  const peer = await subtle.importKey('raw', raw(peerKey), { name: 'ECDH', namedCurve: 'P-256' }, false, []);
  const bits = await subtle.deriveBits({ name: 'ECDH', public: peer }, mine, 256);
  const hk = await subtle.importKey('raw', bits, 'HKDF', false, ['deriveKey']);
  return subtle.deriveKey({ name: 'HKDF', hash: 'SHA-256', salt: enc.encode('myteam-remote-v1'), info: enc.encode(`${macId}|${phoneId}`) },
    hk, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}
async function seal(packet, key, from, to) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await subtle.encrypt({ name: 'AES-GCM', iv, additionalData: enc.encode(`${from}>${to}`) }, key, enc.encode(JSON.stringify(packet)));
  return b64(Buffer.concat([iv, new Uint8Array(ct)]));
}
async function open(body, key, from, to) {
  const data = raw(body);
  const plain = await subtle.decrypt({ name: 'AES-GCM', iv: data.slice(0, 12), additionalData: enc.encode(`${from}>${to}`) }, key, data.slice(12));
  return JSON.parse(dec.decode(plain));
}
async function confirmationCode(macKey, phoneKey) {
  const digest = new Uint8Array(await subtle.digest('SHA-256', Buffer.concat([enc.encode('myteam-remote-code-v1'), raw(macKey), raw(phoneKey)])));
  return String(new DataView(digest.buffer).getUint32(0) % 1000000).padStart(6, '0');
}

let mac;
try {
  const macToken = await login('app');
  const phone = await login('web');
  const keys = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
  const phoneKey = b64(new Uint8Array(await subtle.exportKey('raw', keys.publicKey)));
  const phoneId = (await call('POST', '/api/remote/devices', phone, { kind: 'phone', name: 'iPhone', publicKey: phoneKey })).device.id;

  const lines = [];
  let errors = '';
  mac = spawn(path.join(root, '.build/debug/MyteamSmokeTests'), ['--remote-live', base, macToken]);
  mac.stdout.on('data', (d) => lines.push(...String(d).split('\n').filter(Boolean)));
  mac.stderr.on('data', (d) => { errors += d; });
  const exited = new Promise((r) => mac.on('exit', r));
  const until = async (test, what) => {
    for (let i = 0; i < 300; i++) { const v = await test(); if (v) return v; await new Promise((r) => setTimeout(r, 100)); }
    throw new Error(`等不到：${what}\n${lines.join('\n')}\n${errors}`);
  };

  const macId = (await until(() => lines.find((l) => l.startsWith('REGISTERED ')), 'Mac 登记')).slice(11);
  const macDevice = (await call('GET', '/api/remote/devices', phone)).devices.find((d) => d.id === macId);
  assert.equal((await call('POST', '/api/remote/links', phone, { id: macId })).link, 'pending');
  await until(async () => (await call('GET', '/api/remote/devices', phone)).devices.find((d) => d.id === macId)?.link === 'approved', 'Mac 同意');
  const shown = (await until(() => lines.find((l) => l.startsWith('CODE ')), '确认码')).slice(5);
  assert.equal(shown, await confirmationCode(macDevice.publicKey, phoneKey), '两端算出同一个确认码');

  const key = await sharedKey(keys.privateKey, macDevice.publicKey, macId, phoneId);
  const task = { v: 1, t: 'task', id: 'e2e-task-1', ts: Date.now(), member: 'xdec', text: '帮我看一下今天的回归结果' };
  const sent = await call('POST', '/api/remote/messages', phone, { to: macId, body: await seal(task, key, phoneId, macId) });
  assert.equal(sent.status, 200);
  const stored = db.prepare('SELECT body FROM remote_messages WHERE id = ?').get(sent.id).body;
  assert.ok(!stored.includes('回归') && !Buffer.from(stored, 'base64').toString('utf8').includes('回归'), '服务器上存的是密文');

  const got = await call('GET', '/api/remote/poll?wait=20', phone);
  assert.equal(got.messages.length, 1);
  const reply = await open(got.messages[0].body, key, macId, phoneId);
  assert.deepEqual([reply.t, reply.id, reply.member, reply.text], ['reply', 'e2e-task-1', 'xdec', '收到：帮我看一下今天的回归结果']);
  assert.equal(await exited, 0, errors);
  await call('GET', `/api/remote/poll?after=${got.messages[0].id}`, phone);
  assert.equal(db.prepare('SELECT COUNT(*) n FROM remote_messages').get().n, 0, '两端确认后服务器不留消息');
  log(`PASS: 手机遥控联调（确认码 ${shown}，登记、配对、加密派任务、加密回复、送达即删）`);
} finally {
  mac?.kill();
  db.close();
  server.close();
  server.closeAllConnections?.();
  fs.rmSync(dir, { recursive: true, force: true });
}
