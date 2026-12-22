// 验证码邮件。MAIL_PROVIDER：
//   console（默认）  只打印到终端，本地开发用
//   resend           通过 Resend HTTP 接口发送，需要 RESEND_API_KEY 和 MAIL_FROM
//   tencent          腾讯云邮件推送 SES（模板发送），需要 TENCENT_SECRET_ID、TENCENT_SECRET_KEY、
//                    TENCENT_SES_TEMPLATE_ID 和 MAIL_FROM；TENCENT_SES_REGION 默认 ap-guangzhou（另可选 ap-hongkong）
//   webhook          POST 到 MAIL_WEBHOOK_URL（JSON: {to, subject, text, html}），用来接其他发信服务
import crypto from 'node:crypto';

const SUBJECT = 'Myteam 登录验证码';

function render(code) {
  const text = `你的 Myteam 验证码是 ${code}，10 分钟内有效。\n\n如果不是你本人操作，忽略这封邮件即可。`;
  const html = `<div style="font-family:-apple-system,'PingFang SC',sans-serif;font-size:15px;color:#132;line-height:1.7">
<p>你的 Myteam 验证码是：</p>
<p style="font-size:30px;font-weight:700;letter-spacing:6px;margin:12px 0">${code}</p>
<p>10 分钟内有效。如果不是你本人操作，忽略这封邮件即可。</p></div>`;
  return { subject: SUBJECT, text, html };
}

export function createMailer(env) {
  const kind = (env.MAIL_PROVIDER || 'console').toLowerCase();

  if (kind === 'resend') {
    if (!env.RESEND_API_KEY || !env.MAIL_FROM) throw new Error('MAIL_PROVIDER=resend 需要 RESEND_API_KEY 和 MAIL_FROM');
    return {
      kind,
      async sendCode(to, code) {
        const r = await fetch('https://api.resend.com/emails', {
          method: 'POST',
          headers: { Authorization: `Bearer ${env.RESEND_API_KEY}`, 'Content-Type': 'application/json' },
          body: JSON.stringify({ from: env.MAIL_FROM, to: [to], ...render(code) }),
          signal: AbortSignal.timeout(10_000),
        });
        if (!r.ok) throw new Error(`Resend ${r.status}`);
      },
    };
  }

  if (kind === 'tencent') {
    const need = ['TENCENT_SECRET_ID', 'TENCENT_SECRET_KEY', 'TENCENT_SES_TEMPLATE_ID', 'MAIL_FROM'].filter((k) => !env[k]);
    if (need.length) throw new Error(`MAIL_PROVIDER=tencent 需要 ${need.join('、')}`);
    const templateId = Number(env.TENCENT_SES_TEMPLATE_ID);
    if (!Number.isInteger(templateId) || templateId <= 0) throw new Error('TENCENT_SES_TEMPLATE_ID 应该是模板列表里的数字 ID');
    const region = env.TENCENT_SES_REGION || 'ap-guangzhou';
    const endpoint = env.TENCENT_SES_ENDPOINT || 'https://ses.tencentcloudapi.com';
    return {
      kind,
      async sendCode(to, code) {
        const body = JSON.stringify({
          FromEmailAddress: env.MAIL_FROM,
          Destination: [to],
          Subject: env.MAIL_SUBJECT || SUBJECT,
          Template: { TemplateID: templateId, TemplateData: JSON.stringify({ code }) },
          TriggerType: 1, // 触发类：验证码走即时通道
        });
        const headers = tencentHeaders({
          secretId: env.TENCENT_SECRET_ID, secretKey: env.TENCENT_SECRET_KEY,
          host: new URL(endpoint).host, action: 'SendEmail', version: '2020-10-02', region, body,
        });
        const r = await fetch(endpoint, { method: 'POST', headers, body, signal: AbortSignal.timeout(10_000) });
        const out = await r.json().catch(() => ({}));
        const err = out?.Response?.Error;
        if (!r.ok || err) throw new Error(`腾讯云邮件 ${err?.Code || r.status}${err?.Message ? '：' + err.Message : ''}`);
      },
    };
  }

  if (kind === 'webhook') {
    if (!env.MAIL_WEBHOOK_URL) throw new Error('MAIL_PROVIDER=webhook 需要 MAIL_WEBHOOK_URL');
    return {
      kind,
      async sendCode(to, code) {
        const headers = { 'Content-Type': 'application/json' };
        if (env.MAIL_WEBHOOK_TOKEN) headers.Authorization = `Bearer ${env.MAIL_WEBHOOK_TOKEN}`;
        const r = await fetch(env.MAIL_WEBHOOK_URL, {
          method: 'POST', headers, body: JSON.stringify({ to, ...render(code) }), signal: AbortSignal.timeout(10_000),
        });
        if (!r.ok) throw new Error(`webhook ${r.status}`);
      },
    };
  }

  return {
    kind: 'console',
    async sendCode(to, code) {
      console.log(`[邮件·本地] 发给 ${to}：验证码 ${code}`);
    },
  };
}

/** 腾讯云 API 3.0 签名（TC3-HMAC-SHA256），见 https://cloud.tencent.com/document/api/1288/51057 */
export function tencentHeaders({ secretId, secretKey, host, action, version, region, body, timestamp = Math.floor(Date.now() / 1000), service = 'ses' }) {
  const sha = (x) => crypto.createHash('sha256').update(x, 'utf8').digest('hex');
  const hmac = (key, x) => crypto.createHmac('sha256', key).update(x, 'utf8').digest();
  const date = new Date(timestamp * 1000).toISOString().slice(0, 10);
  const contentType = 'application/json; charset=utf-8';
  const signedHeaders = 'content-type;host;x-tc-action';
  const canonical = ['POST', '/', '', `content-type:${contentType}\nhost:${host}\nx-tc-action:${action.toLowerCase()}\n`, signedHeaders, sha(body)].join('\n');
  const scope = `${date}/${service}/tc3_request`;
  const toSign = ['TC3-HMAC-SHA256', String(timestamp), scope, sha(canonical)].join('\n');
  const key = hmac(hmac(hmac('TC3' + secretKey, date), service), 'tc3_request');
  const signature = crypto.createHmac('sha256', key).update(toSign, 'utf8').digest('hex');
  return {
    Authorization: `TC3-HMAC-SHA256 Credential=${secretId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
    'Content-Type': contentType, // Host 由 fetch 按 URL 填写，和签名里的 host 一致
    'X-TC-Action': action,
    'X-TC-Timestamp': String(timestamp),
    'X-TC-Version': version,
    'X-TC-Region': region,
  };
}
