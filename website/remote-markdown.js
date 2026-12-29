(function () {
  'use strict';
  /* ---------- 回复排版：常见的 Markdown。只生成固定的几种标签，内容一律按文字插入，不解析 HTML ---------- */
  function el(tag, text) { var n = document.createElement(tag); if (text != null) n.textContent = text; return n; }
  // 公式先从正文里取出来，换成一个私用区字符占位，免得里面的 _ 和 * 被当成强调
  var MATH = [];
  var MATH_RE = /(^|\n)[ \t]*(```|~~~)[\s\S]*?(?:\n[ \t]*\2|$)|(`+)[\s\S]*?\3|\\\[([\s\S]+?)\\\]|\$\$([\s\S]+?)\$\$|\\\(([\s\S]+?)\\\)|\$(?!\s)((?:\\.|[^$\\\n])+?)\$(?!\d)/g;
  function takeMath(source) {
    MATH = [];
    return source.replace(/[\uE000-\uF8FF]/g, '').replace(MATH_RE, function (all, a, b, c, block1, block2, inline1, inline2) {
      var tex = block1 || block2 || inline1 || inline2;
      if (tex == null || MATH.length >= 6000) return all;            // 代码块和行内代码原样留着
      if (inline2 != null && /\s$/.test(inline2)) return all;         // 「$5 和 $10」不是公式
      MATH.push({ tex: tex.trim(), display: block1 != null || block2 != null });
      return String.fromCharCode(0xE000 + MATH.length - 1);
    });
  }
  function mathNode(ch) {
    var entry = MATH[ch.charCodeAt(0) - 0xE000];
    if (!entry) return document.createTextNode('');
    var node = window.MTMath ? window.MTMath.render(entry.tex, entry.display) : el('code', entry.tex);
    if (!entry.display) return node;
    var wrap = el('span'); wrap.className = 'math-block'; wrap.appendChild(node);
    return wrap;
  }
  var INLINE = /(`+)([\s\S]+?)\1|\*\*([\s\S]+?)\*\*|__([\s\S]+?)__|\*([^\s*][^*]*?)\*|~~([\s\S]+?)~~|\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)|(https?:\/\/[^\s<>）】」，。\uE000-\uF8FF]+)|([\uE000-\uF8FF])/;
  function inline(parent, text) {
    while (text) {
      var m = INLINE.exec(text);
      if (!m) { parent.appendChild(document.createTextNode(text)); return; }
      if (m.index) parent.appendChild(document.createTextNode(text.slice(0, m.index)));
      var node;
      if (m[10]) node = mathNode(m[10]);
      else if (m[1]) node = el('code', m[2].trim());
      else if (m[3] != null || m[4] != null) { node = el('strong'); inline(node, m[3] != null ? m[3] : m[4]); }
      else if (m[5] != null) { node = el('em'); inline(node, m[5]); }
      else if (m[6] != null) { node = el('del'); inline(node, m[6]); }
      else {
        node = el('a', m[7] || m[9]); node.href = m[8] || m[9];
        node.target = '_blank'; node.rel = 'noopener noreferrer';
      }
      parent.appendChild(node);
      text = text.slice(m.index + m[0].length);
    }
  }
  function cells(line) {
    var parts = [''];
    line.trim().replace(/^\||\|$/g, '').replace(/\x60[^\x60]*\x60|\\\||\||[^|\x60\\]+|./g, function (part) {
      if (part === '|') parts.push('');
      else parts[parts.length - 1] += part === '\\|' ? '|' : part;
      return part;
    });
    return parts.map(function (cell) { return cell.trim(); });
  }
  function startsTable(lines, i) {
    return i + 1 < lines.length && lines[i].includes('|') &&
      /^\s*(?:\|\s*:?-+:?\s*\||\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)+\|?)\s*$/.test(lines[i + 1]);
  }
  function markdown(source, nested, renderFlow) {
    var root = el('div'); root.className = 'md';
    source = String(source).replace(/\r\n?/g, '\n');
    if (!nested) source = takeMath(source);
    var lines = source.split('\n'), i = 0, m;
    var special = /^(\s*(```|~~~)|#{1,6}\s|\s*>|\s*([-*+]|\d+[.)])\s+|\s*([-*_])(\s*\4){2,}\s*$)/;
    while (i < lines.length) {
      var line = lines[i];
      if (!line.trim()) { i++; continue; }
      if ((m = /^\s*(```|~~~)/.exec(line))) {
        var isMath = /^\s*(?:\x60{3}|~~~)\s*(?:math|latex|tex)\s*$/i.test(line);
        var code = []; i++;
        while (i < lines.length && lines[i].trim().indexOf(m[1]) !== 0) code.push(lines[i++]);
        var closed = i < lines.length;
        i++;
        if (closed && renderFlow && /^(?:text|txt|plain|plaintext|ascii|diagram)?$/i.test(line.trim().slice(3).trim())) {
          var flow = renderFlow(code.join('\n'));
          if (flow) { root.appendChild(flow); continue; }
        }
        if (isMath && window.MTMath) {
          var block = el('div'); block.className = 'math-block';
          block.appendChild(window.MTMath.render(code.join('\n'), true)); root.appendChild(block); continue;
        }
        var pre = el('pre'); pre.appendChild(el('code', code.join('\n'))); root.appendChild(pre);
      } else if ((m = /^(#{1,6})\s+(.*?)\s*#*\s*$/.exec(line))) {
        var h = el('h' + Math.min(m[1].length + 2, 6)); inline(h, m[2]); root.appendChild(h); i++;
      } else if (/^\s*([-*_])(\s*\1){2,}\s*$/.test(line)) {
        root.appendChild(el('hr')); i++;
      } else if (/^\s*>/.test(line)) {
        var quote = [];
        while (i < lines.length && /^\s*>/.test(lines[i])) quote.push(lines[i++].replace(/^\s*>\s?/, ''));
        var bq = el('blockquote'); bq.appendChild(markdown(quote.join('\n'), true, renderFlow)); root.appendChild(bq);
      } else if (startsTable(lines, i)) {
        var wrap = el('div'); wrap.className = 'table';
        var table = el('table'), head = el('tr');
        var align = cells(lines[i + 1]).map(function (c) { return c.endsWith(':') ? (c.startsWith(':') ? 'center' : 'right') : 'left'; });
        function addCells(row, tag, raw) {
          cells(raw).forEach(function (c, index) {
            var cell = el(tag);
            cell.style.textAlign = align[index] || 'left';
            c.split(/<br\s*\/?>/i).forEach(function (part, n) {
              if (n) cell.appendChild(el('br'));
              inline(cell, part);
            });
            row.appendChild(cell);
          });
        }
        addCells(head, 'th', line);
        table.appendChild(head); i += 2;
        while (i < lines.length && lines[i].indexOf('|') >= 0 && lines[i].trim()) {
          var tr = el('tr');
          addCells(tr, 'td', lines[i++]);
          table.appendChild(tr);
        }
        wrap.appendChild(table); root.appendChild(wrap);
      } else if ((m = /^(\s*)([-*+]|\d+[.)])\s+/.exec(line))) {
        var ordered = /\d/.test(m[2]), list = el(ordered ? 'ol' : 'ul'), indent = m[1].length, item = null;
        if (ordered) list.start = parseInt(m[2], 10) || 1;
        while (i < lines.length) {
          var lm = /^(\s*)([-*+]|\d+[.)])\s+(.*)$/.exec(lines[i]);
          if (lm && lm[1].length <= indent + 1 && /\d/.test(lm[2]) === ordered) {
            item = el('li');
            var task = /^\[([ xX])\]\s+(.*)$/.exec(lm[3]);
            if (task) item.className = 'task';
            inline(item, task ? (task[1] === ' ' ? '☐ ' : '☑ ') + task[2] : lm[3]);
            list.appendChild(item); i++;
          } else if (item && lines[i].trim() && /^\s{2,}/.test(lines[i])) {
            // 缩进的内容属于上一条：收集到缩进结束，当作这一条里面的内容再排一次
            var inner = [];
            while (i < lines.length && (!lines[i].trim() ? i + 1 < lines.length && /^\s{2,}\S/.test(lines[i + 1]) : /^\s{2,}/.test(lines[i]))) inner.push(lines[i++]);
            var cut = Math.min.apply(null, inner.filter(function (x) { return x.trim(); }).map(function (x) { return /^\s*/.exec(x)[0].length; }));
            item.appendChild(markdown(inner.map(function (x) { return x.slice(cut); }).join('\n'), true, renderFlow));
          } else break;
        }
        root.appendChild(list);
      } else {
        var para = [];
        while (i < lines.length && lines[i].trim() && !(para.length && (special.test(lines[i]) || startsTable(lines, i)))) para.push(lines[i++]);
        var p = el('p');
        para.forEach(function (text, k) { if (k) p.appendChild(el('br')); inline(p, text); });
        root.appendChild(p);
      }
    }
    return root;
  }
  window.MTMarkdown = { markdown: markdown, el: el };
})();
