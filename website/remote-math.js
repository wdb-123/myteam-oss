// 把回复里的 LaTeX 公式转成浏览器自带的数学排版（MathML），不依赖第三方库。
// 覆盖常见写法：上下标、分式、根号、求和积分、希腊字母、括号、矩阵和对齐环境、字体和重音。
// 不认识的命令原样显示名字，整个公式解析失败时退回显示源码。
// 用法：MTMath.render(tex, display) 返回一个可以直接插入页面的节点。
(function () {
  'use strict';
  var NS = 'http://www.w3.org/1998/Math/MathML';
  function M(tag, kids, attrs) {
    var n = document.createElementNS(NS, tag), k;
    if (typeof kids === 'string') n.textContent = kids;
    else (kids || []).forEach(function (c) { if (c) n.appendChild(c); });
    for (k in attrs || {}) n.setAttribute(k, attrs[k]);
    return n;
  }
  // 浏览器会把单个字母换成专用的数学斜体字符（如 θ → 𝜃）。有的设备字体里没有这些字符，会显示成空白，
  // 这时改用普通字母加斜体。
  var plainItalic = (function () {
    try {
      var c = document.createElement('canvas'); c.width = c.height = 28;
      var g = c.getContext('2d', { willReadFrequently: true });
      g.font = '20px "STIX Two Math","Cambria Math","Latin Modern Math","Noto Sans Math",serif';
      var ink = function (ch) {
        g.clearRect(0, 0, 28, 28); g.fillText(ch, 3, 21);
        var d = g.getImageData(0, 0, 28, 28).data, out = '';
        for (var i = 3; i < d.length; i += 4) out += d[i] > 40 ? '1' : '0';
        return out;
      };
      var glyph = ink(String.fromCodePoint(0x1D703)), missing = ink(String.fromCodePoint(0x10FFFE));
      return glyph.indexOf('1') < 0 || glyph === missing;
    } catch (e) { return false; }
  })();
  function ident(ch) { return plainItalic ? M('mi', ch, { mathvariant: 'normal', style: 'font-style:italic' }) : M('mi', ch); }
  function upright(x) { if (x.localName === 'mi') { x.setAttribute('mathvariant', 'normal'); x.removeAttribute('style'); } }

  function table(text) {
    var out = {};
    text.trim().split(/\s+/).forEach(function (pair) { var i = pair.indexOf(':'); out[pair.slice(0, i)] = pair.slice(i + 1); });
    return out;
  }

  var LETTERS = table('alpha:α beta:β gamma:γ delta:δ epsilon:ϵ varepsilon:ε zeta:ζ eta:η theta:θ vartheta:ϑ iota:ι kappa:κ lambda:λ mu:μ nu:ν xi:ξ pi:π varpi:ϖ rho:ρ varrho:ϱ sigma:σ varsigma:ς tau:τ upsilon:υ phi:ϕ varphi:φ chi:χ psi:ψ omega:ω ell:ℓ hbar:ℏ imath:ı jmath:ȷ');
  var UPRIGHT = table('Gamma:Γ Delta:Δ Theta:Θ Lambda:Λ Xi:Ξ Pi:Π Sigma:Σ Upsilon:Υ Phi:Φ Psi:Ψ Omega:Ω infty:∞ partial:∂ nabla:∇ emptyset:∅ varnothing:∅ aleph:ℵ Re:ℜ Im:ℑ wp:℘ top:⊤ bot:⊥ angle:∠ triangle:△ square:□ checkmark:✓ prime:′ forall:∀ exists:∃ nexists:∄ neg:¬ lnot:¬ degree:°');
  var SYMBOLS = table('cdot:⋅ cdots:⋯ ldots:… dots:… dotsc:… dotsb:⋯ vdots:⋮ ddots:⋱ times:× div:÷ pm:± mp:∓ ast:∗ star:⋆ circ:∘ bullet:∙ oplus:⊕ ominus:⊖ otimes:⊗ odot:⊙ ' +
    'le:≤ leq:≤ ge:≥ geq:≥ ne:≠ neq:≠ ll:≪ gg:≫ approx:≈ sim:∼ simeq:≃ cong:≅ equiv:≡ propto:∝ doteq:≐ triangleq:≜ coloneqq:≔ lesssim:≲ gtrsim:≳ prec:≺ succ:≻ preceq:⪯ succeq:⪰ ' +
    'in:∈ notin:∉ ni:∋ subset:⊂ supset:⊃ subseteq:⊆ supseteq:⊇ cup:∪ cap:∩ setminus:∖ land:∧ wedge:∧ lor:∨ vee:∨ perp:⊥ parallel:∥ mid:∣ nmid:∤ vdash:⊢ models:⊨ ' +
    'to:→ rightarrow:→ leftarrow:← gets:← leftrightarrow:↔ Rightarrow:⇒ Leftarrow:⇐ Leftrightarrow:⇔ implies:⟹ iff:⟺ mapsto:↦ longrightarrow:⟶ longleftarrow:⟵ uparrow:↑ downarrow:↓ nearrow:↗ searrow:↘ hookrightarrow:↪ rightharpoonup:⇀ leadsto:⇝ ' +
    'colon:: therefore:∴ because:∵ dagger:† ddagger:‡ diamond:⋄ backslash:\\ lbrace:{ rbrace:} lbrack:[ rbrack:] sharp:♯ flat:♭');
  var DELIMS = table('{:{ }:} |:‖ langle:⟨ rangle:⟩ lVert:‖ rVert:‖ Vert:‖ lvert:| rvert:| vert:| lfloor:⌊ rfloor:⌋ lceil:⌈ rceil:⌉ lbrace:{ rbrace:} lbrack:[ rbrack:] backslash:\\ uparrow:↑ downarrow:↓');
  var BIGOPS = table('sum:∑ prod:∏ coprod:∐ bigcup:⋃ bigcap:⋂ bigoplus:⨁ bigotimes:⨂ bigvee:⋁ bigwedge:⋀ bigsqcup:⨆');
  var INTEGRALS = table('int:∫ iint:∬ iiint:∭ oint:∮');
  var FUNCTIONS = 'sin cos tan cot sec csc arcsin arccos arctan sinh cosh tanh log ln lg exp det dim ker deg gcd hom arg Pr tr rank diag sign sgn softmax sigmoid relu'.split(' ');
  var LIMIT_FUNCTIONS = table('lim:lim max:max min:min sup:sup inf:inf limsup:lim\u2009sup liminf:lim\u2009inf argmax:arg\u2009max argmin:arg\u2009min');
  var SPACES = { ',': '.17em', ':': '.22em', '>': '.22em', ';': '.28em', '!': '-.17em', ' ': '.33em', quad: '1em', qquad: '2em', enspace: '.5em', thinspace: '.17em', medspace: '.22em', thickspace: '.28em', nobreakspace: '.33em' };
  var ACCENTS = { hat: '^', widehat: '^', bar: '¯', overline: '‾', tilde: '~', widetilde: '~', vec: '→', overrightarrow: '→', overleftarrow: '←', dot: '˙', ddot: '¨', check: 'ˇ', breve: '˘', acute: '´', grave: '`', mathring: '˚' };
  var STRETCHY_ACCENTS = { widehat: 1, overline: 1, widetilde: 1, overrightarrow: 1, overleftarrow: 1 };
  var BIG = { big: '1.2em', Big: '1.8em', bigg: '2.4em', Bigg: '3em' };
  var IGNORED = 'displaystyle textstyle scriptstyle scriptscriptstyle nonumber notag limits nolimits allowbreak hfill hline centering normalsize large Large small tiny left. right.'.split(' ');
  var RAW = { text: 1, textbf: 1, textit: 1, textrm: 1, texttt: 1, textsf: 1, textnormal: 1, mbox: 1, hbox: 1, operatorname: 1, 'operatorname*': 1, begin: 1, end: 1, tag: 1, 'tag*': 1, label: 1, color: 1 };
  var ENVS = {
    matrix: ['', ''], pmatrix: ['(', ')'], bmatrix: ['[', ']'], Bmatrix: ['{', '}'], vmatrix: ['|', '|'], Vmatrix: ['‖', '‖'], smallmatrix: ['', ''],
    cases: ['{', ''], dcases: ['{', ''], rcases: ['', '}'], array: ['', ''],
  };
  // 双线体、花体等用 Unicode 里的数学字母
  var DOUBLE = table('C:ℂ H:ℍ N:ℕ P:ℙ Q:ℚ R:ℝ Z:ℤ'), SCRIPT = table('B:ℬ E:ℰ F:ℱ H:ℋ I:ℐ L:ℒ M:ℳ R:ℛ e:ℯ g:ℊ o:ℴ'), FRAKTUR = table('C:ℭ H:ℌ I:ℑ R:ℜ Z:ℨ');
  function styled(ch, kind) {
    var upper = /[A-Z]/.test(ch), lower = /[a-z]/.test(ch), digit = /[0-9]/.test(ch);
    var special = kind === 'bb' ? DOUBLE : kind === 'cal' ? SCRIPT : FRAKTUR;
    if (special[ch]) return special[ch];
    var base = kind === 'bb' ? [0x1D538, 0x1D552, 0x1D7D8] : kind === 'cal' ? [0x1D49C, 0x1D4B6, 0] : [0x1D504, 0x1D51E, 0];
    if (upper) return String.fromCodePoint(base[0] + ch.charCodeAt(0) - 65);
    if (lower && (kind !== 'bb' || true)) return String.fromCodePoint(base[1] + ch.charCodeAt(0) - 97);
    if (digit && base[2]) return String.fromCodePoint(base[2] + ch.charCodeAt(0) - 48);
    return ch;
  }

  function tokenize(src) {
    var out = [], i = 0, m;
    while (i < src.length) {
      var c = src[i];
      if (c === '%') { while (i < src.length && src[i] !== '\n') i++; continue; }
      if (c === '\\') {
        m = /^\\([a-zA-Z]+\*?|[\s\S])/.exec(src.slice(i, i + 40));
        if (!m) { i++; continue; }
        i += m[0].length;
        var tok = { t: 'cmd', v: m[1] };
        if (RAW[m[1]]) {   // 这些命令的参数是文字，不按公式拆
          var j = i;
          while (j < src.length && /\s/.test(src[j])) j++;
          if (src[j] === '{') {
            var depth = 0, k = j;
            for (; k < src.length; k++) {
              if (src[k] === '\\') { k++; continue; }
              if (src[k] === '{') depth++;
              else if (src[k] === '}' && --depth === 0) break;
            }
            tok.arg = src.slice(j + 1, k); i = k + 1;
          }
        }
        out.push(tok);
      } else if (/\s/.test(c)) i++;
      else if ((m = /^[0-9]+(\.[0-9]+)?/.exec(src.slice(i, i + 40)))) { out.push({ t: 'num', v: m[0] }); i += m[0].length; }
      else { var ch = String.fromCodePoint(src.codePointAt(i)); out.push({ t: 'chr', v: ch }); i += ch.length; }
    }
    return out;
  }

  function parse(tex, display) {
    var toks = tokenize(tex), pos = 0, budget = toks.length * 4 + 100;
    function peek() { return toks[pos]; }
    function next() { if (--budget < 0) throw new Error('公式太复杂'); return toks[pos++]; }
    function isChr(t, v) { return t && t.t === 'chr' && t.v === v; }
    function isCmd(t, v) { return t && t.t === 'cmd' && t.v === v; }
    function group(nodes) { return nodes.length === 1 ? nodes[0] : M('mrow', nodes); }
    function fence(ch, attrs) { return ch ? M('mo', ch, attrs || { fence: 'true', stretchy: 'true' }) : null; }
    function text(s) { return M('mtext', s.replace(/~/g, '\u00a0').replace(/\\([%$#&_{} ])/g, '$1')); }

    function row(stop) {
      var out = [];
      while (peek() && !stop(peek())) { var n = withScripts(); if (n) out.push(n); }
      return out;
    }
    function arg() {
      var t = peek();
      if (!t) return M('mrow');
      if (isChr(t, '{')) { next(); var inner = row(function (x) { return isChr(x, '}'); }); next(); return group(inner); }
      if (t.t === 'num' && t.v.length > 1) { var first = t.v[0]; t.v = t.v.slice(1); return M('mn', first); }   // x^12 只取 1
      return atom() || M('mrow');
    }
    function delim() {
      var t = next();
      if (!t) return '';
      if (t.t === 'cmd') return DELIMS[t.v] || SYMBOLS[t.v] || '';
      return t.v === '.' ? '' : t.v === '<' ? '⟨' : t.v === '>' ? '⟩' : t.v;
    }
    function withScripts() {
      var t = peek(), base;
      if (isChr(t, '^') || isChr(t, '_')) base = M('mrow'); else base = atom();
      if (!base) return null;
      var sub = null, sup = null;
      for (;;) {
        t = peek();
        if (isChr(t, '_')) { next(); sub = arg(); }
        else if (isChr(t, '^')) { next(); var s = arg(); sup = sup ? M('mrow', [sup, s]) : s; }
        else if (isChr(t, "'")) { var primes = ''; while (isChr(peek(), "'")) { next(); primes += '′'; } var p = M('mo', primes); sup = sup ? M('mrow', [sup, p]) : p; }
        else break;
      }
      var limits = base._limits === 'always' || (base._limits && display);
      if (sub && sup) return M(limits ? 'munderover' : 'msubsup', [base, sub, sup]);
      if (sub) return M(limits ? 'munder' : 'msub', [base, sub]);
      if (sup) return M(limits ? 'mover' : 'msup', [base, sup]);
      return base;
    }
    function eachLeaf(node, fn) {
      if (/^(mi|mn|mtext)$/.test(node.localName)) fn(node);
      else Array.prototype.forEach.call(node.children, function (c) { eachLeaf(c, fn); });
      return node;
    }
    function func(name, limits) {
      var mi = M('mi', name, { mathvariant: 'normal' });
      if (limits) mi._limits = true;
      var t = peek();
      if (!t || isChr(t, '(') || isChr(t, '^') || isChr(t, '_') || isChr(t, '{') || isCmd(t, 'left') || isChr(t, ')')) return mi;
      var wrap = M('mrow', [mi, M('mspace', null, { width: '.17em' })]);
      return wrap;
    }
    function environment(name) {
      var kind = name.replace(/\*$/, '');
      if (kind === 'array' && isChr(peek(), '{')) { next(); row(function (x) { return isChr(x, '}'); }); next(); }
      var rows = cells(function (x) { return isCmd(x, 'end'); });
      next();
      var aligned = /^(aligned|align|alignat|split|eqnarray|alignedat)$/.test(kind);
      var body = grid(rows, aligned ? 'pair' : /cases$/.test(kind) ? 'left' : 'center');
      var f = ENVS[kind];
      return f && (f[0] || f[1]) ? M('mrow', [fence(f[0]), body, fence(f[1])]) : body;
    }
    function cells(stop) {
      var rows = [], line = [];
      for (;;) {
        line.push(row(function (x) { return isChr(x, '&') || isCmd(x, '\\') || isCmd(x, 'cr') || stop(x); }));
        var t = peek();
        if (isChr(t, '&')) { next(); continue; }
        if (isCmd(t, '\\') || isCmd(t, 'cr')) { next(); rows.push(line); line = []; continue; }
        break;
      }
      if (line.some(function (c) { return c.length; }) || !rows.length) rows.push(line);
      return rows;
    }
    function grid(rows, align) {
      return M('mtable', rows.map(function (line) {
        return M('mtr', line.map(function (cell, i) {
          var side = align === 'pair' ? (i % 2 ? 'left' : 'right') : align;
          return M('mtd', [M('mrow', cell)], { style: 'text-align:' + side + (align === 'pair' ? ';padding-left:0;padding-right:0' : '') });
        }));
      }));
    }

    function atom() {
      var t = next(), v, n, a, b;
      if (!t) return null;
      if (t.t === 'num') return M('mn', t.v);
      if (t.t === 'chr') {
        v = t.v;
        if (v === '{') { n = row(function (x) { return isChr(x, '}'); }); next(); return M('mrow', n); }
        if (v === '}' || v === '&') return null;
        if (/[a-zA-Z\u0370-\u03FF]/.test(v)) return ident(v);
        if (v === '-') return M('mo', '−');
        if (v === '*') return M('mo', '∗');
        if (v === '~') return M('mspace', null, { width: '.33em' });
        if ('()[]|'.indexOf(v) >= 0) return M('mo', v, { stretchy: 'false' });
        if (v.codePointAt(0) > 0x2E7F) {   // 公式里夹的中文等文字，连着的并成一段
          while (peek() && peek().t === 'chr' && peek().v.codePointAt(0) > 0x2E7F) v += next().v;
          return M('mtext', v);
        }
        return M('mo', v);
      }
      v = t.v;
      if (LETTERS[v]) return ident(LETTERS[v]);
      if (UPRIGHT[v]) return M('mi', UPRIGHT[v], { mathvariant: 'normal' });
      if (SYMBOLS[v]) return M('mo', SYMBOLS[v]);
      if (BIGOPS[v]) { n = M('mo', BIGOPS[v], { largeop: 'true', movablelimits: 'false' }); n._limits = true; return n; }
      if (INTEGRALS[v]) return M('mo', INTEGRALS[v], { largeop: 'true' });
      if (LIMIT_FUNCTIONS[v]) return func(LIMIT_FUNCTIONS[v], true);
      if (FUNCTIONS.indexOf(v) >= 0) return func(v, false);
      if (SPACES[v]) return M('mspace', null, { width: SPACES[v] });
      if (IGNORED.indexOf(v) >= 0) return null;
      if (ACCENTS[v]) return M('mover', [arg(), M('mo', ACCENTS[v], { stretchy: STRETCHY_ACCENTS[v] ? 'true' : 'false' })], { accent: 'true' });
      if (BIG[v.replace(/[lrm]$/, '')]) {
        var size = BIG[v.replace(/[lrm]$/, '')];
        return fence(delim(), { stretchy: 'true', symmetric: 'true', minsize: size, maxsize: size });
      }
      if (DELIMS[v]) return M('mo', DELIMS[v], { stretchy: 'false' });
      switch (v) {
        case '\\': case 'cr': case 'end': case 'right': return null;
        case '{': case '}': return M('mo', v, { stretchy: 'false' });
        case '%': case '$': case '#': case '&': case '_': return M('mtext', v);
        case 'frac': case 'dfrac': case 'tfrac': case 'cfrac': a = arg(); b = arg(); return M('mfrac', [a, b]);
        case 'binom': case 'dbinom': case 'tbinom': case 'choose':
          a = arg(); b = arg(); return M('mrow', [fence('('), M('mfrac', [a, b], { linethickness: '0' }), fence(')')]);
        case 'sqrt':
          if (isChr(peek(), '[')) { next(); n = row(function (x) { return isChr(x, ']'); }); next(); return M('mroot', [arg(), group(n)]); }
          return M('msqrt', [arg()]);
        case 'left': {
          var l = delim(); n = row(function (x) { return isCmd(x, 'right'); }); next(); var r = delim();
          return M('mrow', [fence(l)].concat(n, [fence(r)]));
        }
        case 'middle': return fence(delim());
        case 'underline': return M('munder', [arg(), M('mo', '_', { stretchy: 'true' })]);
        case 'underbrace': n = M('munder', [arg(), M('mo', '⏟', { stretchy: 'true' })]); n._limits = 'always'; return n;
        case 'overbrace': n = M('mover', [arg(), M('mo', '⏞', { stretchy: 'true' })]); n._limits = 'always'; return n;
        case 'overset': case 'stackrel': a = arg(); b = arg(); return M('mover', [b, a]);
        case 'underset': a = arg(); b = arg(); return M('munder', [b, a]);
        case 'xrightarrow': case 'xleftarrow': return M('mover', [M('mo', v === 'xrightarrow' ? '→' : '←', { stretchy: 'true' }), M('mpadded', [arg()], { width: '+.6em', lspace: '.3em' })]);
        case 'mathbf': case 'boldsymbol': case 'bm': case 'pmb': case 'bf':
          n = M('mrow', [arg()], { style: 'font-weight:bold' });
          if (v === 'mathbf') eachLeaf(n, upright);
          return n;
        case 'mathrm': case 'mathsf': case 'mathtt': case 'rm': case 'mathup':
          return eachLeaf(M('mrow', [arg()]), upright);
        case 'mathit': case 'mathnormal': return arg();
        case 'mathbb': case 'mathcal': case 'mathscr': case 'mathfrak': {
          var kind = v === 'mathbb' ? 'bb' : v === 'mathfrak' ? 'frak' : 'cal';
          return eachLeaf(M('mrow', [arg()]), function (x) {
            x.textContent = Array.from(x.textContent).map(function (c) { return styled(c, kind); }).join('');
            upright(x);
          });
        }
        case 'text': case 'textrm': case 'textnormal': case 'mbox': case 'hbox': case 'textsf': return text(t.arg || '');
        case 'textbf': n = text(t.arg || ''); n.setAttribute('style', 'font-weight:bold'); return n;
        case 'textit': n = text(t.arg || ''); n.setAttribute('style', 'font-style:italic'); return n;
        case 'texttt': n = text(t.arg || ''); n.setAttribute('style', 'font-family:ui-monospace,Menlo,monospace'); return n;
        case 'operatorname': return func(t.arg || '', false);
        case 'operatorname*': return func(t.arg || '', true);
        case 'mathop': n = M('mrow', [arg()]); n._limits = true; return n;
        case 'begin': return environment(t.arg || '');
        case 'tag': case 'tag*': return M('mrow', [M('mspace', null, { width: '2em' }), M('mtext', '(' + (t.arg || '') + ')')]);
        case 'label': case 'color': return null;
        case 'textcolor': arg(); return arg();
        case 'phantom': case 'hphantom': case 'vphantom': return M('mphantom', [arg()]);
        case 'boxed': case 'fbox': return M('mrow', [arg()], { style: 'border:1px solid currentColor;padding:.2em .4em' });
        case 'not': n = atom(); if (n) n.textContent += '\u0338'; return n;
        case 'bmod': case 'mod': return M('mo', 'mod', { lspace: '.28em', rspace: '.28em' });
        case 'pmod': return M('mrow', [M('mspace', null, { width: '.5em' }), M('mo', '(', { stretchy: 'false' }), M('mi', 'mod', { mathvariant: 'normal' }), M('mspace', null, { width: '.33em' }), arg(), M('mo', ')', { stretchy: 'false' })]);
        case 'hspace': case 'vspace': case 'kern': case 'mkern': case 'mspace': arg(); return M('mspace', null, { width: '.5em' });
      }
      return M('mtext', '\\' + v);
    }

    var rows = cells(function () { return false; });
    if (rows.length === 1 && rows[0].length === 1) return M('mrow', rows[0][0]);
    var paired = rows.some(function (line) { return line.length > 1; });
    return grid(rows, paired ? 'pair' : 'center');
  }

  function render(tex, display) {
    try {
      var math = M('math', [parse(String(tex), !!display)], { display: display ? 'block' : 'inline' });
      math.setAttribute('aria-label', tex);
      return math;
    } catch (e) {
      var code = document.createElement('code');
      code.textContent = tex;
      return code;
    }
  }
  window.MTMath = { render: render };
})();
