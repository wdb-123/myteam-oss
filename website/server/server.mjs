#!/usr/bin/env node
// Myteam 官网服务：静态页面 + 邮箱验证码账号 + 埋点事件 + 数据看板接口。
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
  if (auth.startsWith('Bearer ')) return auth.slice(7).trim();
  return parseCookies(req)[COOKIE] || '';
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
async function requestCode(req, res) {
  const body = await readBody(req);
  const email = cleanText(body.email, 254).toLowerCase();
  if (!EMAIL_RE.test(email)) return send(res, 400, { error: 'invalid_email', message: '邮箱格式不对' });
  const ip = clientIp(req);
  if (limited(`code-ip:${ip}`, 20, 3600_000)) return send(res, 429, { error: 'rate_limited', message: '请求太频繁，请稍后再试' });
  const wait = store.codeCooldown(email, 60, 5);
  if (wait > 0) return send(res, 429, { error: 'rate_limited', retryAfter: wait, message: `请 ${wait} 秒后再获取验证码` });

  const code = String(crypto.randomInt(0, 1_000_000)).padStart(6, '0');
  store.saveCode(email, code, 10 * 60);
  try {
    await mailer.sendCode(email, code);
  } catch (e) {
    console.error('[邮件] 发送失败：', e.message);
    return send(res, 502, { error: 'mail_failed', message: '验证码邮件发送失败，请稍后再试' });
  }
  const out = { ok: true, resendAfter: 60 };
  if (mailer.kind === 'console' && !config.production) out.devCode = code; // 本地开发直接回显
  send(res, 200, out);
}

async function verifyCode(req, res) {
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
  return { id: u.id, email: u.email, name: u.name || '', createdAt: u.created_at };
}

function me(req, res) {
  const user = store.userForSession(sessionToken(req));
  // 未登录返回 200 + null，免得浏览器控制台每次都报 401
  if (!user) return send(res, 200, { user: null });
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
  const user = token && store.userForSession(token);
  if (token) store.revokeSession(token);
  if (user) store.addEvent({ name: 'account_logout', user_id: user.id, client: req.headers.authorization ? 'app' : 'web' });
  send(res, 200, { ok: true }, { 'Set-Cookie': cookieHeader('', 0) });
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
  if (rel === '/admin.html') { headers['X-Robots-Tag'] = 'noindex'; headers['X-Frame-Options'] = 'DENY'; }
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
  'POST /api/auth/code': requestCode,
  'POST /api/auth/verify': verifyCode,
  'POST /api/auth/logout': logout,
  'GET /api/me': me,
  'PATCH /api/me': updateMe,
  'DELETE /api/me': deleteMe,
  'POST /api/events': ingest,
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
