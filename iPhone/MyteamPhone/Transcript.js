(function () {
  'use strict';
  const main = document.querySelector('main');
  const earlier = document.getElementById('earlier');
  const {el, markdown} = window.MTMarkdown;
  let current, nodes = new Map();
  let pinned = true, pendingCount = 0;
  window.addEventListener('scroll', () => {
    pinned = document.documentElement.scrollHeight - window.scrollY - innerHeight < 64;
  }, {passive:true});
  window.addEventListener('resize', () => {
    if (pinned) window.scrollTo(0, document.documentElement.scrollHeight);
  });
  earlier.onclick = () => window.webkit.messageHandlers.historyPage.postMessage('before');

  // Links open in the phone's browser; the transcript itself never navigates.
  document.addEventListener('click', event => {
    const link = event.target.closest?.('a[href]');
    if (!link) return;
    event.preventDefault();
    if (/^https?:\/\//i.test(link.href)) window.webkit.messageHandlers.openLink.postMessage(link.href);
  });

  // Long-press a message to copy it or the whole conversation on screen.
  const menu = el('div');
  menu.id = 'copy-menu';
  menu.hidden = true;
  document.body.appendChild(menu);
  const toast = el('div');
  toast.id = 'copy-toast';
  toast.hidden = true;
  document.body.appendChild(toast);
  function textOf(node) {
    const body = node.querySelector('.md') || node.querySelector('p');
    return (body ? body.innerText : node.innerText).trim();
  }
  function speaker(node) {
    if (node.classList.contains('user')) return '我';
    return node.querySelector('.author')?.innerText.trim() || '';
  }
  function copy(text, label) {
    window.webkit.messageHandlers.copyText.postMessage(text);
    toast.textContent = label;
    toast.hidden = false;
    clearTimeout(toast.timer);
    toast.timer = setTimeout(() => { toast.hidden = true; }, 1300);
  }
  function wholeConversation() {
    return [...main.querySelectorAll('article')].map(node => {
      if (node.classList.contains('dispatch')) return '— ' + node.textContent + ' —';
      const who = speaker(node);
      return (who ? who + '：' : '') + textOf(node);
    }).filter(Boolean).join('\n\n');
  }
  function closeMenu() { menu.hidden = true; menu.replaceChildren(); document.querySelector('article.pressed')?.classList.remove('pressed'); }
  function openMenu(node, x, y) {
    closeMenu();
    node.classList.add('pressed');
    const one = el('button', '复制');
    one.onclick = () => { copy(textOf(node), '已复制这条消息'); closeMenu(); };
    const all = el('button', '复制整段对话');
    all.onclick = () => { copy(wholeConversation(), '已复制整段对话'); closeMenu(); };
    menu.append(one, all);
    const links = [...new Set([...node.querySelectorAll('a[href]')].map(a => a.href).filter(h => /^https?:/i.test(h)))];
    if (links.length) {
      const link = el('button', links.length > 1 ? '复制链接（' + links.length + '）' : '复制链接');
      link.onclick = () => { copy(links.join('\n'), '已复制链接'); closeMenu(); };
      menu.append(link);
    }
    menu.hidden = false;
    const width = menu.offsetWidth, height = menu.offsetHeight;
    menu.style.left = Math.max(8, Math.min(innerWidth - width - 8, x - width / 2)) + 'px';
    menu.style.top = Math.max(8, y - height - 14 < 8 ? y + 18 : y - height - 14) + 'px';
  }
  let press;
  main.addEventListener('touchstart', event => {
    const node = event.target.closest('article');
    if (!node || event.touches.length !== 1) return;
    const t = event.touches[0];
    press = {node, x: t.clientX, y: t.clientY, timer: setTimeout(() => {
      press.fired = true;
      openMenu(node, press.x, press.y);
    }, 450)};
  }, {passive:true});
  main.addEventListener('touchmove', event => {
    if (!press) return;
    const t = event.touches[0];
    if (Math.abs(t.clientX - press.x) > 10 || Math.abs(t.clientY - press.y) > 10) { clearTimeout(press.timer); press = null; }
  }, {passive:true});
  main.addEventListener('touchend', event => {
    if (!press) return;
    clearTimeout(press.timer);
    if (press.fired) event.preventDefault();
    press = null;
  });
  document.addEventListener('touchstart', event => {
    if (!menu.hidden && !menu.contains(event.target)) closeMenu();
  }, {passive:true});
  window.addEventListener('scroll', () => { if (!menu.hidden) closeMenu(); }, {passive:true});
  window.copyConversation = () => copy(wholeConversation(), '已复制整段对话');

  function message(item, avatar) {
    const node = el('article');
    if (item.r === 'd') {
      node.className = 'dispatch';
      node.textContent = '已分给 ' + item.x;
      return node;
    }
    if (item.r === 'u') node.className = 'user';
    else if (item.r !== 'report') {
      const label = el('div', item.who || (item.r === 'c' ? '待确认' : 'Myteam'));
      label.className = 'author';
      if (typeof avatar === 'string' && avatar.startsWith('data:image/png;base64,')) {
        const icon = el('img');
        icon.src = avatar;
        icon.alt = '';
        label.prepend(icon);
      }
      node.appendChild(label);
    }
    try { node.appendChild(markdown(item.x)); }
    catch { node.appendChild(el('p', item.x)); }
    if (item.media?.length) node.appendChild(gallery(item));
    if (item.document) {
      const button = el('button', '查看全文与资料  ›');
      button.className = 'open-document';
      button.onclick = () => window.webkit.messageHandlers.openDocument.postMessage(item.document);
      node.appendChild(button);
    }
    return node;
  }

  // Pictures and videos in a message. Swift fetches them from the Mac when a tile scrolls into view
  // (pictures) or is tapped (videos), and hands back a small data: URI.
  const tiles = new Map();
  const seen = new IntersectionObserver(entries => {
    for (const entry of entries) {
      if (!entry.isIntersecting) continue;
      seen.unobserve(entry.target);
      const {id, n} = entry.target.dataset;
      window.webkit.messageHandlers.media.postMessage({id, n: Number(n), open: false});
    }
  }, {rootMargin: '300px 0px'});
  function gallery(item) {
    const box = el('div');
    box.className = 'gallery' + (item.media.length === 1 ? ' single' : '');
    item.media.forEach((media, n) => {
      const tile = el('button');
      tile.className = 'tile ' + media.k;
      tile.dataset.id = item.id;
      tile.dataset.n = String(n);
      tile.setAttribute('aria-label', (media.k === 'video' ? '播放视频 ' : '查看图片 ') + media.name);
      const label = el('span', media.k === 'video' ? '▶︎' : '');
      label.className = 'mark';
      const state = el('span', media.k === 'video' ? media.name : '');
      state.className = 'state';
      tile.append(label, state);
      tile.onclick = event => {
        event.stopPropagation();
        window.webkit.messageHandlers.media.postMessage({id: item.id, n, open: true});
      };
      const key = item.id + ':' + n;
      tiles.set(key, tile);
      if (cached[key]) tile.style.backgroundImage = 'url("' + cached[key] + '")', tile.classList.add('ready');
      else if (media.k === 'image') seen.observe(tile);
      box.appendChild(tile);
    });
    return box;
  }
  const cached = {};
  window.showMedia = (key, uri) => {
    if (typeof uri !== 'string' || !uri.startsWith('data:image/jpeg;base64,')) return;
    cached[key] = uri;
    const tile = tiles.get(key);
    if (tile) { tile.style.backgroundImage = 'url("' + uri + '")'; tile.classList.add('ready'); }
  };
  window.mediaState = (key, text) => {
    const tile = tiles.get(key);
    if (tile) tile.querySelector('.state').textContent = String(text || '');
  };

  window.updateChat = function (data) {
    const before = main.firstElementChild;
    const anchor = before?.getBoundingClientRect().top;
    const atBottom = document.documentElement.scrollHeight - window.scrollY - innerHeight < 90 || (data.pending?.length || 0) > pendingCount;
    pendingCount = data.pending?.length || 0;
    const switched = current !== data.recipient;
    current = data.recipient;
    earlier.hidden = !data.more;
    const next = new Map();
    let position = main.firstElementChild;
    for (const item of data.items) {
      const old = nodes.get(item.id);
      const avatar = data.portraits?.[item.m];
      const media = (item.media || []).map(m => m.k + m.name).join('|');
      const node = old && old.avatar === avatar && old.document === item.document && old.x === item.x && old.who === item.who && old.r === item.r && old.media === media ? old.node : message(item, avatar);
      next.set(item.id, {node, avatar, document:item.document, x:item.x, who:item.who, r:item.r, media});
      if (node !== position) main.insertBefore(node, position);
      position = node.nextElementSibling;
    }
    // Words just sent from the phone, shown at once until the Mac's transcript has them.
    for (const [i, text] of (data.pending || []).entries()) {
      const key = 'pending:' + text;
      const old = nodes.get(key);
      const node = old ? old.node : (() => {
        const n = el('article');
        n.className = 'user pending';
        n.appendChild(el('p', text));
        const state = el('div', '发送中');
        state.className = 'sending';
        n.appendChild(state);
        return n;
      })();
      next.set(key, {node});
      if (node !== position) main.insertBefore(node, position);
      position = node.nextElementSibling;
    }
    while (position) { const extra = position; position = position.nextElementSibling; extra.remove(); }
    nodes = next;
    document.getElementById('empty').textContent = data.items.length || data.pending?.length ? '' : data.empty;
    if (data.items[0]?.r === 'report') {
      if (switched) window.scrollTo(0,0);
    } else if (!switched && before && before.isConnected && before !== main.firstElementChild) {
      window.scrollBy(0, before.getBoundingClientRect().top - anchor);
    } else if (switched || !before || atBottom) {
      window.scrollTo(0, document.documentElement.scrollHeight);
    }
  };
})();
