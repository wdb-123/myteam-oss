(function () {
  'use strict';
  // 产品介绍只响应主动操作。旧链接没有对应锚点，浏览器不会抢先滚过视频。
  if (location.hash === '#features') history.replaceState(history.state, '', location.pathname + location.search);
  if (!location.hash && 'scrollRestoration' in history) history.scrollRestoration = 'manual';
  var intro = document.getElementById('product-overview');
  var showIntro = document.querySelector('button[aria-controls="product-overview"]');
  if (showIntro && intro) showIntro.addEventListener('click', function () {
    intro.focus({ preventScroll: true });
    intro.scrollIntoView({ block: 'start' });
  });

  var T = window.MT || { track: function () {}, trackOnce: function () {} };

  /* ---------- 下载信息：由 scripts/publish-site.sh 生成 release.js ---------- */
  var rel = window.MYTEAM_RELEASE;
  if (rel && rel.file) {
    var mb = rel.size ? (rel.size / 1048576).toFixed(1) + ' MB' : '';
    var kind = /\.dmg$/i.test(rel.file) ? 'DMG' : 'ZIP';
    var label = '下载 Myteam ' + rel.version;

    document.querySelectorAll('[data-download]').forEach(function (a) {
      a.href = rel.file;
      a.setAttribute('download', '');
    });

    var btn = document.getElementById('dl-button');
    btn.href = rel.file;
    btn.textContent = label;
    btn.removeAttribute('aria-disabled');
    btn.setAttribute('download', '');

    document.getElementById('dl-version').textContent =
      '版本 ' + rel.version + '（' + rel.build + '）' + (rel.date ? ' · ' + rel.date + ' 发布' : '');
    document.getElementById('dl-sub').textContent =
      ['macOS ' + (rel.minimumSystem || '14.0') + ' 或更高版本', rel.chip || 'Apple 芯片', [kind, mb].filter(Boolean).join(' ')]
        .filter(Boolean).join(' · ');

    if (rel.sha256) {
      var hash = document.getElementById('dl-hash');
      hash.textContent = 'SHA-256  ' + rel.sha256;
      hash.hidden = false;
    }

    if (rel.github) {
      document.getElementById('dl-github').href = rel.github;
      document.getElementById('dl-release-page').href = rel.releasePage || rel.github;
      document.getElementById('dl-mirror').hidden = false;
    }

    var meta = document.querySelector('[data-release-meta]');
    if (meta) meta.textContent = '最新版本 ' + rel.version + ' · macOS ' + (rel.minimumSystem || '14.0') + '+ · ' + (rel.chip || 'Apple 芯片');
    var foot = document.getElementById('footer-version');
    if (foot) foot.textContent = 'v' + rel.version + ' (' + rel.build + ')';

    if (rel.notes && rel.notes.length) {
      document.getElementById('dl-notes-title').textContent = rel.title ? '本次更新 · ' + rel.title : '本次更新';
      var body = document.getElementById('dl-notes-body');
      var list = null;
      rel.notes.forEach(function (line) {
        var text = line.replace(/`/g, '');
        if (/^- /.test(text)) {
          if (!list) { list = document.createElement('ul'); body.appendChild(list); }
          var li = document.createElement('li');
          li.textContent = text.slice(2);
          list.appendChild(li);
        } else {
          list = null;
          var p = document.createElement('p');
          p.textContent = text;
          body.appendChild(p);
        }
      });
      document.getElementById('dl-notes').hidden = false;
    }
  }

  /* ---------- 视频连续播放，滚动只改变文字高亮 ---------- */
  var video = document.getElementById('demo');
  var steps = Array.prototype.slice.call(document.querySelectorAll('.step'));
  var chapters = Array.prototype.slice.call(document.querySelectorAll('#chapters li'));
  var bar = document.getElementById('progress');
  var media = document.querySelector('.story-media');
  var stacked = window.matchMedia('(max-width: 900px)');
  var reduce = window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  if (!video) return;

  var pausedByUser = reduce;
  function playVideo() {
    var p = video.play();
    if (p && p.catch) p.catch(function () {});
  }
  // Local previews must show the new edit even while the public CDN serves the previous one.
  var original = video.querySelector('source');
  if (original && location.hostname === 'myteam.sale') {
    var edge = original.cloneNode();
    edge.src = new URL(original.getAttribute('src'), 'https://media.myteam.sale/').href;
    video.prepend(edge);
  }
  video.preload = 'metadata';
  video.autoplay = !reduce;
  video.load();

  // Browsers try the second source on load failure, but not after playback begins.
  var sources = video.querySelectorAll('source');
  if (sources.length === 2) {
    var originURL = sources[1].src, fallbackTimer;
    function clearFallback() { clearTimeout(fallbackTimer); }
    function useOrigin() {
      clearFallback();
      if (video.currentSrc !== sources[0].src || video.src === originURL) return;
      var position = video.currentTime;
      video.src = originURL;
      if (position > 0) video.currentTime = position;
      if (!pausedByUser && media.getBoundingClientRect().bottom > 0) playVideo();
    }
    function monitorBuffer() {
      clearFallback();
      if (!pausedByUser && video.currentSrc === sources[0].src) {
        fallbackTimer = setTimeout(function () {
          if (!video.paused && video.readyState < 3) useOrigin();
        }, 6000);
      }
    }
    video.addEventListener('error', useOrigin);
    ['waiting', 'stalled', 'play'].forEach(function (event) { video.addEventListener(event, monitorBuffer); });
    ['playing', 'pause', 'ended'].forEach(function (event) { video.addEventListener(event, clearFallback); });
  }

  function at(el) { return parseFloat(el.getAttribute('data-at')) || 0; }
  function seek(t) {
    if (Math.abs(video.currentTime - t) < 0.3) return;
    try { video.currentTime = t; } catch (e) { /* 元数据还没加载时忽略 */ }
    if (!pausedByUser) playVideo();
  }

  var active = -1, chapterTarget = null;
  function activate(i) {
    if (chapterTarget !== null && i !== chapterTarget) return;
    chapterTarget = null;
    if (i === active) return;
    active = i;
    steps.forEach(function (s, k) { s.classList.toggle('active', k === i); });
    var h = steps[i].querySelector('h2');
    T.trackOnce('step:' + i, 'story_step', { index: i, title: h ? h.textContent.slice(0, 40) : '' });
  }

  // 取最靠近视口中线的一段作为当前段（快速滚动、跳转锚点也不会漏掉）
  var ticking = false;
  function pick() {
    ticking = false;
    var mid = window.innerHeight / 2, best = -1, bestDist = Infinity;
    // 手机上视频吸在顶部，按视频下方可读区域的中线来判断
    if (stacked.matches) {
      var below = media.getBoundingClientRect().bottom;
      if (below > 0 && below < window.innerHeight) mid = below + (window.innerHeight - below) / 2;
    }
    steps.forEach(function (s, k) {
      var r = s.getBoundingClientRect();
      if (r.bottom < 0 || r.top > window.innerHeight) return;
      var d = r.top <= mid && r.bottom >= mid ? 0 : Math.min(Math.abs(r.top - mid), Math.abs(r.bottom - mid));
      if (d < bestDist) { bestDist = d; best = k; }
    });
    if (best >= 0) activate(best);
  }
  window.addEventListener('scroll', function () {
    if (!ticking) { ticking = true; requestAnimationFrame(pick); }
  }, { passive: true });
  window.addEventListener('resize', pick);
  pick();

  // 演示片真正在看：视频可见且累计播放 8 秒算「看了演示」，30 秒算「基本看完」
  var watched = 0, lastT = null;
  video.addEventListener('timeupdate', function () {
    var t = video.currentTime;
    if (lastT !== null && !video.paused && t > lastT && t - lastT < 1.5) {
      watched += t - lastT;
      if (watched >= 8) T.trackOnce('watch', 'video_watch', {});
      if (watched >= 30) T.trackOnce('watch30', 'video_watch_30s', {});
    }
    lastT = t;
    var on = -1;
    chapters.forEach(function (c, k) { if (t >= at(c)) on = k; });
    chapters.forEach(function (c, k) {
      c.classList.toggle('on', k === on);
      c.classList.toggle('done', k < on);
    });
    if (video.duration) bar.style.width = (t / video.duration * 100).toFixed(2) + '%';
  });

  var chapterTimeout;
  function jumpToChapter(c) {
    var t = at(c);
    T.track('chapter_click', { label: c.textContent });
    var target = steps.filter(function (s) { return at(s) === t; })[0];
    if (target) {
      chapterTarget = steps.indexOf(target);
      clearTimeout(chapterTimeout);
      chapterTimeout = setTimeout(function () { chapterTarget = null; }, 1500);
      target.scrollIntoView({ behavior: reduce ? 'instant' : 'smooth', block: 'center' });
    }
    seek(t);
  }
  chapters.forEach(function (c) {
    c.addEventListener('click', function () { jumpToChapter(c); });
  });
  var jump = document.querySelector('[data-cta="hero_flow"]');
  if (jump) jump.addEventListener('click', function (event) {
    var article = document.getElementById(jump.hash.slice(1));
    var chapter = article && chapters.find(function (c) { return at(c) === at(article); });
    if (!chapter) return;
    event.preventDefault();
    jumpToChapter(chapter);
  });

  var play = document.getElementById('play');
  var sound = document.getElementById('sound');
  var expand = document.getElementById('expand');
  function labelControl(button, text) {
    button.title = text;
    button.setAttribute('aria-label', text);
  }
  function syncControls() {
    play.classList.toggle('playing', !video.paused);
    labelControl(play, video.paused ? '播放' : '暂停');
    labelControl(sound, video.muted ? '开声音' : '静音');
    sound.setAttribute('aria-pressed', String(!video.muted));
  }
  ['play', 'pause', 'volumechange'].forEach(function (event) {
    video.addEventListener(event, syncControls);
  });
  syncControls();
  play.addEventListener('click', function () {
    pausedByUser = !video.paused;
    if (pausedByUser) video.pause();
    else playVideo();
  });
  sound.addEventListener('click', function () {
    video.muted = !video.muted;
    T.track(video.muted ? 'video_mute' : 'video_unmute', { at: Math.round(video.currentTime) });
    if (!video.muted && !pausedByUser) playVideo();
  });
  expand.hidden = !(video.requestFullscreen || video.webkitEnterFullscreen || video.webkitRequestFullscreen);
  expand.addEventListener('click', function () {
    video.controls = true;
    try {
      var request = video.requestFullscreen || video.webkitEnterFullscreen || video.webkitRequestFullscreen;
      var result = request.call(video);
      if (result && result.catch) result.catch(function () { video.controls = false; });
    } catch (e) { video.controls = false; }
  });
  function leaveFullscreen() {
    if (!document.fullscreenElement && !document.webkitFullscreenElement) video.controls = false;
  }
  document.addEventListener('fullscreenchange', leaveFullscreen);
  document.addEventListener('webkitfullscreenchange', leaveFullscreen);
  video.addEventListener('webkitendfullscreen', leaveFullscreen);

  if ('IntersectionObserver' in window) {
    new IntersectionObserver(function (entries) {
      entries.forEach(function (e) {
        if (!e.isIntersecting) video.pause();
        else if (!pausedByUser) playVideo();
      });
    }).observe(video);
  }
})();
