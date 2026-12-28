// 官网数据库：账号、验证码、会话、埋点事件。独立的 SQLite 文件，不碰 Myteam 业务数据库。
import fs from 'node:fs';
import path from 'node:path';
import crypto from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';

const SCHEMA = `
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL DEFAULT '',
  source TEXT NOT NULL DEFAULT 'web',
  created_at INTEGER NOT NULL,
  last_login_at INTEGER
);
CREATE TABLE IF NOT EXISTS login_codes (
  id INTEGER PRIMARY KEY,
  email TEXT NOT NULL,
  code_hash TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  consumed_at INTEGER
);
CREATE INDEX IF NOT EXISTS login_codes_email ON login_codes(email, created_at);
CREATE TABLE IF NOT EXISTS sessions (
  id INTEGER PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  user_id INTEGER NOT NULL REFERENCES users(id),
  client TEXT NOT NULL,
  device TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL,
  last_seen_at INTEGER NOT NULL,
  revoked_at INTEGER
);
CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY,
  ts INTEGER NOT NULL,
  day TEXT NOT NULL,
  name TEXT NOT NULL,
  client TEXT NOT NULL DEFAULT 'web',
  anon_id TEXT NOT NULL DEFAULT '',
  session_id TEXT NOT NULL DEFAULT '',
  user_id INTEGER,
  path TEXT NOT NULL DEFAULT '',
  referrer TEXT NOT NULL DEFAULT '',
  app_version TEXT NOT NULL DEFAULT '',
  ua TEXT NOT NULL DEFAULT '',
  props TEXT NOT NULL DEFAULT '{}'
);
CREATE INDEX IF NOT EXISTS events_day_name ON events(day, name);
CREATE INDEX IF NOT EXISTS events_name_ts ON events(name, ts);
`;

// 表结构版本：只能往后追加，已发布的迁移不要改。版本号存在 PRAGMA user_version。
const MIGRATIONS = [
  SCHEMA,
  // 2：按时间清理事件、按用户删除会话
  `CREATE INDEX IF NOT EXISTS events_ts ON events(ts);
   CREATE INDEX IF NOT EXISTS sessions_user ON sessions(user_id);
   CREATE INDEX IF NOT EXISTS events_user ON events(user_id);`,
  // 3：开源仓库每日快照（GitHub 访问量只保留 14 天，这里长期保存）
  `CREATE TABLE IF NOT EXISTS github_daily (
     day TEXT PRIMARY KEY,
     stars INTEGER, forks INTEGER, watchers INTEGER, open_issues INTEGER, release_downloads INTEGER,
     views INTEGER, view_uniques INTEGER, clones INTEGER, clone_uniques INTEGER,
     updated_at INTEGER NOT NULL
   );`,
  // 4：手机遥控。已登记的设备、手机与 Mac 的配对、待转发的消息。
  //    消息内容由两端加密，服务器只转发不解读，送达后即删除。
  `CREATE TABLE IF NOT EXISTS remote_devices (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     pid TEXT NOT NULL UNIQUE,
     user_id INTEGER NOT NULL,
     session_id INTEGER NOT NULL UNIQUE,
     kind TEXT NOT NULL,
     name TEXT NOT NULL DEFAULT '',
     public_key TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     last_seen_at INTEGER NOT NULL
   );
   CREATE INDEX IF NOT EXISTS remote_devices_user ON remote_devices(user_id);
   CREATE TABLE IF NOT EXISTS remote_links (
     mac_id INTEGER NOT NULL,
     phone_id INTEGER NOT NULL,
     status TEXT NOT NULL,
     created_at INTEGER NOT NULL,
     approved_at INTEGER,
     PRIMARY KEY (mac_id, phone_id)
   );
   CREATE TABLE IF NOT EXISTS remote_messages (
     id INTEGER PRIMARY KEY AUTOINCREMENT,
     to_id INTEGER NOT NULL,
     from_id INTEGER NOT NULL,
     body TEXT NOT NULL,
     created_at INTEGER NOT NULL
   );
   CREATE INDEX IF NOT EXISTS remote_messages_to ON remote_messages(to_id, id);`,
];
export const SCHEMA_VERSION = MIGRATIONS.length;

function migrate(db) {
  const current = db.prepare('PRAGMA user_version').get().user_version;
  if (current > MIGRATIONS.length) {
    throw new Error(`数据库版本 ${current} 比当前程序支持的 ${MIGRATIONS.length} 新，请先升级官网服务，不要用旧版打开。`);
  }
  for (let v = current; v < MIGRATIONS.length; v++) {
    db.exec('BEGIN');
    try {
      db.exec(MIGRATIONS[v]);
      db.exec(`PRAGMA user_version = ${v + 1}`);
      db.exec('COMMIT');
    } catch (e) {
      db.exec('ROLLBACK');
      throw e;
    }
  }
}

const now = () => Date.now();
const sha = (s) => crypto.createHash('sha256').update(s).digest('hex');
// 统计按北京时间切日
const dayOf = (ts) => new Date(ts + 8 * 3600_000).toISOString().slice(0, 10);

export function openStore(dbPath, secret, { retentionDays = 400 } = {}) {
  if (dbPath !== ':memory:') fs.mkdirSync(path.dirname(dbPath), { recursive: true });
  const db = new DatabaseSync(dbPath);
  db.exec('PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 3000;');
  migrate(db);

  // 设备只在它的登录会话有效时才算数：退出登录或会话过期后，设备和配对一起失效
  const LIVE = 'EXISTS (SELECT 1 FROM sessions s WHERE s.id = d.session_id AND s.revoked_at IS NULL AND s.expires_at > ?)';
  const codeHash = (email, code) => crypto.createHmac('sha256', secret).update(`${email}:${code}`).digest('hex');
  const q = (sql) => db.prepare(sql);

  const st = {
    lastCode: q('SELECT created_at FROM login_codes WHERE email = ? ORDER BY created_at DESC LIMIT 1'),
    codesSince: q('SELECT COUNT(*) n FROM login_codes WHERE email = ? AND created_at > ?'),
    insertCode: q('INSERT INTO login_codes (email, code_hash, created_at, expires_at) VALUES (?, ?, ?, ?)'),
    latestCode: q('SELECT * FROM login_codes WHERE email = ? AND consumed_at IS NULL ORDER BY created_at DESC LIMIT 1'),
    bumpAttempt: q('UPDATE login_codes SET attempts = attempts + 1 WHERE id = ?'),
    consume: q('UPDATE login_codes SET consumed_at = ? WHERE email = ? AND consumed_at IS NULL'),
    userByEmail: q('SELECT * FROM users WHERE email = ?'),
    insertUser: q('INSERT INTO users (email, name, source, created_at, last_login_at) VALUES (?, ?, ?, ?, ?)'),
    touchUser: q("UPDATE users SET last_login_at = ?, name = CASE WHEN name = '' THEN ? ELSE name END WHERE id = ?"),
    setName: q('UPDATE users SET name = ? WHERE id = ?'),
    insertSession: q('INSERT INTO sessions (token_hash, user_id, client, device, created_at, expires_at, last_seen_at) VALUES (?, ?, ?, ?, ?, ?, ?)'),
    sessionUser: q(`SELECT u.*, s.id AS sid, s.last_seen_at AS seen, s.client AS client FROM sessions s JOIN users u ON u.id = s.user_id
                    WHERE s.token_hash = ? AND s.revoked_at IS NULL AND s.expires_at > ?`),
    seen: q('UPDATE sessions SET last_seen_at = ? WHERE id = ?'),
    revoke: q('UPDATE sessions SET revoked_at = ? WHERE token_hash = ?'),
    insertEvent: q(`INSERT INTO events (ts, day, name, client, anon_id, session_id, user_id, path, referrer, app_version, ua, props)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`),
    purgeCodes: q('DELETE FROM login_codes WHERE created_at < ?'),
    purgeSessions: q('DELETE FROM sessions WHERE expires_at < ? OR (revoked_at IS NOT NULL AND revoked_at < ?)'),
    purgeEvents: q('DELETE FROM events WHERE ts < ?'),
    userById: q('SELECT * FROM users WHERE id = ?'),
    dropSessions: q('DELETE FROM sessions WHERE user_id = ?'),
    dropCodes: q('DELETE FROM login_codes WHERE email = ?'),
    anonymize: q("UPDATE events SET user_id = NULL WHERE user_id = ?"),
    dropUser: q('DELETE FROM users WHERE id = ?'),

    // 手机遥控
    expiredPhones: q(`SELECT d.id FROM remote_devices d JOIN sessions s ON d.session_id=s.id
      LEFT JOIN remote_links l ON d.id=l.phone_id
      WHERE s.client LIKE 'pair:%' AND (l.mac_id IS NULL OR (l.status='pending' AND l.created_at < ?))`),
    revokePhone: q("UPDATE sessions SET revoked_at=? WHERE client LIKE 'pair:%' AND id=(SELECT session_id FROM remote_devices WHERE id=?)"),
    deviceBySession: q('SELECT * FROM remote_devices WHERE session_id = ?'),
    deviceByPid: q(`SELECT d.* FROM remote_devices d WHERE d.pid = ? AND d.user_id = ? AND ${LIVE}`),
    devices: q(`SELECT d.* FROM remote_devices d WHERE d.user_id = ? AND ${LIVE} ORDER BY d.created_at`),
    insertDevice: q(`INSERT INTO remote_devices (pid, user_id, session_id, kind, name, public_key, created_at, last_seen_at)
                     VALUES (?, ?, ?, ?, ?, ?, ?, ?)`),
    updateDevice: q('UPDATE remote_devices SET name = ?, public_key = ?, last_seen_at = ? WHERE id = ?'),
    touchDevice: q('UPDATE remote_devices SET last_seen_at = ? WHERE id = ?'),
    dropDevice: q('DELETE FROM remote_devices WHERE id = ?'),
    dropDeviceLinks: q('DELETE FROM remote_links WHERE mac_id = ? OR phone_id = ?'),
    dropDeviceMessages: q('DELETE FROM remote_messages WHERE to_id = ? OR from_id = ?'),
    link: q('SELECT * FROM remote_links WHERE mac_id = ? AND phone_id = ?'),
    linksOf: q('SELECT * FROM remote_links WHERE mac_id = ? OR phone_id = ?'),
    insertLink: q("INSERT OR IGNORE INTO remote_links (mac_id, phone_id, status, created_at) VALUES (?, ?, 'pending', ?)"),
    approveLink: q("UPDATE remote_links SET status = 'approved', approved_at = ? WHERE mac_id = ? AND phone_id = ? AND status = 'pending'"),
    dropLink: q('DELETE FROM remote_links WHERE mac_id = ? AND phone_id = ?'),
    dropPairMessages: q('DELETE FROM remote_messages WHERE (to_id = ? AND from_id = ?) OR (to_id = ? AND from_id = ?)'),
    queued: q('SELECT COUNT(*) n FROM remote_messages WHERE to_id = ?'),
    insertMessage: q('INSERT INTO remote_messages (to_id, from_id, body, created_at) VALUES (?, ?, ?, ?)'),
    ackMessages: q('DELETE FROM remote_messages WHERE to_id = ? AND id <= ?'),
    messages: q(`SELECT m.id, m.body, m.created_at AS ts, d.pid AS "from" FROM remote_messages m JOIN remote_devices d ON d.id = m.from_id
                 WHERE m.to_id = ? ORDER BY m.id LIMIT ?`),
    purgeMessages: q('DELETE FROM remote_messages WHERE created_at < ?'),
    deadDevices: q(`SELECT d.id FROM remote_devices d WHERE NOT ${LIVE}`),
    userDevices: q('SELECT id FROM remote_devices WHERE user_id = ?'),
  };

  function dropDevice(id) {
    st.revokePhone.run(now(), id);
    st.dropDeviceLinks.run(id, id);
    st.dropDeviceMessages.run(id, id);
    st.dropDevice.run(id);
  }

  /** 日常清理：一天前的验证码、过期或已退出一个月的会话、超过保留期的事件 */
  function maintain() {
    const t = now();
    // 先清掉会话已失效的设备，再清会话：会话编号可能被复用，不能让新会话接手旧设备
    const dead = st.deadDevices.all(t);
    for (const d of dead) dropDevice(d.id);
    return {
      remoteMessages: Number(st.purgeMessages.run(t - 86400_000).changes),
      remoteDevices: dead.length,
      codes: Number(st.purgeCodes.run(t - 86400_000).changes),
      sessions: Number(st.purgeSessions.run(t - 30 * 86400_000, t - 30 * 86400_000).changes),
      events: retentionDays > 0 ? Number(st.purgeEvents.run(t - retentionDays * 86400_000).changes) : 0,
    };
  }
  maintain();
  setInterval(maintain, 6 * 3600_000).unref();

  return {
    db,

    /** 距离可以再发验证码还要等几秒；0 表示可以发 */
    codeCooldown(email, gapSec, perHour) {
      const t = now();
      const last = st.lastCode.get(email);
      if (last && t - last.created_at < gapSec * 1000) return Math.ceil((gapSec * 1000 - (t - last.created_at)) / 1000);
      if (st.codesSince.get(email, t - 3600_000).n >= perHour) return 600;
      return 0;
    },

    saveCode(email, code, ttlSec) {
      const t = now();
      st.insertCode.run(email, codeHash(email, code), t, t + ttlSec * 1000);
    },

    /** 校验验证码：只认最新一条，最多错 5 次 */
    consumeCode(email, code) {
      const row = st.latestCode.get(email);
      if (!row) return { ok: false, reason: 'wrong' };
      if (row.expires_at < now()) return { ok: false, reason: 'expired' };
      if (row.attempts >= 5) return { ok: false, reason: 'too_many' };
      st.bumpAttempt.run(row.id);
      const a = Buffer.from(row.code_hash), b = Buffer.from(codeHash(email, code));
      if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) {
        return { ok: false, reason: row.attempts + 1 >= 5 ? 'too_many' : 'wrong' };
      }
      st.consume.run(now(), email);
      return { ok: true };
    },

    /** 首次验证即注册 */
    upsertUser(email, name, source) {
      const t = now();
      const existing = st.userByEmail.get(email);
      if (existing) {
        st.touchUser.run(t, name || '', existing.id);
        return { user: st.userByEmail.get(email), isNew: false };
      }
      st.insertUser.run(email, name || '', source, t, t);
      return { user: st.userByEmail.get(email), isNew: true };
    },

    updateName(userId, name) { st.setName.run(name, userId); },

    maintain,

    /** 注销账号：删除账号、会话和验证码；历史事件保留但去掉与账号的关联 */
    deleteUser(userId) {
      const user = st.userById.get(userId);
      if (!user) return false;
      db.exec('BEGIN');
      try {
        for (const d of st.userDevices.all(userId)) dropDevice(d.id);
        st.dropSessions.run(userId);
        st.dropCodes.run(user.email);
        st.anonymize.run(userId);
        st.dropUser.run(userId);
        db.exec('COMMIT');
      } catch (e) {
        db.exec('ROLLBACK');
        throw e;
      }
      return true;
    },

    /** 一致性快照备份，写到新文件（目标已存在时失败） */
    backup(dest) {
      fs.mkdirSync(path.dirname(dest), { recursive: true });
      db.prepare('VACUUM INTO ?').run(dest);
    },

    close() { db.close(); },

    createSession(token, userId, client, device, days) {
      const t = now();
      st.insertSession.run(sha(token), userId, client, device || '', t, t + days * 86400_000, t);
    },

    userForSession(token, remote = false) {
      if (!token || token.length > 200) return null;
      const t = now();
      const row = st.sessionUser.get(sha(token), t);
      if (!row || (!remote && row.client.startsWith('pair:'))) return null;
      if (t - row.seen > 3600_000) st.seen.run(t, row.sid);
      return row;
    },

    revokeSession(token) { st.revoke.run(now(), sha(token)); },

    /* ---- 手机遥控 ---- */

    prunePairedPhones() {
      for (const d of st.expiredPhones.all(now() - 120_000)) dropDevice(d.id);
    },

    /** 当前登录会话登记的设备；没有登记过返回 null */
    deviceForSession(sid) { return st.deviceBySession.get(sid) || null; },

    /** 登记或更新本会话的设备。换了公钥等于换了身份：原有配对和排队消息作废 */
    registerDevice(userId, sid, kind, name, publicKey, maxPerUser = 10) {
      const t = now();
      const old = st.deviceBySession.get(sid);
      if (old) {
        if (old.kind !== kind) return { error: 'kind_mismatch' };
        if (old.public_key !== publicKey) { st.dropDeviceLinks.run(old.id, old.id); st.dropDeviceMessages.run(old.id, old.id); }
        st.updateDevice.run(name, publicKey, t, old.id);
        return { device: st.deviceBySession.get(sid), created: false };
      }
      if (st.devices.all(userId, t).length >= maxPerUser) return { error: 'too_many_devices' };
      st.insertDevice.run(crypto.randomBytes(12).toString('base64url'), userId, sid, kind, name, publicKey, t, t);
      return { device: st.deviceBySession.get(sid), created: true };
    },

    /** 这个账号下会话仍有效的全部设备 */
    devicesForUser(userId) { return st.devices.all(userId, now()); },

    deviceByPid(userId, pid) { return st.deviceByPid.get(String(pid || ''), userId, now()) || null; },

    touchDevice(id) { st.touchDevice.run(now(), id); },

    /** 移除设备，连同它的配对和排队消息 */
    removeDevice(id) { dropDevice(id); },

    linksOf(deviceId) { return st.linksOf.all(deviceId, deviceId); },

    linkStatus(macId, phoneId) { return st.link.get(macId, phoneId)?.status || 'none'; },

    /** 手机申请连接某台 Mac；已有申请或已配对时不变。返回当前状态 */
    requestLink(macId, phoneId) {
      st.insertLink.run(macId, phoneId, now());
      return st.link.get(macId, phoneId).status;
    },

    /** Mac 同意某台手机；没有待处理的申请时返回 false */
    approveLink(macId, phoneId) { return Number(st.approveLink.run(now(), macId, phoneId).changes) > 0; },

    /** 解除配对（或拒绝申请），并清掉两台设备之间排队的消息 */
    removeLink(macId, phoneId) {
      st.dropPairMessages.run(macId, phoneId, phoneId, macId);
      return Number(st.dropLink.run(macId, phoneId).changes) > 0;
    },

    /** 给对端排一条消息；对端积压太多时返回 null */
    addMessage(toId, fromId, body, maxQueued = 200) {
      if (st.queued.get(toId).n >= maxQueued) return null;
      return Number(st.insertMessage.run(toId, fromId, body, now()).lastInsertRowid);
    },

    /** 确认收到 after 及之前的消息（删除），再取之后的消息 */
    takeMessages(deviceId, after, limit = 50) {
      if (after > 0) st.ackMessages.run(deviceId, after);
      return st.messages.all(deviceId, limit);
    },

    addEvent(e) {
      const t = now();
      st.insertEvent.run(t, dayOf(t), e.name, e.client || 'web', e.anon_id || '', e.session_id || '', e.user_id ?? null,
        e.path || '', e.referrer || '', e.app_version || '', e.ua || '', JSON.stringify(e.props || {}));
    },

    stats(days) {
      const since = now() - days * 86400_000;
      const all = (sql, ...a) => db.prepare(sql).all(since, ...a);
      const one = (sql, ...a) => db.prepare(sql).get(since, ...a);

      const daily = all(`
        SELECT day,
          SUM(name = 'page_view') AS pv,
          COUNT(DISTINCT CASE WHEN name = 'page_view' THEN anon_id END) AS uv,
          SUM(name = 'download_click') AS download_clicks,
          SUM(name = 'download_file') AS downloads,
          SUM(name = 'account_signup') AS signups,
          SUM(name = 'account_login') AS logins,
          COUNT(DISTINCT CASE WHEN name = 'app_launch' THEN anon_id END) AS app_active
        FROM events WHERE ts > ? GROUP BY day ORDER BY day`);

      const distinct = (name) => one(`SELECT COUNT(DISTINCT anon_id) n FROM events WHERE ts > ? AND name = ? AND anon_id <> ''`, name).n;
      const count = (name) => one('SELECT COUNT(*) n FROM events WHERE ts > ? AND name = ?', name).n;

      const totals = {
        visitors: distinct('page_view'),
        pageViews: count('page_view'),
        downloadClicks: count('download_click'),
        downloads: count('download_file'),
        signups: count('account_signup'),
        logins: count('account_login'),
        appInstalls: distinct('app_launch'),
        users: db.prepare('SELECT COUNT(*) n FROM users').get().n,
      };

      // 官网转化漏斗（按匿名访客去重）
      const funnel = [
        ['访问官网', 'page_view'], ['看了演示', 'video_watch'], ['看到下载区', 'section_view_download'],
        ['点了下载', 'download_click'], ['注册/登录', 'auth_success'],
      ].map(([label, name]) => {
        if (name === 'section_view_download') {
          return { label, n: one(`SELECT COUNT(DISTINCT anon_id) n FROM events WHERE ts > ? AND name = 'section_view'
                                  AND json_extract(props, '$.id') = 'download'`).n };
        }
        return { label, n: distinct(name) };
      });

      const steps = all(`SELECT CAST(json_extract(props, '$.index') AS INTEGER) AS idx, json_extract(props, '$.title') AS title,
                           COUNT(DISTINCT anon_id) AS n
                         FROM events WHERE ts > ? AND name = 'story_step' GROUP BY idx ORDER BY idx`);

      const referrers = all(`SELECT CASE WHEN referrer = '' THEN '直接访问' ELSE referrer END AS ref, COUNT(DISTINCT anon_id) n
                             FROM events WHERE ts > ? AND name = 'page_view' GROUP BY ref ORDER BY n DESC LIMIT 10`);

      const campaigns = all(`SELECT json_extract(props, '$.utm_source') AS source, json_extract(props, '$.utm_campaign') AS campaign,
                               COUNT(DISTINCT anon_id) n
                             FROM events WHERE ts > ? AND name = 'page_view' AND json_extract(props, '$.utm_source') IS NOT NULL
                             GROUP BY source, campaign ORDER BY n DESC LIMIT 10`);

      const files = all(`SELECT json_extract(props, '$.file') AS file, COUNT(*) n FROM events
                         WHERE ts > ? AND name = 'download_file' GROUP BY file ORDER BY n DESC LIMIT 10`);

      const appVersions = all(`SELECT app_version AS version, COUNT(DISTINCT anon_id) n FROM events
                               WHERE ts > ? AND name = 'app_launch' GROUP BY app_version ORDER BY n DESC LIMIT 10`);

      const topEvents = all(`SELECT name, client, COUNT(*) n FROM events WHERE ts > ? GROUP BY name, client ORDER BY n DESC LIMIT 30`);

      const recentUsers = db.prepare(`SELECT email, name, source, created_at, last_login_at FROM users
                                      ORDER BY created_at DESC LIMIT 20`).all();

      return { days, generatedAt: now(), totals, daily, funnel, steps, referrers, campaigns, files, appVersions, topEvents, recentUsers };
    },

    /** 保存开源仓库某一天的快照；只更新传入的字段，同一天多次保存会合并 */
    saveGithubDay(row) {
      const cols = GITHUB_COLS.filter((c) => row[c] != null);
      if (!/^\d{4}-\d{2}-\d{2}$/.test(row.day || '') || !cols.length) return;
      db.prepare(`INSERT INTO github_daily (day, ${cols.join(', ')}, updated_at) VALUES (?, ${cols.map(() => '?').join(', ')}, ?)
                  ON CONFLICT(day) DO UPDATE SET ${cols.map((c) => `${c} = excluded.${c}`).join(', ')}, updated_at = excluded.updated_at`)
        .run(row.day, ...cols.map((c) => Number(row[c]) || 0), now());
    },

    /** 最近 days 天的仓库快照，按日期升序 */
    githubDaily(days) {
      const since = dayOf(now() - days * 86400_000);
      return db.prepare(`SELECT day, ${GITHUB_COLS.join(', ')} FROM github_daily WHERE day > ? ORDER BY day`).all(since);
    },
  };
}

const GITHUB_COLS = ['stars', 'forks', 'watchers', 'open_issues', 'release_downloads', 'views', 'view_uniques', 'clones', 'clone_uniques'];
