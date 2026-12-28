// 手机遥控：登录、和 Mac 配对、给员工派任务、看回复。
// 加密和 Mac 端（Sources/MyteamCore/RemoteRelay.swift）是同一套算法，改动要两边一起改：
//   密钥  = HKDF-SHA256(ECDH P-256 共享值, salt "myteam-remote-v1", info "<Mac 编号>|<手机编号>")
//   密文  = base64(12 字节随机数 ‖ AES-256-GCM 密文和校验)，附加数据 "<发送方编号>><接收方编号>"
//   确认码 = SHA-256("myteam-remote-code-v1" ‖ Mac 公钥 ‖ 手机公钥) 前 4 字节按大端取整，模 1000000
// 服务器只转发密文。私钥不可导出，存在本机浏览器里；任务记录只存在本机。
(function () {
  'use strict';
  var $ = function (id) { return document.getElementById(id); };
  var subtle = window.crypto && window.crypto.subtle;
  var enc = new TextEncoder(), dec = new TextDecoder();
  var PANES = ['loading', 'unsupported', 'login', 'pair', 'chat'];
  var S = { selfId: '', keys: null, devices: [], cursor: 0, running: 0, macId: '', members: [], member: '', shared: {}, greeted: '', log: [],
    asks: [], answered: {}, steps: {}, nodes: {},
    hist: {}, asked: {}, shown: {}, switchMs: 0 };

  /* ---------- 小工具 ---------- */
  function show(name) { PANES.forEach(function (p) { $(p).hidden = p !== name; }); }
  function b64(bytes) { var s = ''; for (var i = 0; i < bytes.length; i++) s += String.fromCharCode(bytes[i]); return btoa(s); }
  function raw(text) { var s = atob(text), out = new Uint8Array(s.length); for (var i = 0; i < s.length; i++) out[i] = s.charCodeAt(i); return out; }
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function uuid() {
    if (crypto.randomUUID) return crypto.randomUUID();
    var b = crypto.getRandomValues(new Uint8Array(16));
    return Array.prototype.map.call(b, function (x) { return ('0' + x.toString(16)).slice(-2); }).join('');
  }
  var polling = null;   // 挂起中的轮询请求。同一地址的请求浏览器会排队，开新一轮前必须先取消旧的
  function api(path, method, body, timeout, hold) {
    var ctl = new AbortController();
    if (hold) { if (polling) polling.abort(); polling = ctl; }
    var timer = setTimeout(function () { ctl.abort(); }, timeout || 15000);
    return fetch(path, {
      method: method || 'GET', credentials: 'same-origin', cache: 'no-store', signal: ctl.signal,
      headers: body ? { 'Content-Type': 'application/json' } : {},
      body: body ? JSON.stringify(body) : undefined,
    }).then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (data) { data.status = r.status; return data; });
    }).catch(function () { return { status: 0 }; }).finally(function () { clearTimeout(timer); });
  }
  function deviceName() {
    var ua = navigator.userAgent;
    if (/iPhone/.test(ua)) return 'iPhone';
    if (/iPad/.test(ua)) return 'iPad';
    if (/Android/.test(ua)) return 'Android 手机';
    return '浏览器';
  }

  /* ---------- 本机存储：私钥放 IndexedDB（不可导出），任务记录放 localStorage ---------- */
  function store(mode, work) {
    return new Promise(function (resolve, reject) {
      var open = indexedDB.open('myteam-remote', 1);
      open.onupgradeneeded = function () { open.result.createObjectStore('keys'); };
      open.onerror = function () { reject(open.error); };
      open.onsuccess = function () {
        var tx = open.result.transaction('keys', mode), req = work(tx.objectStore('keys'));
        tx.oncomplete = function () { open.result.close(); resolve(req && req.result); };
        tx.onerror = function () { open.result.close(); reject(tx.error); };
      };
    });
  }
  function loadKeys() {
    return store('readonly', function (s) { return s.get('device'); }).then(function (saved) {
      if (saved && saved.privateKey && saved.publicKey) return saved;
      return subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, false, ['deriveBits']).then(function (pair) {
        return subtle.exportKey('raw', pair.publicKey).then(function (pub) {
          var fresh = { privateKey: pair.privateKey, publicKey: b64(new Uint8Array(pub)) };
          return store('readwrite', function (s) { return s.put(fresh, 'device'); }).then(function () { return fresh; });
        });
      });
    });
  }
  function forget() {
    Object.keys(localStorage).forEach(function (k) { if (k.indexOf('mt_remote_') === 0) localStorage.removeItem(k); });
    return store('readwrite', function (s) { return s.clear(); }).catch(function () {});
  }
  function loadLog() {
    try { S.log = JSON.parse(localStorage.getItem('mt_remote_log_' + S.macId) || '[]'); } catch (e) { S.log = []; }
    // 已经回复的不用再留：回复在对话记录里
    S.log = S.log.filter(function (x) { return x.state !== 'done'; });
    S.log.forEach(function (x) { if (x.conv == null) x.conv = x.member || ''; });
  }
  // 每段对话（群聊是空串，员工是编号）在本机留最近几十条。切换时先从这里显示，再向 Mac 要新的。
  function history(key) {
    if (S.hist[key]) return S.hist[key];
    var saved = null;
    try { saved = JSON.parse(localStorage.getItem('mt_remote_hist_' + S.macId + '_' + key) || 'null'); } catch (e) { /* 读不出来就当没有 */ }
    return (S.hist[key] = saved && Array.isArray(saved.items) ? { items: saved.items, more: !!saved.more, at: 0, stale: true } : { items: [], more: false, at: 0, stale: true, empty: true });
  }
  function saveHistory(key) {
    var h = S.hist[key];
    try { localStorage.setItem('mt_remote_hist_' + S.macId + '_' + key, JSON.stringify({ items: h.items.slice(-36), more: h.more || h.items.length > 36 })); } catch (e) { /* 存不下就只留在内存里 */ }
  }
  function saveLog() {
    try { localStorage.setItem('mt_remote_log_' + S.macId, JSON.stringify(S.log.slice(-60))); } catch (e) { /* 存不下就只留在内存里 */ }
  }

  /* ---------- 加密 ---------- */
  function sharedKey(mac) {
    var id = mac.id + ':' + mac.publicKey;
    if (S.shared[id]) return S.shared[id];
    S.shared[id] = subtle.importKey('raw', raw(mac.publicKey), { name: 'ECDH', namedCurve: 'P-256' }, false, []).then(function (peer) {
      return subtle.deriveBits({ name: 'ECDH', public: peer }, S.keys.privateKey, 256);
    }).then(function (bits) {
      return subtle.importKey('raw', bits, 'HKDF', false, ['deriveKey']);
    }).then(function (hk) {
      return subtle.deriveKey({ name: 'HKDF', hash: 'SHA-256', salt: enc.encode('myteam-remote-v1'), info: enc.encode(mac.id + '|' + S.selfId) },
        hk, { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
    });
    return S.shared[id];
  }
  function seal(packet, mac) {
    return sharedKey(mac).then(function (key) {
      var iv = crypto.getRandomValues(new Uint8Array(12));
      return subtle.encrypt({ name: 'AES-GCM', iv: iv, additionalData: enc.encode(S.selfId + '>' + mac.id) }, key, enc.encode(JSON.stringify(packet)))
        .then(function (ct) {
          var out = new Uint8Array(12 + ct.byteLength);
          out.set(iv); out.set(new Uint8Array(ct), 12);
          return b64(out);
        });
    });
  }
  function open(body, mac) {
    return sharedKey(mac).then(function (key) {
      var data = raw(body);
      return subtle.decrypt({ name: 'AES-GCM', iv: data.slice(0, 12), additionalData: enc.encode(mac.id + '>' + S.selfId) }, key, data.slice(12));
    }).then(function (plain) { return JSON.parse(dec.decode(plain)); });
  }
  function confirmationCode(mac) {
    var label = enc.encode('myteam-remote-code-v1'), a = raw(mac.publicKey), b = raw(S.keys.publicKey);
    var all = new Uint8Array(label.length + a.length + b.length);
    all.set(label); all.set(a, label.length); all.set(b, label.length + a.length);
    return subtle.digest('SHA-256', all).then(function (d) {
      return ('000000' + (new DataView(d).getUint32(0) % 1000000)).slice(-6);
    });
  }

  /* ---------- 登录 ---------- */
  var pendingEmail = '';
  function say(id, text, ok) { $(id).textContent = text || ''; $(id).classList.toggle('ok', !!ok); }
  function showLogin() {
    S.running++;
    $('state').hidden = true; $('more').hidden = true;
    $('pair-form').hidden = false; $('email-form').hidden = true; $('code-form').hidden = true;
    api('/api/auth/options').then(function (r) {
      $('email-form').hidden = r.email === false;
    });
    say('login-msg', '');
    show('login');
  }
  $('pair-form').addEventListener('submit', async function (e) {
    e.preventDefault();
    var form = e.target, btn = form.querySelector('button');
    btn.disabled = true;
    try {
      var keys = await loadKeys();
      var r = await api('/api/remote/claim', 'POST', { code: form.paircode.value, publicKey: keys.publicKey, browser: true });
      if (r.status !== 200) return say('login-msg', r.message || '配对失败，请刷新 Mac 配对码。');
      form.reset();
      location.reload();
    } catch (_) { show('unsupported'); }
    finally { btn.disabled = false; }
  });
  $('email-form').addEventListener('submit', function (e) {
    e.preventDefault();
    var form = e.target, btn = form.querySelector('button');
    pendingEmail = form.email.value.trim();
    btn.disabled = true;
    api('/api/auth/code', 'POST', { email: pendingEmail }).then(function (r) {
      btn.disabled = false;
      if (r.status !== 200) return say('login-msg', r.message || '验证码没发出去，请稍后再试。');
      $('pair-form').hidden = true; form.hidden = true; $('code-form').hidden = false;
      $('code-to').textContent = '验证码已发到 ' + pendingEmail;
      say('login-msg', r.devCode ? '本地开发模式：验证码 ' + r.devCode : '10 分钟内有效。没收到的话看看垃圾邮件。', true);
      $('code-form').code.focus();
    });
  });
  $('code-form').addEventListener('submit', function (e) {
    e.preventDefault();
    var form = e.target, btn = form.querySelector('button[type=submit]');
    btn.disabled = true;
    api('/api/auth/verify', 'POST', { email: pendingEmail, code: form.code.value.trim(), device: deviceName() }).then(function (r) {
      btn.disabled = false;
      if (r.status !== 200) return say('login-msg', r.message || '登录失败，请重试。');
      form.code.value = '';
      start();
    });
  });
  $('change-email').addEventListener('click', function () {
    $('pair-form').hidden = false; $('code-form').hidden = true; $('email-form').hidden = false; say('login-msg', '');
  });
  $('more').addEventListener('click', function () {
    if (!confirm('退出登录？这台手机和 Mac 的配对会解除，本机的任务记录会清掉。')) return;
    S.running++;
    api('/api/auth/logout', 'POST', {}).then(forget).then(function () { location.reload(); });
  });

  /* ---------- 连接与轮询 ---------- */
  function start() {
    show('loading');
    var run = ++S.running;
    S.cursor = 0; S.shared = {}; S.greeted = '';
    loadKeys().then(function (keys) {
      S.keys = keys;
      return register();
    }).then(function (ok) {
      if (!ok || run !== S.running) return;
      $('more').hidden = false;
      loop(run, 0);
    }).catch(function () { show('unsupported'); });
  }
  function register() {
    return api('/api/remote/devices', 'POST', { kind: 'phone', name: deviceName(), publicKey: S.keys.publicKey }).then(function (r) {
      if (r.status === 401 || r.error === 'pair_locked') { showLogin(); return false; }
      if (r.status !== 200 || !r.device) { say('pair-msg', r.message || '暂时连不上 Myteam 服务，正在重试…'); show('pair'); return sleep(3000).then(register); }
      S.selfId = r.device.id;
      return true;
    });
  }
  function loop(run, wait) {
    if (run !== S.running) return;
    api('/api/remote/poll?after=' + S.cursor + '&wait=' + wait, 'GET', null, (wait + 15) * 1000, true).then(function (r) {
      if (run !== S.running) return;
      if (r.status === 401) return showLogin();
      if (r.status === 409) return register().then(function (ok) { if (ok) loop(run, 0); });
      if (r.status !== 200) return sleep(3000).then(function () { loop(run, 0); });
      S.devices = r.devices || [];
      var chain = Promise.resolve();
      (r.messages || []).forEach(function (m) {
        chain = chain.then(function () { return receive(m); }).then(function () { S.cursor = Math.max(S.cursor, m.id); });
      });
      return chain.then(render).then(function () { loop(run, 25); });
    });
  }
  // 回到前台时浏览器可能已经掐断了挂起的请求：重新开始轮询，并刷新员工名单
  document.addEventListener('visibilitychange', function () {
    if (document.hidden || !S.selfId || $('login').hidden === false) return;
    S.greeted = '';
    loop(++S.running, 0);
  });

  function macs() { return S.devices.filter(function (d) { return d.kind === 'mac'; }); }
  function currentMac() {
    var ok = macs().filter(function (d) { return d.link === 'approved'; });
    return ok.filter(function (d) { return d.id === S.macId; })[0] || ok[0] || null;
  }

  /* ---------- 收消息 ---------- */
  function receive(message) {
    var mac = macs().filter(function (d) { return d.id === message.from && d.link === 'approved'; })[0];
    if (!mac) return Promise.resolve();
    return open(message.body, mac).then(function (p) {
      if (p.t === 'roster') {
        S.members = p.members || [];
        if (!S.members.some(function (m) { return m.id === S.member; })) S.member = '';
        // 群聊和每位员工的对话都先取一页放着，之后切换直接显示
        [''].concat(S.members.slice(0, 12).map(function (m) { return m.id; })).forEach(function (key, n) {
          setTimeout(function () { refresh(key, mac, false); }, 250 * n);
        });
        return;
      }
      if (p.t === 'asks') {   // 员工等你决定的问题，每次是完整清单
        S.asks = (p.asks || []).filter(function (a) { return a && a.id && a.text; }).slice(-20);
        Object.keys(S.answered).forEach(function (id) { if (!S.asks.some(function (a) { return a.id === id; })) delete S.answered[id]; });
        return;
      }
      if (p.t === 'page') return page(p, mac);
      if (p.t === 'changed') {   // Mac 上的对话有新内容：都标成过期，当前这段马上重新要
        Object.keys(S.hist).forEach(function (k) { S.hist[k].stale = true; });
        return refresh(S.member, mac, true);
      }
      var item = S.log.filter(function (x) { return x.id === p.id; })[0];
      if (!item) return;
      if (p.t === 'steps') {   // 进行中的最近几步，只放内存里
        if (item.state === 'accepted' || item.state === 'sending') S.steps[item.id] = { list: (p.steps || []).slice(-6), n: p.n || 0, who: memberName(p.member) };
        return;
      }
      if (p.t === 'accepted') {
        if (item.state === 'sending') item.state = 'accepted';
        if (p.ev) item.ev = p.ev;
        if (p.text) item.to = p.text;   // 实际交给了谁（群聊里由 Mac 分派）
        refresh(item.conv, mac, true);
      } else if (p.t === 'reply') {
        if (!(p.n > 0)) { item.state = 'done'; delete S.steps[item.id]; }
        if (!item.ev) item.reply = p.text || '';   // 旧版 Mac 不带记录编号时，回复直接挂在这条下面
        Object.keys(S.hist).forEach(function (k) { S.hist[k].stale = true; });
        refresh(item.conv, mac, true);
      } else if (p.t === 'route') {   // 秘书建议交给谁，等你点一下
        item.state = 'route'; item.route = { member: p.member, name: p.name || memberName(p.member) };
      } else if (p.t === 'error') {
        item.state = 'error'; item.error = p.text || '没有办成。'; delete S.steps[item.id];
        if (item.ask) delete S.answered[item.ask];   // 回答没交到，问题重新显示出来
      }
      saveLog();
    }).catch(function () { /* 解不开的消息直接丢弃 */ });
  }
  function memberName(id) {
    var m = S.members.filter(function (x) { return x.id === id; })[0];
    return m ? m.name : '';
  }
  // 向 Mac 要一段对话的最新一页。刚要过的不重复要，除非明确有新内容。
  function refresh(key, mac, force) {
    if (!mac || key == null) return;
    var h = history(key), now = Date.now();
    if (!force && !h.stale && now - h.at < 15000) return;
    if (now - (S.asked[key] || 0) < (force ? 400 : 3000)) return;
    S.asked[key] = now;
    post({ t: 'history', member: key }, mac);
  }
  function page(p, mac) {
    var key = p.member || '', h = history(key), items = (p.items || []).filter(function (x) { return x && x.id && typeof x.x === 'string'; });
    if (p.before) {   // 更早的一页：接在前面
      var have = {}; h.items.forEach(function (x) { have[x.id] = true; });
      h.items = items.filter(function (x) { return !have[x.id]; }).concat(h.items);
      h.more = !!p.more;
    } else {
      var first = items.length ? h.items.map(function (x) { return x.id; }).indexOf(items[0].id) : -1;
      if (first >= 0) h.items = h.items.slice(0, first).concat(items);   // 和已有的接得上：只换掉后半段
      else { h.items = items; h.more = !!p.more; }
      h.at = Date.now(); h.stale = false; h.empty = false;
    }
    // 记录里已经有的，本机那份「发送中」的副本就可以丢了
    var seen = {}; h.items.forEach(function (x) { seen[x.id] = true; });
    S.log = S.log.filter(function (x) { return !(x.state === 'done' && (x.conv || '') === key && (!x.ev || seen[x.ev])); });
    saveLog(); saveHistory(key);
    if (key !== S.member) warm(key);
  }
  // 没在看的对话，趁空闲把回复先排好版，切过去就不用等
  function warm(key) {
    var todo = history(key).items.slice(-12).filter(function (x) { return x.r === 'm' && !S.nodes[x.id]; });
    var idle = window.requestIdleCallback || function (fn) { return setTimeout(fn, 60); };
    (function next() {
      var x = todo.pop();
      if (!x) return;
      idle(function () { reply(x.id, x.x, false); next(); });
    })();
  }
  // 排好版的回复留着重用（最多 400 条）：步骤每一两秒刷新一次，切换对话也不该重排公式
  function reply(id, source, bad) {
    var kept = S.nodes[id];
    if (kept && kept.source === source) return kept.node;
    var node = el('div'); node.className = 'bubble theirs' + (bad ? ' bad' : '');
    if (bad) node.textContent = source; else node.appendChild(markdown(source));
    var ids = Object.keys(S.nodes);
    if (ids.length >= 400) ids.slice(0, 100).forEach(function (k) { delete S.nodes[k]; });
    S.nodes[id] = { source: source, node: node };
    return node;
  }
  function post(packet, mac) {
    packet.v = 1; packet.ts = Date.now();
    return seal(packet, mac).then(function (body) { return api('/api/remote/messages', 'POST', { to: mac.id, body: body }); });
  }

  var el = window.MTMarkdown.el, markdown = window.MTMarkdown.markdown;

  /* ---------- 界面 ---------- */
  function render() {
    var mac = currentMac();
    $('state').hidden = !mac;
    if (mac) {
      $('dot').classList.toggle('on', mac.online);
      $('state-text').textContent = mac.online ? 'Mac 在线' : 'Mac 离线';
      if (S.macId !== mac.id) { S.macId = mac.id; loadLog(); S.members = []; S.member = ''; S.asks = []; S.answered = {}; S.steps = {}; S.nodes = {}; S.hist = {}; S.asked = {}; S.shown = {}; }
      if (S.greeted !== mac.id) { S.greeted = mac.id; post({ t: 'hello' }, mac); S.asked = {}; refresh(S.member, mac, true); }
      renderChat(mac);
      show('chat');
      return;
    }
    S.macId = ''; S.greeted = '';
    renderPair();
    show('pair');
  }

  function renderPair() {
    var list = macs(), box = $('macs');
    var waiting = list.filter(function (d) { return d.link === 'pending'; })[0];
    $('no-mac').hidden = list.length > 0;
    $('pending').hidden = !waiting;
    $('pair-title').textContent = waiting ? '在 Mac 上确认' : '连接你的 Mac';
    box.textContent = '';
    box.hidden = !!waiting;
    if (waiting) {
      confirmationCode(waiting).then(function (code) { $('code').textContent = code.slice(0, 3) + ' ' + code.slice(3); });
      $('cancel-link').onclick = function () { api('/api/remote/links/remove', 'POST', { id: waiting.id }).then(function () { loop(++S.running, 0); }); };
      return;
    }
    list.forEach(function (d) {
      var card = document.createElement('div'); card.className = 'card';
      var info = document.createElement('div'); info.className = 'grow';
      var name = document.createElement('div'); name.className = 'name'; name.textContent = d.name || 'Mac';
      var sub = document.createElement('div'); sub.className = 'sub'; sub.textContent = d.online ? '在线' : '离线，开机联网后才能确认';
      info.appendChild(name); info.appendChild(sub);
      var btn = document.createElement('button'); btn.className = 'btn btn-small'; btn.textContent = '连接';
      btn.onclick = function () {
        btn.disabled = true;
        api('/api/remote/links', 'POST', { id: d.id }).then(function (r) {
          if (r.status !== 200) { btn.disabled = false; return say('pair-msg', r.message || '申请没发出去，请重试。'); }
          say('pair-msg', '');
          loop(++S.running, 0);
        });
      };
      card.appendChild(info); card.appendChild(btn); box.appendChild(card);
    });
  }

  var KIND = { say: '说明', read: '读取', search: '搜索', edit: '修改', run: '运行', tool: '工具' };
  // 任务进行中：员工最近的几步
  function progress(item) {
    var box = el('div'), live = S.steps[item.id]; box.className = 'prog';
    var head = el('div'); head.className = 'prog-head';
    var dot = el('span'); dot.className = 'pulse'; head.appendChild(dot);
    head.appendChild(document.createTextNode(((live && live.who) || item.to || item.name) + ' 正在处理' + (live && live.n ? ' · 第 ' + live.n + ' 步' : '…')));
    box.appendChild(head);
    (live ? live.list : []).forEach(function (step, i, all) {
      var row = el('div'); row.className = 'prog-row' + (i === all.length - 1 ? ' now' : '');
      var kind = el('span', KIND[step.k] || '工具'); kind.className = 'prog-kind k-' + (KIND[step.k] ? step.k : 'tool');
      row.appendChild(kind); row.appendChild(el('span', String(step.x || '')));
      box.appendChild(row);
    });
    return box;
  }
  // 员工等你决定的问题：点选项或自己写一句
  function answer(ask, text, mac) {
    text = String(text || '').trim();
    if (!text) return;
    var item = { id: uuid(), member: ask.member, name: ask.name, text: text, ts: Date.now(), state: 'sending', ask: ask.id, question: ask.text.slice(0, 200), conv: ask.member };
    S.log.push(item); S.answered[ask.id] = true; saveLog();
    S.member = ask.member;
    renderChat(mac);
    $('log').scrollTop = $('log').scrollHeight;
    post({ t: 'answer', id: item.id, ask: ask.id, text: text }, mac).then(function (r) {
      if (r.status !== 200) { item.state = 'error'; item.error = r.message || '没发出去，请检查网络后重试。'; delete S.answered[ask.id]; }
      else if (r.peerOnline === false) item.note = 'Mac 离线，10 分钟内上线才会交给员工';
      saveLog(); renderChat(mac);
    });
  }
  function renderAsks(mac) {
    var box = $('asks'), open = S.asks.filter(function (a) { return !S.answered[a.id]; });
    var typing = document.activeElement && box.contains(document.activeElement) && document.activeElement.tagName === 'INPUT';
    var mark = open.map(function (a) { return a.id; }).join(',');
    box.hidden = !open.length;
    if (box.dataset.mark === mark || typing && open.length) return;   // 正在打字时不重画，免得输入被清掉
    box.dataset.mark = mark;
    box.textContent = '';
    open.forEach(function (ask) {
      var card = el('div'); card.className = 'ask';
      var who = el('div', ask.name + ' 等你决定'); who.className = 'ask-who';
      var text = el('div', ask.text); text.className = 'ask-text';
      var options = el('div'); options.className = 'ask-options';
      (ask.options || []).forEach(function (option) {
        var b = el('button', option); b.type = 'button'; b.className = 'ask-option';
        b.onclick = function () { answer(ask, option, mac); };
        options.appendChild(b);
      });
      var own = el('form'); own.className = 'ask-own';
      var input = el('input'); input.placeholder = (ask.options || []).length ? '或者自己写一句' : '写下你的决定'; input.maxLength = 4000; input.setAttribute('aria-label', '回答 ' + ask.name);
      var go = el('button', '回答'); go.type = 'submit'; go.className = 'btn btn-small';
      own.appendChild(input); own.appendChild(go);
      own.onsubmit = function (e) { e.preventDefault(); answer(ask, input.value, mac); };
      card.appendChild(who); card.appendChild(text); card.appendChild(options); card.appendChild(own);
      box.appendChild(card);
    });
  }

  var STATE = { sending: '发送中…', accepted: '已交给', done: '已回复', error: '没有办成', route: '等你确认交给谁' };
  function convName(key) { return key ? memberName(key) || '这位员工' : '群聊'; }
  // 切换对话：先用本机存的记录立刻画出来，再去要新的。画这一下的耗时记在 S.switchMs（毫秒）。
  function select(key, mac) {
    var t0 = performance.now();
    S.member = key;
    // 这段对话里还有好几条长回复没排过版时（刚打开页面、预排版还没轮到），先只画最近几条，
    // 下一拍再补齐，保证慢的手机上切换也不卡。
    var cold = history(key).items.slice(-12).filter(function (x) { return (x.r === 'm' || x.r === 'c') && !S.nodes[x.id]; }).length;
    if (cold > 3 && !S.shown[key]) {
      S.shown[key] = 5;
      renderChat(mac, true);
      delete S.shown[key];
      setTimeout(function () { if (S.member === key) renderChat(currentMac() || mac, true); }, 30);
    } else renderChat(mac, true);
    S.switchMs = Math.round((performance.now() - t0) * 10) / 10;
    window.MTRemoteSwitchMs = S.switchMs;
    refresh(key, mac, false);
  }
  function send(text, key, mac) {
    var item = { id: uuid(), conv: key, member: key, name: convName(key), text: text, ts: Date.now(), state: 'sending' };
    S.log.push(item); saveLog();
    renderChat(mac, true);
    post({ t: 'task', id: item.id, member: key, text: text }, mac).then(function (r) {
      if (r.status !== 200) { item.state = 'error'; item.error = r.message || '没发出去，请检查网络后重发。'; }
      else if (r.peerOnline === false) item.note = 'Mac 离线，10 分钟内上线才会执行';
      saveLog(); renderChat(mac);
    });
  }
  function renderChat(mac, toBottom) {
    var log = $('log'), key = S.member, h = history(key);
    var atBottom = toBottom || log.scrollHeight - log.scrollTop - log.clientHeight < 80;
    var frag = document.createDocumentFragment();
    var limit = S.shown[key] || 12, items = h.items.slice(-limit), seen = {};
    h.items.forEach(function (x) { seen[x.id] = true; });
    if (h.items.length > items.length || h.more) {
      var earlier = el('button', '显示更早的消息'); earlier.type = 'button'; earlier.className = 'link earlier';
      earlier.onclick = function () {
        S.shown[key] = limit + 12;
        if (h.items.length <= limit && h.items.length) post({ t: 'history', member: key, before: h.items[0].id }, mac);
        var from = log.scrollHeight;
        renderChat(mac);
        log.scrollTop = log.scrollHeight - from;
      };
      frag.appendChild(earlier);
    }
    items.forEach(function (x) {
      var wrap = el('div'); wrap.className = 'item';
      if (x.r === 'u') {
        var mine = el('div', x.x); mine.className = 'bubble mine'; wrap.appendChild(mine);
      } else if (x.r === 'd') {
        var to = el('div', '交给 ' + x.x); to.className = 'meta right'; wrap.appendChild(to);
      } else {
        var who = el('div', x.r === 'c' ? '秘书' : (x.who || '员工')); who.className = 'meta who';
        wrap.appendChild(who); wrap.appendChild(reply(x.id, x.x, false));
      }
      frag.appendChild(wrap);
    });
    // 本机刚发出、还没出现在记录里的
    var local = S.log.filter(function (item) { return (item.conv || '') === key; });
    local.forEach(function (item) {
      var wrap = el('div'); wrap.className = 'item';
      var stale = item.state === 'accepted' && Date.now() - item.ts > 6 * 3600 * 1000;
      if (stale && item.ev && seen[item.ev]) return;
      if (!(item.ev && seen[item.ev])) {
        if (item.question) { var asked = el('div', item.name + ' 问：' + item.question); asked.className = 'meta asked'; wrap.appendChild(asked); }
        var mine = el('div', item.text); mine.className = 'bubble mine'; wrap.appendChild(mine);
        var meta = el('div'); meta.className = 'meta right';
        var target = item.to || item.name;
        meta.textContent = (item.state === 'accepted' ? STATE.accepted + ' ' + target : (item.ask ? '回答 ' : '发给 ') + target + ' · ' + STATE[item.state]) + (item.note ? ' · ' + item.note : '');
        if (stale) meta.textContent = '发给 ' + target + ' · 一直没等到回复，请回 Mac 上看';
        wrap.appendChild(meta);
      }
      if (item.state === 'accepted' && !stale) wrap.appendChild(progress(item));
      if (item.state === 'route' && item.route) {
        var card = el('div'); card.className = 'ask route';
        var tip = el('div', '秘书建议交给 ' + item.route.name); tip.className = 'ask-text';
        var row = el('div'); row.className = 'ask-own';
        var yes = el('button', '交给 ' + item.route.name); yes.type = 'button'; yes.className = 'btn btn-small';
        var no = el('button', '不发了'); no.type = 'button'; no.className = 'btn btn-small btn-ghost';
        yes.onclick = function () {
          S.log = S.log.filter(function (x) { return x !== item; });
          S.member = item.route.member;
          send(item.text, item.route.member, mac);
        };
        no.onclick = function () { S.log = S.log.filter(function (x) { return x !== item; }); saveLog(); renderChat(mac); };
        row.appendChild(yes); row.appendChild(no); card.appendChild(tip); card.appendChild(row); wrap.appendChild(card);
      }
      if (item.reply || item.error) {
        var who = el('div', item.error ? 'Myteam' : item.name); who.className = 'meta who';
        wrap.appendChild(who); wrap.appendChild(reply('local-' + item.id, item.reply || item.error, !!item.error));
      }
      if (wrap.childNodes.length) frag.appendChild(wrap);
    });
    if (!frag.childNodes.length) {
      var empty = el('p'); empty.className = 'empty';
      empty.textContent = !S.members.length ? (mac.online ? '正在读取员工名单…' : 'Mac 现在离线。开机联网并打开 Myteam 后才能派活。')
        : h.empty ? '正在读取对话记录…'
        : key ? '和 ' + convName(key) + ' 还没有对话。写下要做的事，任务在你的 Mac 上执行。'
        : '群聊里还没有消息。在这里说需求，会自动分给合适的员工。';
      frag.appendChild(empty);
    }
    log.textContent = '';
    log.appendChild(frag);
    renderAsks(mac);
    if (atBottom) log.scrollTop = log.scrollHeight;

    var box = $('members'), keys = [''].concat(S.members.map(function (m) { return m.id; }));
    var mark = keys.join(',') + '|' + S.members.map(function (m) { return m.busy ? 1 : 0; }).join('');
    if (box.dataset.mark !== mark) {   // 名单没变就不重画，只改选中状态
      box.dataset.mark = mark;
      box.textContent = '';
      keys.forEach(function (id) {
        var m = S.members.filter(function (x) { return x.id === id; })[0];
        var chip = el('button'); chip.type = 'button'; chip.className = 'chip'; chip.dataset.key = id;
        chip.title = m ? m.job || '' : '发到群聊，自动分给合适的员工';
        if (m && m.busy) { var busy = el('span'); busy.className = 'busy'; busy.title = '正在忙'; chip.appendChild(busy); }
        chip.appendChild(document.createTextNode(m ? m.name : '群聊'));
        chip.onclick = function () { select(id, currentMac() || mac); };
        box.appendChild(chip);
      });
    }
    Array.prototype.forEach.call(box.children, function (chip) { chip.setAttribute('aria-pressed', String(chip.dataset.key === key)); });
    $('text').placeholder = !S.members.length ? '等待员工名单…' : key ? '交给 ' + convName(key) + ' 做什么？' : '发到群聊，自动分给合适的员工';
    $('send').disabled = !S.members.length || !$('text').value.trim();
  }

  $('text').addEventListener('input', function () {
    this.style.height = 'auto';
    this.style.height = Math.min(this.scrollHeight, 140) + 'px';
    $('send').disabled = !S.members.length || !this.value.trim();
  });
  $('compose').addEventListener('submit', function (e) {
    e.preventDefault();
    var mac = currentMac(), text = $('text').value.trim(), key = S.member;
    if (!mac || !S.members.length || !text) return;
    if (key && !memberName(key)) return;
    $('text').value = ''; $('text').style.height = 'auto';
    send(text, key, mac);
  });

  /* ---------- 启动 ---------- */
  if (!subtle || !window.indexedDB || !window.isSecureContext) { show('unsupported'); return; }
  api('/api/me').then(function (r) {
    if (r.status === 404 || r.status === 0) { say('login-msg', '连不上 Myteam 服务，请稍后再试。'); return showLogin(); }
    if (r.user) return start();
    api('/api/remote/devices').then(function (list) {
      if (list.status === 200 && list.self) start(); else showLogin();
    });
  });
})();
