// 邮箱验证码登录 / 注册。没有后端（纯静态托管）时整块隐藏。
(function () {
  'use strict';
  var T = window.MT || { track: function () {} };
  var $ = function (id) { return document.getElementById(id); };
  var box = $('account'), loginBtn = $('login-btn'), menuWrap = $('account-menu');
  var avatar = $('avatar'), menu = $('menu');
  var dialog = $('auth'), emailForm = $('auth-email'), codeForm = $('auth-code'), msg = $('auth-msg');
  var resend = $('auth-resend');
  var pending = { email: '', name: '' };
  var countdown = null;

  function api(path, method, body) {
    return fetch(path, {
      method: method || 'GET', credentials: 'same-origin',
      headers: body ? { 'Content-Type': 'application/json' } : {},
      body: body ? JSON.stringify(body) : undefined,
    }).then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (data) { data.status = r.status; return data; });
    });
  }

  function say(text, ok) { msg.textContent = text || ''; msg.classList.toggle('ok', !!ok); }

  function show(user) {
    box.hidden = !user && !loginBtn;
    current = user;
    var hint = $('account-hint');
    if (!user) {
      if (loginBtn) loginBtn.hidden = false;
      menuWrap.hidden = true;
      if (hint) { hint.hidden = true; }
      return;
    }
    if (loginBtn) loginBtn.hidden = true;
    menuWrap.hidden = false;
    var label = user.name || user.email;
    avatar.textContent = label.trim().charAt(0).toUpperCase();
    avatar.title = user.email;
    $('menu-email').textContent = user.name ? user.name + ' · ' + user.email : user.email;
    if (hint) { hint.textContent = '已用 ' + user.email + ' 登录。安装后在 Myteam「设置 → 账号」用同一邮箱登录即可。'; hint.hidden = false; }
  }

  function step(which) {
    emailForm.hidden = which !== 'email';
    codeForm.hidden = which !== 'code';
    (which === 'email' ? emailForm.email : codeForm.code).focus();
  }

  function startCountdown(sec) {
    clearInterval(countdown);
    var left = sec;
    resend.disabled = true;
    resend.textContent = '重新发送（' + left + 's）';
    countdown = setInterval(function () {
      left -= 1;
      if (left <= 0) { clearInterval(countdown); resend.disabled = false; resend.textContent = '重新发送'; }
      else resend.textContent = '重新发送（' + left + 's）';
    }, 1000);
  }

  function sendCode() {
    var btn = emailForm.querySelector('button');
    btn.disabled = true; say('正在发送…');
    return api('/api/auth/code', 'POST', { email: pending.email }).then(function (r) {
      btn.disabled = false;
      if (!r.ok) {
        say(r.message || '发送失败，请稍后再试');
        T.track('auth_error', { stage: 'code', reason: r.error || String(r.status) });
        if (r.retryAfter && !codeForm.hidden) startCountdown(r.retryAfter);
        return;
      }
      $('auth-to').textContent = pending.email;
      step('code');
      startCountdown(r.resendAfter || 60);
      say(r.devCode ? '本地开发模式：验证码 ' + r.devCode : '没收到的话，看看垃圾邮件文件夹。', true);
      T.track('auth_code_sent', {});
    }).catch(function () { btn.disabled = false; say('网络错误，请稍后再试'); });
  }

  emailForm.addEventListener('submit', function (e) {
    e.preventDefault();
    pending.email = emailForm.email.value.trim().toLowerCase();
    pending.name = emailForm.name.value.trim();
    sendCode();
  });

  codeForm.addEventListener('submit', function (e) {
    e.preventDefault();
    var btn = codeForm.querySelector('button');
    btn.disabled = true; say('正在验证…');
    api('/api/auth/verify', 'POST', { email: pending.email, code: codeForm.code.value.trim(), name: pending.name, anonId: T.anonId || '' })
      .then(function (r) {
        btn.disabled = false;
        if (!r.ok) {
          say(r.message || '验证失败');
          T.track('auth_error', { stage: 'verify', reason: r.reason || r.error || String(r.status) });
          if (r.reason === 'too_many' || r.reason === 'expired') codeForm.code.value = '';
          return;
        }
        T.track('auth_success', { isNew: !!r.isNew });
        say(r.isNew ? '注册成功，欢迎加入 Myteam！' : '登录成功', true);
        show(r.user);
        setTimeout(function () { dialog.close(); }, 700);
      }).catch(function () { btn.disabled = false; say('网络错误，请稍后再试'); });
  });

  $('auth-back').addEventListener('click', function () { clearInterval(countdown); say(''); step('email'); });
  resend.addEventListener('click', function () { sendCode(); });

  if (loginBtn) loginBtn.addEventListener('click', function () {
    say(''); codeForm.reset(); step('email');
    dialog.showModal();
    T.track('auth_open', { from: 'nav' });
  });

  avatar.addEventListener('click', function (e) {
    e.stopPropagation();
    menu.hidden = !menu.hidden;
    avatar.setAttribute('aria-expanded', String(!menu.hidden));
  });
  document.addEventListener('click', function (e) {
    if (!menu.hidden && !menu.contains(e.target)) { menu.hidden = true; avatar.setAttribute('aria-expanded', 'false'); }
  });

  $('logout-btn').addEventListener('click', function () {
    api('/api/auth/logout', 'POST', {}).then(function () { menu.hidden = true; show(null); });
  });

  // 注销账号
  var del = $('delete-dialog'), delForm = $('delete-form'), delMsg = $('delete-msg');
  var current = null;
  $('delete-btn').addEventListener('click', function () {
    if (!current) return;
    menu.hidden = true;
    delForm.reset(); delMsg.textContent = '';
    $('delete-email').textContent = current.email;
    del.showModal();
  });
  delForm.addEventListener('submit', function (e) {
    e.preventDefault();
    var btn = delForm.querySelector('button');
    btn.disabled = true; delMsg.textContent = '正在注销…';
    api('/api/me', 'DELETE', { confirm: delForm.confirm.value.trim() }).then(function (r) {
      btn.disabled = false;
      if (!r.ok) { delMsg.textContent = r.message || '注销失败，请稍后再试'; return; }
      show(null);
      delMsg.textContent = '账号已注销。';
      setTimeout(function () { del.close(); }, 900);
    }).catch(function () { btn.disabled = false; delMsg.textContent = '网络错误，请稍后再试'; });
  });

  // 有后端才显示账号入口
  api('/api/me').then(function (r) {
    if (r.status === 200 && 'user' in r && (r.user || r.emailEnabled !== false)) show(r.user);
  }).catch(function () {});
})();
