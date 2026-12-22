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
process.env.GITHUB_REPO = ''; // 测试不连 GitHub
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

test('开源仓库数据：读取、缓存、快照合并、看板接口', async () => {
  const { createGithub, snapshotRows } = await import('./github.mjs');
  const { openStore } = await import('./store.mjs');
  const calls = [];
  const fake = async (url, opts) => {
    calls.push({ url, auth: opts.headers.Authorization });
    const p = new URL(url).pathname;
    const json = (b, status = 200) => ({ ok: status < 400, status, json: async () => b });
    if (p === '/repos/o/r') return json({ html_url: 'https://github.com/o/r', stargazers_count: 12, forks_count: 3, subscribers_count: 2, open_issues_count: 1 });
    if (p === '/repos/o/r/releases') return json([{ tag_name: 'v1.0.0', name: 'Myteam 1.0.0', published_at: '2026-12-20T00:00:00Z',
      assets: [{ name: 'Myteam-1.0.0-1.dmg', download_count: 40, size: 1 }, { name: 'Myteam-1.0.0-1.dmg.sha256', download_count: 2 }] }]);
    if (p === '/repos/o/r/traffic/views') return json({ count: 9, uniques: 5, views: [{ timestamp: '2026-12-20T00:00:00Z', count: 9, uniques: 5 }] });
    if (p === '/repos/o/r/traffic/clones') return json({ count: 4, uniques: 2, clones: [{ timestamp: '2026-12-21T00:00:00Z', count: 4, uniques: 2 }] });
    if (p === '/repos/o/r/traffic/popular/referrers') return json([{ referrer: 'myteam.sale', count: 6, uniques: 4 }]);
    if (p === '/repos/o/r/traffic/popular/paths') return json([], 403);
    return json({}, 404);
  };

  const gh = createGithub({ repo: 'o/r', token: 'tok', fetchImpl: fake });
  const d = await gh.read();
  assert.equal(d.stars, 12);
  assert.equal(d.releaseDownloads, 42);
  assert.equal(d.releases[0].assets.length, 2);
  assert.deepEqual(d.traffic.referrers, [{ ref: 'myteam.sale', count: 6, uniques: 4 }]);
  assert.deepEqual(d.traffic.paths, [], '没有权限的一项不影响其他数据');
  assert.ok(calls.every((c) => c.auth === 'Bearer tok'));
  const n = calls.length;
  await gh.read();
  assert.equal(calls.length, n, '15 分钟内用缓存');

  const anon = await createGithub({ repo: 'o/r', fetchImpl: fake }).read();
  assert.equal(anon.traffic, null, '没有令牌不请求访问量');
  assert.ok(!calls.slice(n).some((c) => c.url.includes('/traffic/')));
  await assert.rejects(createGithub({ repo: 'o/missing', fetchImpl: fake }).read(), /GitHub 404/);

  const rows = snapshotRows(d, '2026-12-21');
  const db = openStore(path.join(dir, 'gh.db'), 'secret');
  for (const r of rows) db.saveGithubDay(r);
  db.saveGithubDay({ day: '2026-12-21', stars: 13 }); // 同一天再存，只改 Star
  const saved = Object.fromEntries(db.githubDaily(3650).map((r) => [r.day, r]));
  assert.equal(saved['2026-12-20'].views, 9);
  assert.equal(saved['2026-12-21'].stars, 13);
  assert.equal(saved['2026-12-21'].clones, 4, '合并保存不覆盖其他字段');
  assert.equal(saved['2026-12-21'].release_downloads, 42);
  db.close();

  assert.equal((await fetch(base + '/api/admin/github')).status, 401);
  const r = await fetch(base + '/api/admin/github', { headers: { Authorization: 'Bearer test-admin' } });
  assert.deepEqual(await r.json(), { enabled: false });
});

test('腾讯云邮件：签名、模板参数和错误', async () => {
  const http = await import('node:http');
  const crypto = await import('node:crypto');
  const { createMailer } = await import('./mailer.mjs');
  const seen = [];
  let fail = false;
  const fake = http.createServer((req, res) => {
    let raw = '';
    req.on('data', (c) => (raw += c));
    req.on('end', () => {
      seen.push({ headers: req.headers, raw });
      res.setHeader('Content-Type', 'application/json');
      res.end(JSON.stringify(fail
        ? { Response: { Error: { Code: 'FailedOperation.NotAuthenticatedSender', Message: '发信地址未验证' }, RequestId: 'r2' } }
        : { Response: { MessageId: 'm1', RequestId: 'r1' } }));
    });
  });
  await new Promise((r) => fake.listen(0, '127.0.0.1', r));
  const endpoint = `http://127.0.0.1:${fake.address().port}`;
  try {
    assert.throws(() => createMailer({ MAIL_PROVIDER: 'tencent', TENCENT_SECRET_ID: 'x' }), /TENCENT_SECRET_KEY、TENCENT_SES_TEMPLATE_ID、MAIL_FROM/);
    const mail = createMailer({
      MAIL_PROVIDER: 'tencent', TENCENT_SECRET_ID: 'AKIDtest', TENCENT_SECRET_KEY: 'keytest', TENCENT_SES_TEMPLATE_ID: '12345',
      MAIL_FROM: 'Myteam <noreply@mail.myteam.sale>', TENCENT_SES_ENDPOINT: endpoint,
    });
    assert.equal(mail.kind, 'tencent');
    await mail.sendCode('user@example.com', '654321');

    const { headers, raw } = seen[0];
    const body = JSON.parse(raw);
    assert.deepEqual(body.Destination, ['user@example.com']);
    assert.equal(body.FromEmailAddress, 'Myteam <noreply@mail.myteam.sale>');
    assert.equal(body.Template.TemplateID, 12345);
    assert.equal(body.Template.TemplateData, '{"code":"654321"}');
    assert.equal(body.TriggerType, 1);
    assert.equal(headers['x-tc-action'], 'SendEmail');
    assert.equal(headers['x-tc-version'], '2020-10-02');
    assert.equal(headers['x-tc-region'], 'ap-guangzhou');

    // 按腾讯云文档的四步独立重算签名
    const ts = headers['x-tc-timestamp'];
    const date = new Date(Number(ts) * 1000).toISOString().slice(0, 10);
    const h = (x) => crypto.createHash('sha256').update(x).digest('hex');
    const mac = (k, x) => crypto.createHmac('sha256', k).update(x).digest();
    const canonical = `POST\n/\n\ncontent-type:${headers['content-type']}\nhost:${headers.host}\nx-tc-action:sendemail\n\ncontent-type;host;x-tc-action\n${h(raw)}`;
    const toSign = `TC3-HMAC-SHA256\n${ts}\n${date}/ses/tc3_request\n${h(canonical)}`;
    const sig = crypto.createHmac('sha256', mac(mac(mac('TC3keytest', date), 'ses'), 'tc3_request')).update(toSign).digest('hex');
    assert.equal(headers.authorization,
      `TC3-HMAC-SHA256 Credential=AKIDtest/${date}/ses/tc3_request, SignedHeaders=content-type;host;x-tc-action, Signature=${sig}`);

    fail = true;
    await assert.rejects(mail.sendCode('user@example.com', '111111'), /腾讯云邮件 FailedOperation\.NotAuthenticatedSender：发信地址未验证/);
  } finally {
    fake.close();
  }
});
