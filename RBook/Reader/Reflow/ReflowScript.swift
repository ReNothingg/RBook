import Foundation

nonisolated enum ReflowScript {
    static let source: String = #"""
(() => {
  'use strict';
  if (window.RB) { return; }
  const HNS = 'http://www.w3.org/1999/xhtml';
  const XLINK = 'http://www.w3.org/1999/xlink';
  const EPUBNS = 'http://www.idpf.org/2007/ops';
  const XMLNS = 'http://www.w3.org/XML/1998/namespace';
  const SKIP = new Set(['script', 'style', 'noscript', 'template', 'xmp', 'iframe', 'noembed', 'noframes']);
  const WORD = /[\p{L}\p{N}\p{M}'’­_-]/u;
  const NOTE_BLOCK = /^(p|li|aside|div|section|dd|dt|blockquote|td|th|article|footer|note|figcaption)$/;
  const HEADING = /^h[1-6]$/;
  const FOLD = new Map();
  const HAS_HL = typeof Highlight === 'function' && typeof CSS !== 'undefined' && !!CSS.highlights;

  const S = {
    cfg: null, gen: 0, ready: false, measureOnly: false, done: false,
    W: 1, H: 1, paged: true, dir: 1, cols: 1, slot0: 0, pages: 1, page: 0,
    pad: { t: 0, r: 0, b: 0, l: 0 },
    nodes: [], starts: [], total: 0, valid: false, map: null, text: null, folded: null,
    anns: [], annNames: [], search: null,
    selActive: false, selAtDown: false, downAt: 0,
    pen: null, penFrame: 0, hoverTimer: 0, penClearTimer: 0, aligned: false,
    styles: {}, anchor: null, anchorY: null, lastOffset: null, origDir: null, spacer: null,
    resizeTimer: 0, relayoutTimer: 0, listening: false, flashTimer: 0
  };

  const post = (m) => {
    m.gen = S.gen;
    m.chapter = S.cfg ? S.cfg.chapter : null;
    try { window.webkit.messageHandlers.rbook.postMessage(m); } catch (e) {}
  };
  const mk = (tag) => document.createElementNS(HNS, tag);
  const clamp = (v, a, b) => Math.max(a, Math.min(b, v));
  const rectObj = (q) => q ? { x: q.left, y: q.top, w: q.width, h: q.height } : null;

  function headElement() {
    let h = document.head || document.getElementsByTagName('head')[0];
    if (!h) {
      h = mk('head');
      const de = document.documentElement;
      de.insertBefore(h, de.firstChild);
    }
    return h;
  }

  function styleSlot(name) {
    let s = S.styles[name];
    if (!s || !s.isConnected) {
      s = mk('style');
      s.setAttribute('data-rb-style', name);
      headElement().appendChild(s);
      S.styles[name] = s;
    }
    return s;
  }

  function rejectElement(n) {
    const ln = (n.localName || '').toLowerCase();
    if (SKIP.has(ln)) { return true; }
    return n.hasAttribute && n.hasAttribute('data-rb-ui');
  }

  function buildIndex() {
    const nodes = [];
    const starts = [];
    let off = 0;
    const root = document.body || document.documentElement;
    if (root) {
      const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT | NodeFilter.SHOW_CDATA_SECTION, {
        acceptNode(n) {
          if (n.nodeType === 1) { return rejectElement(n) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_SKIP; }
          return NodeFilter.FILTER_ACCEPT;
        }
      });
      let n;
      while ((n = walker.nextNode())) {
        nodes.push(n);
        starts.push(off);
        off += n.data.length;
      }
    }
    S.nodes = nodes;
    S.starts = starts;
    S.total = off;
    S.valid = true;
    S.map = null;
    S.text = null;
  }

  function ensureIndex() { if (!S.valid) { buildIndex(); } }

  function nodeIndex(node) {
    ensureIndex();
    if (!S.map) {
      S.map = new Map();
      for (let i = 0; i < S.nodes.length; i++) { S.map.set(S.nodes[i], i); }
    }
    const v = S.map.get(node);
    return v === undefined ? -1 : v;
  }

  function fullText() {
    ensureIndex();
    if (S.text === null) {
      const parts = new Array(S.nodes.length);
      for (let i = 0; i < S.nodes.length; i++) { parts[i] = S.nodes[i].data; }
      S.text = parts.join('');
    }
    return S.text;
  }

  function lastStartAtOrBefore(off) {
    let lo = 0, hi = S.starts.length - 1, ans = -1;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      if (S.starts[mid] <= off) { ans = mid; lo = mid + 1; } else { hi = mid - 1; }
    }
    return ans;
  }

  function locate(off, preferEnd) {
    ensureIndex();
    const n = S.nodes.length;
    if (!n) { return null; }
    off = clamp(Math.round(off), 0, S.total);
    let i = lastStartAtOrBefore(off);
    if (i < 0) { i = 0; }
    if (preferEnd) {
      while (i > 0 && S.starts[i] === off) { i--; }
    }
    const node = S.nodes[i];
    return { node, index: i, offset: clamp(off - S.starts[i], 0, node.data.length) };
  }

  function offsetOf(container, offset) {
    ensureIndex();
    if (!container) { return 0; }
    if (container.nodeType === 3 || container.nodeType === 4) {
      const i = nodeIndex(container);
      if (i >= 0) { return S.starts[i] + clamp(offset, 0, container.data.length); }
    }
    const r = document.createRange();
    try { r.setStart(container, offset); } catch (e) { return 0; }
    r.collapse(true);
    let lo = 0, hi = S.nodes.length - 1, ans = S.nodes.length;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      let c = 1;
      try { c = r.comparePoint(S.nodes[mid], 0); } catch (e) { c = 1; }
      if (c >= 0) { ans = mid; hi = mid - 1; } else { lo = mid + 1; }
    }
    return ans < S.nodes.length ? S.starts[ans] : S.total;
  }

  function rangeFor(s, e) {
    if (!(e > s)) { return null; }
    const a = locate(s, false);
    const b = locate(e, true);
    if (!a || !b) { return null; }
    const r = document.createRange();
    try {
      r.setStart(a.node, a.offset);
      r.setEnd(b.node, b.offset);
    } catch (err) { return null; }
    return r;
  }

  function textBetween(s, e) {
    return fullText().slice(Math.max(0, s), Math.max(0, e));
  }

  const scratch = () => (S.scratchRange || (S.scratchRange = document.createRange()));

  function charRect(node, k) {
    const r = scratch();
    const len = node.data.length;
    const lim = Math.min(len, k + 32);
    for (let i = Math.max(0, k); i < lim; i++) {
      r.setStart(node, i);
      r.setEnd(node, i + 1);
      const rs = r.getClientRects();
      for (let j = 0; j < rs.length; j++) {
        const q = rs[j];
        if (q.width > 0 || q.height > 0) { return q; }
      }
    }
    return null;
  }

  function nodeRects(node) {
    const r = scratch();
    r.selectNodeContents(node);
    return r.getClientRects();
  }

  function slotOf(docX) { return Math.floor(docX / S.W); }

  function pageOfRect(q) {
    if (S.paged) {
      const cx = (q.left + q.right) / 2 + window.scrollX;
      return S.dir * (slotOf(cx) - S.slot0);
    }
    const cy = (q.top + q.bottom) / 2 + window.scrollY;
    return Math.floor(cy / S.H);
  }

  function nonEmptyRects(list) {
    const out = [];
    for (let i = 0; i < list.length; i++) {
      const q = list[i];
      if (q.width > 0 || q.height > 0) { out.push(q); }
    }
    return out;
  }

  function compareNode(i) {
    const rs = nonEmptyRects(nodeRects(S.nodes[i]));
    if (!rs.length) { return null; }
    const first = rs[0], last = rs[rs.length - 1];
    if (S.paged) {
      if (pageOfRect(last) < S.page) { return -1; }
      if (pageOfRect(first) > S.page) { return 1; }
      return 0;
    }
    if (last.bottom <= 1) { return -1; }
    if (first.top >= S.H - 1) { return 1; }
    return 0;
  }

  function charBefore(q) {
    if (S.paged) { return pageOfRect(q) < S.page; }
    return q.bottom <= 1;
  }

  function firstVisibleOffset() {
    ensureIndex();
    const n = S.nodes.length;
    if (!n) { return 0; }
    let lo = 0, hi = n - 1, ans = -1, ansCmp = 0;
    while (lo <= hi) {
      const mid = (lo + hi) >> 1;
      let probe = mid, c = compareNode(mid), steps = 0;
      while (c === null && probe < hi && steps < 48) { probe++; steps++; c = compareNode(probe); }
      if (c === null) {
        if (steps >= 48) { lo = probe + 1; } else { hi = mid - 1; }
        continue;
      }
      if (c < 0) { lo = probe + 1; } else { ans = probe; ansCmp = c; hi = mid - 1; }
    }
    if (ans < 0) { return S.total; }
    if (ansCmp > 0) { return S.starts[ans]; }
    const node = S.nodes[ans];
    const len = node.data.length;
    let a = 0, b = len - 1, res = -1;
    while (a <= b) {
      const m = (a + b) >> 1;
      const q = charRect(node, m);
      if (!q) { b = m - 1; continue; }
      if (charBefore(q)) { a = m + 1; } else { res = m; b = m - 1; }
    }
    if (res < 0) { res = 0; }
    const data = node.data;
    while (res < len && /\s/.test(data[res])) { res++; }
    return S.starts[ans] + Math.min(res, len);
  }

  function rectForOffset(o) {
    const loc = locate(o, false);
    if (!loc) { return null; }
    let i = loc.index, k = loc.offset;
    for (let tries = 0; i < S.nodes.length && tries < 400; tries++, i++, k = 0) {
      const q = charRect(S.nodes[i], k);
      if (q) { return q; }
    }
    i = loc.index - 1;
    for (let tries = 0; i >= 0 && tries < 50; tries++, i--) {
      const node = S.nodes[i];
      const q = charRect(node, Math.max(0, node.data.length - 1));
      if (q) { return q; }
    }
    return null;
  }

  function pageForOffset(o) {
    const q = rectForOffset(o);
    if (!q) { return o >= S.total ? S.pages - 1 : 0; }
    return clamp(pageOfRect(q), 0, S.pages - 1);
  }

  function computeGeometry() {
    const c = S.cfg;
    S.W = Math.max(1, Math.round(window.innerWidth || document.documentElement.clientWidth || c.vw || 1));
    S.H = Math.max(1, Math.round(window.innerHeight || document.documentElement.clientHeight || c.vh || 1));
    S.paged = c.mode !== 'scroll';
    S.cols = (S.paged && c.twoColumns && S.W >= 900 && S.W > S.H) ? 2 : 1;
    const p = c.pad || { t: 24, r: 24, b: 24, l: 24 };
    const maxSide = Math.max(0, Math.floor(S.W / S.cols / 3));
    const maxTop = Math.max(0, Math.floor(S.H / 4));
    S.pad = { t: clamp(p.t, 0, maxTop), r: clamp(p.r, 0, maxSide), b: clamp(p.b, 0, maxTop), l: clamp(p.l, 0, maxSide) };
  }

  function layoutCSS() {
    const p = S.pad, W = S.W, H = S.H;
    const ch = Math.max(48, H - p.t - p.b);
    let css = '';
    if (S.paged) {
      const gap = p.l + p.r;
      css += 'html{margin:0!important;padding:0!important;height:' + H + 'px!important;min-height:0!important;max-height:none!important;width:auto!important;max-width:none!important;writing-mode:horizontal-tb!important;-webkit-writing-mode:horizontal-tb!important;overflow:visible!important;column-count:auto!important;}';
      css += 'body{margin:0!important;box-sizing:border-box!important;width:' + W + 'px!important;min-width:0!important;max-width:none!important;height:' + H + 'px!important;min-height:0!important;max-height:none!important;padding:' + p.t + 'px ' + p.r + 'px ' + p.b + 'px ' + p.l + 'px!important;-webkit-column-count:' + S.cols + '!important;column-count:' + S.cols + '!important;-webkit-column-width:auto!important;column-width:auto!important;-webkit-column-gap:' + gap + 'px!important;column-gap:' + gap + 'px!important;column-fill:auto!important;-webkit-column-rule:none!important;column-rule:none!important;overflow:visible!important;writing-mode:horizontal-tb!important;-webkit-writing-mode:horizontal-tb!important;position:relative!important;transform:none!important;float:none!important;display:block!important;}';
    } else {
      css += 'html{margin:0!important;padding:0!important;height:auto!important;min-height:0!important;width:auto!important;max-width:none!important;writing-mode:horizontal-tb!important;-webkit-writing-mode:horizontal-tb!important;column-count:auto!important;}';
      css += 'body{margin:0!important;box-sizing:border-box!important;width:auto!important;max-width:none!important;height:auto!important;max-height:none!important;min-height:' + H + 'px!important;padding:' + p.t + 'px ' + p.r + 'px ' + p.b + 'px ' + p.l + 'px!important;-webkit-column-count:auto!important;column-count:auto!important;column-width:auto!important;overflow:visible!important;position:relative!important;display:block!important;}';
    }
    css += 'img,video,canvas,object,embed,iframe,picture{max-width:100%!important;max-height:' + ch + 'px!important;box-sizing:border-box;-webkit-column-break-inside:avoid;break-inside:avoid;object-fit:contain;}';
    css += 'img{height:auto!important;}';
    css += 'svg{max-width:100%!important;max-height:' + ch + 'px!important;-webkit-column-break-inside:avoid;break-inside:avoid;}';
    css += 'pre{white-space:pre-wrap!important;overflow-wrap:break-word!important;word-wrap:break-word!important;}';
    css += 'table{max-width:100%!important;}';
    css += 'figure{max-width:100%!important;}';
    return css;
  }

  function setImportant(el, props) {
    if (!el || !el.style) { return; }
    for (const k of Object.keys(props)) { el.style.setProperty(k, String(props[k]), 'important'); }
  }

  function clearInline(el, names) {
    if (!el || !el.style) { return; }
    for (const k of names) { el.style.removeProperty(k); }
  }

  const INLINE_KEYS = ['margin', 'padding', 'box-sizing', 'width', 'min-width', 'max-width', 'height', 'min-height', 'max-height', 'column-count', '-webkit-column-count', 'column-gap', '-webkit-column-gap', 'column-width', 'column-fill', 'overflow', 'writing-mode', 'position', 'transform', 'float', 'display'];

  function applyInlineLayout() {
    const de = document.documentElement, body = document.body;
    const p = S.pad, W = S.W, H = S.H;
    clearInline(de, INLINE_KEYS);
    clearInline(body, INLINE_KEYS);
    if (S.paged) {
      const gap = p.l + p.r;
      setImportant(de, { 'margin': '0px', 'padding': '0px', 'height': H + 'px', 'min-height': '0px', 'max-height': 'none', 'writing-mode': 'horizontal-tb', 'column-count': 'auto', 'overflow': 'visible' });
      setImportant(body, { 'margin': '0px', 'box-sizing': 'border-box', 'width': W + 'px', 'min-width': '0px', 'max-width': 'none', 'height': H + 'px', 'min-height': '0px', 'max-height': 'none', 'padding': p.t + 'px ' + p.r + 'px ' + p.b + 'px ' + p.l + 'px', 'column-count': String(S.cols), '-webkit-column-count': String(S.cols), 'column-width': 'auto', 'column-gap': gap + 'px', '-webkit-column-gap': gap + 'px', 'column-fill': 'auto', 'overflow': 'visible', 'writing-mode': 'horizontal-tb', 'position': 'relative', 'transform': 'none', 'float': 'none', 'display': 'block' });
    } else {
      setImportant(de, { 'margin': '0px', 'padding': '0px', 'height': 'auto', 'min-height': '0px', 'writing-mode': 'horizontal-tb', 'column-count': 'auto' });
      setImportant(body, { 'margin': '0px', 'box-sizing': 'border-box', 'width': 'auto', 'max-width': 'none', 'height': 'auto', 'max-height': 'none', 'min-height': H + 'px', 'padding': p.t + 'px ' + p.r + 'px ' + p.b + 'px ' + p.l + 'px', 'column-count': 'auto', '-webkit-column-count': 'auto', 'column-width': 'auto', 'overflow': 'visible', 'position': 'relative', 'display': 'block' });
    }
  }

  function applyLayoutCSS() {
    styleSlot('layout').textContent = layoutCSS();
    applyInlineLayout();
  }

  function ensureExtent() {
    const de = document.documentElement;
    if (!de) { return; }
    let sp = S.spacer;
    if (!sp || !sp.isConnected) {
      sp = mk('div');
      sp.setAttribute('data-rb-ui', 'extent');
      sp.setAttribute('aria-hidden', 'true');
      de.appendChild(sp);
      S.spacer = sp;
    }
    if (!S.paged) {
      sp.style.cssText = 'display:none!important;';
      return;
    }
    const x = Math.max(0, S.pages * S.W - 1);
    const side = S.dir < 0 ? 'right:' + x + 'px!important;left:auto!important;' : 'left:' + x + 'px!important;right:auto!important;';
    sp.style.cssText = 'display:block!important;position:absolute!important;top:0!important;width:1px!important;height:1px!important;margin:0!important;padding:0!important;border:0!important;visibility:hidden!important;pointer-events:none!important;float:none!important;transform:none!important;' + side;
  }

  function whenStylesReady(cb) {
    let finished = false;
    const done = () => { if (!finished) { finished = true; cb(); } };
    const pending = Array.from(document.querySelectorAll('link')).filter((l) => /stylesheet/i.test(l.getAttribute('rel') || '') && !l.sheet && !l.disabled);
    if (!pending.length) { done(); return; }
    let left = pending.length;
    const one = () => { left--; if (left <= 0) { setTimeout(done, 0); } };
    for (const l of pending) {
      l.addEventListener('load', one, { once: true });
      l.addEventListener('error', one, { once: true });
    }
    window.addEventListener('load', () => setTimeout(done, 0), { once: true });
    setTimeout(done, 2500);
  }

  function measure() {
    if (!document.body) { S.pages = 1; return; }
    if (S.paged) {
      const sx = window.scrollX;
      const b = document.body.getBoundingClientRect();
      S.slot0 = slotOf((b.left + b.right) / 2 + sx);
      let endSlot = S.slot0;
      const consider = (q) => {
        if (!q || (q.width <= 0 && q.height <= 0)) { return; }
        const s = slotOf((q.left + q.right) / 2 + sx);
        if (S.dir * (s - endSlot) > 0) { endSlot = s; }
      };
      ensureIndex();
      for (let i = S.nodes.length - 1, scanned = 0; i >= 0 && scanned < 600; i--) {
        const nd = S.nodes[i];
        if (!/\S/.test(nd.data)) { continue; }
        scanned++;
        const rs = nonEmptyRects(nodeRects(nd));
        if (rs.length) { consider(rs[rs.length - 1]); break; }
      }
      const media = document.body.querySelectorAll('img, svg, video, audio, object, embed, iframe, hr, table, canvas, math, picture');
      for (let i = media.length - 1, c = 0; i >= 0 && c < 8; i--, c++) {
        const rs = media[i].getClientRects();
        if (rs.length) { consider(rs[rs.length - 1]); }
      }
      S.pages = clamp(S.dir * (endSlot - S.slot0) + 1, 1, 200000);
    } else {
      const de = document.scrollingElement || document.documentElement;
      S.pages = clamp(Math.ceil((de.scrollHeight - 2) / S.H), 1, 200000);
    }
    S.page = clamp(S.page, 0, S.pages - 1);
    ensureExtent();
  }

  function scrollToPage(p) {
    p = clamp(Math.round(p) || 0, 0, S.pages - 1);
    S.page = p;
    if (S.paged) {
      window.scrollTo((S.slot0 + S.dir * p) * S.W, 0);
    } else {
      window.scrollTo(0, p * S.H);
    }
  }

  function goText(o) {
    if (S.paged) {
      scrollToPage(pageForOffset(o));
      return;
    }
    const q = rectForOffset(o);
    if (!q) { window.scrollTo(0, 0); return; }
    window.scrollTo(0, Math.max(0, q.top + window.scrollY - S.pad.t));
  }

  function goFraction(f) {
    f = clamp(Number(f) || 0, 0, 1);
    ensureIndex();
    if (S.total > 0) { goText(Math.floor(f * S.total)); return; }
    if (S.paged) { scrollToPage(Math.round(f * (S.pages - 1))); return; }
    const de = document.scrollingElement || document.documentElement;
    window.scrollTo(0, f * Math.max(0, de.scrollHeight - S.H));
  }

  function findTarget(id) {
    if (!id) { return null; }
    let el = document.getElementById(id);
    if (!el) {
      const named = document.getElementsByName(id);
      if (named && named.length) { el = named[0]; }
    }
    if (!el) {
      try { el = document.querySelector('[id="' + CSS.escape(id) + '"]'); } catch (e) { el = null; }
    }
    return el;
  }

  function goFragment(id) {
    const el = findTarget(id);
    if (!el) { return null; }
    const off = offsetOf(el, 0);
    const rs = nonEmptyRects(el.getClientRects());
    let q = rs.length ? rs[0] : null;
    if (!q) {
      const raw = el.getClientRects();
      if (raw.length) { q = raw[0]; }
    }
    if (S.paged) {
      if (q) { scrollToPage(clamp(pageOfRect(q), 0, S.pages - 1)); }
      else { scrollToPage(pageForOffset(off)); }
    } else if (q) {
      window.scrollTo(0, Math.max(0, q.top + window.scrollY - S.pad.t));
    } else {
      goText(off);
    }
    return off;
  }

  function pin(o) {
    S.anchor = (typeof o === 'number' && isFinite(o) && o >= 0) ? Math.round(o) : null;
    S.anchorY = (S.anchor !== null && !S.paged) ? window.scrollY : null;
  }

  function state() {
    if (!S.paged) {
      const de = document.scrollingElement || document.documentElement;
      const sh = de.scrollHeight, y = window.scrollY;
      S.pages = clamp(Math.ceil((sh - 2) / S.H), 1, 200000);
      S.page = (y + S.H >= sh - 2) ? S.pages - 1 : clamp(Math.floor((y + 2) / S.H), 0, S.pages - 1);
    }
    let off = 0;
    try { off = firstVisibleOffset(); } catch (e) { off = 0; }
    S.lastOffset = off;
    return { ok: true, page: S.page, pages: S.pages, textOffset: off, total: S.total, rtl: S.dir < 0, cols: S.cols, w: S.W, h: S.H, paged: S.paged };
  }

  function applyDir() {
    const de = document.documentElement;
    const body = document.body;
    const c = S.cfg;
    if (c.dir === 'rtl' || c.dir === 'ltr') {
      de.setAttribute('dir', c.dir);
      if (body) { body.setAttribute('dir', c.dir); }
    } else if (S.origDir) {
      if (S.origDir.html === null) { de.removeAttribute('dir'); } else { de.setAttribute('dir', S.origDir.html); }
      if (body) {
        if (S.origDir.body === null) { body.removeAttribute('dir'); } else { body.setAttribute('dir', S.origDir.body); }
      }
    }
    const d = body ? getComputedStyle(body).direction : 'ltr';
    S.dir = d === 'rtl' ? -1 : 1;
  }

  function applyLang() {
    const de = document.documentElement;
    const l = S.cfg.lang;
    if (l && !de.getAttribute('lang') && !de.getAttributeNS(XMLNS, 'lang')) { de.setAttribute('lang', l); }
  }

  function markAlignment() {
    if (!document.body || S.aligned) { return; }
    S.aligned = true;
    const theme = styleSlot('theme');
    const sheet = theme.sheet;
    const wasDisabled = sheet ? sheet.disabled : false;
    if (sheet) { sheet.disabled = true; }
    try {
      const list = document.body.querySelectorAll('p, div, li, dd, dt, blockquote, figcaption, address, td, th, section, article');
      const lim = Math.min(list.length, 30000);
      const rtl = getComputedStyle(document.body).direction === 'rtl';
      for (let i = 0; i < lim; i++) {
        const el = list[i];
        const ta = getComputedStyle(el).textAlign;
        if (ta === 'center' || ta === '-webkit-center' || ta === 'right' || ta === '-webkit-right' || (ta === 'end' && !rtl) || (ta === 'left' && rtl)) {
          el.setAttribute('data-rb-keep', '');
        }
      }
    } catch (e) {
    } finally {
      if (sheet) { sheet.disabled = wasDisabled; }
    }
  }

  function prepareDocument() {
    const de = document.documentElement;
    S.origDir = { html: de.getAttribute('dir'), body: document.body ? document.body.getAttribute('dir') : null };
    applyLang();
    styleSlot('extra').textContent = S.cfg.extraCSS || '';
    styleSlot('theme').textContent = S.cfg.css || '';
    styleSlot('layout');
    applyDir();
  }

  function setHighlight(name, ranges, priority) {
    if (!HAS_HL) { return; }
    if (!ranges || !ranges.length) { CSS.highlights.delete(name); return; }
    try {
      const h = new Highlight(...ranges);
      h.priority = priority || 0;
      CSS.highlights.set(name, h);
    } catch (e) {}
  }

  function clearHighlight(name) { if (HAS_HL) { CSS.highlights.delete(name); } }

  function renderAnnotations() {
    const old = document.querySelectorAll('[data-rb-note]');
    for (let i = 0; i < old.length; i++) { old[i].remove(); }
    for (const name of S.annNames) { clearHighlight(name); }
    S.annNames = [];
    clearPen();
    ensureIndex();
    const groups = {};
    const notes = [];
    for (const a of S.anns) {
      const r = rangeFor(a.s, a.e);
      if (!r) { continue; }
      const style = a.st === 'ul' ? 'ul' : (a.st === 'st' ? 'st' : 'hl');
      const name = 'rb-' + style + '-' + a.c;
      (groups[name] || (groups[name] = [])).push(r);
      if (a.n) {
        const loc = locate(a.e, true);
        if (loc) { notes.push({ a, loc, off: a.e }); }
      }
    }
    for (const name of Object.keys(groups)) {
      setHighlight(name, groups[name], 1);
      S.annNames.push(name);
    }
    notes.sort((x, y) => y.off - x.off);
    let mutated = false;
    for (const item of notes) {
      const m = mk('span');
      m.setAttribute('data-rb-note', item.a.id);
      m.setAttribute('data-rb-ui', 'note');
      m.setAttribute('contenteditable', 'false');
      m.setAttribute('aria-hidden', 'true');
      if (item.a.hex) { m.style.setProperty('--rb-note', item.a.hex); }
      try {
        const r = document.createRange();
        r.setStart(item.loc.node, item.loc.offset);
        r.collapse(true);
        r.insertNode(m);
        mutated = true;
      } catch (e) {}
    }
    if (mutated) { S.valid = false; }
  }

  function annotationAt(x, y) {
    if (!S.anns.length) { return null; }
    const o = caretOffsetAt(x, y);
    if (o === null) { return null; }
    let best = null;
    for (const a of S.anns) {
      if (o < a.s - 1 || o > a.e + 1) { continue; }
      const r = rangeFor(a.s, a.e);
      if (!r) { continue; }
      const rs = nonEmptyRects(r.getClientRects());
      let hit = false;
      for (const q of rs) {
        if (x >= q.left - 4 && x <= q.right + 4 && y >= q.top - 4 && y <= q.bottom + 4) { hit = true; break; }
      }
      if (hit && (!best || (a.e - a.s) < best.len)) {
        best = { id: a.id, len: a.e - a.s, rect: unionRect(visibleRects(rs)) };
      }
    }
    return best ? { type: 'annotation', id: best.id, rect: best.rect } : null;
  }

  function visibleRects(list) {
    const out = [];
    for (let i = 0; i < list.length; i++) {
      const q = list[i];
      if (q.width <= 0 && q.height <= 0) { continue; }
      if (q.right < 0 || q.left > S.W || q.bottom < 0 || q.top > S.H) { continue; }
      out.push(q);
    }
    return out;
  }

  function unionRect(list) {
    if (!list || !list.length) { return null; }
    let l = Infinity, t = Infinity, r = -Infinity, b = -Infinity;
    for (const q of list) {
      l = Math.min(l, q.left); t = Math.min(t, q.top); r = Math.max(r, q.right); b = Math.max(b, q.bottom);
    }
    return { x: l, y: t, w: r - l, h: b - t };
  }

  function caretOffsetAt(x, y) {
    let node = null, offset = 0;
    if (document.caretRangeFromPoint) {
      const r = document.caretRangeFromPoint(x, y);
      if (r) { node = r.startContainer; offset = r.startOffset; }
    } else if (document.caretPositionFromPoint) {
      const p = document.caretPositionFromPoint(x, y);
      if (p) { node = p.offsetNode; offset = p.offset; }
    }
    if (!node || (node.nodeType !== 3 && node.nodeType !== 4)) { return null; }
    if (nodeIndex(node) < 0) { return null; }
    return offsetOf(node, offset);
  }

  function pointOnText(x, y, o) {
    const loc = locate(o, false);
    if (!loc) { return false; }
    const candidates = [loc.offset, loc.offset - 1];
    for (const k of candidates) {
      if (k < 0 || k >= loc.node.data.length) { continue; }
      const q = charRect(loc.node, k);
      if (q && x >= q.left - 14 && x <= q.right + 14 && y >= q.top - 10 && y <= q.bottom + 10) { return true; }
    }
    return false;
  }

  function wordAround(o) {
    const t = fullText();
    let s = clamp(o, 0, t.length), e = s;
    while (s > 0 && WORD.test(t[s - 1])) { s--; }
    while (e < t.length && WORD.test(t[e])) { e++; }
    return [s, e];
  }

  function snapRange(a, b) {
    const t = fullText();
    let s = Math.min(a, b), e = Math.max(a, b);
    s = clamp(s, 0, t.length);
    e = clamp(e, 0, t.length);
    while (s > 0 && WORD.test(t[s - 1])) { s--; }
    while (e < t.length && WORD.test(t[e])) { e++; }
    while (s < e && /\s/.test(t[s])) { s++; }
    while (e > s && /\s/.test(t[e - 1])) { e--; }
    return [s, e];
  }

  function rawHref(a) {
    return (a.getAttribute('href') || a.getAttributeNS(XLINK, 'href') || '').trim();
  }

  function closestLink(el) {
    for (let n = el; n && n.nodeType === 1; n = n.parentNode) {
      const ln = (n.localName || '').toLowerCase();
      if ((ln === 'a' || ln === 'area') && rawHref(n)) { return n; }
    }
    return null;
  }

  function isNoteRef(a) {
    const type = (a.getAttributeNS(EPUBNS, 'type') || a.getAttribute('epub:type') || '') + ' ' + (a.getAttribute('role') || '') + ' ' + (a.getAttribute('class') || '') + ' ' + (a.getAttribute('type') || '');
    if (/noteref|footnote|endnote|annoref|rearnote|doc-noteref|note-ref|fnref|footnote-ref/i.test(type)) { return true; }
    if (a.closest && a.closest('sup, sub')) { return true; }
    const txt = (a.textContent || '').trim();
    if (txt.length > 0 && txt.length <= 6 && /^[\[\(\{]?[\d*†‡§¶a-zA-Zа-я]{1,4}[\]\)\}]?$/.test(txt)) { return true; }
    return false;
  }

  function noteText(id) {
    const t = findTarget(id);
    if (!t) { return null; }
    const tln = (t.localName || '').toLowerCase();
    if (HEADING.test(tln) || tln === 'body' || tln === 'html') { return null; }
    let el = t;
    if (!NOTE_BLOCK.test(tln) || (el.textContent || '').trim().length < 2) {
      let p = el.parentElement;
      while (p && !NOTE_BLOCK.test((p.localName || '').toLowerCase()) && (p.localName || '').toLowerCase() !== 'body') { p = p.parentElement; }
      if (p && (p.localName || '').toLowerCase() !== 'body') { el = p; }
    }
    const eln = (el.localName || '').toLowerCase();
    if (eln === 'body' || HEADING.test(eln)) { return null; }
    let txt = '';
    try { txt = el.innerText || ''; } catch (e) { txt = ''; }
    if (!txt) { txt = el.textContent || ''; }
    txt = txt.replace(/[ \t ]+/g, ' ').replace(/\n\s*\n+/g, '\n\n').trim();
    if (!txt || txt.length > 2500) { return null; }
    if (el.querySelector && el.querySelector('h1, h2, h3, h4, h5, h6') && txt.length > 400) { return null; }
    return txt;
  }

  function linkInfo(a) {
    const raw = rawHref(a);
    let abs = raw;
    try { abs = new URL(raw, document.baseURI).href; } catch (e) {}
    const rs = nonEmptyRects(a.getClientRects());
    const rect = rectObj(rs.length ? rs[0] : a.getBoundingClientRect());
    const info = { href: abs, raw, rect, text: (a.textContent || '').trim().slice(0, 80), noteref: isNoteRef(a), sameDocument: false };
    try {
      const u = new URL(abs);
      const here = new URL(location.href);
      if (u.protocol === here.protocol && u.host === here.host && u.pathname === here.pathname && u.hash) {
        info.sameDocument = true;
        const id = decodeURIComponent(u.hash.slice(1));
        info.fragment = id;
        if (info.noteref) {
          const nt = noteText(id);
          if (nt) { info.note = nt; }
        }
      }
    } catch (e) {}
    return info;
  }

  function imageHref(im) {
    const h = im.getAttributeNS(XLINK, 'href') || im.getAttribute('href') || im.getAttribute('src') || '';
    try { return new URL(h, document.baseURI).href; } catch (e) { return h; }
  }

  function imageInfo(el) {
    let img = el.closest ? el.closest('img, image, svg, picture') : null;
    if (!img) { return null; }
    const ln = (img.localName || '').toLowerCase();
    let src = '';
    if (ln === 'picture') {
      const inner = img.querySelector('img');
      if (inner) { img = inner; src = inner.currentSrc || inner.src || ''; }
    } else if (ln === 'img') {
      src = img.currentSrc || img.src || '';
    } else if (ln === 'image') {
      src = imageHref(img);
      const owner = img.ownerSVGElement;
      if (owner) { img = owner; }
    } else if (ln === 'svg') {
      const inner = img.querySelector('image');
      if (inner) { src = imageHref(inner); }
    }
    const r = img.getBoundingClientRect();
    if (r.width < 28 || r.height < 28) { return null; }
    return { type: 'image', src, rect: rectObj(r), alt: (img.getAttribute && (img.getAttribute('alt') || img.getAttribute('title'))) || '' };
  }

  function selectionActive() {
    const s = document.getSelection();
    return !!(s && s.rangeCount && !s.isCollapsed && String(s).trim().length);
  }

  function hitTest(x, y) {
    if (selectionActive() || (S.selAtDown && Date.now() - S.downAt < 1500)) { return { type: 'ignore' }; }
    const el = document.elementFromPoint(x, y);
    if (el) {
      const a = closestLink(el);
      if (a) { return Object.assign({ type: 'link' }, linkInfo(a)); }
      const marker = el.closest ? el.closest('[data-rb-note]') : null;
      if (marker) { return { type: 'annotation', id: marker.getAttribute('data-rb-note'), rect: rectObj(marker.getBoundingClientRect()) }; }
      const img = imageInfo(el);
      if (img) { return img; }
    }
    const ann = annotationAt(x, y);
    if (ann) { return ann; }
    return { type: 'tap', x, y };
  }

  function onClick(e) {
    const target = e.target && e.target.nodeType === 1 ? e.target : (e.target ? e.target.parentElement : null);
    const a = target ? closestLink(target) : null;
    if (!a) { return; }
    e.preventDefault();
    e.stopPropagation();
    if (S.selAtDown && Date.now() - S.downAt < 1500) { return; }
    const info = linkInfo(a);
    info.type = 'link';
    post(info);
  }

  function onPointerDown(e) {
    if (e.pointerType === 'pen' && penIgnored()) { return; }
    S.selAtDown = selectionActive();
    S.downAt = Date.now();
    if (e.pointerType !== 'pen' || !penEnabled()) { return; }
    clearHover();
    S.pen = { id: e.pointerId, x: e.clientX, y: e.clientY, start: null, end: null, moved: false };
    const o = caretOffsetAt(e.clientX, e.clientY);
    if (o !== null && pointOnText(e.clientX, e.clientY, o)) { S.pen.start = o; S.pen.end = o; }
  }

  function onPointerMove(e) {
    if (e.pointerType !== 'pen' || penIgnored()) { return; }
    const pen = S.pen;
    if (!pen || e.pointerId !== pen.id) {
      if (!e.buttons) { hoverAt(e.clientX, e.clientY); }
      return;
    }
    if (!pen.moved && Math.hypot(e.clientX - pen.x, e.clientY - pen.y) < 7) { return; }
    pen.moved = true;
    e.preventDefault();
    const o = caretOffsetAt(e.clientX, e.clientY);
    if (o === null) { return; }
    if (pen.start === null) {
      if (!pointOnText(e.clientX, e.clientY, o)) { return; }
      pen.start = o;
    }
    pen.end = o;
    if (!S.penFrame) {
      S.penFrame = requestAnimationFrame(() => {
        S.penFrame = 0;
        if (!S.pen || S.pen.start === null) { return; }
        const [s, en] = snapRange(S.pen.start, S.pen.end);
        const r = rangeFor(s, en);
        setHighlight('rb-pen', r ? [r] : [], 2);
      });
    }
  }

  function onPointerUp(e) {
    if (e.pointerType !== 'pen' || penIgnored()) { return; }
    const pen = S.pen;
    if (!pen || e.pointerId !== pen.id) { return; }
    S.pen = null;
    if (S.penFrame) { cancelAnimationFrame(S.penFrame); S.penFrame = 0; }
    if (!pen.moved) {
      clearPen();
      const hit = hitTest(e.clientX, e.clientY);
      if (hit.type !== 'ignore') { hit.pen = true; post(hit); }
      return;
    }
    if (pen.start === null || pen.end === null) { clearPen(); return; }
    const [s, en] = snapRange(pen.start, pen.end);
    if (en <= s) { clearPen(); return; }
    const r = rangeFor(s, en);
    if (!r) { clearPen(); return; }
    setHighlight('rb-pen', [r], 2);
    clearTimeout(S.penClearTimer);
    S.penClearTimer = setTimeout(clearPen, 5000);
    post({ type: 'penHighlight', start: s, end: en, text: r.toString(), rect: unionRect(visibleRects(r.getClientRects())), x: e.clientX, y: e.clientY });
  }

  function onPointerCancel(e) {
    if (e.pointerType !== 'pen' || penIgnored()) { return; }
    if (S.pen && e.pointerId === S.pen.id) { S.pen = null; clearPen(); }
  }

  function clearPen() {
    clearTimeout(S.penClearTimer);
    clearHighlight('rb-pen');
  }

  function penEnabled() { return !!(S.cfg && S.cfg.pen && S.cfg.pen.highlight) && !penIgnored(); }

  function penIgnored() { return !!(S.cfg && S.cfg.pen && S.cfg.pen.ignore); }

  function hoverAt(x, y) {
    if (!S.cfg || !S.cfg.pen || !S.cfg.pen.hover || penIgnored()) { return; }
    const o = caretOffsetAt(x, y);
    if (o === null || !pointOnText(x, y, o)) { clearHover(); return; }
    const [s, e] = wordAround(o);
    const r = e > s ? rangeFor(s, e) : null;
    if (!r) { clearHover(); return; }
    setHighlight('rb-hover', [r], 1);
    clearTimeout(S.hoverTimer);
    S.hoverTimer = setTimeout(clearHover, 1400);
  }

  function clearHover() {
    clearTimeout(S.hoverTimer);
    clearHighlight('rb-hover');
  }

  function onTouchStart(e) {
    if (!penEnabled() && !penIgnored()) { return; }
    const t = e.changedTouches && e.changedTouches[0];
    if (t && t.touchType === 'stylus') { e.preventDefault(); }
  }

  function onSelectionChange() {
    const a = selectionActive();
    if (a !== S.selActive) {
      S.selActive = a;
      post({ type: 'selection', active: a });
    }
  }

  function onResize() {
    clearTimeout(S.resizeTimer);
    S.resizeTimer = setTimeout(() => {
      if (Math.round(window.innerWidth) !== S.W || Math.round(window.innerHeight) !== S.H) { relayout('resize'); }
    }, 70);
  }

  function installListeners() {
    if (S.listening) { return; }
    S.listening = true;
    document.addEventListener('click', onClick, true);
    document.addEventListener('pointerdown', onPointerDown, true);
    document.addEventListener('pointermove', onPointerMove, true);
    document.addEventListener('pointerup', onPointerUp, true);
    document.addEventListener('pointercancel', onPointerCancel, true);
    document.addEventListener('pointerleave', (e) => { if (e.pointerType === 'pen') { clearHover(); } }, true);
    document.addEventListener('touchstart', onTouchStart, { capture: true, passive: false });
    document.addEventListener('selectionchange', onSelectionChange);
    window.addEventListener('resize', onResize);
  }

  function queueRelayout(reason, delay) {
    clearTimeout(S.relayoutTimer);
    S.relayoutTimer = setTimeout(() => relayout(reason), delay);
  }

  function currentAnchor() {
    if (S.anchor !== null && !S.paged && S.anchorY !== null && Math.abs(window.scrollY - S.anchorY) > 2) {
      S.anchor = null;
      S.anchorY = null;
    }
    if (S.anchor !== null) { return S.anchor; }
    if (S.lastOffset !== null) { return S.lastOffset; }
    try { return firstVisibleOffset(); } catch (e) { return 0; }
  }

  function restoreAnchor(off) {
    S.anchor = off;
    goText(off);
    S.anchorY = S.paged ? null : window.scrollY;
  }

  function relayout(reason) {
    if (!S.ready) { return; }
    const off = currentAnchor();
    const before = S.pages + ':' + S.W + ':' + S.H;
    computeGeometry();
    applyLayoutCSS();
    measure();
    restoreAnchor(off);
    const st = state();
    st.changed = before !== (S.pages + ':' + S.W + ':' + S.H);
    st.type = 'layout';
    st.reason = reason;
    post(st);
  }

  function scheduleLateRelayouts() {
    if (document.readyState !== 'complete') {
      window.addEventListener('load', () => queueRelayout('load', 0), { once: true });
    }
    for (const l of Array.from(document.querySelectorAll('link'))) {
      if (!l.sheet) { l.addEventListener('load', () => queueRelayout('styles', 30), { once: true }); }
    }
    for (const img of Array.from(document.images || [])) {
      if (!img.complete) { img.addEventListener('load', () => queueRelayout('images', 120), { once: true }); }
    }
    if (document.fonts) {
      if (document.fonts.status !== 'loaded') { document.fonts.ready.then(() => queueRelayout('fonts', 0)); }
      if (document.fonts.addEventListener) { document.fonts.addEventListener('loadingdone', () => queueRelayout('fonts', 60)); }
    }
  }

  function afterPaint(cb) {
    let done = false;
    const run = () => { if (!done) { done = true; cb(); } };
    requestAnimationFrame(() => requestAnimationFrame(run));
    setTimeout(run, 300);
  }

  function fragmentOffsets(ids) {
    const out = {};
    for (const id of (ids || [])) {
      const el = findTarget(id);
      if (el) { out[id] = offsetOf(el, 0); }
    }
    return out;
  }

  function foldUnit(c) {
    let f = FOLD.get(c);
    if (f === undefined) {
      f = String.fromCharCode(c).normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase();
      FOLD.set(c, f);
    }
    return f;
  }

  function isSpaceUnit(c) {
    return c === 32 || c === 9 || c === 10 || c === 13 || c === 12 || c === 160 || c === 0x1680 || (c >= 0x2000 && c <= 0x200A) || c === 0x2028 || c === 0x2029 || c === 0x202F || c === 0x205F || c === 0x3000;
  }

  function isIgnorableUnit(c) {
    return c === 0xAD || c === 0x200B || c === 0x200C || c === 0x200D || c === 0x2060 || c === 0xFEFF;
  }

  function foldString(t, withMap) {
    const n = t.length;
    let out = new Uint16Array(n + 16);
    let map = withMap ? new Int32Array(n + 16) : null;
    let m = 0;
    let prevSpace = false;
    const push = (code, i) => {
      if (m >= out.length) {
        const grown = new Uint16Array(out.length * 2);
        grown.set(out);
        out = grown;
        if (map) { const gm = new Int32Array(map.length * 2); gm.set(map); map = gm; }
      }
      out[m] = code;
      if (map) { map[m] = i; }
      m++;
    };
    for (let i = 0; i < n; i++) {
      const c = t.charCodeAt(i);
      if (isIgnorableUnit(c)) { continue; }
      if (isSpaceUnit(c)) {
        if (!prevSpace) { push(32, i); prevSpace = true; }
        continue;
      }
      prevSpace = false;
      if (c < 128) {
        push(c >= 65 && c <= 90 ? c + 32 : c, i);
        continue;
      }
      const f = foldUnit(c);
      for (let k = 0; k < f.length; k++) { push(f.charCodeAt(k), i); }
    }
    let s = '';
    const CH = 8192;
    for (let i = 0; i < m; i += CH) {
      s += String.fromCharCode.apply(null, out.subarray(i, Math.min(m, i + CH)));
    }
    return { s, map: map ? map.subarray(0, m) : null };
  }

  function folded() {
    if (!S.folded || S.folded.len !== fullText().length) {
      const f = foldString(fullText(), true);
      f.len = fullText().length;
      S.folded = f;
    }
    return S.folded;
  }

  function findMatches(query, limit) {
    const q = foldString(String(query || ''), false).s.trim();
    if (!q) { return []; }
    const F = folded();
    const res = [];
    let from = 0;
    while (res.length < (limit || 5000)) {
      const i = F.s.indexOf(q, from);
      if (i < 0) { break; }
      const s = F.map[i];
      const e = F.map[i + q.length - 1] + 1;
      res.push([s, e]);
      from = i + Math.max(1, q.length);
    }
    return res;
  }

  function nearestMatch(ms, approx) {
    let best = 0, bd = Infinity;
    for (let i = 0; i < ms.length; i++) {
      const d = Math.abs(ms[i][0] - approx);
      if (d < bd) { bd = d; best = i; }
    }
    return best;
  }

  function renderSearch(ms, cur) {
    const all = [];
    const lim = Math.min(ms.length, 1500);
    for (let i = 0; i < lim; i++) {
      if (i === cur) { continue; }
      const r = rangeFor(ms[i][0], ms[i][1]);
      if (r) { all.push(r); }
    }
    setHighlight('rb-search', all, 3);
    if (cur >= 0 && cur < ms.length) {
      const r = rangeFor(ms[cur][0], ms[cur][1]);
      setHighlight('rb-search-cur', r ? [r] : [], 4);
    } else {
      clearHighlight('rb-search-cur');
    }
  }

  function doSearch(query, matchIndex, approx, navigate) {
    S.search = { query, cur: -1 };
    const ms = findMatches(query, 5000);
    if (!ms.length) {
      clearHighlight('rb-search');
      clearHighlight('rb-search-cur');
      return -1;
    }
    let k = (matchIndex >= 0 && matchIndex < ms.length) ? matchIndex : nearestMatch(ms, approx >= 0 ? approx : 0);
    if (approx >= 0) {
      const near = nearestMatch(ms, approx);
      if (Math.abs(ms[near][0] - approx) + 200 < Math.abs(ms[k][0] - approx)) { k = near; }
    }
    S.search.cur = k;
    renderSearch(ms, k);
    if (navigate) {
      if (S.paged) {
        scrollToPage(pageForOffset(ms[k][0]));
      } else {
        const q = rectForOffset(ms[k][0]);
        if (q) { window.scrollTo(0, Math.max(0, q.top + window.scrollY - S.H * 0.35)); }
      }
    }
    return ms[k][0];
  }

  function verifyRange(s, e, text) {
    const t = fullText();
    if (!text) { return [s, e]; }
    const norm = (x) => foldString(x, false).s.trim();
    const want = norm(text);
    if (!want) { return [s, e]; }
    if (norm(t.slice(s, e)) === want) { return [s, e]; }
    const ms = findMatches(text, 2000);
    if (!ms.length) { return [s, e]; }
    const k = nearestMatch(ms, s);
    return ms[k];
  }

  function doSpeak(s, e, text, move) {
    const [a, b] = verifyRange(s, e, text);
    const r = rangeFor(a, b);
    if (!r) { clearHighlight('rb-speech'); return null; }
    setHighlight('rb-speech', [r], 3);
    if (S.paged) {
      const p = pageForOffset(a);
      const pe = pageForOffset(Math.max(a, b - 1));
      if (S.page < p || S.page > pe) {
        S.anchor = null;
        if (move) { scrollToPage(p); return null; }
        return { page: p };
      }
      return null;
    }
    const q = rectForOffset(a);
    if (q && (q.top < S.pad.t || q.bottom > S.H - S.pad.b)) {
      const de = document.scrollingElement || document.documentElement;
      const y = clamp(q.top + window.scrollY - S.H * 0.3, 0, Math.max(0, de.scrollHeight - S.H));
      S.anchor = null;
      if (move) { window.scrollTo(0, y); return null; }
      return { y };
    }
    return null;
  }

  function flash(s, e) {
    const r = rangeFor(s, e);
    if (!r) { return false; }
    clearTimeout(S.flashTimer);
    let n = 0;
    const tick = () => {
      if (n % 2 === 0) { setHighlight('rb-flash', [r], 5); } else { clearHighlight('rb-flash'); }
      n++;
      if (n < 6) { S.flashTimer = setTimeout(tick, 240); } else { clearHighlight('rb-flash'); }
    };
    tick();
    return true;
  }

  function applyTarget(t) {
    S.anchor = null;
    S.anchorY = null;
    if (!t) { scrollToPage(0); return true; }
    switch (t.kind) {
      case 'end':
        scrollToPage(S.pages - 1);
        if (!S.paged) {
          const de = document.scrollingElement || document.documentElement;
          window.scrollTo(0, Math.max(0, de.scrollHeight - S.H));
        }
        return true;
      case 'text':
        goText(t.value);
        pin(t.value);
        return true;
      case 'fraction': {
        goFraction(t.value);
        ensureIndex();
        if (S.total > 0) { pin(Math.floor(clamp(Number(t.value) || 0, 0, 1) * S.total)); }
        return true;
      }
      case 'page': scrollToPage(t.value); return true;
      case 'fragment': {
        const off = goFragment(t.value);
        if (off === null) { scrollToPage(0); return false; }
        pin(off);
        return true;
      }
      case 'search': {
        const off = doSearch(t.query, t.match, t.value, true);
        if (off < 0) {
          const fallback = t.value >= 0 ? t.value : 0;
          goText(fallback);
          pin(fallback);
          return false;
        }
        pin(off);
        return true;
      }
      case 'speech':
        goText(t.start);
        doSpeak(t.start, t.end, t.text, true);
        pin(t.start);
        return true;
      case 'flash':
        goText(t.start);
        flash(t.start, t.end);
        pin(t.start);
        return true;
      default:
        scrollToPage(0);
        return true;
    }
  }

  function readyState(extra) {
    const st = state();
    st.type = 'ready';
    st.toc = fragmentOffsets(S.cfg.tocIds);
    return Object.assign(st, extra || {});
  }

  function bootMeasure() {
    const finish = () => {
      if (S.done) { return; }
      S.done = true;
      try {
        markAlignment();
        applyDir();
        computeGeometry();
        applyLayoutCSS();
        buildIndex();
        measure();
        post({ type: 'measured', chapter: S.cfg.chapter, pages: S.pages, key: S.cfg.key, total: S.total });
      } catch (e) {
        post({ type: 'measured', chapter: S.cfg.chapter, pages: 0, key: S.cfg.key, total: 0 });
      }
    };
    computeGeometry();
    applyLayoutCSS();
    const waits = [new Promise((res) => whenStylesReady(res))];
    if (document.readyState !== 'complete') { waits.push(new Promise((res) => window.addEventListener('load', res, { once: true }))); }
    if (document.fonts && document.fonts.ready) { waits.push(document.fonts.ready); }
    Promise.all(waits).then(finish, finish);
    setTimeout(finish, 5000);
  }

  const RB = {
    boot(cfg) {
      S.cfg = cfg || {};
      S.gen = S.cfg.gen || 0;
      S.measureOnly = !!S.cfg.measureOnly;
      try {
        const broken = !document.body || document.getElementsByTagName('parsererror').length > 0;
        if (broken && !S.cfg.htmlFallback) { post({ type: 'parseError' }); return; }
        if (!document.body) {
          S.ready = true;
          post({ type: S.measureOnly ? 'measured' : 'ready', chapter: S.cfg.chapter, pages: 1, page: 0, textOffset: 0, total: 0, ok: true, key: S.cfg.key, toc: {} });
          return;
        }
        prepareDocument();
        if (S.measureOnly) { bootMeasure(); return; }
        installListeners();
        computeGeometry();
        applyLayoutCSS();
        whenStylesReady(() => {
          try {
            markAlignment();
            applyDir();
            computeGeometry();
            applyLayoutCSS();
            buildIndex();
            measure();
            S.anns = S.cfg.annotations || [];
            renderAnnotations();
            if (S.cfg.search && (!S.cfg.target || S.cfg.target.kind !== 'search')) { doSearch(S.cfg.search, -1, -1, false); }
            applyTarget(S.cfg.target);
            S.ready = true;
            const first = readyState();
            afterPaint(() => {
              let st = first;
              try { st = readyState(); } catch (e) {}
              post(st);
            });
            scheduleLateRelayouts();
          } catch (e) {
            post({ type: 'error', message: String((e && e.stack) || e) });
            S.ready = true;
            try { post(readyState()); } catch (e2) { post({ type: 'ready', page: 0, pages: 1, textOffset: 0, total: 0, ok: true, toc: {} }); }
          }
        });
      } catch (e) {
        post({ type: 'error', message: String((e && e.stack) || e) });
        S.ready = true;
        try { post(readyState()); } catch (e2) { post({ type: 'ready', page: 0, pages: 1, textOffset: 0, total: 0, ok: true, toc: {} }); }
      }
    },
    update(c) {
      c = c || {};
      if (!S.ready) { Object.assign(S.cfg, c); return { ok: false }; }
      const off = currentAnchor();
      Object.assign(S.cfg, c);
      if ('extraCSS' in c) { styleSlot('extra').textContent = c.extraCSS || ''; }
      if ('css' in c) { styleSlot('theme').textContent = c.css || ''; }
      if ('dir' in c) { applyDir(); }
      if ('lang' in c) { applyLang(); }
      if (!penEnabled()) { clearPen(); }
      if (!S.cfg.pen || !S.cfg.pen.hover || penIgnored()) { clearHover(); }
      computeGeometry();
      applyLayoutCSS();
      measure();
      restoreAnchor(off);
      const st = state();
      st.type = 'layout';
      return st;
    },
    relayout() {
      if (!S.ready) { return { ok: false }; }
      const off = currentAnchor();
      computeGeometry();
      applyLayoutCSS();
      measure();
      restoreAnchor(off);
      return state();
    },
    state() { return S.ready ? state() : { ok: false }; },
    syncScroll() {
      if (!S.ready) { return { ok: false }; }
      if (!S.paged && S.anchorY !== null && Math.abs(window.scrollY - S.anchorY) > 2) {
        S.anchor = null;
        S.anchorY = null;
      }
      return state();
    },
    goToPage(p) { S.anchor = null; scrollToPage(p); return state(); },
    setPage(p) { S.anchor = null; scrollToPage(p); return state(); },
    goToText(o) { applyTarget({ kind: 'text', value: o }); return state(); },
    goToFraction(f) { applyTarget({ kind: 'fraction', value: f }); return state(); },
    goToFragment(id) { const found = applyTarget({ kind: 'fragment', value: id }); const st = state(); st.found = found; return st; },
    goToEnd() { applyTarget({ kind: 'end' }); return state(); },
    tapAt(x, y) { try { return hitTest(x, y); } catch (e) { return { type: 'tap', x, y }; } },
    selectionInfo() {
      const sel = document.getSelection();
      if (!sel || !sel.rangeCount || sel.isCollapsed) { return { ok: false }; }
      const r = sel.getRangeAt(0);
      const s = offsetOf(r.startContainer, r.startOffset);
      const e = offsetOf(r.endContainer, r.endOffset);
      const rects = visibleRects(r.getClientRects());
      return { ok: true, start: Math.min(s, e), end: Math.max(s, e), text: String(sel), rect: unionRect(rects), rects: rects.map(rectObj) };
    },
    clearSelection() { const s = document.getSelection(); if (s) { s.removeAllRanges(); } return { ok: true }; },
    setAnnotations(list) { S.anns = list || []; renderAnnotations(); return { ok: true }; },
    flash(s, e) { return { ok: flash(s, e) }; },
    revealText(s, e) { applyTarget({ kind: 'flash', start: s, end: e }); return state(); },
    search(q, m, approx) { const found = applyTarget({ kind: 'search', query: q, match: m, value: approx }); const st = state(); st.found = found; return st; },
    highlightSearch(q) { doSearch(q, -1, -1, false); return { ok: true }; },
    clearSearch() { S.search = null; clearHighlight('rb-search'); clearHighlight('rb-search-cur'); return { ok: true }; },
    speak(s, e, text, move) {
      const want = doSpeak(s, e, text, move !== false);
      const st = state();
      if (want && typeof want.page === 'number') { st.targetPage = want.page; }
      if (want && typeof want.y === 'number') { st.targetY = want.y; }
      return st;
    },
    clearSpeech() { clearHighlight('rb-speech'); return { ok: true }; },
    text() { return { ok: true, text: fullText() }; },
    clearPen() { clearPen(); return { ok: true }; },
    noteText(id) { const t = noteText(id); return { ok: !!t, text: t || '' }; },
    fragmentOffset(id) { const el = findTarget(id); return { ok: !!el, offset: el ? offsetOf(el, 0) : 0 }; }
  };

  Object.defineProperty(window, 'RB', { value: RB, configurable: false, writable: false });
})();
"""#
}
