#!/usr/bin/env node
// 备份官网数据库：生成一致性快照，校验完整性，只保留最近 N 份。
//   node website/server/backup.mjs                  默认备份到 website/server/data/backups，保留 14 份
//   DB_PATH=... BACKUP_DIR=... BACKUP_KEEP=30 node website/server/backup.mjs
// 服务运行时也可以直接备份（WAL 模式下读写不冲突）。
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const here = path.dirname(fileURLToPath(import.meta.url));
const dbPath = process.env.DB_PATH || path.join(here, 'data', 'myteam-site.db');
const dir = process.env.BACKUP_DIR || path.join(path.dirname(dbPath), 'backups');
const keep = Math.max(1, Number(process.env.BACKUP_KEEP || 14));

if (!fs.existsSync(dbPath)) {
  console.error(`找不到数据库：${dbPath}`);
  process.exit(1);
}
fs.mkdirSync(dir, { recursive: true });

const stamp = new Date(Date.now() + 8 * 3600_000).toISOString().replace(/[-:]/g, '').replace('T', '-').slice(0, 15);
const dest = path.join(dir, `myteam-site-${stamp}.db`);
const tmp = dest + '.partial';
fs.rmSync(tmp, { force: true });

const src = new DatabaseSync(dbPath, { readOnly: true });
src.prepare('VACUUM INTO ?').run(tmp);
src.close();

const check = new DatabaseSync(tmp, { readOnly: true });
const ok = check.prepare('PRAGMA integrity_check').get().integrity_check;
const users = check.prepare('SELECT COUNT(*) n FROM users').get().n;
check.close();
if (ok !== 'ok') {
  fs.rmSync(tmp, { force: true });
  console.error(`备份校验失败：${ok}`);
  process.exit(1);
}
fs.renameSync(tmp, dest);
fs.chmodSync(dest, 0o600); // 含注册邮箱，只给服务账号读

const old = fs.readdirSync(dir).filter((f) => /^myteam-site-\d{8}-\d{6}\.db$/.test(f)).sort().reverse().slice(keep);
for (const f of old) fs.rmSync(path.join(dir, f));

const mb = (fs.statSync(dest).size / 1048576).toFixed(2);
console.log(`已备份 ${dest}（${mb} MB，${users} 个账号），删除旧备份 ${old.length} 份，保留最近 ${keep} 份`);
