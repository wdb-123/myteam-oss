import { DatabaseSync } from 'node:sqlite';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const dir = mkdtempSync(join(tmpdir(), 'myteam-phone-'));
Object.assign(process.env, { NODE_ENV: 'test', DB_PATH: join(dir, 'test.sqlite3'), MAIL_PROVIDER: 'console', ADMIN_TOKEN: 'local', GITHUB_REPO: '' });
const { server } = await import('../../website/server/server.mjs');
const db = new DatabaseSync(process.env.DB_PATH);
try {
  await new Promise(r => server.listen(0, '127.0.0.1', r));
  const base = 'http://127.0.0.1:' + server.address().port;
  const email = 'phone@example.com';
  async function post(path, fields = {}) {
    const r = await fetch(base + '/api/auth/' + path, {method: 'POST', headers: {'Content-Type': 'application/json'}, body: JSON.stringify({email, ...fields})});
    if (!r.ok) throw new Error('Local login failed: ' + r.status);
    return r.json();
  }
  const { token } = await post('verify', {code: (await post('code')).devCode, client: 'app'});
  db.prepare('UPDATE login_codes SET created_at = created_at - 120000 WHERE email = ?').run(email);
  const { stdout } = await promisify(execFile)(process.argv[2], [base, token, (await post('code')).devCode], {timeout: 50000});
  console.log(stdout);
} finally {
  db.close();
  server.close();
  server.closeAllConnections();
  rmSync(dir, {recursive: true, force: true});
}
