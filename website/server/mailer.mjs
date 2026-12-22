// 验证码邮件。MAIL_PROVIDER：
//   console（默认）  只打印到终端，本地开发用
//   resend           通过 Resend HTTP 接口发送，需要 RESEND_API_KEY 和 MAIL_FROM
//   webhook          POST 到 MAIL_WEBHOOK_URL（JSON: {to, subject, text, html}），用来接阿里云/腾讯云等自己的发信服务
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
