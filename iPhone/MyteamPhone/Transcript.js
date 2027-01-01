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
    if (!body?.querySelector('.flow')) return (body || node).innerText.trim();
    body.classList.add('copying');
    try { return body.innerText.trim(); }
    finally { body.classList.remove('copying'); }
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
    hideTools();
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
  // A single floating toolbar keeps actions out of the transcript and clipboard.
  const tools = el('div');
  tools.id = 'message-tools';
  tools.setAttribute('role','toolbar');
  tools.setAttribute('aria-label','消息操作');
  document.body.appendChild(tools);
  let selected, selectedY;
  function hideTools() {
    selected?.classList.remove('show-actions');
    selected = null;
    tools.hidden = true;
    tools.replaceChildren();
  }
  hideTools();
  window.dismissMessageTools = () => {
    if (!menu.hidden) { closeMenu(); return true; }
    if (tools.hidden) return false;
    hideTools(); return true;
  };
  function tool(name, label, path, action) {
    const b = el('button');
    b.className = 'message-' + name;
    b.title = label;
    b.setAttribute('aria-label',label);
    const svg = document.createElementNS('http://www.w3.org/2000/svg','svg');
    svg.setAttribute('viewBox','0 0 24 24');
    svg.setAttribute('aria-hidden','true');
    const shape = document.createElementNS(svg.namespaceURI,'path');
    shape.setAttribute('d',path);
    svg.append(shape); b.append(svg);
    if (name === 'retry') b.append('重试');
    b.onclick = () => { hideTools(); action(); };
    tools.append(b);
  }
  function selectMessage(node,item) {
    const same = selected === node;
    hideTools();closeMenu();
    if (same) return;
    selected = node;
    node.classList.add('show-actions');
    tool('copy','复制这条消息','M10 8H5a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h9a2 2 0 0 0 2-2v-9a2 2 0 0 0-2-2ZM8 5a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2',
      () => copy(item.x,'已复制这条消息'));
    if (window.canRetryMessage?.(item)) {
      tool('retry','重试','M3 4v6h6M3.5 10A9 9 0 1 1 5 18',()=>window.retryMessage(item));
    }
    tool('more','更多操作','M5 12h.1M12 12h.1M19 12h.1',
      () => openMenu(node,parseFloat(tools.style.left)+60,parseFloat(tools.style.top)));
    if (item.ts) {
      const time = new Date(item.ts);
      if (Number.isFinite(time.getTime())) tools.append(el('time',time.toLocaleTimeString([], {hour:'2-digit',minute:'2-digit'})));
    }
    tools.hidden = false;
    // Keep the tool strip below the message, even beside a fixed composer.
    const bottom = (document.querySelector('footer')?.getBoundingClientRect().top || innerHeight)-tools.offsetHeight-6;
    const before = node.getBoundingClientRect();
    if (before.bottom+5>bottom && before.height<bottom) {
      window.scrollBy(0,Math.ceil(before.bottom+5-bottom));
    }
    selectedY = window.scrollY;
    const rect = node.getBoundingClientRect();
    tools.style.top = Math.min(bottom,rect.bottom+5)+'px';
    tools.style.left = Math.max(6,Math.min(innerWidth-tools.offsetWidth-6,rect.left))+'px';
  }
  document.addEventListener('click',e=>{
    if (!tools.contains(e.target) && !menu.contains(e.target)) {
      if (!menu.hidden) closeMenu();
      if (selected && (!selected.contains(e.target)||e.target.closest('button,a'))) hideTools();
    }
  },true);
  window.addEventListener('scroll',()=>{if(selected&&Math.abs(window.scrollY-selectedY)>1)hideTools();},{passive:true});
  window.addEventListener('resize',hideTools);
  document.addEventListener('keydown',e=>{if(e.key==='Escape')window.dismissMessageTools();});
  let press;
  main.addEventListener('touchstart', event => {
    const node = event.target.closest('article');
    if (!node || event.target.closest('button') || event.touches.length !== 1) return;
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

  function cycle(source) {
    const rows = source.split('\n').map(row => row.trim()).filter(Boolean);
    if (rows.length !== 3 || !/^[↑▲⬆]\s+[│┃|]$/.test(rows[1])) return;
    const base = /^[└╰][─━-]+\s*([^│┃|↓↑▼▲⬇⬆→←┌└├┬┼┘─━]*?)\s*←?[─━-]*[┘╯]$/.exec(rows[2]);
    if (!base || [...base[1]].length > 120) return;
    const parts = rows[0].split('→').map(part => part.trim());
    if (parts.length < 2 || parts.length > 4 ||
        parts.some(s => [...s].length > 120 || /[│┃|↓↑▼▲⬇⬆←┌└├┬┼]/.test(s) || !/[\p{L}\p{N}]/u.test(s))) return;
    const cards = parts.map(part => {
      const group = /^([^（(]+)[（(]([^）)]+)[）)]$/.exec(part);
      return group ? {title:group[1].trim(), detail:group[2]} : {title:part};
    });
    return drawRelation(source, cards, cards.slice(1).map(() => ({forward:true, caption:''})), base[1].trim());
  }

  // Mirror TextFlow.swift. Accept a complete, single chain or leave the code intact.
  function relation(source) {
    if (!/[↓↑▼▲⬇⬆]/.test(source) || source.length > 8192 || new TextEncoder().encode(source).length > 8192) return;
    if (source.includes('→')) return cycle(source);
    const cards = [], links = [];
    const branch = /[│┃|↓↑▼▲⬇⬆→←┌└├┬┼]/;
    let forward, caption = '', stem = false;
    for (const raw of source.split('\n')) {
      const line = raw.trim();
      if (!line) continue;
      if ([...line].length > 120) return;
      if (/^[│┃|↓↑▼▲⬇⬆]/.test(line)) {
        if (!cards.length) return;
        if (!/^[│┃|]/.test(line)) {
          if (forward !== undefined) return;
          forward = /^[↓▼⬇]/.test(line);
        }
        const note = line.slice(1).trim();
        if (branch.test(note) || (caption && note)) return;
        if (note) caption = note;
        stem = true;
        continue;
      }
      if (cards.length >= 10 || branch.test(line) || !/[\p{L}\p{N}]/u.test(line)) return;
      if (cards.length) {
        if (forward === undefined) return;
        links.push({forward, caption});
      }
      const colon = line.includes('：') ? line.indexOf('：') : line.indexOf(': ');
      const split = colon > 0 && colon < line.length - 1;
      cards.push({title:split ? line.slice(0, colon) : line, detail:split ? line.slice(colon + 1).trim() : ''});
      forward = undefined; caption = ''; stem = false;
    }
    if (stem || !links.length) return;

    return drawRelation(source, cards, links);
  }

  function drawRelation(source, cards, links, feedback) {
    const figure = el('figure');
    figure.className = 'flow';
    const header = el('figcaption', '关系图');
    const button = el('button', '复制原文');
    button.onclick = () => copy(source, '已复制关系图原文');
    header.appendChild(button);
    const path = el('div');
    path.className = 'flow-path';
    if (feedback !== undefined) {
      path.classList.add('cycle');
      path.style.setProperty('--count', cards.length);
    } else if (cards.length <= 3) path.classList.add('short');
    cards.forEach(({title, detail}, i) => {
      const card = el('div');
      card.className = 'flow-card';
      if (links[i - 1]?.forward && links[i]?.forward === false) card.classList.add('focus');
      card.appendChild(el('strong', title));
      if (detail) card.appendChild(el('span', detail));
      path.appendChild(card);
      const edge = links[i];
      if (!edge) return;
      const link = el('div', edge.caption);
      link.className = 'flow-edge' + (edge.forward ? '' : ' reverse');
      const arrow = el('i');
      arrow.setAttribute('role', 'img');
      arrow.setAttribute('aria-label', (edge.forward ? title : cards[i + 1].title) + '指向' +
        (edge.forward ? cards[i + 1].title : title));
      link.prepend(arrow);
      (feedback !== undefined ? card : path).appendChild(link);
    });
    if (feedback !== undefined) {
      const back = el('div', feedback);
      back.className = 'flow-return';
      back.setAttribute('role', 'img');
      back.setAttribute('aria-label', cards.at(-1).title + '返回' + cards[0].title + '，' + feedback);
      path.appendChild(back);
    }
    // Preserve preformatted source for both single-message and transcript copies.
    figure.append(header, path, el('pre', source));
    return figure;
  }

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
    try { node.appendChild(markdown(item.x, false, relation)); }
    catch { node.appendChild(el('p', item.x)); }
    if (item.media?.length) node.appendChild(gallery(item));
    if (item.x) {
      node.tabIndex = 0;
      node.setAttribute('aria-haspopup','true');
      node.onclick = e => {
        if (!e.target.closest('a,button,input,video')) selectMessage(node,item);
      };
      node.onkeydown = e => {
        if (e.target===node && (e.key==='Enter'||e.key===' ')) {
          e.preventDefault();selectMessage(node,item);
        }
      };
    }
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
  // Android's paper notes reuse the same diagram reading as the transcript.
  window.MTRelation = relation;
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

  // Portraits arrive once per member, not with every update.
  const portraits = {};
  window.setPortraits = map => {
    for (const [id, uri] of Object.entries(map || {})) {
      if (typeof uri === 'string' && uri.startsWith('data:image/png;base64,')) portraits[id] = uri;
    }
  };

  // Replies still being written, below the transcript. Only a draft whose text changed is laid out again.
  const live = document.getElementById('live');
  let drafts = new Map();
  window.updateDrafts = function (list, keep) {
    const stay = keep ?? (document.documentElement.scrollHeight - window.scrollY - innerHeight < 90);
    const next = new Map();
    let position = live.firstElementChild;
    for (const item of list || []) {
      const old = drafts.get(item.id);
      let entry = old;
      if (!old || old.x !== item.x || old.who !== item.who) {
        const node = old?.node || el('article');
        node.className = 'draft';
        const label = el('div', item.who || '员工');
        label.className = 'author';
        const avatar = portraits[item.m];
        if (avatar) { const icon = el('img'); icon.src = avatar; icon.alt = ''; label.prepend(icon); }
        const state = el('span', '正在输入');
        state.className = 'typing';
        label.appendChild(state);
        let body;
        try { body = markdown(item.x, false); } catch { body = el('p', item.x); }
        node.replaceChildren(label, body);
        entry = {node, x: item.x, who: item.who};
      }
      next.set(item.id, entry);
      if (entry.node !== position) live.insertBefore(entry.node, position);
      position = entry.node.nextElementSibling;
    }
    while (position) { const extra = position; position = position.nextElementSibling; extra.remove(); }
    drafts = next;
    if (stay && list?.length) window.scrollTo(0, document.documentElement.scrollHeight);
  };

  // New messages: like a terminal chat, a divider sits above what came while the owner was away,
  // in another conversation, or scrolled up reading older messages.
  const readUpTo = new Map();
  const divider = el('div');
  divider.className = 'unread';
  divider.appendChild(el('span', '新消息'));
  const jump = el('button', '新消息 ↓');
  jump.id = 'jump';
  jump.hidden = true;
  document.body.appendChild(jump);
  let mark = null, freshUntil = 0, active = false;
  jump.onclick = () => {
    const top = divider.isConnected ? divider.getBoundingClientRect().top + window.scrollY - 12 : document.documentElement.scrollHeight;
    window.scrollTo({top, behavior: 'smooth'});
  };
  function noteRead(items) {
    const last = [...items].reverse().find(item => item.r !== 'report');
    if (!last || !active || readUpTo.get(current) === last.id) return;
    readUpTo.set(current, last.id);
    window.webkit?.messageHandlers?.read?.postMessage({recipient: current, id: last.id});
  }
  function showJump() {
    jump.hidden = !(divider.isConnected && divider.getBoundingClientRect().top > innerHeight - 40);
  }
  let shown = [];
  window.addEventListener('scroll', () => {
    showJump();
    if (pinned) noteRead(shown);
  }, {passive:true});

  window.updateChat = function (data, list) {
    const before = main.firstElementChild;
    const anchor = before?.getBoundingClientRect().top;
    const wasPinned = document.documentElement.scrollHeight - window.scrollY - innerHeight < 90;
    const typed = (data.pending?.length || 0) > pendingCount;
    const atBottom = wasPinned || typed;
    pendingCount = data.pending?.length || 0;
    const switched = current !== data.recipient;
    current = data.recipient;
    earlier.hidden = !data.more;
    const report = data.items[0]?.r === 'report';
    if (switched) {
      mark = null;
      freshUntil = Date.now() + 4000;
      if (!readUpTo.has(current) && data.lastRead) readUpTo.set(current, data.lastRead);
    }
    if (data.active && !active) freshUntil = Date.now() + 4000;
    active = !!data.active;
    // The owner answered: what came before has been read.
    if (typed) {
      mark = null;
      const last = data.items.at(-1);
      if (last) readUpTo.set(current, last.id);
    }
    let placed = false;
    const known = readUpTo.get(current);
    if (!report && !typed && !mark && known && data.items.length) {
      let start = data.items.findIndex(item => item.id === known);
      if (start === -1 && !data.more) start = data.items.length;
      const away = !active || Date.now() < freshUntil || !wasPinned;
      const first = away ? data.items.slice(start + 1).find(item => item.r !== 'u' && item.r !== 'd') : undefined;
      if (first) { mark = first.id; placed = true; }
    }
    const next = new Map();
    let position = main.firstElementChild;
    for (const item of data.items) {
      if (item.id === mark) {
        if (divider !== position) main.insertBefore(divider, position);
        position = divider.nextElementSibling;
      }
      const old = nodes.get(item.id);
      const avatar = portraits[item.m];
      const media = (item.media || []).map(m => m.k + m.name).join('|');
      const node = old && old.avatar === avatar && old.retryRun === item.retryRun && old.ts === item.ts && old.document === item.document && old.x === item.x && old.who === item.who && old.r === item.r && old.media === media ? old.node : message(item, avatar);
      next.set(item.id, {node, avatar, retryRun:item.retryRun, ts:item.ts, document:item.document, x:item.x, who:item.who, r:item.r, media});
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
    if (!data.items.some(item => item.id === mark)) { mark = null; divider.remove(); }
    if (selected && (!selected.isConnected || switched || !active)) hideTools();
    nodes = next;
    shown = data.items;
    window.updateDrafts(list, false);
    document.getElementById('empty').textContent = data.items.length || data.pending?.length || list?.length ? '' : data.empty;
    if (report) {
      if (switched) window.scrollTo(0,0);
    } else if (placed && (switched || atBottom)) {
      // Start reading at the divider when what came is longer than the screen.
      const top = divider.getBoundingClientRect().top + window.scrollY;
      const rest = document.documentElement.scrollHeight - top;
      window.scrollTo(0, rest > innerHeight ? top - 12 : document.documentElement.scrollHeight);
    } else if (!switched && before && before.isConnected && before !== main.firstElementChild) {
      window.scrollBy(0, before.getBoundingClientRect().top - anchor);
    } else if (switched || !before || atBottom) {
      window.scrollTo(0, document.documentElement.scrollHeight);
    }
    pinned = document.documentElement.scrollHeight - window.scrollY - innerHeight < 64;
    if (!report && pinned) noteRead(data.items);
    showJump();
  };
})();
