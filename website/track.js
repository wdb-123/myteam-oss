// 官网埋点：批量发到同源的 /api/events。静态托管（没有后端）时请求失败会被静默忽略。
// 浏览器开启「请勿追踪」或 Global Privacy Control 时不发送任何事件。
(function () {
  'use strict';
  var optedOut = navigator.doNotTrack === '1' || window.doNotTrack === '1' || navigator.globalPrivacyControl === true;
  var queue = [];
  var timer = null;
  var once = {};

  function uuid() {
    if (window.crypto && crypto.randomUUID) return crypto.randomUUID();
    return 'x' + Math.random().toString(36).slice(2) + Date.now().toString(36);
  }
  function stored(storage, key) {
    try {
      var v = storage.getItem(key);
      if (!v) { v = uuid(); storage.setItem(key, v); }
      return v;
    } catch (e) { return ''; }
  }
  var anonId = optedOut ? '' : stored(window.localStorage, 'mt_aid');
  var sessionId = optedOut ? '' : stored(window.sessionStorage, 'mt_sid');

  function payload(list) {
    return JSON.stringify({ client: 'web', anonId: anonId, sessionId: sessionId, events: list });
  }

  function flush(useBeacon) {
    clearTimeout(timer); timer = null;
    if (!queue.length) return;
    var list = queue.splice(0, 25);
    var body = payload(list);
    if (useBeacon && navigator.sendBeacon) {
      navigator.sendBeacon('/api/events', new Blob([body], { type: 'text/plain' }));
    } else {
      fetch('/api/events', { method: 'POST', body: body, keepalive: true, credentials: 'same-origin',
        headers: { 'Content-Type': 'text/plain' } }).catch(function () {});
    }
    if (queue.length) flush(useBeacon);
  }

  function track(name, props) {
    if (optedOut) return;
    queue.push({ name: name, props: props || {}, path: location.pathname + location.hash });
    if (!timer) timer = setTimeout(flush, 1500);
  }
  // 同一页面只记一次
  function trackOnce(key, name, props) {
    if (once[key]) return;
    once[key] = true;
    track(name, props);
  }

  window.addEventListener('pagehide', function () { flush(true); });
  document.addEventListener('visibilitychange', function () { if (document.visibilityState === 'hidden') flush(true); });

  window.MT = { track: track, trackOnce: trackOnce, flush: flush, anonId: anonId };

  /* ---------- 通用事件 ---------- */
  var params = new URLSearchParams(location.search);
  var first = { title: document.title.slice(0, 80) };
  ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content'].forEach(function (k) {
    if (params.get(k)) first[k] = params.get(k).slice(0, 60);
  });
  var ref = '';
  try { if (document.referrer && new URL(document.referrer).host !== location.host) ref = new URL(document.referrer).host; } catch (e) {}
  if (!optedOut) queue.push({ name: 'page_view', props: first, path: location.pathname, referrer: ref });
  timer = setTimeout(flush, 800);

  document.addEventListener('DOMContentLoaded', function () {
    // 各个区块第一次进入视口
    if ('IntersectionObserver' in window) {
      var io = new IntersectionObserver(function (entries) {
        entries.forEach(function (e) {
          if (e.isIntersecting) { trackOnce('sec:' + e.target.id, 'section_view', { id: e.target.id }); io.unobserve(e.target); }
        });
      }, { rootMargin: '0px 0px -40% 0px' }); // 区块进入屏幕上方 60% 就算看到，长区块也能触发
      ['flow', 'features', 'download', 'faq'].forEach(function (id) {
        var el = document.getElementById(id); if (el) io.observe(el);
      });
    }

    // 滚动深度
    var marks = [25, 50, 75, 100];
    window.addEventListener('scroll', function () {
      var h = document.documentElement.scrollHeight - window.innerHeight;
      if (h <= 0) return;
      var pct = (window.scrollY / h) * 100;
      marks.forEach(function (m) { if (pct >= m - 1) trackOnce('depth:' + m, 'scroll_depth', { pct: m }); });
    }, { passive: true });

    // 下载按钮、其他按钮、常见问题
    document.addEventListener('click', function (e) {
      var a = e.target.closest && e.target.closest('a,summary');
      if (!a) return;
      var rel = window.MYTEAM_RELEASE || {};
      if (a.hasAttribute('data-track')) {
        var real = /downloads\/|\/releases\/download\//.test(a.getAttribute('href') || '');
        track(real ? 'download_click' : 'cta_click', { id: a.getAttribute('data-track'), version: rel.version || '', file: real ? a.getAttribute('href') : '' });
      } else if (a.hasAttribute('data-cta')) {
        track('cta_click', { id: a.getAttribute('data-cta') });
      } else if (a.tagName === 'SUMMARY' && !a.parentElement.open) {
        track('faq_open', { q: a.textContent.trim().slice(0, 60) });
      } else if (a.closest('.nav nav')) {
        track('nav_click', { to: a.getAttribute('href') });
      }
    });
  });
})();
