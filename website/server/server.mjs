#!/usr/bin/env node
// Myteam 官网服务：静态页面 + 邮箱验证码账号 + 埋点事件 + 数据看板接口 + 手机遥控的配对与转发。
// 只用 Node 自带模块（需要 Node 22.13+，内置 node:sqlite），不需要 npm install。
//
//   node website/server/server.mjs            本地运行，默认 http://127.0.0.1:8765
//
// 环境变量见 website/server/README.md。
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { openStore } from './store.mjs';
import { createMailer } from './mailer.mjs';
import { createGithub, snapshotRows } from './github.mjs';

const here = path.dirname(fileURLToPath(import.meta.url));
const env = process.env;
const config = {
  host: env.HOST || '127.0.0.1',
  port: Number(env.PORT || 8765),
  siteDir: path.resolve(env.SITE_DIR || path.join(here, '..')),
  dbPath: env.DB_PATH || path.join(here, 'data', 'myteam-site.db'),
  production: env.NODE_ENV === 'production',
  cookieSecure: env.COOKIE_SECURE ? env.COOKIE_SECURE === '1' : env.NODE_ENV === 'production',
  secret: env.APP_SECRET || '',
  adminToken: env.ADMIN_TOKEN || '',
  sessionDays: Number(env.SESSION_DAYS || 30),
  trustProxy: env.TRUST_PROXY === '1',
  retentionDays: Number(env.EVENT_RETENTION_DAYS ?? 400),
  githubRepo: env.GITHUB_REPO ?? 'wdb-123/myteam-oss',
  githubToken: env.GITHUB_TOKEN || '',
};

if (!config.secret) {
  if (config.production) { console.error('生产环境必须设置 APP_SECRET'); process.exit(1); }
  config.secret = 'dev-secret-not-for-production';
}
if (!config.adminToken) {
  if (config.production) { console.error('生产环境必须设置 ADMIN_TOKEN'); process.exit(1); }
  config.adminToken = crypto.randomBytes(12).toString('base64url');
  console.log(`[开发] 数据看板口令（本次启动有效）：${config.adminToken}`);
}

const store = openStore(config.dbPath, config.secret, { retentionDays: config.retentionDays });
const mailer = createMailer(env);
const github = createGithub({ repo: config.githubRepo, token: config.githubToken });

/* ---------------- 小工具 ---------------- */
const EMAIL_RE = /^[^\s@]{1,64}@[^\s@]{1,190}\.[^\s@]{2,24}$/;
const EVENT_RE = /^[a-z][a-z0-9_]{1,47}$/;
const COOKIE = 'mt_session';

function send(res, status, body, headers = {}) {
  const data = body === undefined ? '' : JSON.stringify(body);
  res.writeHead(status, { 'Content-Type': 'application/json; charset=utf-8', 'Cache-Control': 'no-store', ...headers });
  res.end(data);
}

function readBody(req, limit = 32 * 1024) {
  return new Promise((resolve, reject) => {
    let size = 0; const chunks = [];
    req.on('data', (c) => {
      size += c.length;
      if (size > limit) { reject(Object.assign(new Error('too large'), { status: 413 })); req.destroy(); return; }
      chunks.push(c);
    });
    req.on('end', () => {
      if (!chunks.length) return resolve({});
      try { resolve(JSON.parse(Buffer.concat(chunks).toString('utf8'))); }
      catch { reject(Object.assign(new Error('bad json'), { status: 400 })); }
    });
    req.on('error', reject);
  });
}

function clientIp(req) {
  if (config.trustProxy) {
    // 取最后一跳：由我们自己的反向代理追加，客户端伪造不了
    const fwd = req.headers['x-forwarded-for'];
    if (fwd) return String(fwd).split(',').pop().trim();
  }
  return req.socket.remoteAddress || '';
}

function parseCookies(req) {
  const out = {};
  for (const part of String(req.headers.cookie || '').split(';')) {
    const i = part.indexOf('=');
    if (i > 0) out[part.slice(0, i).trim()] = decodeURIComponent(part.slice(i + 1).trim());
  }
  return out;
}

function sessionToken(req) {
  const auth = req.headers.authorization || '';
  const token = auth.startsWith('Bearer ') ? auth.slice(7).trim() : parseCookies(req)[COOKIE] || '';
  // A scoped token must also be unusable against a pre-pairing server after a rollback.
  if (token.startsWith('mtpair.')) return scopedToken(token);
  return token;
}

function scopedToken(token) {
  return crypto.createHmac('sha256', config.secret).update(token).digest('base64url');
}

function cookieHeader(value, maxAge) {
  return `${COOKIE}=${value}; Path=/; HttpOnly; SameSite=Lax; Max-Age=${maxAge}${config.cookieSecure ? '; Secure' : ''}`;
}

// 进程内限流：key -> [时间戳...]。单实例够用；多实例部署时换成共享存储。
const hits = new Map();
function limited(key, max, windowMs) {
  const now = Date.now();
  const list = (hits.get(key) || []).filter((t) => now - t < windowMs);
  if (list.length >= max) { hits.set(key, list); return true; }
  list.push(now); hits.set(key, list);
  return false;
}
setInterval(() => {
  const now = Date.now();
  for (const [k, v] of hits) if (!v.length || now - v[v.length - 1] > 3600_000) hits.delete(k);
}, 600_000).unref();

// 同源检查：浏览器带 Origin 时必须是本站；应用（无 Origin）用 Bearer。
function sameOrigin(req) {
  const origin = req.headers.origin;
  if (!origin) return true;
  try { return new URL(origin).host === req.headers.host; } catch { return false; }
}

function cleanText(v, max) {
  return typeof v === 'string' ? v.trim().slice(0, max) : '';
}

/* ---------------- 账号 ---------------- */
const emailEnabled = !config.production || mailer.kind !== 'console';
const sending = new Set();
async function requestCode(req, res) {
  if (!emailEnabled) return send(res, 503, { error: 'mail_unavailable',
    message: '邮箱登录暂未开放。连接 iPhone 请在 Mac 设置中点「配对 iPhone」，扫码或输入配对码。' });
  const body = await readBody(req);
  const email = cleanText(body.email, 254).toLowerCase();
  if (!EMAIL_RE.test(email)) return send(res, 400, { error: 'invalid_email', message: '邮箱格式不对' });
  const ip = clientIp(req);
  if (limited(`code-ip:${ip}`, 20, 3600_000)) return send(res, 429, { error: 'rate_limited', message: '请求太频繁，请稍后再试' });
  const wait = store.codeCooldown(email, 60, 5);
  if (wait > 0) return send(res, 429, { error: 'rate_limited', retryAfter: wait, message: `请 ${wait} 秒后再获取验证码` });

  const code = String(crypto.randomInt(0, 1_000_000)).padStart(6, '0');
  if (sending.has(email)) return send(res, 429, { error: 'rate_limited', message: '邮件正在发送，请稍候' });
  sending.add(email);
  try {
    await mailer.sendCode(email, code);
  } catch (e) {
    console.error('[邮件] 发送失败');
    return send(res, 502, { error: 'mail_failed', message: '验证码邮件发送失败，请稍后再试' });
  } finally { sending.delete(email); }
  store.saveCode(email, code, 10 * 60);
  const out = { ok: true, resendAfter: 60 };
  if (mailer.kind === 'console' && !config.production) out.devCode = code; // 本地开发直接回显
  send(res, 200, out);
}

async function verifyCode(req, res) {
  if (!emailEnabled) return send(res, 503, { error: 'mail_unavailable', message: '邮箱登录暂未开放，请使用 Mac 配对码。' });
  const body = await readBody(req);
  const email = cleanText(body.email, 254).toLowerCase();
  const code = cleanText(body.code, 12).replace(/\s/g, '');
  const client = body.client === 'app' ? 'app' : 'web';
  if (!EMAIL_RE.test(email) || !/^\d{6}$/.test(code)) return send(res, 400, { error: 'invalid_code', message: '请输入 6 位验证码' });
  if (limited(`verify-ip:${clientIp(req)}`, 30, 600_000)) return send(res, 429, { error: 'rate_limited', message: '尝试次数过多，请稍后再试' });

  const result = store.consumeCode(email, code);
  if (!result.ok) {
    const msg = { expired: '验证码已过期，请重新获取', too_many: '错误次数过多，请重新获取验证码', wrong: '验证码不正确' }[result.reason] || '验证码不正确';
    return send(res, 400, { error: 'invalid_code', reason: result.reason, message: msg });
  }

  const name = cleanText(body.name, 40);
  const { user, isNew } = store.upsertUser(email, name, client);
  const token = crypto.randomBytes(32).toString('base64url');
  store.createSession(token, user.id, client, cleanText(body.device, 120), config.sessionDays);

  const base = { client, user_id: user.id, anon_id: cleanText(body.anonId, 64), app_version: cleanText(body.appVersion, 32) };
  if (isNew) store.addEvent({ ...base, name: 'account_signup', props: { client } });
  store.addEvent({ ...base, name: 'account_login', props: { client, isNew } });

  const payload = { ok: true, isNew, user: publicUser(user) };
  if (client === 'app') return send(res, 200, { ...payload, token });
  send(res, 200, payload, { 'Set-Cookie': cookieHeader(token, config.sessionDays * 86400) });
}

function publicUser(u) {
  return { id: u.id, email: u.email.startsWith('device:') ? '' : u.email, name: u.name || '', createdAt: u.created_at };
}

function me(req, res) {
  const user = store.userForSession(sessionToken(req));
  // 未登录返回 200 + null，免得浏览器控制台每次都报 401
  if (!user) return send(res, 200, { user: null, emailEnabled });
  send(res, 200, { user: publicUser(user) });
}

async function updateMe(req, res) {
  const user = store.userForSession(sessionToken(req));
  if (!user) return send(res, 401, { error: 'unauthorized' });
  const body = await readBody(req);
  const name = cleanText(body.name, 40);
  store.updateName(user.id, name);
  send(res, 200, { user: publicUser({ ...user, name }) });
}

// 注销账号：需要再输入一遍邮箱确认。删除账号、会话、验证码，历史统计去掉与账号的关联。
async function deleteMe(req, res) {
  const token = sessionToken(req);
  const user = store.userForSession(token);
  if (!user) return send(res, 401, { error: 'unauthorized' });
  const body = await readBody(req);
  if (cleanText(body.confirm, 254).toLowerCase() !== user.email) {
    return send(res, 400, { error: 'confirm_mismatch', message: '请输入当前账号的邮箱确认注销' });
  }
  store.deleteUser(user.id);
  store.addEvent({ name: 'account_delete', client: req.headers.authorization ? 'app' : 'web' });
  send(res, 200, { ok: true }, { 'Set-Cookie': cookieHeader('', 0) });
}

function logout(req, res) {
  const token = sessionToken(req);
  const user = token && store.userForSession(token, true);
  const device = user && store.deviceForSession(user.sid);
  if (device) {   // 退出登录即取消这台设备的遥控资格
    const peers = store.linksOf(device.id).map((l) => (l.mac_id === device.id ? l.phone_id : l.mac_id));
    store.removeDevice(device.id);
    wake(device.id);
    peers.forEach(wake);
  }
  if (token) store.revokeSession(token);
  if (user?.email.startsWith('device:') && user.client === 'app') {
    store.deleteUser(user.id);
    return send(res, 200, { ok: true });
  }
  if (user) store.addEvent({ name: 'account_logout', user_id: user.id, client: req.headers.authorization ? 'app' : 'web' });
  send(res, 200, { ok: true }, { 'Set-Cookie': cookieHeader('', 0) });
}

/* ---------------- 手机遥控：配对与转发 ----------------
   登录过的设备沿用邮箱会话，新设备可申请单台 Mac 专用的设备会话。
   两种方式均须 Mac 确认；消息由两端加密，服务器只负责转发。 */
const KEY_RE = /^[A-Za-z0-9+/_=-]{32,200}$/;
const ONLINE_MS = 75_000;      // 轮询最长挂起 50 秒，超过 75 秒没来就算离线
const MAX_WAIT = 50;           // 秒；要小于反向代理的读超时（Nginx 配置里是 60 秒）
const MAX_BODY = 64 * 1024;    // 单条消息密文上限（字符）
const waiters = new Map();     // 设备内部编号 -> Set<唤醒函数>

function wake(deviceId) {
  for (const fn of [...(waiters.get(deviceId) || [])]) fn();
}

function remoteAuth(req, res, { needDevice = true } = {}) {
  const user = store.userForSession(sessionToken(req), true);
  if (!user) { send(res, 401, { error: 'unauthorized' }); return null; }
  const device = store.deviceForSession(user.sid);
  if (user.client.startsWith('pair:')) {
    user.mac = user.client.slice(5);
    const mac = store.deviceByPid(user.id, user.mac);
    if (!mac || !device || store.linkStatus(mac.id, device.id) === 'none') {
      send(res, 401, { error: 'pair_expired' }); return null;
    }
  }
  if (needDevice && !device) { send(res, 409, { error: 'no_device', message: '这台设备还没有登记' }); return null; }
  return { user, device };
}

// Only the Mac holds an account session. A code grants one pending request, never account access.
const invites = new Map();
function startRemote(req, res) {
  if (limited('start:' + clientIp(req), 10, 3600_000)) return send(res, 429, { error: 'rate_limited' });
  const { user } = store.upsertUser('device:' + crypto.randomUUID(), '这台 Mac', 'device');
  const token = crypto.randomBytes(32).toString('base64url');
  store.createSession(token, user.id, 'app', 'Myteam Mac', 365);
  send(res, 200, { token, user: publicUser(user) });
}

function pruneInvites() {
  for (const [code, entry] of invites) if (entry.until <= Date.now()) invites.delete(code);
}
setInterval(() => { pruneInvites(); store.prunePairedPhones(); }, 30_000).unref();

async function invitePhone(req, res) {
  const body = await readBody(req);
  const ctx = remoteAuth(req, res);
  if (!ctx) return;
  const { user, device } = ctx;
  if (device.kind !== 'mac' || user.client !== 'app') return send(res, 403, { error: 'mac_only' });
  pruneInvites();
  if (body.cancel) {
    if (invites.get(body.cancel)?.pid === device.pid) invites.delete(body.cancel);
    return send(res, 200, { ok: true });
  }
  if (limited('invite:' + device.pid, 15, 60_000)) return send(res, 429, { error: 'rate_limited' });
  for (const [code, entry] of invites) if (entry.pid === device.pid) invites.delete(code);
  let code;
  do { code = String(crypto.randomInt(100_000_000)).padStart(8, '0'); } while (invites.has(code));
  invites.set(code, { pid: device.pid, key: device.public_key, owner: user.id, until: Date.now() + 120_000 });
  send(res, 200, { code });
}

async function claimPhone(req, res) {
  const body = await readBody(req);
  if (limited('claim:' + clientIp(req), 10, 60_000)) return send(res, 429, { error: 'rate_limited', message: '尝试次数过多，请稍后再试。' });
  const key = cleanText(body.publicKey, 200);
  if (!KEY_RE.test(key)) return send(res, 400, { error: 'invalid_device' });
  if (body.browser && store.userForSession(sessionToken(req))) {
    return send(res, 409, { error: 'signed_in', message: '已有账号登录，请刷新页面。' });
  }
  const invite = invites.get(body.code);
  const mac = invite && store.deviceByPid(invite.owner, invite.pid);
  if (!mac || mac.public_key !== invite.key || invite.until <= Date.now() ||
      (body.mac && body.mac !== mac.pid) || (body.macKey && body.macKey !== mac.public_key)) {
    return send(res, 400, { error: 'invalid_invite', message: '配对码无效或已过期，请在 Mac 上刷新。' });
  }
  invites.delete(body.code);
  store.prunePairedPhones();
  const token = 'mtpair.' + crypto.randomBytes(32).toString('base64url');
  const internal = scopedToken(token);
  store.createSession(internal, mac.user_id, 'pair:' + mac.pid, 'Myteam iPhone', 365);
  const result = store.registerDevice(mac.user_id, store.userForSession(internal, true).sid, 'phone', body.browser ? 'Myteam · 手机浏览器' : 'Myteam · iPhone', key);
  if (result.error) {
    store.revokeSession(internal);
    return send(res, 409, { error: result.error, message: '配对设备已达上限，请在 Mac 上解除不用的设备。' });
  }
  store.requestLink(mac.id, result.device.id);
  wake(mac.id);
  const payload = { mac: mac.pid, publicKey: mac.public_key };
  if (body.browser) return send(res, 200, payload, { 'Set-Cookie': cookieHeader(token, 365 * 86400) });
  send(res, 200, { token, ...payload });
}

function publicDevice(d, self, links) {
  const out = { id: d.pid, kind: d.kind, name: d.name, publicKey: d.public_key, online: Date.now() - d.last_seen_at < ONLINE_MS,
    lastSeenAt: d.last_seen_at, self: !!self && d.id === self.id };
  if (self && d.kind !== self.kind) {
    const mac = self.kind === 'mac' ? self.id : d.id, phone = self.kind === 'mac' ? d.id : self.id;
    out.link = links.find((l) => l.mac_id === mac && l.phone_id === phone)?.status || 'none';
  }
  return out;
}

function deviceList(user, self) {
  const links = self ? store.linksOf(self.id) : [];
  return store.devicesForUser(user.id)
    .filter(d => !user.mac || d.pid === user.mac || d.id === self?.id).map((d) => publicDevice(d, self, links));
}

// 登记本机。Mac 只能用应用登录（Bearer），手机只能用网页登录（Cookie）。
async function remoteRegister(req, res) {
  const ctx = remoteAuth(req, res, { needDevice: false });
  if (!ctx) return;
  const body = await readBody(req);
  const kind = body.kind === 'mac' ? 'mac' : body.kind === 'phone' ? 'phone' : '';
  const publicKey = cleanText(body.publicKey, 200);
  if (!kind || !KEY_RE.test(publicKey)) return send(res, 400, { error: 'invalid_device' });
  if (ctx.user.mac && (kind !== 'phone' || publicKey !== ctx.device.public_key)) return send(res, 403, { error: 'pair_locked' });
  if ((kind === 'mac') !== (ctx.user.client === 'app')) return send(res, 403, { error: 'wrong_client', message: 'Mac 要在 Myteam 应用里登记，手机在网页里登记' });
  const result = store.registerDevice(ctx.user.id, ctx.user.sid, kind, cleanText(body.name, 60), publicKey);
  if (result.error) return send(res, 409, { error: result.error });
  if (result.created) store.addEvent({ name: 'remote_device_add', client: ctx.user.client, user_id: ctx.user.id, props: { kind } });
  send(res, 200, { device: publicDevice(result.device, result.device, []) });
}

function remoteDevices(req, res) {
  const ctx = remoteAuth(req, res, { needDevice: false });
  if (!ctx) return;
  send(res, 200, { self: ctx.device ? ctx.device.pid : null, devices: deviceList(ctx.user, ctx.device) });
}

// 移除一台设备：自己，或同账号下的另一台（手机丢了可以在 Mac 上踢掉）
async function remoteRemoveDevice(req, res) {
  const ctx = remoteAuth(req, res, { needDevice: false });
  if (!ctx) return;
  const body = await readBody(req);
  const target = body.id ? store.deviceByPid(ctx.user.id, body.id) : ctx.device;
  if (ctx.user.mac && target?.id !== ctx.device.id) return send(res, 403, { error: 'pair_locked' });
  if (!target) return send(res, 404, { error: 'not_found' });
  const peers = store.linksOf(target.id).map((l) => (l.mac_id === target.id ? l.phone_id : l.mac_id));
  store.removeDevice(target.id);
  wake(target.id);
  peers.forEach(wake);
  send(res, 200, { ok: true });
}

// 取出一对设备：本机和对端，必须同账号、一台 Mac 一台手机
async function remotePair(req, res) {
  const ctx = remoteAuth(req, res);
  if (!ctx) return null;
  const body = await readBody(req, 96 * 1024);
  const peer = store.deviceByPid(ctx.user.id, body.to ?? body.id);
  if (!peer || (ctx.user.mac && peer.pid !== ctx.user.mac) || peer.kind === ctx.device.kind) { send(res, 404, { error: 'not_found' }); return null; }
  const mac = ctx.device.kind === 'mac' ? ctx.device : peer, phone = ctx.device.kind === 'mac' ? peer : ctx.device;
  return { ...ctx, body, peer, mac, phone };
}

// 手机申请连接一台 Mac
async function remoteLinkRequest(req, res) {
  const p = await remotePair(req, res);
  if (!p) return;
  if (p.device.kind !== 'phone') return send(res, 403, { error: 'phone_only', message: '连接要从手机发起' });
  if (limited(`link:${p.user.id}`, 20, 3600_000)) return send(res, 429, { error: 'rate_limited' });
  if (p.user.mac && store.linkStatus(p.mac.id, p.phone.id) === 'none') return send(res, 401, { error: 'pair_expired' });
  const status = store.requestLink(p.mac.id, p.phone.id);
  wake(p.mac.id);
  send(res, 200, { link: status });
}

// Mac 同意一台手机
async function remoteLinkApprove(req, res) {
  const p = await remotePair(req, res);
  if (!p) return;
  if (p.device.kind !== 'mac') return send(res, 403, { error: 'mac_only', message: '只能在 Mac 上确认' });
  store.prunePairedPhones();
  if (!store.approveLink(p.mac.id, p.phone.id)) return send(res, 409, { error: 'no_request' });
  store.addEvent({ name: 'remote_paired', client: 'app', user_id: p.user.id });
  wake(p.phone.id);
  send(res, 200, { link: 'approved' });
}

// 任一端解除配对，或 Mac 拒绝申请
async function remoteLinkRemove(req, res) {
  const p = await remotePair(req, res);
  if (!p) return;
  store.removeLink(p.mac.id, p.phone.id);
  store.prunePairedPhones();
  wake(p.peer.id);
  send(res, 200, { link: 'none' });
}

// 给已配对的对端发一条消息（密文）
async function remoteSend(req, res) {
  const p = await remotePair(req, res);
  if (!p) return;
  if (store.linkStatus(p.mac.id, p.phone.id) !== 'approved') return send(res, 403, { error: 'not_paired', message: '这两台设备还没有配对' });
  const text = typeof p.body.body === 'string' ? p.body.body : '';
  if (!text || text.length > MAX_BODY) return send(res, 400, { error: 'invalid_body' });
  if (limited(`msg:${p.device.id}`, 240, 60_000)) return send(res, 429, { error: 'rate_limited' });
  const id = store.addMessage(p.peer.id, p.device.id, text);
  if (id == null) return send(res, 429, { error: 'queue_full', message: '对方积压的消息太多，等它上线后再发' });
  store.touchDevice(p.device.id);
  wake(p.peer.id);
  send(res, 200, { ok: true, id, peerOnline: Date.now() - p.peer.last_seen_at < ONLINE_MS });
}

// 长轮询收消息。after = 已收到的最后一条编号（服务器据此删除已送达的消息）；
// wait = 最多挂起几秒。有新消息、新的连接申请或配对变化时立即返回。
function remotePoll(req, res) {
  const ctx = remoteAuth(req, res);
  if (!ctx) return;
  const url = new URL(req.url, 'http://localhost');
  const after = Math.max(0, Math.floor(Number(url.searchParams.get('after')) || 0));
  const wait = Math.min(Math.max(Number(url.searchParams.get('wait')) || 0, 0), MAX_WAIT);
  const id = ctx.device.id;
  store.touchDevice(id);

  const reply = () => {
    const device = store.deviceForSession(ctx.user.sid);
    if (!device || !store.userForSession(sessionToken(req), true)) return send(res, 409, { error: 'no_device' });
    store.touchDevice(id);
    send(res, 200, { messages: store.takeMessages(id, after), devices: deviceList(ctx.user, device) });
  };
  const first = store.takeMessages(id, after);
  if (first.length || wait === 0) return reply();

  const set = waiters.get(id) || new Set();
  waiters.set(id, set);
  let timer;
  const done = (answer) => {
    clearTimeout(timer);
    set.delete(fire);
    if (!set.size) waiters.delete(id);
    if (answer) reply();
  };
  const fire = () => done(true);
  set.add(fire);
  timer = setTimeout(fire, wait * 1000);
  req.on('close', () => { if (!res.writableEnded) done(false); });
}

/* ---------------- 埋点 ---------------- */
async function ingest(req, res) {
  if (limited(`events-ip:${clientIp(req)}`, 600, 600_000)) return send(res, 429, { error: 'rate_limited' });
  const body = await readBody(req, 64 * 1024);
  const list = Array.isArray(body.events) ? body.events : (body.name ? [body] : []);
  const user = store.userForSession(sessionToken(req));
  const client = body.client === 'app' ? 'app' : 'web';
  const ua = cleanText(req.headers['user-agent'], 200);
  let accepted = 0;
  for (const e of list.slice(0, 25)) {
    if (!e || !EVENT_RE.test(e.name || '')) continue;
    // 账号事件只能由服务器自己记，防止伪造注册数
    if (e.name.startsWith('account_')) continue;
    let props = e.props && typeof e.props === 'object' && !Array.isArray(e.props) ? e.props : {};
    let json = JSON.stringify(props);
    if (json.length > 2048) { props = { truncated: true }; json = '{"truncated":true}'; }
    store.addEvent({
      name: e.name,
      client,
      anon_id: cleanText(body.anonId, 64),
      session_id: cleanText(body.sessionId, 64),
      user_id: user ? user.id : null,
      path: cleanText(e.path, 300),
      referrer: cleanText(e.referrer, 300),
      app_version: cleanText(body.appVersion, 32),
      ua,
      props,
    });
    accepted++;
  }
  send(res, 200, { ok: true, accepted });
}

/* ---------------- 数据看板 ---------------- */
function isAdmin(req, res) {
  const auth = req.headers.authorization || '';
  const given = Buffer.from(auth.startsWith('Bearer ') ? auth.slice(7) : '');
  const want = Buffer.from(config.adminToken);
  if (given.length !== want.length || !crypto.timingSafeEqual(given, want)) {
    limited(`admin-ip:${clientIp(req)}`, 1, 1); // 记录一次
    send(res, 401, { error: 'unauthorized' });
    return false;
  }
  return true;
}
const daysParam = (url) => Math.min(Math.max(Number(url.searchParams.get('days')) || 30, 1), 365);

function adminStats(req, url, res) {
  if (!isAdmin(req, res)) return;
  send(res, 200, store.stats(daysParam(url)));
}

const today = () => new Date(Date.now() + 8 * 3600_000).toISOString().slice(0, 10);
async function syncGithub(force) {
  const data = await github.read({ force });
  if (data) for (const row of snapshotRows(data, today())) store.saveGithubDay(row);
  return data;
}

async function adminGithub(req, url, res) {
  if (!isAdmin(req, res)) return;
  if (!github.enabled) return send(res, 200, { enabled: false });
  let live = null, error = null;
  try { live = await syncGithub(url.searchParams.get('refresh') === '1'); } catch (e) { error = e.message; }
  send(res, 200, { enabled: true, repo: config.githubRepo, live, error, daily: store.githubDaily(daysParam(url)) });
}

/* ---------------- 静态文件（支持 Range） ---------------- */
const TYPES = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8', '.png': 'image/png', '.jpg': 'image/jpeg', '.svg': 'image/svg+xml',
  '.mp4': 'video/mp4', '.dmg': 'application/x-apple-diskimage', '.zip': 'application/zip', '.ico': 'image/x-icon',
  '.txt': 'text/plain; charset=utf-8', '.webmanifest': 'application/manifest+json',
};
const HIDDEN = /^\/(server|notes)(\/|$)|^\/README\.md$|\/\./;

function serveStatic(req, res, url) {
  let rel;
  try { rel = decodeURIComponent(url.pathname); } catch { return send(res, 400, { error: 'bad path' }); }
  if (rel === '/admin' || rel === '/admin/') rel = '/admin.html';
  if (rel === '/privacy') rel = '/privacy.html';
  if (rel === '/remote' || rel === '/remote/') rel = '/remote.html';
  if (rel.endsWith('/')) rel += 'index.html';
  if (HIDDEN.test(rel)) return notFound(res);
  const file = path.join(config.siteDir, rel);
  if (!file.startsWith(config.siteDir + path.sep)) return notFound(res);
  let stat;
  try { stat = fs.statSync(file); } catch { return notFound(res); }
  if (!stat.isFile()) return notFound(res);

  const type = TYPES[path.extname(file).toLowerCase()] || 'application/octet-stream';
  const headers = {
    'Content-Type': type,
    'Accept-Ranges': 'bytes',
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'strict-origin-when-cross-origin',
    'Cache-Control': /\.(mp4|png|jpg|dmg|zip)$/.test(file) ? 'public, max-age=3600' : 'no-cache',
  };
  if (rel === '/admin.html' || rel === '/remote.html') { headers['X-Robots-Tag'] = 'noindex'; headers['X-Frame-Options'] = 'DENY'; }
  let start = 0, end = stat.size - 1, status = 200;
  const range = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range || '');
  if (range && (range[1] || range[2])) {
    if (range[1] === '') { start = Math.max(0, stat.size - Number(range[2])); }
    else { start = Number(range[1]); if (range[2]) end = Math.min(Number(range[2]), stat.size - 1); }
    if (start >= stat.size || start > end) {
      res.writeHead(416, { 'Content-Range': `bytes */${stat.size}` }); return res.end();
    }
    status = 206;
    headers['Content-Range'] = `bytes ${start}-${end}/${stat.size}`;
  }
  headers['Content-Length'] = end - start + 1;

  // 安装包真实下载数：从文件开头开始的 GET 才算一次
  if (req.method === 'GET' && rel.startsWith('/downloads/') && start === 0) {
    store.addEvent({ name: 'download_file', client: 'web', ua: cleanText(req.headers['user-agent'], 200),
      user_id: store.userForSession(sessionToken(req))?.id ?? null, props: { file: path.basename(file) } });
  }

  res.writeHead(status, headers);
  if (req.method === 'HEAD') return res.end();
  fs.createReadStream(file, { start, end }).on('error', () => res.destroy()).pipe(res);
}

function notFound(res) {
  res.writeHead(404, { 'Content-Type': 'text/plain; charset=utf-8' });
  res.end('Not found');
}

/* ---------------- 路由 ---------------- */
const routes = {
  'GET /api/auth/options': (_, res) => send(res, 200, { email: emailEnabled, pairing: true }),
  'POST /api/remote/start': startRemote,
  'POST /api/remote/invite': invitePhone,
  'POST /api/remote/claim': claimPhone,
  'POST /api/auth/code': requestCode,
  'POST /api/auth/verify': verifyCode,
  'POST /api/auth/logout': logout,
  'GET /api/me': me,
  'PATCH /api/me': updateMe,
  'DELETE /api/me': deleteMe,
  'POST /api/events': ingest,
  'GET /api/remote/devices': remoteDevices,
  'POST /api/remote/devices': remoteRegister,
  'POST /api/remote/devices/remove': remoteRemoveDevice,
  'POST /api/remote/links': remoteLinkRequest,
  'POST /api/remote/links/approve': remoteLinkApprove,
  'POST /api/remote/links/remove': remoteLinkRemove,
  'POST /api/remote/messages': remoteSend,
  'GET /api/remote/poll': remotePoll,
};

export const server = http.createServer(async (req, res) => {
  const url = new URL(req.url, 'http://localhost');
  try {
    if (url.pathname.startsWith('/api/')) {
      if (req.method !== 'GET' && !sameOrigin(req)) return send(res, 403, { error: 'forbidden_origin' });
      if (url.pathname === '/api/health') return send(res, 200, { ok: true });
      if (req.method === 'GET' && url.pathname === '/api/admin/stats') return adminStats(req, url, res);
      if (req.method === 'GET' && url.pathname === '/api/admin/github') return await adminGithub(req, url, res);
      const handler = routes[`${req.method} ${url.pathname}`];
      if (!handler) return send(res, 404, { error: 'not_found' });
      return await handler(req, res);
    }
    if (req.method !== 'GET' && req.method !== 'HEAD') return send(res, 405, { error: 'method_not_allowed' });
    serveStatic(req, res, url);
  } catch (e) {
    if (!res.headersSent) send(res, e.status || 500, { error: e.status ? e.message : 'server_error' });
    if (!e.status) console.error(e);
  }
});

if (process.argv[1] && path.resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  server.listen(config.port, config.host, () => {
    console.log(`Myteam 官网：http://${config.host}:${config.port}/   数据看板：/admin   邮件：${mailer.kind}`);
  });
  // 定时保存开源仓库快照，没人打开看板也能攒下趋势
  if (github.enabled) {
    const tick = () => syncGithub(true).catch((e) => console.error('[GitHub] 读取失败：', e.message));
    setTimeout(tick, 30_000).unref();
    setInterval(tick, 6 * 3600_000).unref();
  }
}
