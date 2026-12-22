// node --test website/server/server.test.mjs   （不需要 npm install）
import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'myteam-site-'));
process.env.DB_PATH = path.join(dir, 'test.db');
process.env.ADMIN_TOKEN = 'test-admin';
process.env.MAIL_PROVIDER = 'console';
const { server } = await import('./server.mjs');
let base;
const codes = [];
const log = console.log;

before(async () => {
  console.log = (...a) => { const m = /验证码 (\d{6})/.exec(a.join(' ')); if (m) codes.push(m[1]); };
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  base = `http://127.0.0.1:${server.address().port}`;
});
after(() => { console.log = log; server.close(); fs.rmSync(dir, { recursive: true, force: true }); });

const post = (p, body, headers = {}) => fetch(base + p, {
  method: 'POST', headers: { 'Content-Type': 'application/json', ...headers }, body: JSON.stringify(body),
});

test('网页：验证码注册、会话、退出', async () => {
  let r = await post('/api/auth/code', { email: 'Web@Example.com' });
  assert.equal(r.status, 200);
  const { devCode } = await r.json();
  assert.match(devCode, /^\d{6}$/);
  assert.equal((await post('/api/auth/code', { email: 'web@example.com' })).status, 429, '60 秒内不能重发');

  r = await post('/api/auth/verify', { email: 'web@example.com', code: '000000' === devCode ? '111111' : '000000' });
  assert.equal(r.status, 400);

  r = await post('/api/auth/verify', { email: 'web@example.com', code: devCode, name: '小王' });
  assert.equal(r.status, 200);
  const body = await r.json();
  assert.equal(body.isNew, true);
  assert.equal(body.token, undefined, '网页不在 JSON 里返回令牌');
  const cookie = r.headers.get('set-cookie');
  assert.match(cookie, /HttpOnly/);
  const session = cookie.split(';')[0];

  r = await fetch(base + '/api/me', { headers: { cookie: session } });
  assert.equal((await r.json()).user.name, '小王');

  assert.equal((await post('/api/auth/verify', { email: 'web@example.com', code: devCode })).status, 400, '验证码只能用一次');

  await post('/api/auth/logout', {}, { cookie: session });
  r = await fetch(base + '/api/me', { headers: { cookie: session } });
  assert.equal((await r.json()).user, null);
});

test('验证码错 5 次作废', async () => {
  await post('/api/auth/code', { email: 'brute@example.com' });
  const real = codes.at(-1);
  const wrong = real === '123456' ? '654321' : '123456';
  for (let i = 0; i < 5; i++) await post('/api/auth/verify', { email: 'brute@example.com', code: wrong });
  const r = await post('/api/auth/verify', { email: 'brute@example.com', code: real });
  assert.equal(r.status, 400);
  assert.equal((await r.json()).reason, 'too_many');
});

test('应用：Bearer 令牌登录、启动统计', async () => {
  await post('/api/auth/code', { email: 'app@example.com' });
  let r = await post('/api/auth/verify', { email: 'app@example.com', code: codes.at(-1), client: 'app', anonId: 'install-1', appVersion: '0.26.39' });
  const { token, isNew } = await r.json();
  assert.ok(token && isNew);
  const auth = { Authorization: `Bearer ${token}` };
  r = await fetch(base + '/api/me', { headers: auth });
  assert.equal((await r.json()).user.email, 'app@example.com');
  r = await post('/api/events', { client: 'app', anonId: 'install-1', appVersion: '0.26.39',
    events: [{ name: 'app_launch', props: { build: '170', os: 'macOS 14.5.0', arch: 'arm64' } }] }, auth);
  assert.equal((await r.json()).accepted, 1);
});

test('埋点：过滤非法事件，拒绝跨站和伪造账号事件', async () => {
  let r = await post('/api/events', { anonId: 'v1', events: [{ name: 'page_view', props: { utm_source: 'xhs' } }, { name: 'account_signup' }, { name: 'Bad Name' }] });
  assert.equal((await r.json()).accepted, 1);
  r = await post('/api/events', { events: [{ name: 'page_view' }] }, { Origin: 'https://evil.example' });
  assert.equal(r.status, 403);
});

test('静态文件：隐藏服务端代码，支持 Range', async () => {
  for (const p of ['/server/store.mjs', '/README.md', '/notes/x.md', '/%2e%2e/README.md']) {
    assert.equal((await fetch(base + p)).status, 404, p);
  }
  assert.equal((await fetch(base + '/')).status, 200);
  const r = await fetch(base + '/assets/myteam-icon.png', { headers: { Range: 'bytes=0-9' } });
  assert.equal(r.status, 206);
  assert.equal((await r.arrayBuffer()).byteLength, 10);
});

test('数据看板：需要口令，统计正确', async () => {
  assert.equal((await fetch(base + '/api/admin/stats')).status, 401);
  const r = await fetch(base + '/api/admin/stats?days=7', { headers: { Authorization: 'Bearer test-admin' } });
  const s = await r.json();
  assert.equal(s.totals.signups, 2);
  assert.equal(s.totals.appInstalls, 1);
  assert.equal(s.appVersions[0].version, '0.26.39');
  assert.equal(s.campaigns[0].source, 'xhs');
  assert.ok(s.recentUsers.some((u) => u.email === 'app@example.com' && u.source === 'app'));
});

test('注销账号：需要邮箱确认，删除后令牌失效，统计去掉关联', async () => {
  await post('/api/auth/code', { email: 'bye@example.com' });
  let r = await post('/api/auth/verify', { email: 'bye@example.com', code: codes.at(-1), client: 'app' });
  const { token, user } = await r.json();
  const auth = { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' };
  await post('/api/events', { events: [{ name: 'cta_click' }] }, { Authorization: `Bearer ${token}` });

  r = await fetch(base + '/api/me', { method: 'DELETE', headers: auth, body: JSON.stringify({ confirm: 'other@example.com' }) });
  assert.equal(r.status, 400);
  r = await fetch(base + '/api/me', { method: 'DELETE', headers: auth, body: JSON.stringify({ confirm: ' BYE@example.com ' }) });
  assert.equal(r.status, 200);
  assert.equal((await (await fetch(base + '/api/me', { headers: auth })).json()).user, null);

  const { DatabaseSync } = await import('node:sqlite');
  const db = new DatabaseSync(process.env.DB_PATH, { readOnly: true });
  assert.equal(db.prepare('SELECT COUNT(*) n FROM users WHERE email = ?').get('bye@example.com').n, 0);
  assert.equal(db.prepare('SELECT COUNT(*) n FROM sessions WHERE user_id = ?').get(user.id).n, 0);
  assert.equal(db.prepare('SELECT COUNT(*) n FROM events WHERE user_id = ?').get(user.id).n, 0);
  assert.ok(db.prepare("SELECT COUNT(*) n FROM events WHERE name = 'cta_click'").get().n >= 1, '匿名统计保留');
  db.close();
});

test('数据库：版本迁移、拒绝更新版本、清理过期数据、备份', async () => {
  const { openStore, SCHEMA_VERSION } = await import('./store.mjs');
  const { DatabaseSync } = await import('node:sqlite');
  const file = path.join(dir, 'migrate.db');

  // 模拟第 1 版的旧库：用当前程序建好后退回到版本 1，并去掉第 2 版加的索引
  const seed = openStore(file, 's');
  seed.db.exec('DROP INDEX events_ts; DROP INDEX sessions_user; DROP INDEX events_user; PRAGMA user_version = 1;');
  seed.db.prepare('INSERT INTO users (email, created_at) VALUES (?, ?)').run('old@example.com', 1);
  seed.close();

  const store = openStore(file, 's', { retentionDays: 30 });
  assert.equal(store.db.prepare('PRAGMA user_version').get().user_version, SCHEMA_VERSION);
  assert.equal(store.db.prepare('SELECT email FROM users').get().email, 'old@example.com', '升级保留旧数据');
  assert.ok(store.db.prepare("SELECT 1 FROM sqlite_master WHERE name = 'events_ts'").get(), '第 2 版索引已补上');

  store.db.prepare("INSERT INTO events (ts, day, name) VALUES (?, '2020-01-01', 'page_view')").run(Date.now() - 40 * 86400_000);
  store.addEvent({ name: 'page_view' });
  store.db.prepare("INSERT INTO login_codes (email, code_hash, created_at, expires_at) VALUES ('x', 'h', ?, ?)").run(Date.now() - 2 * 86400_000, 0);
  const removed = store.maintain();
  assert.deepEqual([removed.events, removed.codes], [1, 1]);
  assert.equal(store.db.prepare('SELECT COUNT(*) n FROM events').get().n, 1);

  const copy = path.join(dir, 'copy.db');
  store.backup(copy);
  store.close();
  const b = new DatabaseSync(copy, { readOnly: true });
  assert.equal(b.prepare('PRAGMA integrity_check').get().integrity_check, 'ok');
  assert.equal(b.prepare('SELECT COUNT(*) n FROM users').get().n, 1);
  b.close();

  const newer = new DatabaseSync(file);
  newer.exec(`PRAGMA user_version = ${SCHEMA_VERSION + 1}`);
  newer.close();
  assert.throws(() => openStore(file, 's'), /比当前程序支持的/);
});
