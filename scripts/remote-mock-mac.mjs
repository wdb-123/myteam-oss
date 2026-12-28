#!/usr/bin/env node
// 开发用：本地起一个官网服务器，并扮演一台开了遥控的 Mac，用来在浏览器里调试手机页面（/remote）。
// 不需要运行 Myteam，也不动应用的登录状态。用临时数据库，退出即删。
//   node scripts/remote-mock-mac.mjs [端口] [邮箱]      默认 8799、dev@example.com
// 在浏览器打开 http://127.0.0.1:端口/remote ，输入终端显示的临时配对码，也可测试原来的同账号登录。
// 手机申请连接后，这台假 Mac 等 6 秒自动同意；任务会先走几步再回复，发给「测试（会失败）」则回一个错误。
// 任务里带「问」字时，回复后员工会提一个问题等你回答。
// 发到群聊的话默认分给研发；带「谁」字时秘书只给出建议，等手机确认。每段对话预置了十几条带公式的长回复。
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const port = Number(process.argv[2] || 8799), email = process.argv[3] || 'dev@example.com';
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'myteam-mock-mac-'));
Object.assign(process.env, { DB_PATH: path.join(dir, 'mock.db'), ADMIN_TOKEN: 'mock', MAIL_PROVIDER: 'console', GITHUB_REPO: '' });
const { server } = await import(path.join(root, 'website/server/server.mjs'));
await new Promise((r) => server.listen(port, '127.0.0.1', r));
const base = `http://127.0.0.1:${port}`;
process.on('SIGINT', () => { fs.rmSync(dir, { recursive: true, force: true }); process.exit(0); });

const { subtle } = globalThis.crypto;
const enc = new TextEncoder(), dec = new TextDecoder();
const b64 = (u) => Buffer.from(u).toString('base64');
const raw = (s) => new Uint8Array(Buffer.from(s, 'base64'));
let token = '';
const call = async (method, p, body) => {
  const r = await fetch(base + p, { method, headers: { 'Content-Type': 'application/json', ...(token && { Authorization: 'Bearer ' + token }) }, body: body && JSON.stringify(body) });
  return { status: r.status, ...(await r.json()) };
};

const { devCode } = await call('POST', '/api/auth/code', { email });
token = (await call('POST', '/api/auth/verify', { email, code: devCode, client: 'app' })).token;
// 让同一个邮箱马上能在浏览器里再要一次验证码
new DatabaseSync(process.env.DB_PATH).prepare('UPDATE login_codes SET created_at = created_at - 120000').run();

const keys = await subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']);
const macKey = b64(new Uint8Array(await subtle.exportKey('raw', keys.publicKey)));
const me = (await call('POST', '/api/remote/devices', { kind: 'mac', name: 'Mac（模拟）', publicKey: macKey })).device.id;
const invite = await call("POST", "/api/remote/invite", {});
console.log(`\n假 Mac 已上线。打开 ${base}/remote ，输入测试配对码 ${invite.code}，或用 ${email} 登录。\n`);

const shared = new Map();
async function keyFor(phone) {
  if (!shared.has(phone.id)) {
    const peer = await subtle.importKey('raw', raw(phone.publicKey), { name: 'ECDH', namedCurve: 'P-256' }, false, []);
    const bits = await subtle.deriveBits({ name: 'ECDH', public: peer }, keys.privateKey, 256);
    const hk = await subtle.importKey('raw', bits, 'HKDF', false, ['deriveKey']);
    shared.set(phone.id, await subtle.deriveKey({ name: 'HKDF', hash: 'SHA-256', salt: enc.encode('myteam-remote-v1'), info: enc.encode(`${me}|${phone.id}`) },
      hk, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']));
  }
  return shared.get(phone.id);
}
async function send(packet, phone) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await subtle.encrypt({ name: 'AES-GCM', iv, additionalData: enc.encode(`${me}>${phone.id}`) }, await keyFor(phone), enc.encode(JSON.stringify({ v: 1, ts: Date.now(), ...packet })));
  await call('POST', '/api/remote/messages', { to: phone.id, body: b64(Buffer.concat([iv, new Uint8Array(ct)])) });
}
async function code(phone) {
  const d = new Uint8Array(await subtle.digest('SHA-256', Buffer.concat([enc.encode('myteam-remote-code-v1'), raw(macKey), raw(phone.publicKey)])));
  return String(new DataView(d.buffer).getUint32(0) % 1000000).padStart(6, '0');
}
const members = [
  { id: 'dev', name: '研发', job: '写代码、修问题', busy: false },
  { id: 'ops', name: '运营', job: '内容和发布', busy: true },
  { id: 'fail', name: '测试（会失败）', job: '发给它会收到错误', busy: false },
];

// 带各种格式的回复，用来检查手机页的排版
const sampleReply = (task) => [
  `## 已收到任务`, ``, `> ${task}`, ``,
  `**结论**：第一步做完了，*明细*在 Mac 上，见 \`docs/RELEASING.md\`。`, ``,
  `1. 跑了自测`, `   - 通过 13 组`, `   - 最慢一步 206 ms`, `2. 改了两个文件`, ``,
  `- [x] 登录`, `- [ ] 上线`, ``,
  '```bash', 'bash scripts/check.sh --quick   # 这一行很长，用来看代码块能不能横向滚动而不是把页面撑宽', '```', ``,
  `| 项目 | 结果 | 备注 |`, `|---|---|---|`, `| 登录 | 通过 | 无 |`, `| 配对 | 通过 | 确认码一致 |`, ``,
  `### 第 2 步：先把 \\(x\\) 和 \\(y\\) 变成表征`, `两边各过一个编码器：`, ``,
  `\\[`, `s_x=f_\\theta(x),\\qquad s_y=f_{\\bar\\theta}(y)`, `\\]`, ``,
  `- \\(s_x\\)：已经看到的内容在脑子里的样子`, `- \\(s_y\\)：目标内容在脑子里的样子`, ``,
  `预测器输出对 \\(s_y\\) 的猜测：`, ``, `\\[`, `\\hat s_y=g_\\phi(s_x,\\,z)`, `\\]`, ``, `损失变成：`, ``,
  `\\[`, `L=\\bigl\\lVert g_\\phi\\bigl(f_\\theta(x),z\\bigr)\\;-\\;f_{\\bar\\theta}(y)\\bigr\\rVert^2`, `\\]`, ``,
  `注意力：$$\\mathrm{Attention}(Q,K,V)=\\operatorname{softmax}\\left(\\frac{QK^\\top}{\\sqrt{d_k}}\\right)V$$`,
  `求和 $\\sum_{i=1}^{n} x_i^2 \\le \\int_0^\\infty e^{-t}\\,dt$，集合 $\\mathbb{R}^n$，花体 $\\mathcal{L}$，价格 $5 和 $10 不是公式，代码 \`a_b $x$\` 原样。`, ``,
  `\\[ \\begin{aligned} \\theta_{t+1} &= \\theta_t - \\eta\\nabla_\\theta L \\\\ \\bar\\theta &\\leftarrow \\tau\\bar\\theta + (1-\\tau)\\theta \\end{aligned} \\qquad A=\\begin{bmatrix} a & b \\\\ c & d \\end{bmatrix} \\]`, ``,
  `---`, `参考 https://example.com/docs 和 [说明](https://example.com)。<b>这段标签应该原样显示</b>`,
].join('\n');

const asks = [];
const asked = new Set();

// 对话记录：和真应用一样是一条时间线，群聊看全部，员工的对话只看和 TA 有关的。
// 预先放一些带公式和表格的长回复，用来量切换对话时的耗时。
const events = [];
const nameOf = (id) => members.find((m) => m.id === id)?.name || '员工';
const add = (e) => { const full = { id: crypto.randomUUID(), ...e }; events.push(full); return full; };
for (let i = 0; i < 16; i++) {
  const member = ['dev', 'ops'][i % 2];
  add({ r: 'u', x: `第 ${i + 1} 件事：${member === 'dev' ? '跑一下回归' : '写一段发布说明'}`, ts: Date.now() - (40 - i) * 60000, to: [member] });
  add({ r: 'd', x: nameOf(member), to: [member] });
  add({ r: 'm', m: member, who: nameOf(member), x: sampleReply(`第 ${i + 1} 件事`), to: [member] });
}
const historyPage = (member, before) => {
  let list = events.filter((e) => member ? e.to.includes(member) && e.r !== 'd' : true);
  if (before) { const cut = list.findIndex((e) => e.id === before); if (cut >= 0) list = list.slice(0, cut); }
  const items = list.slice(-12).map(({ to, ...rest }) => rest);
  return { items, more: list.length > items.length };
};
let cursor = 0, wait = 0;
for (;;) {
  const r = await call('GET', `/api/remote/poll?after=${cursor}&wait=${wait}`);
  wait = 20;
  if (r.status !== 200) { await new Promise((x) => setTimeout(x, 1000)); continue; }
  for (const d of r.devices) if (d.link === 'none') asked.delete(d.id);
  for (const phone of r.devices.filter((d) => d.kind === 'phone' && d.link === 'pending' && !asked.has(d.id))) {
    asked.add(phone.id);
    console.log(`「${phone.name}」申请连接，确认码 ${await code(phone)}，6 秒后自动同意`);
    setTimeout(() => call('POST', '/api/remote/links/approve', { id: phone.id }).then(() => console.log('已同意')), 6000);
  }
  for (const m of r.messages) {
    cursor = Math.max(cursor, m.id);
    const phone = r.devices.find((d) => d.id === m.from && d.link === 'approved');
    if (!phone) continue;
    let p;
    try {
      const data = raw(m.body);
      p = JSON.parse(dec.decode(await subtle.decrypt({ name: 'AES-GCM', iv: data.slice(0, 12), additionalData: enc.encode(`${phone.id}>${me}`) }, await keyFor(phone), data.slice(12))));
    } catch { console.log('解不开的消息，已丢弃'); continue; }
    console.log('收到', p.t, p.member || '', p.text || '');
    if (p.t === 'hello') { await send({ t: 'roster', members, name: 'Myteam' }, phone); await send({ t: 'asks', asks }, phone); }
    if (p.t === 'history') { const page = historyPage(p.member || '', p.before); await send({ t: 'page', member: p.member || '', before: p.before, ...page }, phone); }
    if (p.t === 'answer') {
      const at = asks.findIndex((a) => a.id === p.ask);
      if (at < 0) { await send({ t: 'error', id: p.id, text: '这个问题已经回答过了，或者需要回 Mac 上处理。' }, phone); continue; }
      const [ask] = asks.splice(at, 1);
      const said = add({ r: 'u', x: `你之前提出的问题：${ask.text}\n我的决定：${p.text}`, ts: Date.now(), to: [ask.member] });
      await send({ t: 'accepted', id: p.id, member: ask.member, text: ask.name, ev: said.id }, phone);
      await send({ t: 'asks', asks }, phone);
      setTimeout(() => { const text = `收到你的决定：**${p.text}**。我按这个继续。`; add({ r: 'm', m: ask.member, who: ask.name, x: text, to: [ask.member] }); send({ t: 'reply', id: p.id, member: ask.member, text, n: 0 }, phone); }, 2000);
    }
    if (p.t === 'task') {
      if (p.member === 'fail') { await send({ t: 'error', id: p.id, text: '这件事需要在 Mac 上确认后才能开始（模拟的错误）。' }, phone); continue; }
      // 发到群聊（member 是空串）：带「谁」字时秘书只给建议，等手机确认；否则直接分给研发
      if (!p.member && /谁/.test(p.text)) { setTimeout(() => send({ t: 'route', id: p.id, member: 'ops', name: nameOf('ops'), text: p.text }, phone), 1500); continue; }
      const group = !p.member;
      p.member = p.member || 'dev';
      const said = add({ r: 'u', x: p.text, ts: Date.now(), to: [p.member] });
      if (group) add({ r: 'd', x: nameOf(p.member), to: [p.member] });
      await send({ t: 'accepted', id: p.id, member: p.member, text: nameOf(p.member), ev: said.id }, phone);
      // 每 1.2 秒走一步，走完回复；任务里带「问」字时最后会提一个问题
      const all = [['say', '先看一下项目里和这件事有关的文件'], ['search', 'grep -rn "remote" Sources/'], ['read', 'Sources/MyteamApp/RemoteControl.swift'],
        ['edit', 'website/remote.js'], ['run', 'bash scripts/check.sh --quick   # 一条很长的命令，用来看这一行在手机上会不会把页面撑宽或者被截断得看不清楚'], ['say', '检查通过，整理结果']];
      all.forEach((_, i) => setTimeout(() => send({ t: 'steps', id: p.id, member: p.member, n: i + 1, steps: all.slice(Math.max(0, i - 5), i + 1).map(([k, x]) => ({ k, x })) }, phone), 1200 * (i + 1)));
      setTimeout(async () => {
        add({ r: 'm', m: p.member, who: nameOf(p.member), x: sampleReply(p.text), to: [p.member] });
        await send({ t: 'reply', id: p.id, member: p.member, text: sampleReply(p.text), n: 0 }, phone);
        if (/问/.test(p.text)) {
          asks.push({ id: crypto.randomUUID(), member: p.member, name: members.find((m) => m.id === p.member)?.name || '员工', text: '回归通过了。要不要现在把这次改动发布到线上？发布后官网下载包会更新。', options: ['现在发布', '先不发布，等我回 Mac 上看'] });
          await send({ t: 'asks', asks }, phone);
        }
      }, 1200 * (all.length + 1));
    }
  }
}
