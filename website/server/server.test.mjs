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

/* ---------------- 手机遥控：配对与转发 ---------------- */
const { DatabaseSync: Sqlite } = await import('node:sqlite');
let peekDb;
const peek = () => (peekDb ??= new Sqlite(process.env.DB_PATH));
after(() => peekDb?.close());
const KEY_A = 'A'.repeat(43), KEY_B = 'B'.repeat(43), KEY_C = 'C'.repeat(43);

async function login(email, client) {
  // 同一个邮箱要登录两次（Mac 和手机）：把上一条验证码的时间拨回去，绕开 60 秒重发间隔
  peek().prepare('UPDATE login_codes SET created_at = created_at - 120000 WHERE email = ?').run(email);
  assert.equal((await post('/api/auth/code', { email })).status, 200);
  const r = await post('/api/auth/verify', { email, code: codes.at(-1), client });
  assert.equal(r.status, 200);
  if (client === 'app') return { Authorization: 'Bearer ' + (await r.json()).token };
  return { cookie: r.headers.get('set-cookie').split(';')[0] };
}
const get = (p, headers) => fetch(base + p, { headers });
const json = async (r) => ({ status: r.status, ...(await r.json()) });

test('手机遥控：登记、配对、转发、解除', async () => {
  const mac = await login('remote@example.com', 'app');
  const phone = await login('remote@example.com', 'web');
  const stranger = await login('other@example.com', 'web');

  // 没登录、没登记、客户端不对、公钥不合法
  assert.equal((await get('/api/remote/devices', {})).status, 401);
  assert.equal((await get('/api/remote/poll', mac)).status, 409);
  assert.equal((await post('/api/remote/devices', { kind: 'mac', publicKey: KEY_A }, phone)).status, 403, '网页会话不能登记成 Mac');
  assert.equal((await post('/api/remote/devices', { kind: 'phone', publicKey: KEY_A }, mac)).status, 403, '应用会话不能登记成手机');
  assert.equal((await post('/api/remote/devices', { kind: 'mac', publicKey: 'short' }, mac)).status, 400);

  let r = await json(await post('/api/remote/devices', { kind: 'mac', name: '书房的 Mac', publicKey: KEY_A }, mac));
  assert.equal(r.status, 200);
  const macId = r.device.id;
  assert.match(macId, /^[\w-]{16}$/);
  r = await json(await post('/api/remote/devices', { kind: 'mac', name: '书房 Mac', publicKey: KEY_A }, mac));
  assert.equal(r.device.id, macId, '同一个会话重复登记不会多出一台');
  r = await json(await post('/api/remote/devices', { kind: 'phone', name: 'iPhone', publicKey: KEY_B }, phone));
  const phoneId = r.device.id;
  r = await json(await post('/api/remote/devices', { kind: 'phone', name: '别人的手机', publicKey: KEY_C }, stranger));
  const strangerId = r.device.id;

  // 手机看得到同账号的 Mac 和它的公钥，看不到别人的设备
  r = await json(await get('/api/remote/devices', phone));
  assert.equal(r.self, phoneId);
  assert.deepEqual(r.devices.map((d) => d.name).sort(), ['iPhone', '书房 Mac']);
  const seen = r.devices.find((d) => d.id === macId);
  assert.deepEqual([seen.kind, seen.publicKey, seen.link, seen.online], ['mac', KEY_A, 'none', true]);

  // 没配对不能发；别人的手机连不上这台 Mac；Mac 不能替手机发起；没有申请时不能同意
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x' }, phone)).status, 403);
  assert.equal((await post('/api/remote/links', { id: macId }, stranger)).status, 404);
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x' }, stranger)).status, 404);
  assert.equal((await post('/api/remote/links', { id: phoneId }, mac)).status, 403);
  assert.equal((await post('/api/remote/links/approve', { id: phoneId }, mac)).status, 409);
  assert.equal((await post('/api/remote/links/approve', { id: strangerId }, mac)).status, 404);

  // 手机申请时，Mac 挂起的轮询立即返回并看到申请
  const waiting = get('/api/remote/poll?wait=20', mac).then(json);
  await new Promise((r) => setTimeout(r, 50));
  const t0 = Date.now();
  r = await json(await post('/api/remote/links', { id: macId }, phone));
  assert.equal(r.link, 'pending');
  r = await waiting;
  assert.ok(Date.now() - t0 < 2000, '不用等到超时');
  assert.equal(r.devices.find((d) => d.id === phoneId).link, 'pending');
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x' }, phone)).status, 403, '待确认时还不能发');
  assert.equal((await post('/api/remote/links/approve', { id: macId }, phone)).status, 403, '手机不能自己同意');

  r = await json(await post('/api/remote/links/approve', { id: phoneId }, mac));
  assert.equal(r.link, 'approved');

  // 转发：手机发两条，Mac 按顺序收到；确认后服务器删除
  assert.equal((await post('/api/remote/messages', { to: macId, body: '' }, phone)).status, 400);
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x'.repeat(64 * 1024 + 1) }, phone)).status, 400);
  r = await json(await post('/api/remote/messages', { to: macId, body: 'cipher-1' }, phone));
  assert.equal(r.peerOnline, true);
  await post('/api/remote/messages', { to: macId, body: 'cipher-2' }, phone);
  r = await json(await get('/api/remote/poll', mac));
  assert.deepEqual(r.messages.map((m) => [m.body, m.from]), [['cipher-1', phoneId], ['cipher-2', phoneId]]);
  const last = r.messages.at(-1).id;
  r = await json(await get('/api/remote/poll', mac));
  assert.equal(r.messages.length, 2, '没确认之前重复取到同样的消息');
  r = await json(await get(`/api/remote/poll?after=${last}`, mac));
  assert.equal(r.messages.length, 0);
  assert.equal(peek().prepare('SELECT COUNT(*) n FROM remote_messages').get().n, 0, '送达的消息已删除');

  // 回程：Mac 回复时，手机挂起的轮询立即返回
  const reply = get('/api/remote/poll?wait=20', phone).then(json);
  await new Promise((r) => setTimeout(r, 50));
  await post('/api/remote/messages', { to: phoneId, body: 'cipher-reply' }, mac);
  r = await reply;
  assert.deepEqual(r.messages.map((m) => m.body), ['cipher-reply']);

  // 没有新消息时挂到超时再返回空
  const t1 = Date.now();
  r = await json(await get(`/api/remote/poll?wait=1&after=${r.messages[0].id}`, phone));
  assert.ok(Date.now() - t1 >= 900);
  assert.equal(r.messages.length, 0);

  // 积压上限
  for (let i = 0; i < 200; i++) await post('/api/remote/messages', { to: macId, body: 'q' }, phone);
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'q' }, phone)).status, 429);

  // 换公钥等于换身份：配对和积压一起作废
  await post('/api/remote/devices', { kind: 'phone', name: 'iPhone', publicKey: KEY_C }, phone);
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x' }, phone)).status, 403);
  assert.equal(peek().prepare('SELECT COUNT(*) n FROM remote_messages').get().n, 0);

  // 重新配对后，Mac 解除；再配对后手机退出登录，设备消失、Mac 立即得到通知
  await post('/api/remote/links', { id: macId }, phone);
  await post('/api/remote/links/approve', { id: phoneId }, mac);
  r = await json(await post('/api/remote/links/remove', { id: phoneId }, mac));
  assert.equal(r.link, 'none');
  assert.equal((await post('/api/remote/messages', { to: macId, body: 'x' }, phone)).status, 403);
  await post('/api/remote/links', { id: macId }, phone);
  await post('/api/remote/links/approve', { id: phoneId }, mac);
  const gone = get('/api/remote/poll?wait=20', mac).then(json);
  await new Promise((r) => setTimeout(r, 50));
  await post('/api/auth/logout', {}, phone);
  r = await gone;
  assert.deepEqual(r.devices.map((d) => d.id), [macId]);
  assert.equal(peek().prepare('SELECT COUNT(*) n FROM remote_links').get().n, 0);

  // Mac 可以把同账号的另一台设备踢掉；注销账号后设备清空
  const phone2 = await login('remote2@example.com', 'web');
  const mac2 = await login('remote2@example.com', 'app');
  const p2 = (await json(await post('/api/remote/devices', { kind: 'phone', publicKey: KEY_B }, phone2))).device.id;
  await post('/api/remote/devices', { kind: 'mac', publicKey: KEY_A }, mac2);
  assert.equal((await post('/api/remote/devices/remove', { id: p2 }, mac)).status, 404, '不能踢别的账号的设备');
  assert.equal((await post('/api/remote/devices/remove', { id: p2 }, mac2)).status, 200);
  assert.equal((await get('/api/remote/poll', phone2)).status, 409);
  r = await fetch(base + '/api/me', { method: 'DELETE', headers: { 'Content-Type': 'application/json', ...mac2 }, body: JSON.stringify({ confirm: 'remote2@example.com' }) });
  assert.equal(r.status, 200);
  assert.equal(peek().prepare("SELECT COUNT(*) n FROM remote_devices d JOIN users u ON u.id = d.user_id WHERE u.email = 'remote2@example.com'").get().n, 0);
});

test('手机遥控：页面在 /remote，不被搜索引擎收录，不能被别的网站嵌入', async () => {
  const r = await fetch(base + '/remote');
  assert.equal(r.status, 200);
  assert.match(r.headers.get('content-type'), /text\/html/);
  assert.equal(r.headers.get('x-robots-tag'), 'noindex');
  assert.equal(r.headers.get('x-frame-options'), 'DENY');
  assert.match(await r.text(), /remote\.js/);
  assert.equal((await fetch(base + '/remote.js')).status, 200);
  assert.equal((await fetch(base + '/remote-math.js')).status, 200);
  assert.equal((await fetch(base + '/remote-markdown.js')).status, 200);
});

test('手机遥控：会话过期后设备随清理一起删除，过期消息不保留', async () => {
  const { openStore } = await import('./store.mjs');
  const s = openStore(':memory:', 'k');
  const { user } = s.upsertUser('a@example.com', '', 'app');
  s.createSession('mac-token', user.id, 'app', '', 30);
  s.createSession('phone-token', user.id, 'web', '', 30);
  const mac = s.registerDevice(user.id, s.userForSession('mac-token').sid, 'mac', 'Mac', KEY_A).device;
  const phone = s.registerDevice(user.id, s.userForSession('phone-token').sid, 'phone', 'iPhone', KEY_B).device;
  s.requestLink(mac.id, phone.id);
  s.approveLink(mac.id, phone.id);
  s.addMessage(mac.id, phone.id, 'old');
  s.db.prepare('UPDATE remote_messages SET created_at = ?').run(Date.now() - 2 * 86400_000);
  s.addMessage(mac.id, phone.id, 'fresh');
  assert.equal(s.maintain().remoteMessages, 1, '一天前的消息被清掉');
  assert.deepEqual(s.takeMessages(mac.id, 0).map((m) => m.body), ['fresh']);

  s.db.prepare("UPDATE sessions SET expires_at = ? WHERE client = 'web'").run(Date.now() - 1000);
  assert.equal(s.devicesForUser(user.id).length, 1, '会话过期的设备不再列出');
  assert.equal(s.maintain().remoteDevices, 1);
  assert.equal(s.db.prepare('SELECT COUNT(*) n FROM remote_devices').get().n, 1);
  assert.equal(s.db.prepare('SELECT COUNT(*) n FROM remote_links').get().n, 0);
  assert.equal(s.db.prepare('SELECT COUNT(*) n FROM remote_messages').get().n, 0);
  s.close();
});

test('手机配对码仅限单台 Mac，刷新、关闭、使用后失效，不能操作账号', async () => {
  const mac = await login('pairing@example.com', 'app');
  const sibling = await login('pairing@example.com', 'app');
  const add = async (auth, publicKey) => (await json(await post('/api/remote/devices', {kind: 'mac', publicKey}, auth))).device.id;
  const id = await add(mac, KEY_A), other = await add(sibling, KEY_C);
  const invite = async () => (await json(await post('/api/remote/invite', {}, mac))).code;
  const claim = (code, browser = false) => post('/api/remote/claim', {code, publicKey: KEY_B, browser});
  const stale = await invite();
  const closed = await invite();
  assert.match(stale, /^\d{8}$/);
  assert.equal((await claim(stale)).status, 400);
  await post('/api/remote/invite', {cancel: closed}, mac);
  assert.equal((await claim(closed)).status, 400);
  const expired = await invite();
  const realTime = Date.now;
  try {
    Date.now = () => realTime() + 121000;
    assert.equal((await claim(expired)).status, 400);
  } finally { Date.now = realTime; }
  const code = await invite();
  const phone = {Authorization: 'Bearer ' + (await json(await claim(code))).token};
  assert.equal((await claim(code)).status, 400);
  assert.equal((await json(await get('/api/me', phone))).user, null);
  assert.equal((await fetch(base + '/api/me', {method:'DELETE', headers:phone})).status, 401);
  const list = await json(await get('/api/remote/devices', phone));
  assert.deepEqual(list.devices.map(d => d.id), [id, list.self]);
  assert.equal(list.devices[0].link, 'pending');
  assert.equal((await post('/api/remote/devices/remove', {id}, phone)).status, 403);
  assert.equal((await post('/api/remote/devices', {kind:'phone', publicKey:KEY_C}, phone)).status, 403);
  assert.equal((await post('/api/remote/links', {id:other}, phone)).status, 404);
  assert.equal((await post('/api/remote/messages', {to:id, body:'sealed'}, phone)).status, 403);
  assert.equal((await post('/api/remote/links/approve', {id:list.self}, mac)).status, 200);
  assert.equal((await post('/api/remote/messages', {to:id, body:'sealed'}, phone)).status, 200);
  assert.equal((await post('/api/remote/links/remove', {id:list.self}, mac)).status, 200);
  assert.equal((await get('/api/remote/devices', phone)).status, 401);
  const browser = await claim(await invite(), true);
  assert.equal((await browser.json()).token, undefined);
  const cookie = browser.headers.get('set-cookie');
  assert.match(cookie, /HttpOnly/);
  const web = {cookie:cookie.split(';')[0]};
  assert.equal((await get('/api/remote/devices', web)).status, 200);
  assert.equal((await json(await get('/api/me', web))).user, null);
  assert.equal((await json(await get('/api/me', mac))).user.email, 'pairing@example.com');
  await post('/api/auth/logout', {}, mac);
  assert.equal((await get('/api/remote/devices', web)).status, 401);
});

test('生产环境没有配置邮件服务时，不生成验证码，仍可开通独立设备', async () => {
  const restore = {...process.env};
  Object.assign(process.env, {NODE_ENV:'production', APP_SECRET:'test-only', DB_PATH:path.join(dir, 'prod-test.db')});
  const prod = (await import('./server.mjs?test-no-email')).server;
  for (const k of ['NODE_ENV','APP_SECRET','DB_PATH']) {
    if (restore[k] == null) delete process.env[k]; else process.env[k] = restore[k];
  }
  await new Promise(r => prod.listen(0, '127.0.0.1', r));
  const local = 'http://127.0.0.1:' + prod.address().port;
  try {
    const count = codes.length;
    const req = (p, data) => fetch(local+p, {method:'POST',body:JSON.stringify(data)});
    const disabled = await req('/api/auth/code', {email:'blocked@example.com'});
    assert.equal(disabled.status, 503);
    assert.equal(codes.length, count);
    assert.deepEqual(await (await fetch(local+'/api/auth/options')).json(), {email:false, pairing:true});
    const device = await (await req('/api/remote/start', {})).json();
    assert.equal(device.user.email, '');
    assert.ok(device.token);
  } finally { prod.close(); }
});
