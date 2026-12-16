// mate-draw-native.js: the small browser-like world the drawing engine runs in inside the app's private global G.
// It gives the engine timers on the host clock, a minimal element model whose changes are recorded as paint ops
// (drained by mate-host.js and applied to the real SVG), and the mateCanvas API the host calls.
(function (G) {
  'use strict';
  const host = G.__host || {};
  const call = (name, ...a) => { try { return typeof host[name] === 'function' ? host[name](...a) : undefined; } catch (e) { return undefined; } };
  const hostNow = () => { const t = call('now'); return typeof t === 'number' && Number.isFinite(t) ? t : Date.now() / 1000; };
  const log = s => call('log', String(s));
  G.window = G; G.self = G;
  G.performance = { now: () => hostNow() * 1000 };
  G.console = G.console || { log: s => log(s), warn: s => log(s), error: s => log(s), info: s => log(s) };

  // ---------------------------------------------------------------- timers on the host clock
  const timers = new Map();
  let timerIds = 0;
  function addTimer(fn, ms, args, repeat) {
    const id = ++timerIds;
    timers.set(id, { fn, ms: Math.max(0, +ms || 0), args, repeat });
    call('schedule', id, Math.max(0, +ms || 0) / 1000);
    return id;
  }
  G.setTimeout = (fn, ms, ...args) => addTimer(fn, ms, args, false);
  G.setInterval = (fn, ms, ...args) => addTimer(fn, ms, args, true);
  G.clearTimeout = G.clearInterval = id => { if (timers.delete(id)) call('cancel', id); };
  G.__fireTimer = id => {
    const t = timers.get(id);
    if (!t) return;
    if (t.repeat) call('schedule', id, t.ms / 1000); else timers.delete(id);
    try { if (typeof t.fn === 'function') t.fn(...(t.args || [])); } catch (e) { log('timer ' + id + ' threw: ' + (e && e.message || e)); }
  };

  // ---------------------------------------------------------------- the element model and its paint record
  let nodes = 0, queue = [], queued = new Set();
  const ANIM = /^(\w+)\s+([\d.]+)s\s+cubic-bezier\(([^)]*)\)\s+(-?[\d.]+)s/;
  const layerOf = e => (e && e.attrs && e.attrs.has('data-layer') ? e.attrs.get('data-layer') : null);
  function unitOf(e) {
    while (e && e.parentNode) { if (layerOf(e.parentNode)) return e; e = e.parentNode; }
    return null;
  }
  function dirty(e) {
    const u = unitOf(e);
    if (!u || queued.has(u)) return;
    queued.add(u); queue.push({ set: u });
  }
  const shipped = e => { const u = unitOf(e); return !!(u && u.shipped && e.shipped); };
  class Style {
    constructor(el) { Object.defineProperty(this, '_el', { value: el }); Object.defineProperty(this, '_v', { value: {} }); }
    _set(k, v) {
      const el = this._el; v = v == null ? '' : String(v);
      if (k === 'animation') {
        if (v === 'none') { el.anim = null; if (shipped(el)) queue.push({ op: 'stop', n: el.n }); return; }
        const m = ANIM.exec(v);
        el.anim = m ? { name: m[1], dur: +m[2], delay: +m[4], fn: m[3].split(',').map(Number), at: hostNow() } : null;
        if (el.parentNode) dirty(el);
        return;
      }
      this._v[k] = v;
      if (shipped(el) && (k === 'opacity' || k === 'strokeDashoffset')) { queue.push({ op: 'prop', key: k === 'opacity' ? 'opacity' : 'dash', value: v === '' ? 1 : +v, n: el.n }); return; }
      if (el.parentNode) dirty(el);
    }
  }
  for (const k of ['opacity', 'animation', 'strokeDashoffset', 'transform', 'background', 'filter', 'display', 'visibility', 'transformOrigin', 'transformBox', 'fill', 'stroke'])
    Object.defineProperty(Style.prototype, k, { get() { return k === 'animation' ? '' : (this._v[k] || ''); }, set(v) { this._set(k, v); } });
  class El {
    constructor(tag) { this.n = ++nodes; this.tagName = tag; this.nodeName = tag; this.attrs = new Map(); this.childNodes = []; this.parentNode = null; this.style = new Style(this); this._text = ''; this.dataset = {}; this.ownerDocument = G.document; }
    get children() { return this.childNodes; }
    get firstChild() { return this.childNodes[0] || null; }
    get lastChild() { return this.childNodes[this.childNodes.length - 1] || null; }
    get nextSibling() { const p = this.parentNode; return p ? p.childNodes[p.childNodes.indexOf(this) + 1] || null : null; }
    get id() { return this.attrs.get('id') || ''; }
    setAttribute(k, v) {
      v = String(v);
      this.attrs.set(k, v);
      if (k === 'transform' && shipped(this)) { queue.push({ op: 'prop', key: 'transform', value: v, n: this.n }); return; }
      if (this.parentNode) dirty(this);
    }
    getAttribute(k) { return this.attrs.has(k) ? this.attrs.get(k) : null; }
    hasAttribute(k) { return this.attrs.has(k); }
    removeAttribute(k) { if (this.attrs.delete(k) && this.parentNode) dirty(this); }
    _detach() {
      const p = this.parentNode;
      if (!p) return;
      const wasUnit = !!layerOf(p);
      p.childNodes.splice(p.childNodes.indexOf(this), 1);
      this.parentNode = null;
      if (wasUnit) {
        if (queued.has(this)) { queued.delete(this); queue = queue.filter(q => q.set !== this); }
        if (this.shipped) { queue.push({ op: 'remove', n: this.n }); unship(this); }
      } else dirty(p);
    }
    insertBefore(c, ref) {
      if (c.wrapFor === undefined && ref && ref.shipped && !c.shipped && !c.childNodes.length && c.tagName === 'g') c.wrapFor = ref;
      c._detach();
      const i = ref ? this.childNodes.indexOf(ref) : -1;
      if (i < 0) this.childNodes.push(c); else this.childNodes.splice(i, 0, c);
      c.parentNode = this;
      if (c.wrapFor) return c;
      if (layerOf(this)) dirty(c); else dirty(this);
      return c;
    }
    appendChild(c) {
      if (this.wrapFor && this.wrapFor === c) {
        const p = this.parentNode, i = p.childNodes.indexOf(c);
        if (i >= 0) p.childNodes.splice(i, 1);
        this.childNodes.push(c); c.parentNode = this; this.wrapFor = null; this.shipped = true;
        queue.push({ op: 'wrap', g: this.n, child: c.n });
        return c;
      }
      return this.insertBefore(c, null);
    }
    append(...cs) { cs.forEach(c => this.appendChild(c)); }
    removeChild(c) { c._detach(); return c; }
    remove() { this._detach(); }
    replaceWith(x) { const p = this.parentNode; if (!p) return; p.insertBefore(x, this); this._detach(); }
    get textContent() { return this._text + this.childNodes.map(c => c.textContent).join(''); }
    set textContent(v) { for (const c of this.childNodes.slice()) c.parentNode = null; this.childNodes = []; this._text = String(v == null ? '' : v); if (this.parentNode) dirty(this); }
    set innerHTML(html) {
      this.textContent = '';
      const stack = [this], re = /<(\/?)([\w:-]+)([^>]*?)(\/?)>|([^<]+)/g;
      let m;
      while ((m = re.exec(String(html)))) {
        const top = stack[stack.length - 1];
        if (m[5]) { if (m[5].trim()) top._text += m[5]; continue; }
        if (m[1]) { if (stack.length > 1) stack.pop(); continue; }
        const e = G.document.createElementNS('http://www.w3.org/2000/svg', m[2]);
        m[3].replace(/([\w:-]+)\s*=\s*"([^"]*)"/g, (_, k, v) => { e.attrs.set(k, v); return ''; });
        top.appendChild(e);
        if (!m[4]) stack.push(e);
      }
    }
    _all() { return this.childNodes.flatMap(c => [c, ...c._all()]); }
    querySelectorAll(sel) {
      sel = String(sel).trim();
      const id = /^#(.+)$/.exec(sel), attr = /^(\w+)?\[([\w-]+)(?:="([^"]*)")?\]$/.exec(sel);
      return this._all().filter(e => id ? e.attrs.get('id') === id[1] : attr ? (!attr[1] || e.tagName === attr[1]) && e.attrs.has(attr[2]) && (attr[3] == null || e.attrs.get(attr[2]) === attr[3]) : e.tagName === sel);
    }
    querySelector(sel) { return this.querySelectorAll(sel)[0] || null; }
    getBBox() {
      const a = k => +this.attrs.get(k) || 0, t = this.tagName;
      if (t === 'rect' || t === 'image' || t === 'window' || t === 'photo' || t === 'scene3d') return { x: a('x'), y: a('y'), width: a('width'), height: a('height') };
      if (t === 'circle') return { x: a('cx') - a('r'), y: a('cy') - a('r'), width: 2 * a('r'), height: 2 * a('r') };
      if (t === 'path') { const b = call('pathBox', this.attrs.get('d') || ''); if (Array.isArray(b)) return { x: b[0], y: b[1], width: b[2], height: b[3] }; }
      if (t === 'text') {
        const json = JSON.stringify(textOf(this)), b = call('textBox', json);
        if (Array.isArray(b)) return { x: b[0], y: b[1], width: b[2], height: b[3] };
      }
      return { x: 0, y: 0, width: 0, height: 0 };
    }
    getTotalLength() { const v = call('pathLength', this.attrs.get('d') || ''); return typeof v === 'number' ? v : 0; }
    getPointAtLength(l) { const p = call('pathPoint', this.attrs.get('d') || '', l); return Array.isArray(p) ? { x: p[0], y: p[1] } : { x: 0, y: 0 }; }
    addEventListener() {} removeEventListener() {}
    getAnimations() { return []; }
  }
  function unship(e) { e.shipped = false; for (const c of e.childNodes) unship(c); }
  function textOf(e) {
    const a = k => e.attrs.get(k);
    const spans = e.childNodes.filter(c => c.tagName === 'tspan');
    const lines = spans.length ? spans.map(s => ({ x: s.attrs.has('x') ? +s.attrs.get('x') : null, dy: +(s.attrs.get('dy') || 0), text: s.textContent })) : [{ x: +a('x') || 0, dy: 0, text: e._text }];
    return { family: a('font-family') || '', size: +a('font-size') || 16, weight: a('font-weight') || 400, anchor: a('text-anchor') || 'start', baseline: a('dominant-baseline') || null, x: +a('x') || 0, y: +a('y') || 0, lines };
  }
  function serial(e, k) {
    e.shipped = true;
    const node = { n: e.n, tag: e.tagName, a: Object.fromEntries(e.attrs) };
    if (k != null) node.k = k;
    const st = {};
    for (const key of Object.keys(e.style._v)) if (e.style._v[key] !== '') st[key] = e.style._v[key];
    if (Object.keys(st).length) node.st = st;
    if (e.anim) node.anim = e.anim;
    if (e.tagName === 'text') { node.text = textOf(e); for (const c of e.childNodes) c.shipped = true; }
    else if (e.childNodes.length) node.ch = e.childNodes.map(c => serial(c));
    return node;
  }
  G.__drainRender = () => {
    if (!queue.length) return '';
    const out = [];
    for (const q of queue) {
      if (q.op) { out.push(q); continue; }
      const u = q.set;
      queued.delete(u);
      const layer = u.parentNode && layerOf(u.parentNode);
      if (!layer) continue;
      const sib = u.parentNode.childNodes, i = sib.indexOf(u);
      let before = null;
      for (let j = i + 1; j < sib.length; j++) if (sib[j].shipped) { before = sib[j].n; break; }
      const k = u.attrs.has('data-k') && /^\d+$/.test(u.attrs.get('data-k')) ? +u.attrs.get('data-k') : undefined;
      out.push({ op: 'set', group: layer, before, node: serial(u, k) });
    }
    queue = []; queued = new Set();
    return out.length ? JSON.stringify(out) : '';
  };
  G.document = {
    createElementNS: (ns, tag) => new El(String(tag)),
    createElement: tag => new El(String(tag)),
    createTextNode: t => { const e = new El('#text'); e._text = String(t); return e; },
  };
  G.document.body = new El('body');
  G.document.documentElement = G.document.body;

  // ---------------------------------------------------------------- shared globals backed by the host
  G.__mateInk = '#3380FF';
  G.__canvasUnitPoints = 1;
  G.__inkFor = (...a) => call('inkFor', ...a);
  G.__busyFor = (...a) => call('busyFor', ...a);
  G.__lumFor = (...a) => call('lumFor', ...a);
  G.__figuresFloat = () => { const v = call('figuresFloat'); return v === undefined ? true : !!v; };
  G.__shape3d = (kind, recipe) => call('shape3d', kind, recipe);
  G.__hostDrawsPointers = G.__hostDrawsButtons = G.__hostDrawsWindows = G.__hostDrawsMarquee = true;
  G.__mateInTick3d = false;
  G.__mateMotion = spec => {
    const items = [];
    for (const it of spec.items || []) {
      if (!it || !it.el || !it.el.n) continue;
      const e = it.el;
      if (it.key === 'opacity') e.style._v.opacity = String(it.to);
      else if (it.key === 'transform') e.attrs.set('transform', `matrix(${it.to[0]} 0 0 ${it.to[0]} ${it.to[1]} ${it.to[2]})`);
      else if (it.key === 'dash') e.style._v.strokeDashoffset = String(it.to);
      if (shipped(e)) items.push({ key: it.key, from: it.from, to: it.to, n: e.n });
    }
    if (items.length) queue.push({ op: 'motion', begin: +spec.begin || hostNow(), dur: Math.max(0.001, +spec.dur || 0.3), fn: spec.fn || [0.3, 0.1, 0.3, 1], items });
  };

  // ---------------------------------------------------------------- mateCanvas
  const clock = { now: hostNow, set: (fn, s) => G.setTimeout(fn, s * 1000), clear: id => G.clearTimeout(id) };
  let pieces = '', d = null, root = null, W = 0, H = 0, subtitles = false, turnFirstMark = 0, firstLine = 0;
  let analysis = null, analysisKey = '', turnError = null, turnWarnings = [];
  const json = v => JSON.stringify(v);
  const MD = () => G.MateDraw;
  function fresh(o, paced) {
    if (d) d.clear();
    queue = []; queued = new Set();
    W = +o.w || 800; H = +o.h || 600;
    const ink = typeof o.ink === 'string' && /^#[0-9a-f]{6}$/i.test(o.ink.trim()) ? o.ink.trim().toUpperCase() : '#3380FF';
    G.__mateInk = ink;
    G.__canvasUnitPoints = (+o.width || W) / W;
    root = new El('stage');
    turnFirstMark = 0; firstLine = 0; analysis = null; analysisKey = ''; turnError = null; turnWarnings = [];
    d = MD().live({ w: W, h: H, surface: 'none' }, root, {
      clock, pace: paced ? 'speech' : 'speech', prefix: pieces + '\n', width: o.width,
      onSound: (i, s) => call('markSound', i, s),
      onButton: (i, s) => call('buttonReady', i, s),
      onLineDrawn: k => call('markDrawn', k),
    });
    return true;
  }
  function analyse() {
    const marks = d.marks, says = d.says;
    const key = `${marks.length}/${says.length}/${d.error ? 1 : 0}/${turnError}`;
    if (analysis && key === analysisKey) return analysis;
    analysisKey = key;
    const M = MD(), actions = [];
    let inked = 0, free = 0, card = false;
    const pointing = new Set(), cards = new Set();
    const cardBoxes = marks.map((m, i) => (!d.gone(i) && (m.do === 'window' || m.role === 'paper' || m.do === 'stage3d' || m.role === 'photo') ? M.markBox(m) : null)).filter(Boolean);
    const onCard = M.onCardTest(cardBoxes);
    marks.forEach((m, i) => {
      if (m.do === 'edit') return;
      const signal = M.isSignal(m), b = M.markBox(m), line = d.owner(i);
      if (!signal) inked++;
      if (d.gone(i)) return;
      const isCard = M.isCardMark(m);
      if (isCard && !m.sourcePlate && !(m.do === 'image' && /^favicon:/i.test(m.query || ''))) card = true;
      if (!isCard && !signal && !M.pointsAtScreen(m) && m.do !== 'text' && m.do !== 'highlight' && !M.FUNCTION_ROLES.has(m.role)) free++;
      if (line != null && line >= 0) {
        if (isCard || (b && onCard(b))) cards.add(line);
        else if (M.pointsAtScreen(m)) pointing.add(line);
      }
      if (i < turnFirstMark) return;
      const c = m.at ? m.at : b ? [b[0] + b[2] / 2, b[1] + b[3] / 2] : [0, 0];
      const base = { x: c[0], y: c[1], r: m.ring || m.r || null, box: m.box || b, label: m.label == null ? null : m.label, line, i };
      if (m.do === 'image' && m.query) actions.push(Object.assign(base, { role: 'photo', box: b, text: m.query }));
      else if (m.do === 'text' && m.link) actions.push(Object.assign(base, { role: 'link', text: m.link }));
      else if (M.ACTION_ROLES.has(m.role)) actions.push(Object.assign(base, { role: m.role, text: m.payload == null ? '' : typeof m.payload === 'string' ? m.payload : json(m.payload) }));
    });
    analysis = {
      lines: says.map(s => s.text), actions, marks: marks.length, inked, picture: card || free >= 3, firstLine,
      error: turnError, warnings: turnWarnings.slice(0, 5),
      pointingLines: [...pointing].sort((a, b) => a - b), cardLines: [...cards].sort((a, b) => a - b),
    };
    return analysis;
  }
  const api = {
    setPieces(src) { pieces = String(src == null ? '' : src); return true; },
    beginStream(o) { o = o || {}; subtitles = !!o.subtitles; return fresh(o, true); },
    feed(o) {
      if (!d) return null;
      o = o || {};
      const r = d.update(String(o.code == null ? '' : o.code), !!o.done);
      if (r) {
        if (r.error && !turnError) turnError = r.error;
        for (const w of r.warnings || []) if (!turnWarnings.includes(w)) turnWarnings.push(w);
      }
      for (const w of d.layout ? d.layout.warnings() : []) if (!turnWarnings.includes(w)) turnWarnings.push(w);
      return json(analyse());
    },
    line(k) {
      if (!d) return false;
      d.lineStart(k);
      if (subtitles && d.says[k]) call('caption', d.says[k].text);
      return true;
    },
    lineLength(k, s) { return d ? d.lineEnd(k, +s) : false; },
    finish() { if (d) d.finishNow(); return !!d; },
    now: () => hostNow(),
    isFinished: () => (d ? d.isFinished() : true),
    timeline() {
      if (!d) return null;
      const lines = d.lines.map((L, k) => ({ k, text: L.text, start: L.start, length: L.len != null ? L.len : L.estimate }));
      const statements = d.stmts.filter(s => s.n1 > s.n0).map(s => {
        const ms = []; for (let i = s.n0; i < s.n1; i++) ms.push(i);
        const drawn = ms.filter(i => d.info[i] && d.info[i].done).length, first = d.info[s.n0], line = d.owner(s.n0);
        return { label: s.call || s.decl || 'statement', line, state: drawn === ms.length ? 'drawn' : first ? 'drawing' : 'waiting', first: first ? first.start : null, end: d.info[s.n1 - 1] ? d.info[s.n1 - 1].end : null, drawnMarks: drawn, marks: ms.length };
      });
      return json({ lines, statements, frames: null });
    },
    continueStream(o) {
      if (!d) return null;
      if (o && o.subtitles != null) subtitles = !!o.subtitles;
      const r = d.continueTurn();
      turnFirstMark = r.keep; firstLine = r.firstLine; analysis = null; turnError = null; turnWarnings = [];
      return json({ firstLine: r.firstLine, marks: r.keep, code: r.code });
    },
    renderWhole(o) {
      o = o || {};
      fresh(o, false);
      d.update(String(o.code == null ? '' : o.code), true);
      for (let k = 0; k < d.lines.length; k++) { d.lineEnd(k, 1.2); d.lineStart(k); }
      d.finishNow();
      return json(d.report());
    },
    clear() { if (d) d.clear(); d = null; queue = []; queued = new Set(); analysis = null; return true; },
    state() { return d ? d.state({ maxChars: 12000, status: d.isFinished() ? 'Status: finished; everything is on screen.' : 'Status: still being drawn; more may come.' }) : null; },
    keepNotesOnly() { return d ? json(d.keepNotesOnly()) : null; },
    dropPointing() { if (!d) return null; const r = d.dropPointing(); analysis = null; return json(r); },
    screenMarks(withOpacity) { return d ? json(d.screenMarks(!!withOpacity)) : null; },
    hideUnvalidatedScreenMarks() { return d ? d.hideUnvalidatedScreenMarks() : 0; },
    scrollScreenMarks(updates) { return d ? d.scrollScreenMarks(updates) : 0; },
    cards() { return d ? json(d.cardsNow()) : null; },
    closeCard(o) { return d ? json(d.dropMarks((o && o.marks) || [])) : null; },
    zoomCard(o) { return d ? d.zoomMarks((o && o.marks) || [], o && o.to) : false; },
    moveCard(o) { return d ? d.moveMarks((o && o.marks) || [], o && +o.dx || 0, o && +o.dy || 0) : false; },
    buttonSpot(o) {
      o = o || {};
      const b = Array.isArray(o.box) ? o.box : [0, 0, 0, 0], gap = +o.gap || 10, w = 140, h = 32, avoid = Array.isArray(o.avoid) ? o.avoid : [];
      const hit = c => avoid.some(a => Array.isArray(a) && c[0] < a[0] + a[2] && a[0] < c[0] + c[2] && c[1] < a[1] + a[3] && a[1] < c[1] + c[3]);
      const tries = [[b[0] + b[2] / 2 - w / 2, b[1] + b[3] + gap], [b[0] + b[2] + gap, b[1] + b[3] / 2 - h / 2], [b[0] + b[2] / 2 - w / 2, b[1] - gap - h], [b[0] - gap - w, b[1] + b[3] / 2 - h / 2]];
      const spot = tries.map(t => [t[0], t[1], w, h]).find(c => !hit(c)) || [tries[0][0], tries[0][1], w, h];
      return json(spot.map(v => Math.round(v)));
    },
    markBox(o) { return d ? json(d.drawnBox(o && +o.i)) : null; },
    tick3d(o) { return d && o ? d.tick3d(String(o.stage || ''), o.ticks, +o.dt || 0) : null; },
  };
  G.mateCanvas = api;
})(this);
