// mate-host.js: page script of the explainer WKWebView. It boots the 2D drawing canvas (mate-draw-native.js plus
// mate-draw-engine.js) inside a private global, answers its host calls, paints its render ops into one real SVG,
// samples the screenshot for legible ink, runs pointer gestures, buttons and photos, and talks to Swift.
(function () {
  'use strict';
  const W = globalThis.window || globalThis;
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const SHARED = ['__mateInk', '__canvasUnitPoints', '__inkFor', '__busyFor', '__lumFor', '__figuresFloat', '__shape3d',
    '__hostDrawsPointers', '__hostDrawsButtons', '__hostDrawsWindows', '__hostDrawsMarquee', '__mateMotion', '__mateInTick3d'];
  const POINT_ROLES = new Set(['point', 'target', 'hover']);
  const ACTION_ROLES = new Set(['type', 'copy', 'open', 'handoff']);
  const DOT_X = [16, 36], DOT_R = 6, DOT_HIT = 10, ZOOM_MARGIN = 60;

  const finite = v => typeof v === 'number' && Number.isFinite(v);
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  const hostNow = () => W.performance.now() / 1000;
  const parse = s => { if (typeof s !== 'string' || !s) return null; try { return JSON.parse(s); } catch (e) { return null; } };
  function post(type, body) {
    try { W.webkit.messageHandlers.heymate.postMessage({ type, body }); } catch (e) { /* no handler */ }
  }
  const stage3d = () => globalThis.MateStage3D || null;

  // ---------------------------------------------------------------- screen sampling
  let screen = null;
  function setScreen(o) {
    screen = null;
    try {
      const w = o && o.width, h = o && o.height, rgba = o && o.rgba;
      if (!Number.isSafeInteger(w) || !Number.isSafeInteger(h) || w < 1 || h < 1 || w * h > 4096 * 4096) return false;
      if (typeof rgba !== 'string' || typeof globalThis.atob !== 'function') return false;
      const bytes = globalThis.atob(rgba);
      if (bytes.length !== w * h * 4) return false;
      const lum = new Uint8Array(w * h);
      for (let i = 0, p = 0; i < lum.length; i++, p += 4)
        lum[i] = Math.round(0.2126 * bytes.charCodeAt(p) + 0.7152 * bytes.charCodeAt(p + 1) + 0.0722 * bytes.charCodeAt(p + 2));
      // Summed-area table of neighbour changes: each pixel adds |right - self| + |below - self|.
      const stride = w + 1, Table = w * h * 510 < 4e9 ? Uint32Array : Float64Array, sat = new Table(stride * (h + 1));
      for (let y = 0; y < h; y++) {
        let row = 0;
        for (let x = 0; x < w; x++) {
          const i = y * w + x, v = lum[i];
          row += (x + 1 < w ? Math.abs(lum[i + 1] - v) : 0) + (y + 1 < h ? Math.abs(lum[i + w] - v) : 0);
          sat[(y + 1) * stride + x + 1] = sat[y * stride + x + 1] + row;
        }
      }
      screen = { w, h, lum, sat, stride };
      return true;
    } catch (e) { screen = null; return false; }
  }
  function area(x, y, w, h) {
    if (!screen || ![x, y, w, h].every(finite)) return null;
    const left = Math.max(0, Math.floor(x)), top = Math.max(0, Math.floor(y));
    const right = Math.min(screen.w - 1, Math.ceil(x + w)), bottom = Math.min(screen.h - 1, Math.ceil(y + h));
    return left < right && top < bottom ? { left, top, right, bottom } : null;
  }
  function lumFor(x, y, w, h) {
    const a = area(x, y, w, h);
    if (!a) return -1;
    const N = 40, BINS = 20, nx = Math.min(N, a.right - a.left + 1), ny = Math.min(N, a.bottom - a.top + 1);
    const count = new Array(BINS).fill(0), sum = new Array(BINS).fill(0);
    for (let j = 0; j < ny; j++) {
      const py = ny > 1 ? a.top + Math.round(j * (a.bottom - a.top) / (ny - 1)) : a.top;
      for (let i = 0; i < nx; i++) {
        const px = nx > 1 ? a.left + Math.round(i * (a.right - a.left) / (nx - 1)) : a.left;
        const v = screen.lum[py * screen.w + px], b = Math.min(BINS - 1, Math.floor(v * BINS / 256));
        count[b]++; sum[b] += v;
      }
    }
    let best = 0;
    for (let b = 1; b < BINS; b++) if (count[b] > count[best]) best = b;
    return sum[best] / count[best] / 255;
  }
  function busyFor(x, y, w, h) {
    const a = area(x, y, w, h);
    if (!a) return 0;
    const s = screen.sat, st = screen.stride;
    const total = s[a.bottom * st + a.right] - s[a.top * st + a.right] - s[a.bottom * st + a.left] + s[a.top * st + a.left];
    return total / ((a.right - a.left) * (a.bottom - a.top) * 2 * 255);
  }
  const inkFor = (x, y, w, h) => (lumFor(x, y, w, h) > 0.55 ? '#15171C' : '#FFFFFF');
  const sampling = Object.freeze({ set: setScreen, clear() { screen = null; }, inkFor, busyFor, lumFor });

  // ---------------------------------------------------------------- text measuring
  let measureContext = null;
  try { measureContext = W.document.createElement('canvas').getContext('2d'); } catch (e) { measureContext = null; }
  let measureSvg = null;
  function measurer() {
    if (!measureSvg || !measureSvg.isConnected) {
      measureSvg = W.document.createElementNS(SVG_NS, 'svg');
      measureSvg.setAttribute('width', '10'); measureSvg.setAttribute('height', '10');
      Object.assign(measureSvg.style, { position: 'absolute', left: '-10000px', top: '-10000px', visibility: 'hidden', pointerEvents: 'none' });
      W.document.body.appendChild(measureSvg);
    }
    return measureSvg;
  }
  function fillText(t, spec) {
    const set = (k, v) => { if (v != null && v !== '') t.setAttribute(k, v); };
    set('font-family', spec.family); set('font-size', spec.size); set('font-weight', spec.weight);
    set('text-anchor', spec.anchor); set('x', spec.x); set('y', spec.y);
    if (spec.baseline && spec.baseline !== 'auto') t.setAttribute('dominant-baseline', spec.baseline);
    const lines = Array.isArray(spec.lines) ? spec.lines : [];
    while (t.firstChild) t.firstChild.remove();
    if (lines.length === 1 && !lines[0].dy && (lines[0].x == null || +lines[0].x === +spec.x)) { t.textContent = String(lines[0].text == null ? '' : lines[0].text); return; }
    for (const line of lines) {
      const span = W.document.createElementNS(SVG_NS, 'tspan');
      if (line.x != null) span.setAttribute('x', line.x);
      span.setAttribute('dy', line.dy || 0);
      span.textContent = String(line.text == null ? '' : line.text);
      t.appendChild(span);
    }
  }
  function textBox(json) {
    try {
      const spec = JSON.parse(json), t = W.document.createElementNS(SVG_NS, 'text');
      fillText(t, spec);
      measurer().appendChild(t);
      const b = t.getBBox();
      t.remove();
      return [b.x, b.y, b.width, b.height];
    } catch (e) { return [0, 0, 0, 0]; }
  }
  function withPath(d, fn, fallback) {
    let p = null;
    try {
      p = W.document.createElementNS(SVG_NS, 'path');
      p.setAttribute('d', d ? String(d) : 'M0 0');
      measurer().appendChild(p);
      return fn(p);
    } catch (e) { return fallback; } finally { if (p) p.remove(); }
  }
  function textWidth(family, size, weight, text) {
    text = String(text == null ? '' : text);
    if (measureContext && typeof measureContext.measureText === 'function') {
      measureContext.font = `${weight || 400} ${size}px ${family}`;
      return measureContext.measureText(text).width;
    }
    return text.length * (+size || 16) * 0.55;
  }

  // ---------------------------------------------------------------- canvas boot and host services
  let G = null;
  const mc = () => (G ? G.mateCanvas : null);
  const timers = new Map();
  let drawnLines = [], acked = new Set(), lineOffset = 0, analysis = null, handled = new Set(), heardMax = -1;
  let stale = false, validating = false, source = null, lastMarks = null;

  const host = {
    now: hostNow,
    schedule(id, s) {
      host.cancel(id);
      const fire = () => { timers.delete(id); try { if (G) G.__fireTimer(id); } finally { paint(); } };
      timers.set(id, W.setTimeout(fire, finite(s) && s > 0 ? s * 1000 : 0));
    },
    cancel(id) { if (timers.has(id)) { W.clearTimeout(timers.get(id)); timers.delete(id); } },
    log(text) { try { console.log('[mate]', text); } catch (e) { /* ignore */ } },
    textBox,
    textWidth,
    pathBox: d => withPath(d, p => { const b = p.getBBox(); return [b.x, b.y, b.width, b.height]; }, [0, 0, 0, 0]),
    pathLength: d => withPath(d, p => p.getTotalLength(), 0),
    pathPoint: (d, at) => withPath(d, p => { const q = p.getPointAtLength(+at || 0); return [q.x, q.y]; }, [0, 0]),
    inkFor, busyFor, lumFor,
    figuresFloat: () => true,
    shape3d() {},
    caption: text => post('caption', String(text)),
    markSound(i, json) { const v = parse(json); if (v) post('sound', v); },
    buttonReady: (i, seconds) => buttonReady(i, seconds),
    markDrawn(line) {
      drawnLines.push(line);
      if (validating && G) { G.mateCanvas.hideUnvalidatedScreenMarks(); refreshScreenMarks(); }
    },
  };

  function boot() {
    if (G) return;
    const src = W.__mateSources || {};
    const g = { __host: host, requestAnimationFrame: undefined, cancelAnimationFrame: undefined };
    g.globalThis = g;
    for (const name of SHARED) Object.defineProperty(W, name, { configurable: true, get: () => g[name], set: v => { g[name] = v; } });
    const native = String(src.native || '').replace(/\}\)\(this\);\s*$/, '})(G);');
    // eslint-disable-next-line no-new-func
    new Function('G', 'with (G) {\n' + native + '\n' + String(src.engine || '') + '\n}')(g);
    G = g;
    G.mateCanvas.setPieces(String(src.pieces || ''));
  }

  function call(fn) {
    if (!G) return null;
    try { return fn(mc()); } finally { paint(); }
  }

  // ---------------------------------------------------------------- render surface
  let div = null, svg = null, defs = null, groups = {}, nodes = new Map();
  let canvasW = 0, canvasH = 0, unit = 1;
  const KEYFRAMES = `
@keyframes pen { from { stroke-dashoffset: 1; } to { stroke-dashoffset: 0; } }
@keyframes fadein { from { opacity: 0; } }
@keyframes grow { from { opacity: 0; transform: scale(0.6); } }
@keyframes pop { 0% { transform: scale(0); } 60% { transform: scale(1.14); } 80% { transform: scale(0.96); } 100% { transform: scale(1); } }
@keyframes write { 0% { clip-path: inset(-20% 100% -20% -2%); opacity: 0; } 12% { opacity: 1; } 100% { clip-path: inset(-20% -2% -20% -2%); opacity: 1; } }
@keyframes swipe { from { transform: scaleX(0); } }
@keyframes marquee { from { opacity: 0; transform: scale(0.85); } }
@keyframes set { from { visibility: inherit; } to { visibility: inherit; } }
#mate-canvas circle, #mate-canvas [data-pop] { transform-box: fill-box; transform-origin: center; }
#mate-canvas button[data-mate-button] { transform-origin: center; }
`;

  function setupSurface() {
    const doc = W.document;
    if (!div) {
      const style = doc.createElement('style');
      style.textContent = KEYFRAMES;
      doc.head.appendChild(style);
      div = doc.createElement('div');
      div.id = 'mate-canvas';
      Object.assign(div.style, { position: 'absolute', left: '0px', top: '0px', width: '100%', height: '100%', overflow: 'hidden', touchAction: 'none' });
      div.addEventListener('pointerdown', onDown);
      div.addEventListener('pointermove', onMove);
      div.addEventListener('pointerup', onUp);
      div.addEventListener('pointercancel', onCancel);
      div.addEventListener('wheel', onWheel, { passive: false });
      doc.body.appendChild(div);
    }
    const s3 = stage3d();
    if (s3) s3.reset();
    stopGlides();
    div.textContent = '';
    nodes = new Map();
    photoFrames = new Map();
    const w = canvasW || W.innerWidth || 1, h = canvasH || W.innerHeight || 1;
    svg = doc.createElementNS(SVG_NS, 'svg');
    svg.setAttribute('viewBox', `0 0 ${w} ${h}`);
    Object.assign(svg.style, { position: 'absolute', left: '0px', top: '0px', width: w * unit + 'px', height: h * unit + 'px', overflow: 'visible' });
    defs = doc.createElementNS(SVG_NS, 'defs');
    svg.appendChild(defs);
    groups = { defs };
    for (const id of ['under', 'main', 'hl', 'words']) {
      const g = doc.createElementNS(SVG_NS, 'g');
      g.setAttribute('id', id);
      svg.appendChild(g);
      groups[id] = g;
    }
    div.appendChild(svg);
    if (s3) s3.attach(div, { tick3d: tick3dHandle, onBuild: onBuildVisit });
  }

  function tick3dHandle(stageId, ticks, dt) {
    if (!G) return null;
    try { return G.mateCanvas.tick3d({ stage: stageId, ticks, dt }); } finally { paint(); }
  }
  function onBuildVisit(x, y, name) {
    post('pointAt', { x: x / unit, y: y / unit, label: name, role: 'build', w: canvasW, h: canvasH });
  }

  // ---------------------------------------------------------------- timing curve
  function bezier(fn) {
    const f = Array.isArray(fn) && fn.length === 4 && fn.every(finite) ? fn : [0.25, 0.1, 0.25, 1];
    const x1 = clamp(f[0], 0, 1), y1 = f[1], x2 = clamp(f[2], 0, 1), y2 = f[3];
    const cx = 3 * x1, bx = 3 * (x2 - x1) - cx, ax = 1 - cx - bx;
    const cy = 3 * y1, by = 3 * (y2 - y1) - cy, ay = 1 - cy - by;
    const X = t => ((ax * t + bx) * t + cx) * t, Y = t => ((ay * t + by) * t + cy) * t, dX = t => (3 * ax * t + 2 * bx) * t + cx;
    return p => {
      if (!(p > 0)) return 0;
      if (p >= 1) return 1;
      let t = p;
      for (let i = 0; i < 8; i++) {
        const e = X(t) - p;
        if (Math.abs(e) < 1e-7) return Y(t);
        const d = dX(t);
        if (Math.abs(d) < 1e-6) break;
        t -= e / d;
      }
      let lo = 0, hi = 1;
      t = p;
      for (let i = 0; i < 40; i++) {
        const x = X(t);
        if (Math.abs(x - p) < 1e-7) break;
        if (x < p) lo = t; else hi = t;
        t = (lo + hi) / 2;
      }
      return Y(t);
    };
  }

  // ---------------------------------------------------------------- building nodes
  const fmt3 = v => (+v).toFixed(3);
  function applyStyle(el, node) {
    if (node.st) for (const k of Object.keys(node.st)) if (k !== 'animation') { try { el.style[k] = node.st[k]; } catch (e) { /* ignore */ } }
    if (node.anim && node.anim.name) {
      const a = node.anim, fn = Array.isArray(a.fn) && a.fn.length === 4 ? a.fn : [0.25, 0.1, 0.25, 1];
      const delay = (+a.delay || 0) - (finite(a.at) ? hostNow() - a.at : 0);
      el.style.animation = `${a.name} ${fmt3(Math.max(0.001, +a.dur || 0))}s cubic-bezier(${fn.join(',')}) ${fmt3(delay)}s both`;
    }
  }
  const num = (v, d) => { const n = parseFloat(v); return finite(n) ? n : d; };
  function svgEl(tag, attrs, parent) {
    const e = W.document.createElementNS(SVG_NS, tag);
    for (const k of Object.keys(attrs || {})) if (attrs[k] != null) e.setAttribute(k, attrs[k]);
    if (parent) parent.appendChild(e);
    return e;
  }

  function buildWindow(node) {
    const a = node.a || {};
    const x = num(a.x, 0), y = num(a.y, 0), w = num(a.width, 300), h = num(a.height, 200), header = num(a['data-header'], 28);
    const g = svgEl('g', { 'data-window': '' });
    if (a.transform) g.setAttribute('transform', a.transform);
    const board = svgEl('rect', { x, y, width: w, height: h, rx: 12, fill: a['data-bg'] || '#FAF5EA' }, g);
    board.style.filter = 'drop-shadow(0 6px 18px rgba(0,0,0,0.18))';
    const kind = a['data-board'];
    if (kind === 'grid' || kind === 'dots') {
      const id = 'mate-board-' + node.n;
      const pd = svgEl('defs', {}, g);
      const pat = svgEl('pattern', { id, width: 24, height: 24, patternUnits: 'userSpaceOnUse', x, y: y + header }, pd);
      if (kind === 'grid') svgEl('path', { d: 'M24 0 L0 0 0 24', fill: 'none', stroke: 'rgba(0,0,0,0.07)', 'stroke-width': 1 }, pat);
      else svgEl('circle', { cx: 12, cy: 12, r: 1.3, fill: 'rgba(0,0,0,0.16)' }, pat);
      svgEl('rect', { x: x + 1, y: y + header, width: Math.max(0, w - 2), height: Math.max(0, h - header - 6), fill: `url(#${id})` }, g);
    }
    const bar = `M${x} ${y + header} V${y + 12} Q${x} ${y} ${x + 12} ${y} H${x + w - 12} Q${x + w} ${y} ${x + w} ${y + 12} V${y + header} Z`;
    svgEl('path', { d: bar, fill: '#ECECEF' }, g);
    const tintAlpha = num(a['data-tint-alpha'], 0.08);
    if (a['data-tint']) svgEl('path', { d: bar, fill: a['data-tint'], 'fill-opacity': tintAlpha }, g);
    svgEl('line', { x1: x, y1: y + header, x2: x + w, y2: y + header, stroke: 'rgba(0,0,0,0.12)', 'stroke-width': 1 }, g);
    svgEl('circle', { cx: x + DOT_X[0], cy: y + header / 2, r: DOT_R, fill: '#FF5F57' }, g);
    svgEl('circle', { cx: x + DOT_X[1], cy: y + header / 2, r: DOT_R, fill: '#28C840' }, g);
    const title = String(a['data-title'] || '').toLowerCase();
    if (title) {
      const t = svgEl('text', { x: x + w / 2, y: y + header / 2, 'text-anchor': 'middle', 'dominant-baseline': 'central',
        'font-family': '-apple-system, system-ui, sans-serif', 'font-size': 13, fill: '#7A7E86' }, g);
      t.textContent = title;
    }
    return g;
  }

  let photoFrames = new Map(), photoUrls = new Map(), askedPhotos = new Set(), missingPhotos = new Set();
  let pageLinks = new Map(), pageSearches = new Map(), askedPages = new Set();
  function buildPhoto(node) {
    const a = node.a || {};
    const x = num(a.x, 0), y = num(a.y, 0), w = num(a.width, 100), h = num(a.height, 100), radius = num(a['data-radius'], 2);
    const g = svgEl('g', { 'data-photo': '' });
    const rot = num(a['data-rotate'], NaN);
    if (finite(rot)) g.setAttribute('transform', `rotate(${rot} ${x + w / 2} ${y + h / 2})`);
    svgEl('rect', { x, y, width: w, height: h, rx: radius, fill: '#D9DCE2' }, g);
    const frame = { g, n: node.n, x, y, w, h, radius, filled: false };
    const query = a['data-query'];
    if (query) {
      if (!photoFrames.has(query)) photoFrames.set(query, []);
      photoFrames.get(query).push(frame);
      if (photoUrls.has(query)) fillPhoto(frame, photoUrls.get(query));
    }
    return g;
  }
  function fillPhoto(frame, url) {
    if (frame.filled) return;
    frame.filled = true;
    const id = 'mate-photo-' + frame.n;
    const clip = svgEl('clipPath', { id }, frame.g);
    svgEl('rect', { x: frame.x, y: frame.y, width: frame.w, height: frame.h, rx: frame.radius }, clip);
    const img = svgEl('image', { x: frame.x, y: frame.y, width: frame.w, height: frame.h, preserveAspectRatio: 'xMidYMid slice', 'clip-path': `url(#${id})` }, frame.g);
    img.style.opacity = '0';
    img.style.transition = 'opacity 0.4s ease';
    img.addEventListener('load', () => { img.style.opacity = '1'; });
    img.setAttribute('href', url);
  }

  function build(node) {
    let el;
    if (node.tag === 'window') el = buildWindow(node);
    else if (node.tag === 'photo') el = buildPhoto(node);
    else {
      el = svgEl(node.tag, node.a);
      if (node.text) fillText(el, node.text);
    }
    applyStyle(el, node);
    el.__n = node.n;
    if (node.k != null) el.__k = node.k;
    nodes.set(node.n, el);
    if (Array.isArray(node.ch) && node.tag !== 'window' && node.tag !== 'photo') for (const c of node.ch) el.appendChild(build(c));
    return el;
  }
  function forget(el) {
    if (!el) return;
    if (el.__n != null && nodes.get(el.__n) === el) nodes.delete(el.__n);
    glides.delete(el);
    for (const c of Array.from(el.children || [])) forget(c);
  }

  // ---------------------------------------------------------------- applying ops
  function targetOf(op) {
    if (op.n != null) return nodes.get(op.n) || null;
    if (op.mask != null && defs) {
      for (const m of defs.querySelectorAll('mask')) if (m.getAttribute('id') === String(op.mask)) return m.querySelector('path');
    }
    return null;
  }
  function cancelEdit(el, key) {
    if (!el) return;
    if (key === 'transform' || key == null) glides.delete(el);
    const edits = el.__edits;
    if (!edits) return;
    for (const k of key == null ? Object.keys(edits) : [key]) { if (edits[k]) { try { edits[k].cancel(); } catch (e) { /* ignore */ } delete edits[k]; } }
  }
  function withAnimationsKept(el, move) {
    const kept = [];
    const all = [el, ...Array.from(el.querySelectorAll ? el.querySelectorAll('*') : [])];
    for (const e of all) {
      const list = typeof e.getAnimations === 'function' ? e.getAnimations() : [];
      for (const a of list) {
        if (!a.animationName) continue;
        if (a.playState === 'finished') e.style.animation = 'none';
        else kept.push([e, a.animationName, a.currentTime]);
      }
    }
    move();
    for (const [e, name, time] of kept) {
      for (const a of typeof e.getAnimations === 'function' ? e.getAnimations() : []) if (a.animationName === name && time != null) { try { a.currentTime = time; } catch (er) { /* ignore */ } }
    }
  }
  function apply(op) {
    switch (op.op) {
      case 'set': {
        const node = op.node;
        if (!node) return;
        const old = nodes.get(node.n);
        if (old && old.parentNode) {
          forget(old);
          const el = build(node);
          old.replaceWith(el);
          return;
        }
        const group = groups[op.group];
        if (!group) return;
        const el = build(node), before = op.before != null ? nodes.get(op.before) : null;
        if (before && before.parentNode === group) group.insertBefore(el, before); else group.appendChild(el);
        return;
      }
      case 'remove': {
        const el = nodes.get(op.n);
        if (el) { forget(el); el.remove(); }
        return;
      }
      case 'wrap': {
        const child = nodes.get(op.child);
        if (!child || !child.parentNode) return;
        const g = W.document.createElementNS(SVG_NS, 'g');
        g.__n = op.g;
        nodes.set(op.g, g);
        withAnimationsKept(child, () => { child.parentNode.insertBefore(g, child); g.appendChild(child); });
        return;
      }
      case 'prop': {
        const el = targetOf(op);
        if (!el) return;
        cancelEdit(el, op.key);
        if (op.key === 'transform') { if (op.value == null || op.value === '') el.removeAttribute('transform'); else el.setAttribute('transform', op.value); }
        else if (op.key === 'opacity') el.style.opacity = String(op.value);
        else if (op.key === 'dash') el.style.strokeDashoffset = String(op.value);
        return;
      }
      case 'stop': {
        const el = targetOf(op);
        if (!el) return;
        el.style.animation = 'none';
        cancelEdit(el, null);
        return;
      }
      case 'motion': {
        const begin = finite(op.begin) ? op.begin : hostNow(), dur = Math.max(0.001, +op.dur || 0.3), fn = Array.isArray(op.fn) ? op.fn : [0.25, 0.1, 0.25, 1];
        for (const item of op.items || []) {
          const el = targetOf(item);
          if (!el) continue;
          if (item.key === 'transform') { glide(el, item.from, item.to, begin, dur, fn); continue; }
          const prop = item.key === 'opacity' ? 'opacity' : item.key === 'dash' ? 'strokeDashoffset' : null;
          if (!prop) continue;
          cancelEdit(el, item.key);
          if (typeof el.animate !== 'function') { el.style[prop] = String(item.to); continue; }
          const anim = el.animate([{ [prop]: String(item.from) }, { [prop]: String(item.to) }],
            { delay: (begin - hostNow()) * 1000, duration: dur * 1000, easing: `cubic-bezier(${fn.join(',')})`, fill: 'both' });
          (el.__edits || (el.__edits = {}))[item.key] = anim;
          anim.onfinish = () => {
            el.style[prop] = String(item.to);
            anim.cancel();
            if (el.__edits && el.__edits[item.key] === anim) delete el.__edits[item.key];
          };
        }
        return;
      }
      default: return;
    }
  }

  // Transform glides: uniform scale plus translate, eased like CSS, one per element.
  const glides = new Map();
  let glideFrame = false;
  const matrix = v => `matrix(${v[0]} 0 0 ${v[0]} ${v[1]} ${v[2]})`;
  function glide(el, from, to, begin, dur, fn) {
    if (!Array.isArray(to) || to.length !== 3) return;
    if (!Array.isArray(from) || from.length !== 3) from = to;
    glides.delete(el);
    if (dur < 0.05 && begin <= hostNow()) { el.setAttribute('transform', matrix(to)); return; }
    glides.set(el, { from, to, begin, dur, ease: bezier(fn) });
    runGlides();
  }
  function runGlides() {
    if (glideFrame || !glides.size || typeof W.requestAnimationFrame !== 'function') return;
    glideFrame = true;
    W.requestAnimationFrame(() => {
      glideFrame = false;
      const t = hostNow();
      for (const [el, g] of Array.from(glides)) {
        const p = clamp((t - g.begin) / g.dur, 0, 1), e = g.ease(p);
        el.setAttribute('transform', matrix(g.from.map((v, i) => v + (g.to[i] - v) * e)));
        if (p >= 1) glides.delete(el);
      }
      runGlides();
    });
  }
  function stopGlides() { glides.clear(); }

  function paint() {
    if (!G) return;
    let text = '';
    try { text = G.__drainRender(); } catch (e) { text = ''; }
    if (text) {
      let ops = null;
      try { ops = JSON.parse(text); } catch (e) { console.warn('[mate-host] bad render ops', e); }
      if (Array.isArray(ops) && svg) for (const op of ops) { try { apply(op); } catch (e) { console.warn('[mate-host] op failed', op && op.op, e); } }
    }
    if (drawnLines.length) {
      // A late beat from the previous turn would report a negative line; it was already shown.
      const fresh = drawnLines.splice(0).filter(l => !acked.has(l) && l >= lineOffset);
      fresh.forEach(l => acked.add(l));
      if (fresh.length) {
        const offset = lineOffset;
        const send = () => fresh.forEach(l => post('beatVisible', { line: l - offset }));
        if (typeof W.requestAnimationFrame === 'function') W.requestAnimationFrame(send); else send();
      }
    }
  }

  // ---------------------------------------------------------------- analysis: heard actions and photos
  function heard() {
    if (!analysis || stale || !Array.isArray(analysis.actions)) return;
    for (const a of analysis.actions) {
      if (!a || handled.has(a.i) || a.line == null || a.line > heardMax) continue;
      if (POINT_ROLES.has(a.role)) {
        handled.add(a.i);
        post('pointAt', { x: a.x, y: a.y, box: a.box, label: a.label, role: a.role, w: canvasW, h: canvasH });
      } else if (ACTION_ROLES.has(a.role)) {
        handled.add(a.i);
        post('action', { role: a.role, text: a.text, x: a.x, y: a.y, w: canvasW, h: canvasH });
      }
    }
  }

  const PROFILE = /\b(profile|twitter|x|github|linkedin|instagram|website|site|homepage|bio)\b/i;
  function pageLinkFor(photo, actions) {
    const fb = photo.box;
    const buttons = [];
    for (const a of actions) {
      if (!a || a.role !== 'button') continue;
      const p = parse(a.text);
      if (!p || p.kind !== 'open' || typeof p.value !== 'string' || !/^https?:\/\//i.test(p.value)) continue;
      buttons.push({ p, box: Array.isArray(a.box) ? a.box : [a.x - 60, a.y - 15, 120, 30] });
    }
    if (Array.isArray(fb)) {
      let best = null, bestGap = Infinity;
      for (const b of buttons) {
        const cx = b.box[0] + b.box[2] / 2, gap = b.box[1] - (fb[1] + fb[3]);
        if (cx < fb[0] || cx > fb[0] + fb[2] || gap < -b.box[3] || gap > 0.6 * fb[2]) continue;
        if (Math.abs(gap) < bestGap) { best = b; bestGap = Math.abs(gap); }
      }
      if (best) return best.p.value;
    }
    const named = buttons.find(b => PROFILE.test(String(b.p.text || '')));
    return named ? named.p.value : null;
  }
  function askPage(query) {
    const link = pageLinks.get(query);
    if (!link) return;
    const search = `page: ${link} :: ${query.replace(/^web:\s*/i, '')}`;
    if (askedPages.has(search)) return;
    askedPages.add(search);
    pageSearches.set(search, query);
    post('findPhoto', search);
  }
  function searchPhotos() {
    if (!analysis || !Array.isArray(analysis.actions)) return;
    for (const a of analysis.actions) {
      if (!a || a.role !== 'photo' || typeof a.text !== 'string' || !a.text) continue;
      const q = a.text, link = pageLinkFor(a, analysis.actions);
      if (link) pageLinks.set(q, link);
      if (!askedPhotos.has(q)) {
        askedPhotos.add(q);
        if (!photoUrls.has(q)) post('findPhoto', q);
      } else if (missingPhotos.has(q)) askPage(q);
    }
  }
  function photoFound(search, url) {
    search = String(search == null ? '' : search);
    const isPage = pageSearches.has(search), query = isPage ? pageSearches.get(search) : search;
    if (url) {
      photoUrls.set(query, String(url));
      missingPhotos.delete(query);
      for (const frame of photoFrames.get(query) || []) fillPhoto(frame, String(url));
      return;
    }
    if (isPage || /^nopeople:/i.test(search)) return;
    missingPhotos.add(query);
    askPage(query);
  }
  function forgetPhotos() {
    photoFrames = new Map(); photoUrls = new Map(); askedPhotos = new Set(); missingPhotos = new Set();
    pageLinks = new Map(); pageSearches = new Map(); askedPages = new Set();
  }

  // ---------------------------------------------------------------- cards, buttons, hit rectangles
  let cards = [], lastHits = null;
  const buttons = new Map(), buttonsWanted = new Set(), buttonTimers = [];
  const winMoves = new Map();
  function readCards() {
    const list = G ? parse(G.mateCanvas.cards()) : null;
    cards = Array.isArray(list) ? list.filter(c => c && Array.isArray(c.box)).map(c => ({
      box: c.window && Array.isArray(c.window.box) ? c.window.box : c.box, marks: Array.isArray(c.marks) ? c.marks : [], window: c.window || null,
    })) : [];
    return cards;
  }
  const inside = (b, o) => b[0] >= o[0] - 1 && b[1] >= o[1] - 1 && b[0] + b[2] <= o[0] + o[2] + 1 && b[1] + b[3] <= o[1] + o[3] + 1;
  const contains = (b, x, y) => x >= b[0] && x <= b[0] + b[2] && y >= b[1] && y <= b[1] + b[3];

  function buttonReady(i, seconds) {
    if (buttonsWanted.has(i)) return;
    buttonsWanted.add(i);
    let tries = 0;
    const attempt = () => {
      const a = analysis && Array.isArray(analysis.actions) ? analysis.actions.find(x => x && x.i === i && x.role === 'button') : null;
      if (!a) { if (++tries <= 20) buttonTimers.push(W.setTimeout(attempt, 100)); return; }
      makeButton(i, a, seconds);
    };
    attempt();
  }
  function makeButton(i, action, seconds) {
    if (!div) return;
    const payload = parse(action.text) || { text: String(action.text || '') };
    const box = Array.isArray(action.box) && action.box.length === 4 ? action.box.slice() : [action.x, action.y, 120, 30];
    const el = W.document.createElement('button');
    el.setAttribute('data-mate-button', String(i));
    el.textContent = String(payload.text == null ? '' : payload.text) + (payload.kind === 'open' ? ' ↗' : '');
    const ink = W.__mateInk || '#3380FF';
    Object.assign(el.style, {
      position: 'absolute', margin: '0', padding: '0 14px', border: `1.5px solid ${ink}`, borderRadius: '999px', background: ink,
      color: '#FFFFFF', fontFamily: '-apple-system, system-ui, sans-serif', fontWeight: '600', whiteSpace: 'nowrap', overflow: 'hidden',
      textOverflow: 'ellipsis', cursor: 'pointer', boxShadow: '0 2px 8px rgba(0,0,0,0.2)', opacity: '0', transform: 'scale(0.85)',
      transition: 'opacity 0.25s ease, transform 0.25s ease', pointerEvents: 'none', boxSizing: 'border-box',
    });
    el.addEventListener('click', e => { e.stopPropagation(); post('button', payload); });
    const entry = { i, el, payload, box, owner: null, shown: false };
    readCards();
    for (let k = cards.length - 1; k >= 0; k--) {
      const c = cards[k];
      if (!c.window || !inside(box, c.window.box)) continue;
      const s = c.window.scale || 1, wb = c.window.box;
      entry.owner = { mark: c.window.mark, rel: [(box[0] - wb[0]) / s, (box[1] - wb[1]) / s, box[2] / s, box[3] / s] };
      break;
    }
    buttons.set(i, entry);
    div.appendChild(el);
    placeButtons();
    buttonTimers.push(W.setTimeout(() => {
      if (!el.isConnected) return;
      entry.shown = true;
      el.style.opacity = '1'; el.style.transform = 'none'; el.style.pointerEvents = 'auto';
      refreshHits();
    }, Math.max(0, +seconds || 0) * 1000));
  }
  function buttonBox(entry) {
    if (!entry.owner) return { box: entry.box, scale: 1 };
    const c = cards.find(x => x.window && x.window.mark === entry.owner.mark);
    if (!c) return null;
    const s = c.window.scale || 1, wb = c.window.box, r = entry.owner.rel;
    return { box: [wb[0] + r[0] * s, wb[1] + r[1] * s, r[2] * s, r[3] * s], scale: s };
  }
  function placeButtons() {
    for (const [i, entry] of Array.from(buttons)) {
      const p = buttonBox(entry);
      if (!p) { entry.el.remove(); buttons.delete(i); continue; }
      const st = entry.el.style;
      st.left = p.box[0] * unit + 'px'; st.top = p.box[1] * unit + 'px';
      st.width = p.box[2] * unit + 'px'; st.height = p.box[3] * unit + 'px';
      st.fontSize = Math.max(9, Math.min(p.box[3] * unit * 0.48, 15 * p.scale * unit)) + 'px';
    }
  }
  function dropButtons() {
    for (const t of buttonTimers.splice(0)) W.clearTimeout(t);
    for (const entry of buttons.values()) entry.el.remove();
    buttons.clear();
    buttonsWanted.clear();
  }
  function refreshHits() {
    if (!G || !div) return;
    readCards();
    placeButtons();
    const rects = cards.map(c => c.box.map(v => v * unit));
    const s3 = stage3d();
    if (s3) for (const r of s3.rects) rects.push(r);
    for (const entry of buttons.values()) {
      if (!entry.shown) continue;
      const r = entry.el.getBoundingClientRect();
      rects.push([r.left, r.top, r.width, r.height]);
    }
    const key = JSON.stringify(rects.map(r => r.map(v => Math.round(v))));
    if (key !== lastHits) { lastHits = key; post('hitRects', rects); }
    refreshScreenMarks();
  }
  function refreshScreenMarks() {
    if (!G || source == null) return;
    if (!validating && !G.mateCanvas.isFinished()) return;
    const text = G.mateCanvas.screenMarks();
    if (!text || text === lastMarks) return;
    lastMarks = text;
    const marks = parse(text);
    post('screenMarks', { source, marks: Array.isArray(marks) ? marks : [] });
  }
  if (typeof W.setInterval === 'function') W.setInterval(() => { try { refreshHits(); } catch (e) { /* keep polling */ } }, 250);

  // ---------------------------------------------------------------- gestures
  let gesture = null, inputButton = null;
  const closestButton = t => (t && typeof t.closest === 'function' ? t.closest('[data-mate-button]') : null);
  function cardElements(card) {
    const marks = new Set(card.marks), out = [];
    for (const el of nodes.values()) if (el.__k != null && marks.has(el.__k) && el.isConnected) out.push(el);
    return out;
  }
  function onDown(e) {
    if (closestButton(e.target)) return;
    refreshHits();
    post('touched', null);
    const x = e.clientX, y = e.clientY, s3 = stage3d();
    const stage = s3 ? s3.stageAt(x, y) : null;
    if (stage) gesture = { kind: 'turn', stage, x0: x, y0: y, lx: x, ly: y, moved: false };
    else {
      const cx = x / unit, cy = y / unit;
      let card = null;
      for (let k = cards.length - 1; k >= 0; k--) if (contains(cards[k].box, cx, cy)) { card = cards[k]; break; }
      if (!card) { gesture = null; return; }
      const els = cardElements(card).map(el => [el, el.getAttribute('transform')]);
      gesture = { kind: 'drag', card, els, x0: x, y0: y, lx: x, ly: y, moved: false };
    }
    if (e.pointerId != null && div && typeof div.setPointerCapture === 'function') { try { div.setPointerCapture(e.pointerId); } catch (er) { /* synthetic */ } }
  }
  function onMove(e) {
    const g = gesture;
    if (!g) return;
    const x = e.clientX, y = e.clientY;
    if (Math.hypot(x - g.x0, y - g.y0) > 3) g.moved = true;
    if (g.kind === 'turn') {
      const s3 = stage3d();
      if (s3) s3.turn(g.stage, x - g.lx, y - g.ly);
    } else if (g.moved) {
      const dx = (x - g.x0) / unit, dy = (y - g.y0) / unit;
      for (const [el, own] of g.els) el.setAttribute('transform', `translate(${dx} ${dy})` + (own ? ' ' + own : ''));
      const mark = g.card.window && g.card.window.mark;
      for (const entry of buttons.values()) {
        if ((entry.owner && entry.owner.mark === mark) || (!entry.owner && inside(entry.box, g.card.box))) entry.el.style.translate = `${x - g.x0}px ${y - g.y0}px`;
      }
    }
    g.lx = x; g.ly = y;
  }
  function restoreDrag(g) {
    for (const [el, own] of g.els) { if (own == null) el.removeAttribute('transform'); else el.setAttribute('transform', own); }
    for (const entry of buttons.values()) entry.el.style.translate = '';
  }
  function onUp(e) {
    const g = gesture;
    gesture = null;
    if (!g) return;
    const x = e.clientX, y = e.clientY;
    if (g.kind === 'turn') {
      if (!g.moved) {
        const s3 = stage3d(), name = s3 ? s3.pick(g.stage, x, y) : null;
        if (name != null) post('askPart', name);
      }
      return;
    }
    restoreDrag(g);
    const card = g.card;
    if (g.moved) {
      const dx = (x - g.x0) / unit, dy = (y - g.y0) / unit;
      for (const entry of buttons.values()) if (!entry.owner && inside(entry.box, card.box)) { entry.box[0] += dx; entry.box[1] += dy; }
      call(c => c.moveCard({ marks: card.marks, dx, dy }));
      if (card.window) { const m = winMoves.get(card.window.mark) || [0, 0]; winMoves.set(card.window.mark, [m[0] + dx, m[1] + dy]); }
      refreshHits();
      return;
    }
    const win = card.window;
    if (!win) return;
    const s = win.scale || 1, wb = win.box, header = win.header || 28, cy = wb[1] + header / 2 * s, px = x / unit, py = y / unit;
    const near = k => Math.hypot(px - (wb[0] + DOT_X[k] * s), py - cy) <= DOT_HIT * s;
    if (near(0)) closeCard(card);
    else if (near(1)) zoomCard(card);
  }
  function onCancel() {
    const g = gesture;
    gesture = null;
    if (g && g.kind === 'drag') restoreDrag(g);
    refreshHits();
  }
  function onWheel(e) {
    const s3 = stage3d(), stage = s3 ? s3.stageAt(e.clientX, e.clientY) : null;
    if (!stage) return;
    if (typeof e.preventDefault === 'function') e.preventDefault();
    post('touched', null);
    s3.zoom(stage, e.deltaY);
  }
  function closeCard(card) {
    const mark = card.window && card.window.mark;
    for (const [i, entry] of Array.from(buttons)) if (entry.owner && entry.owner.mark === mark) { entry.el.remove(); buttons.delete(i); }
    const result = parse(call(c => c.closeCard({ marks: card.marks })));
    refreshHits();
    if (result && result.left === 0) W.setTimeout(() => post('empty', null), 600);
  }
  function zoomCard(card) {
    const win = card.window;
    if (win.zoomed) {
      call(c => c.zoomCard({ marks: card.marks, to: null }));
      winMoves.delete(win.mark);
    } else {
      const margin = ZOOM_MARGIN / unit, [bx, by, bw, bh] = win.box, moved = winMoves.get(win.mark) || [0, 0];
      const ox = bx - moved[0], oy = by - moved[1];
      const k = Math.max(0.05, Math.min((canvasW - 2 * margin) / bw, (canvasH - 2 * margin) / bh));
      call(c => c.zoomCard({ marks: card.marks, to: [k, canvasW / 2 - k * (ox + bw / 2), canvasH / 2 - k * (oy + bh / 2)] }));
    }
    refreshHits();
    W.setTimeout(refreshHits, 600);
  }
  function input(phase, x, y, deltaY = 0) {
    if (![x, y, deltaY].every(finite) || !div) return;
    const doc = W.document;
    const target = (typeof doc.elementFromPoint === 'function' && doc.elementFromPoint(x, y)) || div;
    const ev = { clientX: x, clientY: y, deltaY, target, pointerId: null, preventDefault() {}, stopPropagation() {} };
    if (phase === 'down') {
      const b = closestButton(target);
      if (b) { inputButton = b; return; }
      inputButton = null;
      onDown(ev);
    } else if (phase === 'move') { if (!inputButton) onMove(ev); }
    else if (phase === 'up') {
      if (inputButton) { const b = inputButton; inputButton = null; if (closestButton(target) === b) b.click(); return; }
      onUp(ev);
    } else if (phase === 'wheel') onWheel(ev);
  }

  // ---------------------------------------------------------------- public API
  function forgetTurnState() {
    analysis = null; handled = new Set(); heardMax = -1; drawnLines = []; acked = new Set(); stale = false; validating = false;
  }
  globalThis.HeyMateCanvas = {
    begin(o) {
      o = o || {};
      boot();
      dropButtons();
      forgetTurnState();
      lineOffset = 0;
      askedPhotos = new Set(); missingPhotos = new Set(); pageLinks = new Map(); pageSearches = new Map(); askedPages = new Set();
      winMoves.clear();
      canvasW = +o.w > 0 ? +o.w : 800; canvasH = +o.h > 0 ? +o.h : 600;
      const width = +o.width > 0 ? +o.width : canvasW;
      unit = width / canvasW;
      W.__mateUnitPx = unit;
      lastHits = null;
      setupSurface();
      return call(c => c.beginStream({ w: canvasW, h: canvasH, width, subtitles: false, ink: o.ink || '#3380FF' }));
    },
    feed(code, done) {
      if (!G) return null;
      const text = call(c => c.feed({ code, done: !!done }));
      const a = parse(text);
      if (a && Array.isArray(a.actions)) analysis = a;
      searchPhotos();
      heard();
      return text;
    },
    line(k) {
      if (!G) return false;
      const result = call(c => c.line(lineOffset + k));
      heardMax = Math.max(heardMax, lineOffset + k);
      heard();
      return result;
    },
    lineLength(k, seconds) { return call(c => c.lineLength(lineOffset + k, seconds)); },
    continue() {
      if (!G) return null;
      drawnLines = []; acked = new Set(); stale = false; validating = false; analysis = null;
      const text = call(c => c.continueStream({}));
      const r = parse(text);
      lineOffset = r && finite(r.firstLine) ? r.firstLine : 0;
      return text;
    },
    finish() { return call(c => c.finish()); },
    isFinished() { return G ? !!call(c => c.isFinished()) : true; },
    state() { return G ? call(c => c.state()) : null; },
    clear() {
      const result = G ? call(c => c.clear()) : null;
      dropButtons();
      forgetPhotos();
      forgetTurnState();
      winMoves.clear();
      setupSurface();
      refreshHits();
      return result;
    },
    screenChanged() {
      stale = true; validating = true; source = null; lastMarks = null;
      screen = null;
      if (!G) return null;
      analysis = null;
      const result = call(c => c.dropPointing());
      refreshHits();
      return result;
    },
    bindScreenMarks(src, validate = false) { source = src == null ? null : String(src); validating = !!validate; lastMarks = null; },
    screenScrolling() { validating = true; screen = null; },
    scrollScreenMarks(src, updates) {
      if (!G || src == null || String(src) !== source) return;
      screen = null;
      call(c => c.scrollScreenMarks(updates));
    },
    photoFound,
    input,
    screenSampling: sampling,
    inspectDrawing() {
      const out = { error: analysis ? analysis.error || null : null, warnings: analysis && Array.isArray(analysis.warnings) ? analysis.warnings : [], cards: [], screenMarks: [], text: [] };
      if (!G) return out;
      out.cards = readCards().map(c => c.box);
      const marks = parse(G.mateCanvas.screenMarks(true));
      out.screenMarks = Array.isArray(marks) ? marks : [];
      if (svg) {
        const base = div.getBoundingClientRect();
        for (const t of svg.querySelectorAll('text')) {
          const r = t.getBoundingClientRect();
          if (!(r.width > 0 && r.height > 0)) continue;
          out.text.push({ text: t.textContent, box: [(r.left - base.left) / unit, (r.top - base.top) / unit, r.width / unit, r.height / unit] });
        }
      }
      return out;
    },
    inspectFigures() {
      const s3 = stage3d();
      if (!s3) return [];
      return Array.from(s3.stages.values(), s => ({
        id: s.id, zoom: s.zoom, yaw: s.yaw, tilt: s.tilt, spin: s.spin, fov: s.camera ? s.camera.fov : null,
        target: s.target ? [s.target.x, s.target.y, s.target.z] : null, interaction: s.holdUntil || 0,
        motions: s.motions.map(m => m && m.kind),
        parts: Array.from(s.parts.values(), p => {
          const parent = p.parent && p.parent.userData && p.parent.userData.id != null && s.parts.get(p.parent.userData.id) === p.parent ? p.parent.userData.id : null;
          const mat = Array.isArray(p.material) ? p.material[0] : p.material;
          return {
            id: p.userData.id, name: p.name, geometry: p.geometry ? p.geometry.uuid : null,
            color: mat && mat.color ? mat.color.getHexString() : null, visible: p.visible,
            position: [p.position.x, p.position.y, p.position.z], rotation: [p.rotation.x, p.rotation.y, p.rotation.z],
            scale: [p.scale.x, p.scale.y, p.scale.z], parent,
          };
        }),
      }));
    },
  };
})();
