// mate-draw-engine.js: heyMate's drawing engine. It runs drawing programs (a small JavaScript-shaped language)
// into marks, renders marks into an SVG-shaped document with hand-drawn draw-in animation, paces them to speech,
// checks layout, and describes what is drawn. It installs the global MateDraw. No DOM, timers or frames needed to
// run programs; rendering uses whatever element model the host gives (mate-draw-native.js in the app).
(function (GLOBAL) {
'use strict';
const VERSION = 'mate-draw 2.0.0';

// ---------------------------------------------------------------- palette (scripts/drawing-palette.py --check)
const TONES = {
  ink: '#2B2E34', white: '#FFFFFF', grey: '#7D8088', butter: '#FDDC5B', sun: '#FEC254', orange: '#FDA75D',
  peach: '#FDBCA6', coral: '#DC655F', red: '#D74745', pink: '#FD9CBA', lilac: '#9E91E4', violet: '#6B5AD4',
  sky: '#4BA3F7', blue: '#195CC7', mint: '#7AD59C', leaf: '#439458', brown: '#9A633B', tan: '#D6A270',
  cream: '#F6EED8',
};
const REAL_TONES = {
  ink: '#2B2E34', white: '#F1EEE6', grey: '#7C8088', butter: '#E5CC89', sun: '#D1A84B', orange: '#C46016',
  peach: '#CEA48C', coral: '#BD6254', red: '#E23439', pink: '#BF7883', lilac: '#9188B1', violet: '#5B4590',
  sky: '#7DA4C0', blue: '#234877', mint: '#90BA9E', leaf: '#46703D', brown: '#5F4025', tan: '#A98869',
  cream: '#E7DDC8',
};
const COLOR_WORDS = {
  yellow: 'sun', gold: 'sun', golden: 'sun', purple: 'violet', lavender: 'lilac', green: 'leaf', darkgreen: 'leaf',
  lightgreen: 'mint', lime: 'mint', lightblue: 'sky', skyblue: 'sky', darkblue: 'blue', navy: 'blue', black: 'ink',
  gray: 'grey', lightgrey: 'grey', lightgray: 'grey', beige: 'cream', rose: 'pink', magenta: 'pink', salmon: 'peach',
  teal: '#319287', turquoise: '#17B6A8',
};
const DEEPER = {
  butter: 'orange', sun: 'orange', orange: 'brown', peach: 'coral', coral: 'red', red: '#A32B2A', pink: 'coral',
  lilac: 'violet', violet: '#45369A', sky: 'blue', blue: '#0E3A82', mint: 'leaf', leaf: '#2A6339', brown: '#5E3B20',
  tan: 'brown', cream: 'tan', white: 'grey', grey: 'ink', ink: 'ink',
};
const LIMIT = 1500, EDIT_BASE = 2000, MIN_STAGE = 24;
const DEFAULT_INK = '#3380FF';

const isHex = c => typeof c === 'string' && /^#([0-9a-f]{3}|[0-9a-f]{6}|[0-9a-f]{8})$/i.test(c.trim());
const normName = c => String(c).toLowerCase().replace(/[\s_-]+/g, '');
// A tone name, colour word or hex to its hex; table: TONES or REAL_TONES. Unknown: null.
function toneHex(c, table) {
  table = table || TONES;
  if (c == null || c === false) return null;
  if (typeof c === 'function' && c.toneName) c = c.toneName;
  if (typeof c !== 'string') return null;
  if (isHex(c)) return c.trim();
  if (/^(rgb|hsl)a?\(/i.test(c.trim())) return c.trim();
  const n = normName(c);
  if (table[n]) return table[n];
  const w = COLOR_WORDS[n];
  if (w) return isHex(w) ? w : table[w];
  return null;
}
const inkHex = () => { const v = GLOBAL.__mateInk; return isHex(v) ? v.toUpperCase() : DEFAULT_INK; };
const colorOf = (c, fallback) => toneHex(c) || fallback || TONES.ink;
function hexRgb(h) {
  h = String(h).replace('#', '');
  if (h.length === 3) h = h.split('').map(c => c + c).join('');
  const n = parseInt(h.slice(0, 6), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}
const rgbHex = rgb => '#' + rgb.map(v => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, '0')).join('').toUpperCase();
function deeper(c) {
  const n = typeof c === 'string' ? normName(c) : '';
  const name = TONES[n] ? n : (COLOR_WORDS[n] && !isHex(COLOR_WORDS[n]) ? COLOR_WORDS[n] : null);
  if (name && DEEPER[name]) return DEEPER[name];
  const hex = toneHex(c);
  if (!hex || !isHex(hex)) return 'ink';
  return rgbHex(hexRgb(hex).map(v => v * 0.68));
}
const luminance = hex => { const [r, g, b] = hexRgb(hex); return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255; };

// ---------------------------------------------------------------- geometry
// A seeded generator: a Weyl sequence through a 32-bit finaliser. Strings are hashed (FNV-1a) into the seed.
function seedOf(seed) {
  if (typeof seed === 'number' && Number.isFinite(seed)) return (seed * 2654435761) >>> 0;
  let h = 2166136261;
  for (const ch of String(seed)) { h ^= ch.codePointAt(0); h = Math.imul(h, 16777619); }
  return h >>> 0;
}
function rng(seed) {
  let s = seedOf(seed);
  return () => {
    s = (s + 0x9E3779B9) >>> 0;
    let z = s;
    z = Math.imul(z ^ (z >>> 16), 0x85EBCA6B);
    z = Math.imul(z ^ (z >>> 13), 0xC2B2AE35);
    z ^= z >>> 16;
    return (z >>> 0) / 4294967296;
  };
}
const fmt = v => { const r = Math.round(v * 10) / 10; return String(r === 0 ? 0 : r); };
const dist2 = (a, b) => Math.hypot(b[0] - a[0], b[1] - a[1]);
function dedupe(points) {
  const out = [];
  for (const p of points || []) if (p && Number.isFinite(p[0]) && Number.isFinite(p[1]) && (!out.length || dist2(out[out.length - 1], p) > 1e-6)) out.push([p[0], p[1]]);
  return out;
}
const polyLength = p => { let L = 0; for (let i = 1; i < p.length; i++) L += dist2(p[i - 1], p[i]); return L; };
// Centripetal Catmull-Rom through the points: no loops or overshoot, exact ends; closed returns to its start.
function catmull(points, closed, per) {
  const p = dedupe(points);
  if (closed && p.length > 2 && dist2(p[0], p[p.length - 1]) < 1e-6) p.pop();
  if (p.length < 3) return closed && p.length ? p.concat([p[0]]) : p;
  const n = p.length, out = [p[0].slice()];
  const at = i => closed ? p[(i + n) % n] : p[Math.max(0, Math.min(n - 1, i))];
  const segs = closed ? n : n - 1;
  for (let i = 0; i < segs; i++) {
    const p0 = at(i - 1), p1 = at(i), p2 = at(i + 1), p3 = at(i + 2);
    const t01 = Math.sqrt(dist2(p0, p1)) || 1e-4, t12 = Math.sqrt(dist2(p1, p2)) || 1e-4, t23 = Math.sqrt(dist2(p2, p3)) || 1e-4;
    const m1 = [0, 1].map(k => (p2[k] - p1[k]) + t12 * ((p1[k] - p0[k]) / t01 - (p2[k] - p0[k]) / (t01 + t12)));
    const m2 = [0, 1].map(k => (p2[k] - p1[k]) + t12 * ((p3[k] - p2[k]) / t23 - (p3[k] - p1[k]) / (t12 + t23)));
    if (!closed && i === 0) m1[0] = m1[1] = 0, m1[0] = p2[0] - p1[0], m1[1] = p2[1] - p1[1];
    const steps = per || Math.max(4, Math.min(24, Math.ceil(dist2(p1, p2) / 6)));
    for (let s = 1; s <= steps; s++) {
      const t = s / steps, t2 = t * t, t3 = t2 * t;
      const h00 = 2 * t3 - 3 * t2 + 1, h10 = t3 - 2 * t2 + t, h01 = -2 * t3 + 3 * t2, h11 = t3 - t2;
      out.push(s === steps ? p2.slice() : [0, 1].map(k => h00 * p1[k] + h10 * m1[k] + h01 * p2[k] + h11 * m2[k]));
    }
  }
  if (closed) out[out.length - 1] = out[0].slice();
  return out;
}
// Resample at roughly even spacing, keeping every vertex.
function densify(points, step) {
  const p = dedupe(points);
  step = step > 0 ? step : 6;
  if (p.length < 2) return p;
  const out = [p[0]];
  for (let i = 1; i < p.length; i++) {
    const a = p[i - 1], b = p[i], n = Math.max(1, Math.round(dist2(a, b) / step));
    for (let k = 1; k <= n; k++) out.push([a[0] + (b[0] - a[0]) * k / n, a[1] + (b[1] - a[1]) * k / n]);
  }
  return out;
}
// Dashes of exactly `on`, gaps of exactly `off`; the last partial dash is dropped.
function dashes(points, on, off) {
  const p = dedupe(points), out = [];
  if (p.length < 2 || !(on > 0)) return out;
  off = Math.max(0, off || 0);
  let cur = null, inDash = true, left = on;
  for (let i = 1; i < p.length; i++) {
    let a = p[i - 1]; const b = p[i];
    let seg = dist2(a, b);
    while (seg > 1e-9) {
      const take = Math.min(left, seg), t = take / seg;
      const q = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
      if (inDash) { if (!cur) cur = [a]; cur.push(q); }
      left -= take; seg -= take; a = q;
      if (left <= 1e-9) {
        if (inDash) { out.push(cur); cur = null; }
        inDash = !inDash; left = inDash ? on : off;
        if (!inDash && off === 0) { inDash = true; left = on; }
      }
    }
  }
  return out;
}
// A hand-drawn version of a polyline: each segment bows a little and wobbles smoothly; ends stay put.
function handSegments(points, opts) {
  opts = opts || {};
  const p = dedupe(points), r = opts.rng || rng(opts.seed || 1);
  const wob = opts.wobble == null ? 1 : +opts.wobble || 0, bowK = opts.bow === 'pen' ? 0.004 : opts.bow == null ? 0.012 : +opts.bow || 0;
  if (p.length < 2) return p;
  const out = [p[0].slice()];
  for (let i = 1; i < p.length; i++) {
    const a = p[i - 1], b = p[i], L = dist2(a, b), n = Math.max(1, Math.ceil(L / 7));
    const nx = -(b[1] - a[1]) / L, ny = (b[0] - a[0]) / L;
    const bow = (r() - 0.5) * 2 * bowK * L, ph = r() * 6.28, fr = 1.5 + r() * 2;
    const amp = Math.min(1.4, L * 0.02) * wob;
    for (let k = 1; k <= n; k++) {
      const t = k / n, env = Math.sin(Math.PI * t);
      const off = env * bow + env * amp * Math.sin(ph + t * fr * Math.PI);
      out.push(k === n ? b.slice() : [a[0] + (b[0] - a[0]) * t + nx * off, a[1] + (b[1] - a[1]) * t + ny * off]);
    }
  }
  return out;
}
// Points round a hand-drawn ellipse that closes slightly imperfectly.
function ellipsePts(cx, cy, rx, ry, rot, opts) {
  opts = opts || {};
  const r = opts.rng || rng(opts.seed || 1), wob = opts.wobble == null ? 1 : +opts.wobble || 0;
  const start = r() * Math.PI * 2, over = (6 + r() * 8) * Math.PI / 180 * (wob ? 1 : 0);
  const n = Math.max(16, Math.min(90, Math.round((rx + ry) / 3))), c = Math.cos(rot || 0), s = Math.sin(rot || 0);
  const ph = r() * 6.28, drift = (r() - 0.5) * 0.04 * wob, out = [];
  for (let i = 0; i <= n; i++) {
    const t = i / n, a = start + t * (Math.PI * 2 + over);
    const k = 1 + wob * (0.012 * Math.sin(ph + a * 2) + drift * t);
    const x = Math.cos(a) * rx * k, y = Math.sin(a) * ry * k;
    out.push([cx + x * c - y * s, cy + x * s + y * c]);
  }
  return out;
}
// Stroke outlines are unions of convex pieces (gentle runs, plus round discs at joins and ends), all wound the same
// way, so the fill can never fold where the centreline turns tighter than the pen is wide.
function disc(c, r) {
  const x = c[0], y = c[1];
  return `M${fmt(x - r)} ${fmt(y)}A${fmt(r)} ${fmt(r)} 0 1 1 ${fmt(x + r)} ${fmt(y)}A${fmt(r)} ${fmt(r)} 0 1 1 ${fmt(x - r)} ${fmt(y)}Z`;
}
function polyPath(pts) {
  let area = 0;
  for (let i = 0; i < pts.length; i++) { const a = pts[i], b = pts[(i + 1) % pts.length]; area += a[0] * b[1] - b[0] * a[1]; }
  if (area < 0) pts = pts.slice().reverse();
  return 'M' + pts.map(p => fmt(p[0]) + ' ' + fmt(p[1])).join('L') + 'Z';
}
function outlinePieces(line, widthAt, caps) {
  const p = dedupe(line);
  if (p.length < 2 || polyLength(p) < 1e-6) return null;
  const parts = [], n = p.length;
  const dir = i => { const a = p[i], b = p[i + 1], L = dist2(a, b); return [(b[0] - a[0]) / L, (b[1] - a[1]) / L]; };
  let run = [0];
  const flush = () => {
    if (run.length < 2) return;
    const left = [], right = [];
    for (let j = 0; j < run.length; j++) {
      const i = run[j], w = widthAt(i);
      let d;
      if (j === 0) d = dir(i); else if (j === run.length - 1) d = dir(i - 1);
      else { const d1 = dir(i - 1), d2 = dir(i); d = [d1[0] + d2[0], d1[1] + d2[1]]; const L = Math.hypot(d[0], d[1]) || 1; d = [d[0] / L, d[1] / L]; }
      left.push([p[i][0] - d[1] * w, p[i][1] + d[0] * w]);
      right.push([p[i][0] + d[1] * w, p[i][1] - d[0] * w]);
    }
    parts.push(polyPath(left.concat(right.reverse())));
  };
  let turned = 0;
  for (let i = 1; i < n; i++) {
    run.push(i);
    if (i === n - 1) break;
    const d1 = dir(i - 1), d2 = dir(i), ang = Math.acos(Math.max(-1, Math.min(1, d1[0] * d2[0] + d1[1] * d2[1])));
    const w = widthAt(i), short = dist2(p[i - 1], p[i]) < w * 1.2 || dist2(p[i], p[i + 1]) < w * 1.2;
    turned += ang;
    if (ang > 0.42 || (short && ang > 0.08) || turned > 2.4) {
      flush();
      if (w > 0.05) parts.push(disc(p[i], w));
      run = [i]; turned = 0;
    }
  }
  flush();
  if (caps) for (const i of [0, n - 1]) if (widthAt(i) > 0.05) parts.push(disc(p[i], widthAt(i)));
  return parts.join('');
}
// A tapered (brush-pen) outline of a line; null when it has no length.
function outline(line, width, opts) {
  const p = dedupe(line), L = polyLength(p), half = Math.max(0.2, (width || 2) / 2);
  if (p.length < 2 || L < 1e-6) return null;
  const taper = !(opts && opts.taper === false), along = [0];
  for (let i = 1; i < p.length; i++) along.push(along[i - 1] + dist2(p[i - 1], p[i]));
  const ramp = Math.min(L * 0.35, half * 6 + 4);
  return outlinePieces(p, i => {
    if (!taper) return half;
    const a = along[i], e = Math.min(a, L - a);
    return half * (0.38 + 0.62 * Math.min(1, e / ramp));
  }, !taper || true);
}
// An even-width outline with round caps and joins (the screen pen).
function evenOutline(line, halfWidth) {
  const p = dedupe(line);
  if (p.length < 2 || polyLength(p) < 1e-6) return null;
  const h = Math.max(0.2, halfWidth || 1);
  return outlinePieces(p, () => h, true);
}

// ---------------------------------------------------------------- SVG path data (geometry for length and boxes)
// Polylines for each sub-path of an SVG path, with curves and arcs flattened along the real curve.
function pathPolylines(d) {
  const toks = String(d || '').match(/[a-df-z]|[-+]?(?:\d*\.\d+|\d+\.?)(?:e[-+]?\d+)?/gi) || [];
  const out = [];
  let i = 0, cmd = '', x = 0, y = 0, sx = 0, sy = 0, cur = null, lc = null, lq = null;
  const num = () => +toks[i++];
  const has = () => i < toks.length && !/^[a-z]$/i.test(toks[i]);
  const to = (nx, ny) => { if (!cur) { cur = [[x, y]]; out.push(cur); } cur.push([nx, ny]); x = nx; y = ny; };
  const bez = (pts) => { const n = 16, P = [[x, y], ...pts]; for (let k = 1; k <= n; k++) { const t = k / n; let q = P.map(p => p.slice()); while (q.length > 1) q = q.slice(1).map((p, j) => [q[j][0] + (p[0] - q[j][0]) * t, q[j][1] + (p[1] - q[j][1]) * t]); to(q[0][0], q[0][1]); } };
  while (i < toks.length) {
    if (/^[a-z]$/i.test(toks[i])) cmd = toks[i++];
    else if (!cmd) { i++; continue; }
    const rel = cmd === cmd.toLowerCase(), C = cmd.toUpperCase(), ox = rel ? x : 0, oy = rel ? y : 0;
    if (C === 'Z') { if (cur) to(sx, sy); cur = null; lc = lq = null; continue; }
    if (!has()) { if (C !== 'Z') { cmd = ''; } continue; }
    if (C === 'M') { x = num() + ox; y = num() + oy; sx = x; sy = y; cur = [[x, y]]; out.push(cur); cmd = rel ? 'l' : 'L'; lc = lq = null; continue; }
    if (C === 'L') { to(num() + ox, num() + oy); lc = lq = null; }
    else if (C === 'H') { to(num() + ox, y); lc = lq = null; }
    else if (C === 'V') { to(x, num() + oy); lc = lq = null; }
    else if (C === 'C') { const a = [num() + ox, num() + oy], b = [num() + ox, num() + oy], e = [num() + ox, num() + oy]; bez([a, b, e]); lc = b; lq = null; }
    else if (C === 'S') { const a = lc ? [2 * x - lc[0], 2 * y - lc[1]] : [x, y], b = [num() + ox, num() + oy], e = [num() + ox, num() + oy]; bez([a, b, e]); lc = b; lq = null; }
    else if (C === 'Q') { const a = [num() + ox, num() + oy], e = [num() + ox, num() + oy]; bez([a, e]); lq = a; lc = null; }
    else if (C === 'T') { const a = lq ? [2 * x - lq[0], 2 * y - lq[1]] : [x, y], e = [num() + ox, num() + oy]; bez([a, e]); lq = a; lc = null; }
    else if (C === 'A') {
      let rx = Math.abs(num()), ry = Math.abs(num()); const phi = num() * Math.PI / 180, large = num(), sweep = num(), ex = num() + ox, ey = num() + oy;
      if (!rx || !ry) { to(ex, ey); continue; }
      const c = Math.cos(phi), s = Math.sin(phi), dx = (x - ex) / 2, dy = (y - ey) / 2;
      const x1 = c * dx + s * dy, y1 = -s * dx + c * dy;
      const lam = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
      if (lam > 1) { rx *= Math.sqrt(lam); ry *= Math.sqrt(lam); }
      let k = Math.sqrt(Math.max(0, (rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1) / (rx * rx * y1 * y1 + ry * ry * x1 * x1)));
      if (+large === +sweep) k = -k;
      const cx1 = k * rx * y1 / ry, cy1 = -k * ry * x1 / rx;
      const cx = c * cx1 - s * cy1 + (x + ex) / 2, cy = s * cx1 + c * cy1 + (y + ey) / 2;
      const ang = (ux, uy) => Math.atan2(uy, ux);
      const t1 = ang((x1 - cx1) / rx, (y1 - cy1) / ry);
      let dt = ang((-x1 - cx1) / rx, (-y1 - cy1) / ry) - t1;
      if (+sweep && dt < 0) dt += 2 * Math.PI; else if (!+sweep && dt > 0) dt -= 2 * Math.PI;
      const n = Math.max(4, Math.ceil(Math.abs(dt) / 0.15));
      for (let q = 1; q <= n; q++) { const t = t1 + dt * q / n, px = rx * Math.cos(t), py = ry * Math.sin(t); to(q === n ? ex : c * px - s * py + cx, q === n ? ey : s * px + c * py + cy); }
      lc = lq = null;
    } else { i++; }
  }
  return out.filter(l => l.length > 0);
}
const pathLength = d => pathPolylines(d).reduce((s, l) => s + polyLength(l), 0);
function boxOfPoints(pts, pad) {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const p of pts) { if (!p || !Number.isFinite(p[0]) || !Number.isFinite(p[1])) continue; x0 = Math.min(x0, p[0]); y0 = Math.min(y0, p[1]); x1 = Math.max(x1, p[0]); y1 = Math.max(y1, p[1]); }
  if (x0 === Infinity) return null;
  pad = pad || 0;
  return [x0 - pad, y0 - pad, x1 - x0 + 2 * pad, y1 - y0 + 2 * pad];
}
const geometry = { rng, catmull, densify, dashes, handSegments, ellipsePts, outline, evenOutline, pathPolylines, pathLength, fmt };

// ---------------------------------------------------------------- reading program text
const KW_EXPR = new Set(['return', 'typeof', 'instanceof', 'in', 'of', 'new', 'delete', 'void', 'throw', 'case', 'do', 'else', 'yield', 'await', 'extends']);
const PUNCT = ['>>>=', '...', '===', '!==', '**=', '<<=', '>>=', '>>>', '&&=', '||=', '??=', '=>', '?.', '??', '**', '==', '!=', '<=', '>=', '&&', '||', '++', '--', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '<<', '>>'];
function skipString(code, i) {
  const q = code[i];
  for (let j = i + 1; j < code.length; j++) {
    const c = code[j];
    if (c === '\\') { j++; continue; }
    if (c === q) return [j + 1, false];
    if (c === '\n') return [j, true];
  }
  return [code.length, true];
}
function skipTemplate(code, i) {
  for (let j = i + 1; j < code.length; j++) {
    const c = code[j];
    if (c === '\\') { j++; continue; }
    if (c === '`') return [j + 1, false];
    if (c === '$' && code[j + 1] === '{') {
      let depth = 1; j += 2;
      for (; j < code.length && depth; j++) {
        const d = code[j];
        if (d === '"' || d === "'") { j = skipString(code, j)[0] - 1; }
        else if (d === '`') { const r = skipTemplate(code, j); if (r[1]) return [code.length, true]; j = r[0] - 1; }
        else if (d === '{') depth++;
        else if (d === '}') depth--;
      }
      if (depth) return [code.length, true];
      j--;
    }
  }
  return [code.length, true];
}
function skipRegex(code, i) {
  let cls = false;
  for (let j = i + 1; j < code.length; j++) {
    const c = code[j];
    if (c === '\n') return -1;
    if (c === '\\') { j++; continue; }
    if (c === '[') cls = true; else if (c === ']') cls = false;
    else if (c === '/' && !cls) { j++; while (j < code.length && /[a-z]/i.test(code[j])) j++; return j; }
  }
  return -1;
}
function regexAllowed(prev) {
  if (!prev) return true;
  if (prev.t === 'num' || prev.t === 'str' || prev.t === 'tpl' || prev.t === 're') return false;
  if (prev.t === 'id') return KW_EXPR.has(prev.v);
  return !(prev.v === ')' || prev.v === ']' || prev.v === '++' || prev.v === '--');
}
// Tokens of the text from i: {t: id|num|str|tpl|re|p|nl|com, v, s, e, open?}.
function lex(code, i) {
  const toks = [], n = code.length;
  let prev = null;
  i = i || 0;
  while (i < n) {
    const c = code[i];
    if (c === '\n' || c === '\r' || c === ' ' || c === ' ') { if (!toks.length || toks[toks.length - 1].t !== 'nl') toks.push({ t: 'nl', s: i, e: i + 1 }); i++; continue; }
    if (c === ' ' || c === '\t' || c === '\v' || c === '\f' || c === ' ' || c === '﻿') { i++; continue; }
    if (c === '/' && code[i + 1] === '/') { let j = code.indexOf('\n', i); if (j < 0) j = n; toks.push({ t: 'com', s: i, e: j }); i = j; continue; }
    if (c === '/' && code[i + 1] === '*') { let j = code.indexOf('*/', i + 2); const open = j < 0; j = open ? n : j + 2; toks.push({ t: 'com', s: i, e: j, open, nl: code.slice(i, j).includes('\n') }); i = j; continue; }
    let tok;
    if (c === '"' || c === "'") { const [j, open] = skipString(code, i); tok = { t: 'str', s: i, e: j, open }; }
    else if (c === '`') { const [j, open] = skipTemplate(code, i); tok = { t: 'tpl', s: i, e: j, open }; }
    else if (c === '/' && regexAllowed(prev) && skipRegex(code, i) > 0) tok = { t: 're', s: i, e: skipRegex(code, i) };
    else if (/[0-9]/.test(c) || (c === '.' && /[0-9]/.test(code[i + 1] || ''))) {
      const m = /^(?:0[xob][0-9a-f_]+|(?:\d[\d_]*\.?[\d_]*|\.\d[\d_]*)(?:e[-+]?\d+)?)n?/i.exec(code.slice(i, i + 64));
      tok = { t: 'num', s: i, e: i + (m ? m[0].length : 1) };
    } else if (/[A-Za-z_$\u0080-￿]/.test(c)) {
      let j = i + 1;
      while (j < n && /[\w$\u0080-￿]/.test(code[j])) j++;
      tok = { t: 'id', s: i, e: j, v: code.slice(i, j) };
    } else {
      const p = PUNCT.find(op => code.startsWith(op, i)) || c;
      tok = { t: 'p', s: i, e: i + p.length, v: p };
    }
    toks.push(tok); prev = tok; i = tok.e;
  }
  return toks;
}
const BLOCK_START = new Set(['function', 'class', 'if', 'for', 'while', 'do', 'try', 'switch', 'with', '{']);
const HEADER_KW = new Set(['if', 'for', 'while', 'with', 'switch', 'catch']);
const CONT_START = new Set(['.', '?.', '?', '??', ':', ',', '+', '-', '*', '**', '/', '%', '=', '==', '===', '!=', '!==', '<', '>', '<=', '>=',
  '&&', '||', '&', '|', '^', '<<', '>>', '>>>', '=>', '+=', '-=', '*=', '/=', '%=', '**=', '&&=', '||=', '??=', '&=', '|=', '^=', '<<=', '>>=', '>>>=', 'in', 'instanceof', 'else', 'catch', 'finally']);
const CONT_END = new Set(['.', '?.', '?', '??', ':', ',', '+', '-', '*', '**', '/', '%', '=', '==', '===', '!=', '!==', '<', '>', '<=', '>=', '&&', '||',
  '&', '|', '^', '<<', '>>', '>>>', '=>', '+=', '-=', '*=', '/=', '%=', '**=', '&&=', '||=', '??=', '&=', '|=', '^=', '<<=', '>>=', '>>>=', '!', '~', '...',
  'new', 'typeof', 'instanceof', 'in', 'of', 'delete', 'void', 'extends', 'else', 'do', 'await', 'yield', 'case', 'const', 'let', 'var', 'function', 'class', 'async', 'throw', 'return']);
const tv = t => t && (t.t === 'p' || t.t === 'id') ? t.v : null;
// End offsets of the complete top-level statements in code, scanning from `from`. With `final`, the end of the
// text closes the last statement.
function findEnds(code, from, final) {
  const toks = lex(code, from), ends = [];
  let depth = 0, first = null, last = null, open = false, expectBody = false, headerDepth = -1, isDo = false, isIf = false, comment = false;
  const reset = () => { first = null; last = null; open = false; expectBody = false; headerDepth = -1; isDo = false; isIf = false; };
  const sig = k => { for (let j = k; j < toks.length; j++) if (toks[j].t !== 'nl' && toks[j].t !== 'com') return toks[j]; return null; };
  const end = at => {
    if (ends.length && first && first.v === ';' && first === last) ends[ends.length - 1] = at; // a stray ';' joins the statement before
    else ends.push(at);
    reset();
  };
  for (let k = 0; k < toks.length; k++) {
    const t = toks[k];
    if (t.t === 'com') {
      if (t.open) { open = true; continue; }
      if (!first && depth === 0) {
        const lineStart = code.lastIndexOf('\n', t.s - 1) + 1;
        if (/^\s*$/.test(code.slice(lineStart, t.s)) && (t.e < code.length || final)) ends.push(t.e);
      }
      continue;
    }
    if (t.t === 'nl') {
      if (depth || !first || open) continue;
      if (expectBody || CONT_END.has(tv(last))) continue;
      const next = sig(k + 1);
      if (!next) { if (final) end(last.e); continue; }
      if (CONT_START.has(tv(next))) continue;
      end(last.e);
      continue;
    }
    if (t.open) open = true;
    if (!first) { first = t; isDo = t.v === 'do'; isIf = t.v === 'if'; if (t.v === 'async' && tv(toks[k + 1]) === 'function') first = { v: 'function', t: 'id' }; }
    if (expectBody && depth === 0 && t !== first) expectBody = false;
    const v = tv(t);
    if (v === '(' || v === '[' || v === '{') {
      if (v === '(' && depth === 0 && HEADER_KW.has(tv(last))) headerDepth = 0;
      depth++;
    } else if (v === ')' || v === ']' || v === '}') {
      depth = Math.max(0, depth - 1);
      if (v === ')' && depth === 0 && headerDepth === 0) { headerDepth = -1; expectBody = true; }
      if (v === '}' && depth === 0 && BLOCK_START.has(first.v)) {
        last = t;
        const next = sig(k + 1);
        if (!next) { if (final || (t.e < code.length && !isIf && !isDo && false)) end(t.e); continue; }
        const nv = tv(next);
        if (nv === 'else' || nv === 'catch' || nv === 'finally' || (isDo && nv === 'while')) { if (nv === 'else') isIf = true; continue; }
        if (next.t === 'id' && next.e >= code.length && !final && ['else', 'catch', 'finally', 'while'].some(w => w.startsWith(next.v))) continue;
        if (CONT_START.has(nv) && nv !== 'in') continue;
        end(t.e);
        continue;
      }
    } else if (v === ';' && depth === 0) {
      last = t;
      const next = sig(k + 1);
      if (!next) { if (final || (t.e < code.length && !isIf)) end(t.e); continue; }
      if (tv(next) === 'else' && isIf) continue;
      if (isIf && next.t === 'id' && next.e >= code.length && !final && 'else'.startsWith(next.v)) continue;
      end(t.e);
      continue;
    } else if (v === 'else' && depth === 0) { expectBody = true; last = t; continue; }
    else if (v === 'do' && depth === 0 && t === first) { expectBody = true; }
    last = t;
  }
  if (final && first && last) end(last.e);
  return ends;
}
function statementEnds(code, final) { return findEnds(String(code || ''), 0, !!final); }
// A stateful scanner: ends found before the last one are kept as the text grows; the last is recomputed.
function statementScanner() {
  let prev = '', ends = [];
  return (code, final) => {
    code = String(code || '');
    const keep = ends.length > 1 && code.startsWith(prev.slice(0, ends[ends.length - 2])) ? ends.slice(0, -1) : [];
    const from = keep.length ? keep[keep.length - 1] : 0;
    ends = keep.concat(findEnds(code, from, final).filter(e => e > from));
    prev = code;
    return ends.slice();
  };
}

// Names bound by a destructuring pattern (tokens a..b inclusive).
function patternNames(toks, a, b) {
  const names = [];
  let depth = 0, skip = 0;
  for (let k = a; k <= b; k++) {
    const v = tv(toks[k]);
    if (v === '{' || v === '[' || v === '(') { depth++; continue; }
    if (v === '}' || v === ']' || v === ')') { depth--; if (skip && depth < skip) skip = 0; continue; }
    if (skip) continue;
    if (v === '=') { skip = depth; continue; }
    if (v === ',') { skip = 0; continue; }
    if (toks[k].t === 'id') {
      const nx = tv(toks[k + 1]);
      if (nx === ':') continue; // a property key
      names.push(toks[k].v);
    }
  }
  return names;
}
// Rewrites one top-level statement so its declarations live in the shared scope and its loops can be stopped.
// Line breaks are kept, so error lines match the program's own text.
function transform(text) {
  const all = lex(text, 0), toks = all.filter(t => t.t !== 'nl' && t.t !== 'com');
  const edits = [], names = [];
  let decl = null, hoist = false, call = null;
  const first = toks[0];
  const matchClose = k => { let d = 0; for (let j = k; j < toks.length; j++) { const v = tv(toks[j]); if (v === '(' || v === '[' || v === '{') d++; else if (v === ')' || v === ']' || v === '}') { d--; if (!d) return j; } } return toks.length - 1; };
  if (first && first.t === 'id' && /^(const|let|var)$/.test(first.v) && toks[1] && (toks[1].t === 'id' || tv(toks[1]) === '{' || tv(toks[1]) === '[')) {
    decl = first.v;
    edits.push({ s: first.s, e: first.e, text: '(' + ' '.repeat(first.e - first.s - 1) });
    let k = 1, lastTok = toks[toks.length - 1];
    if (tv(lastTok) === ';') lastTok = toks[toks.length - 2];
    while (k < toks.length) {
      let name = null;
      if (toks[k].t === 'id') { name = toks[k].v; names.push(name); k++; }
      else { const j = matchClose(k); names.push(...patternNames(toks, k, j)); k = j + 1; }
      if (tv(toks[k]) === '=') {
        const s = k + 1; let d = 0, j = s;
        for (; j < toks.length; j++) { const v = tv(toks[j]); if (v === '(' || v === '[' || v === '{') d++; else if (v === ')' || v === ']' || v === '}') d--; else if (d === 0 && (v === ',' || v === ';')) break; }
        if (name && toks[s] && j > s) {
          edits.push({ s: toks[s].s, e: toks[s].s, text: `(__mate_pn(${JSON.stringify(name)}), __mate_pe(` });
          edits.push({ s: toks[j - 1].e, e: toks[j - 1].e, text: '))' });
          if (!call) for (let q = s; q < j; q++) if (toks[q].t === 'id' && tv(toks[q + 1]) === '(') { call = toks[q].v; break; }
        }
        k = j;
      }
      if (tv(toks[k]) === ',') { k++; continue; }
      break;
    }
    edits.push({ s: lastTok.e, e: lastTok.e, text: ')' });
  } else if (first && (first.v === 'function' || (first.v === 'async' && tv(toks[1]) === 'function'))) {
    const nameTok = toks.find((t, j) => j > 0 && t.t === 'id' && t.v !== 'function');
    if (nameTok) { names.push(nameTok.v); edits.push({ s: first.s, e: first.s, text: nameTok.v + ' = ' }); hoist = true; decl = 'function'; }
  } else if (first && first.v === 'class' && toks[1] && toks[1].t === 'id') {
    names.push(toks[1].v); edits.push({ s: first.s, e: first.s, text: toks[1].v + ' = ' }); decl = 'class';
  } else if (first && first.t === 'id' && tv(toks[1]) === '(') call = first.v;
  else if (first && first.t === 'id' && tv(toks[1]) === '=' && toks[2] && toks[2].t === 'id' && tv(toks[3]) === '(') call = toks[2].v;
  // Loop guards: every while/for condition (and for-of/in body) checks the run's deadline.
  for (let k = 0; k < toks.length; k++) {
    const v = tv(toks[k]);
    if ((v !== 'while' && v !== 'for') || tv(toks[k - 1]) === '.' || tv(toks[k + 1]) !== '(') continue;
    const o = k + 1, c = matchClose(o);
    if (v === 'while') {
      edits.push({ s: toks[o].e, e: toks[o].e, text: '__mate_g() && (' }, { s: toks[c].s, e: toks[c].s, text: ')' });
      continue;
    }
    const semis = []; let d = 0, iter = false;
    for (let j = o; j <= c; j++) { const w = tv(toks[j]); if (w === '(' || w === '[' || w === '{') d++; else if (w === ')' || w === ']' || w === '}') d--; else if (d === 1 && w === ';') semis.push(j); else if (d === 1 && (w === 'of' || w === 'in')) iter = true; }
    if (semis.length === 2) {
      const [a, b] = semis;
      if (b === a + 1) edits.push({ s: toks[b].s, e: toks[b].s, text: '__mate_g()' });
      else edits.push({ s: toks[a + 1].s, e: toks[a + 1].s, text: '__mate_g() && (' }, { s: toks[b].s, e: toks[b].s, text: ')' });
    } else if (iter && tv(toks[c + 1]) === '{') edits.push({ s: toks[c + 1].e, e: toks[c + 1].e, text: '__mate_g();' });
  }
  edits.sort((a, b) => b.s - a.s || b.e - a.e);
  let body = text;
  for (const ed of edits) body = body.slice(0, ed.s) + ed.text + body.slice(ed.e);
  const comment = !first && all.some(t => t.t === 'com') ? all.filter(t => t.t === 'com').map(t => text.slice(t.s, t.e)).join(' ') : null;
  return { body, names, decl, hoist, call, empty: !first, comment };
}

// ---------------------------------------------------------------- text measuring (estimates; no DOM)
const HAND = "'Patrick Hand', 'Comic Sans MS', cursive", CARD = "'Barlow', 'Helvetica Neue', sans-serif";
const UI = "-apple-system, system-ui, 'Helvetica Neue', sans-serif", SERIF = "Georgia, 'Times New Roman', serif";
const STYLES = {
  hand: { size: 22, weight: 400 }, title: { size: 30, weight: 700 }, body: { size: 20, weight: 400 }, mono: { size: 18, weight: 400 },
  caps: { size: 15, weight: 600, spacing: 0.1 }, ui: { size: 15, weight: 500 }, serif: { size: 22, weight: 400 },
};
const MIN_TEXT = 14, MIN_UI = 11;
const fontOf = style => style === 'ui' ? UI : style === 'serif' ? SERIF : GLOBAL.__mateCardType === true ? CARD : HAND;
const isWide = cp => (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0xA4CF) || (cp >= 0xAC00 && cp <= 0xD7A3) ||
  (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFE30 && cp <= 0xFE4F) || (cp >= 0xFF00 && cp <= 0xFF60) || (cp >= 0xFFE0 && cp <= 0xFFE6) ||
  (cp >= 0x1F300 && cp <= 0x1FAFF) || cp >= 0x20000;
function textWidth(str, size, style) {
  let w = 0;
  for (const ch of String(str)) {
    const cp = ch.codePointAt(0);
    if (isWide(cp)) { w += 1; continue; }
    if (style === 'mono') { w += 0.6; continue; }
    let f = /[ .,:;'|!il1]/.test(ch) ? 0.28 : /[A-Z]/.test(ch) ? 0.6 : /[0-9]/.test(ch) ? 0.52 : /[mwMW]/.test(ch) ? 0.7 : 0.47;
    if (style === 'caps') f = Math.max(f, 0.58) + (STYLES.caps.spacing);
    if (style === 'title') f *= 1.06;
    w += f;
  }
  return w * size;
}
const lineHeightOf = m => (m.lineHeight > 0 ? m.lineHeight : 1.22) * m.size;
// [x, y, w, h] of a text mark (estimated).
function textBox(m) {
  const lines = m.lines || [String(m.text || '')], lh = lineHeightOf(m);
  const w = Math.max(...lines.map(l => textWidth(l, m.size, m.style)), 0);
  const x = m.at[0] - (m.anchor === 'middle' ? w / 2 : m.anchor === 'end' ? w : 0);
  const top = (m.base != null ? m.base : m.at[1]) - m.size * 0.82;
  return [x, top, w, lh * (lines.length - 1) + m.size * 1.08];
}

// ---------------------------------------------------------------- 3D helpers
const AXES = { x: [1, 0, 0], y: [0, 1, 0], z: [0, 0, 1] };
function axisVec(a, dflt) {
  if (Array.isArray(a) && a.length === 3 && a.every(Number.isFinite)) { const L = Math.hypot(...a); if (L > 0) return a.map(v => v / L); }
  if (typeof a === 'string') { const m = /^\s*([+-]?)\s*([xyz])\s*$/i.exec(a); if (m) return AXES[m[2].toLowerCase()].map(v => (m[1] === '-' ? -v : v) + 0); }
  return dflt || [0, 1, 0];
}
const r4 = v => { const r = Math.round(v * 1e4) / 1e4; return r === 0 ? 0 : r; };
function canon(v) {
  if (typeof v === 'number') return Number.isFinite(v) ? r4(v) : undefined;
  if (typeof v === 'string' || typeof v === 'boolean' || v === null) return v;
  if (Array.isArray(v)) return v.map(x => { const c = canon(x); return c === undefined ? null : c; });
  if (v && typeof v === 'object') {
    const o = {};
    for (const k of Object.keys(v).sort()) { const c = canon(v[k]); if (c !== undefined) o[k] = c; }
    return o;
  }
  return undefined;
}
function eulerMatrix(r) {
  const [x, y, z] = r.map(v => v * Math.PI / 180), a = Math.cos(x), b = Math.sin(x), c = Math.cos(y), d = Math.sin(y), e = Math.cos(z), f = Math.sin(z);
  const ae = a * e, af = a * f, be = b * e, bf = b * f;
  return [[c * e, -c * f, d], [af + be * d, ae - bf * d, -b * c], [bf - ae * d, be + af * d, a * c]];
}
function matrixEuler(m) {
  const y = Math.asin(Math.max(-1, Math.min(1, m[0][2])));
  let x, z;
  if (Math.abs(m[0][2]) < 0.9999999) { x = Math.atan2(-m[1][2], m[2][2]); z = Math.atan2(-m[0][1], m[0][0]); }
  else { x = Math.atan2(m[2][1], m[1][1]); z = 0; }
  return [x, y, z].map(v => r4(v * 180 / Math.PI));
}
function axisMatrix(ax, ang) {
  const [x, y, z] = ax, c = Math.cos(ang), s = Math.sin(ang), t = 1 - c;
  return [[t * x * x + c, t * x * y - s * z, t * x * z + s * y], [t * x * y + s * z, t * y * y + c, t * y * z - s * x], [t * x * z - s * y, t * y * z + s * x, t * z * z + c]];
}
const mmul = (A, B) => A.map(row => [0, 1, 2].map(j => row[0] * B[0][j] + row[1] * B[1][j] + row[2] * B[2][j]));
const mvec = (A, v) => A.map(row => row[0] * v[0] + row[1] * v[1] + row[2] * v[2]);
const vec3 = (v, d) => Array.isArray(v) && v.length === 3 && v.every(Number.isFinite) ? v.slice() : (typeof v === 'number' && Number.isFinite(v) ? [v, v, v] : d);
const MATERIALS = new Set(['steel', 'alu', 'aluminum', 'aluminium', 'titanium', 'chrome', 'brass', 'copper', 'gold', 'iron', 'black', 'rubber',
  'glass', 'water', 'wood', 'ceramic', 'paper', 'gloss', 'paint', 'plastic', 'soft', 'matte', 'metal', 'glow']);
const MAT_KEYS = ['color', 'roughness', 'metalness', 'emissive', 'emissiveIntensity', 'opacity', 'double', 'flat', 'bands', 'colors', 'glow'];
const PLACE_KEYS = new Set(['at', 'pos', 'rot', 'rotate', 'scale', 'parent', 'name', 'mat', 'from', 'to', 'mirror', 'copies', 'around', 'cut', 'id', 'tint', ...MAT_KEYS]);
function material3d(o) {
  const m = {};
  let glow = false;
  if (typeof o.mat === 'string' && o.mat.trim()) {
    const at = o.mat.indexOf(':'), name = (at < 0 ? o.mat : o.mat.slice(0, at)).trim().toLowerCase(), col = at < 0 ? '' : o.mat.slice(at + 1).trim();
    if (MATERIALS.has(name)) { m.mat = name; glow = name === 'glow'; if (col) { const h = toneHex(col, glow ? TONES : REAL_TONES); if (h) m.tint = h; } }
    else { m.mat = 'gloss'; const h = toneHex(o.mat.trim(), REAL_TONES); if (h) m.tint = h; }
  } else m.mat = 'gloss';
  for (const k of MAT_KEYS) {
    if (o[k] === undefined || typeof o[k] === 'function') continue;
    if (k === 'color' || k === 'emissive') { const h = toneHex(o[k], glow ? TONES : REAL_TONES); if (h) m[k] = h; }
    else if (k === 'bands' || k === 'colors') { if (Array.isArray(o[k])) m[k] = o[k].map(c => toneHex(c, REAL_TONES) || '#FFFFFF'); }
    else m[k] = canon(o[k]);
  }
  if (o.cut === true) { m.cut = [0, 0, 1, 0]; m.cutFacing = true; }
  else if (Array.isArray(o.cut) && o.cut.length === 4 && o.cut.every(Number.isFinite)) m.cut = o.cut.slice();
  else if (o.cut && (typeof o.cut === 'string' || Array.isArray(o.cut))) m.cut = [...axisVec(o.cut), 0];
  else if (o.cut && typeof o.cut === 'object') m.cut = [...axisVec(o.cut.axis, [1, 0, 0]), +o.cut.at || 0];
  return m;
}

// ---------------------------------------------------------------- running programs
let HEADER_LINES = null;
function headerLines() {
  if (HEADER_LINES != null) return HEADER_LINES;
  HEADER_LINES = 0;
  try { new Function('__mate_s', 'with (__mate_s) {throw new Error("probe")\n}\n//# sourceURL=mate-run-0-0')({}); }
  catch (e) { const m = /mate-run-0-0:(\d+)/.exec(String(e && e.stack)); HEADER_LINES = m ? +m[1] - 1 : (e && e.line ? e.line - 1 : 0); }
  return HEADER_LINES;
}
const REALM = (() => { try { return Function('return this')(); } catch (_) { return GLOBAL; } })();
const nowMs = () => (typeof performance !== 'undefined' && performance && performance.now ? performance.now() : Date.now());
const countLines = (s, a, b) => { let n = 0; for (let i = a; i < b; i++) if (s.charCodeAt(i) === 10) n++; return n; };
const CORE = new Set(['do', 'step', 'turn', 'say', 'pts', 'at', 'r', 'w', 'h', 'rx', 'ry', 'd', 'text', 'smiles', 'lines', 'base']);
function plain(v, depth) {
  if (depth > 6) return undefined;
  if (v == null || typeof v === 'string' || typeof v === 'boolean') return v;
  if (typeof v === 'number') return Number.isFinite(v) ? v : undefined;
  if (typeof v === 'function') return v.toneName || undefined;
  if (Array.isArray(v)) return v.map(x => { const p = plain(x, depth + 1); return p === undefined ? null : p; });
  if (typeof v === 'object') {
    if (v.__part) return v.id;
    const o = {};
    for (const k of Object.keys(v)) { const p = plain(v[k], depth + 1); if (p !== undefined) o[k] = p; }
    return o;
  }
  return undefined;
}
let CONTEXTS = 0;
function makeContext(W, H, opts) {
  opts = opts || {};
  const R = {
    id: ++CONTEXTS, W, H, marks: [], says: [], warnings: [], step: 0, turn: 0, sayNext: null, stmts: [], piece: null, stages: 0,
    live3d: { ticks: {}, anim: {}, parts: {}, inTick: false }, pendingName: null, rand: rng('mate-program'), deadline: Infinity,
    guard: 0, error: null, errorInfo: null, dead: false, partHandles: {}, stageInfo: {}, cards: [],
  };
  const warn = s => { if (R.warnings.length < 200) R.warnings.push(String(s)); };
  const num = (v, d) => (typeof v === 'number' && Number.isFinite(v) ? v : d);
  const opt = o => (o && typeof o === 'object' && !Array.isArray(o) ? o : {});
  const ptsOf = list => Array.isArray(list) ? list.map(p => Array.isArray(p) ? [+p[0], +p[1]] : p && typeof p === 'object' ? [+p.x, +p.y] : null)
    .filter(p => p && Number.isFinite(p[0]) && Number.isFinite(p[1])) : [];
  function checkTime() {
    if (nowMs() > R.deadline) throw new Error(`The program ran too long and was stopped after ${Math.round(R.budget)} ms`);
  }
  // ---- marks
  function mk(kind, fields, o) {
    if (R.marks.length >= LIMIT) throw new Error(`Too many marks: a drawing can have at most ${LIMIT} marks`);
    if ((R.marks.length & 63) === 63) checkTime();
    const m = { do: kind, step: R.step };
    if (R.turn > 0) m.turn = R.turn;
    if (kind !== 'edit' && R.sayNext != null) { m.say = R.sayNext; R.sayNext = null; }
    Object.assign(m, fields);
    if (o) for (const k of Object.keys(o)) {
      if (CORE.has(k)) continue;
      const v = plain(o[k], 0);
      if (v !== undefined) m[k] = v;
    }
    if (R.piece && m.piece == null) m.piece = R.piece;
    Object.defineProperty(m, '__i', { value: R.marks.length, enumerable: false });
    R.marks.push(m);
    return m;
  }
  const withPiece = (name, fn) => { const was = R.piece; R.piece = name; try { return fn(); } finally { R.piece = was; } };
  // ---- 2D marks
  const line = (p, o) => mk('line', { pts: ptsOf(p) }, opt(o));
  const curve = (p, o) => mk('line', { pts: ptsOf(p), smooth: true }, opt(o));
  const arrow = (p, o) => mk('arrow', { pts: ptsOf(p) }, opt(o));
  const circle = (x, y, r, o) => mk('circle', { at: [num(x, 0), num(y, 0)], r: Math.abs(num(r, 20)) }, opt(o));
  const ellipse = (x, y, rx, ry, o) => mk('ellipse', { at: [num(x, 0), num(y, 0)], rx: Math.abs(num(rx, 30)), ry: Math.abs(num(ry, 20)) }, opt(o));
  function rect(x, y, w, h, o) {
    x = num(x, 0); y = num(y, 0); w = num(w, 0); h = num(h, 0);
    if (w < 0) { x += w; w = -w; } if (h < 0) { y += h; h = -h; }
    return mk('rect', { at: [x, y], w, h }, opt(o));
  }
  const poly = (p, o) => mk('poly', { pts: ptsOf(p) }, opt(o));
  const path = (d, o) => mk('path', { d: String(d == null ? '' : d) }, opt(o));
  function dot(x, y, r, o) { if (r && typeof r === 'object') { o = r; r = undefined; } return mk('dot', { at: [num(x, 0), num(y, 0)], r: Math.max(0, num(r, 4)) }, opt(o)); }
  const image = (x, y, w, h, o) => mk('image', { at: [num(x, 0), num(y, 0)], w: Math.abs(num(w, 100)), h: Math.abs(num(h, 80)) }, opt(o));
  const molecule = (smiles, x, y, w, h, o) => mk('molecule', { smiles: String(smiles || ''), at: [num(x, 0), num(y, 0)], w: num(w, 160), h: num(h, 120) }, opt(o));
  const win = (x, y, w, h, o) => mk('window', { at: [num(x, 0), num(y, 0)], w: Math.abs(num(w, 300)), h: Math.abs(num(h, 200)) }, opt(o));
  function text(x, y, words, o) {
    o = opt(o);
    const src = words == null ? '' : String(words);
    let link = null;
    let shown = src.replace(/\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/g, (m, l, u) => { if (!link) link = u; return l; });
    shown = shown.replace(/https?:\/\/[^\s<>"]+/g, u => {
      const tail = (/[.,;:!?)\]'"]+$/.exec(u) || [''])[0], url = u.slice(0, u.length - tail.length);
      if (!link) link = url;
      const host = url.replace(/^https?:\/\/(www\.)?/i, '').split(/[/?#]/)[0];
      return (url.length <= 32 ? url : host + '…') + tail;
    });
    const style = STYLES[o.style] ? o.style : 'hand';
    if (style === 'caps') shown = shown.toUpperCase();
    let size = num(o.size, STYLES[style].size);
    const min = style === 'ui' ? MIN_UI : MIN_TEXT;
    if (size < min) { warn(`Text "${src.slice(0, 30)}" at size ${size} is too small to read, so it was drawn at size ${min}.`); size = min; }
    const lh = (num(o.lineHeight, 0) > 0 ? o.lineHeight : 1.22);
    const wrapAt = num(o.wrap, 0), fit = Array.isArray(o.fit) ? o.fit.map(Number) : null;
    const layout = s => {
      let lines = shown.split('\n');
      const width = wrapAt || (fit && fit[0] > 0 ? fit[0] : 0);
      if (width > 0 && (wrapAt || (fit && lines.length === 1 && textWidth(shown, s, style) > width && /\s/.test(shown)))) {
        const out = [];
        for (const para of lines) {
          let cur = '';
          for (const word of para.split(/\s+/)) {
            const tryLine = cur ? cur + ' ' + word : word;
            if (cur && textWidth(tryLine, s, style) > width) { out.push(cur); cur = word; } else cur = tryLine;
          }
          out.push(cur);
        }
        lines = out;
      }
      return lines;
    };
    let lines = layout(size);
    if (fit && fit[0] > 0) {
      const fits = s => { const ls = layout(s); return Math.max(...ls.map(l => textWidth(l, s, style))) <= fit[0] && (!(fit[1] > 0) || ls.length * lh * s <= fit[1] * 1.05); };
      if (!fits(size)) {
        let s = size;
        while (s > min && !fits(s)) s -= 1;
        warn(`Text "${src.slice(0, 30)}" was shrunk from ${size} to ${s} to fit its box; use fewer or shorter words.`);
        size = s; lines = layout(size);
      }
    }
    const fields = { at: [num(x, 0), num(y, 0)], text: src, size, style, lines };
    if (lines.length > 1 && (wrapAt || fit) && o.baseline == null) fields.base = fields.at[1] - (lines.length - 1) * lh * size / 2 + size * 0.32;
    if (link) fields.link = link;
    return mk('text', fields, o);
  }
  // ---- pacing and edits
  const say = t => { const s = String(t == null ? '' : t); const rec = { text: s, at: R.marks.length, step: R.step }; if (R.turn > 0) rec.turn = R.turn; R.says.push(rec); R.sayNext = s; return rec; };
  const step = n => { R.step = num(+n, R.step + 1); };
  function __turn(n, keep) { R.turn = num(n, R.turn + 1); R.step = 0; R.sayNext = null; return mk('edit', { op: { op: 'turn', turn: R.turn, keep: num(keep, 0) } }); }
  function targetOf(t) {
    if (t == null || t === '') return null;
    if (typeof t === 'number') return 'p' + t;
    if (Array.isArray(t)) { const l = t.map(targetOf).flat().filter(x => x != null); return l.length ? l : null; }
    if (typeof t === 'object') {
      if (t.__marks && t.__marks.length) return t.__marks.slice();
      if (typeof t.__i === 'number') return 'm' + t.__i;
      if (t.marks && Array.isArray(t.marks)) return targetOf(t.marks);
      if (typeof t.id === 'string') return t.id;
      return null;
    }
    return String(t);
  }
  function edit(op, t, fields) {
    const id = targetOf(t);
    if (id == null) { warn(`${op}() needs to be told what to change: give a part id like "p3", a mark id like "m4", or a name.`); return null; }
    return mk('edit', { op: Object.assign({ op, id }, fields) });
  }
  const erase = t => edit('erase', t);
  function recolor(t, c) {
    const f = c && typeof c === 'object' && !Array.isArray(c) ? { color: plain(c.color, 0), fill: plain(c.fill, 0), line: plain(c.line, 0) } : { color: plain(c, 0) };
    for (const k of Object.keys(f)) if (f[k] === undefined) delete f[k];
    return edit('recolor', t, f);
  }
  const restyle = (t, o) => edit('restyle', t, { style: plain(opt(o), 0) });
  const move = (t, dx, dy) => edit('move', t, { dx: num(dx, 0), dy: num(dy, 0) });
  const moveTo = (t, x, y) => edit('moveTo', t, { x: num(x, 0), y: num(y, 0) });
  const scale = (t, k, o) => edit('scale', t, Object.assign({ k: Math.max(0, num(k, 1)) }, opt(o).each === false ? { each: false } : {}));
  function highlight(a, b, c, d, o) {
    if (typeof a === 'number') return mk('highlight', { at: [a, num(b, 0)], w: num(c, 100), h: num(d, 24) }, opt(o));
    return edit('highlight', a, { color: plain(b == null ? 'coral' : b, 0) });
  }
  const startOver = () => mk('edit', { op: { op: 'startOver' } });
  // ---- named handles (ExplanationProgram.swift)
  function named(name, fn) {
    const n0 = R.marks.length;
    let res = typeof fn === 'function' ? fn() : fn;
    const ids = [];
    for (let i = n0; i < R.marks.length; i++) {
      const m = R.marks[i];
      if (m.id == null) m.id = `t${R.turn}-${name}-${i}`;
      ids.push(m.id);
    }
    if (!res || (typeof res !== 'object' && typeof res !== 'function')) res = {};
    try { Object.defineProperty(res, '__marks', { value: ids, enumerable: false, configurable: true, writable: true }); } catch (_) {}
    return res;
  }
  function editNamed(op, handle, args) {
    args = Array.isArray(args) ? args : [];
    if (!handle) { warn(`${op}: nothing on the card has that name.`); return null; }
    if (handle.__part) {
      const p = handle;
      if (op === 'erase') p.show = false;
      else if (op === 'recolor') p.color = args[0];
      else if (op === 'highlight') p.glow = 0.5;
      else if (op === 'scale') p.scale = (p.scale || 1) * num(args[0], 1);
      else if (op === 'move') { const q = p.pos; p.pos = [q[0] + num(args[0], 0), q[1] + num(args[1], 0), q[2]]; }
      else if (op === 'moveTo') { const q = p.pos; p.pos = [num(args[0], q[0]), num(args[1], q[1]), q[2]]; }
      else if (op === 'restyle') { const o = opt(args[0]); for (const k of ['pos', 'rot', 'scale', 'show', 'glow', 'color']) if (o[k] !== undefined) p[k] = o[k]; }
      else warn(`A program cannot make that edit: ${op}.`);
      return p;
    }
    if (handle.__stage && (op === 'recolor' || op === 'restyle')) { warn('A 3D figure itself has no colour or style; recolour or restyle its parts instead.'); return null; }
    const target = handle.__marks && handle.__marks.length ? handle.__marks : handle.id;
    const fns = { erase, recolor, restyle, move, moveTo, scale, highlight: (t, c) => edit('highlight', t, { color: plain(c == null ? 'coral' : c, 0) }) };
    if (!fns[op]) { warn(`There is no such op: ${op}.`); return null; }
    return fns[op](target, ...args);
  }

  // ---- graph
  const compact = v => {
    const a = Math.abs(v), r = (x, s) => String(Math.round(x * 10) / 10) + s;
    if (a >= 1e9) return r(v / 1e9, 'B'); if (a >= 1e6) return r(v / 1e6, 'M'); if (a >= 1e4) return r(v / 1e3, 'k');
    return String(Math.round(v * 1000) / 1000);
  };
  function niceTicks(lo, hi) {
    const span = hi - lo; if (!(span > 0)) return [lo];
    const raw = span / 5, mag = Math.pow(10, Math.floor(Math.log10(raw))), stepV = [1, 2, 5, 10].map(k => k * mag).find(s => span / s <= 6) || raw;
    const out = []; for (let v = Math.ceil(lo / stepV) * stepV; v <= hi + 1e-9; v += stepV) out.push(Math.round(v / stepV) * stepV);
    return out;
  }
  function clipSeg(a, b, X, Y) { // Liang-Barsky in data space
    let t0 = 0, t1 = 1; const dx = b[0] - a[0], dy = b[1] - a[1];
    for (const [p, q] of [[-dx, a[0] - X[0]], [dx, X[1] - a[0]], [-dy, a[1] - Y[0]], [dy, Y[1] - a[1]]]) {
      if (p === 0) { if (q < 0) return null; continue; }
      const t = q / p; if (p < 0) { if (t > t1) return null; t0 = Math.max(t0, t); } else { if (t < t0) return null; t1 = Math.min(t1, t); }
    }
    return [[a[0] + dx * t0, a[1] + dy * t0], [a[0] + dx * t1, a[1] + dy * t1], t0 > 0, t1 < 1];
  }
  function graph(x, y, w, h, o) {
    o = opt(o); x = num(x, 60); y = num(y, 60); w = num(w, 400); h = num(h, 280);
    const XR = Array.isArray(o.x) && o.x.length === 2 && o.x[1] !== o.x[0] ? o.x.map(Number) : [0, 10];
    const YR = Array.isArray(o.y) && o.y.length === 2 && o.y[1] !== o.y[0] ? o.y.map(Number) : [0, 10];
    const X = v => x + (v - XR[0]) / (XR[1] - XR[0]) * w, Y = v => y + h - (v - YR[0]) / (YR[1] - YR[0]) * h;
    const inX = v => v >= Math.min(...XR) && v <= Math.max(...XR), inY = v => v >= Math.min(...YR) && v <= Math.max(...YR);
    const ox = inX(0) ? X(0) : x, oy = inY(0) ? Y(0) : y + h;
    const tone = o.tone || 'ink', ls = num(o.labelSize, 15);
    const ticksOf = (list, R0) => (Array.isArray(list) ? list : niceTicks(Math.min(...R0), Math.max(...R0))).map(t => Array.isArray(t) ? [+t[0], String(t[1])] : [+t, compact(+t)]).filter(t => Number.isFinite(t[0]));
    withPiece('graph', () => {
      const xt = ticksOf(o.xTicks || o.ticks, XR), yt = ticksOf(o.yTicks || o.ticks, YR);
      if (o.grid) {
        for (const [v] of xt) if (inX(v)) line([[X(v), y], [X(v), y + h]], { tone: 'grey', size: 1, alpha: 0.35, wobble: 0, under: true, together: true });
        for (const [v] of yt) if (inY(v)) line([[x, Y(v)], [x + w, Y(v)]], { tone: 'grey', size: 1, alpha: 0.35, wobble: 0, under: true, together: true });
      }
      arrow([[x - 4, oy], [x + w + 14, oy]], { tone, size: 2, head: 10 });
      arrow([[ox, y + h + 4], [ox, y - 14]], { tone, size: 2, head: 10 });
      for (const [v, l] of xt) if (inX(v)) { line([[X(v), oy - 4], [X(v), oy + 4]], { tone, size: 1.5, together: true }); text(X(v), oy + ls + 8, l, { size: ls, anchor: 'middle', tone, place: false, together: true }); }
      for (const [v, l] of yt) if (inY(v) && !(v === 0 && inX(0) && ox > x)) { line([[ox - 4, Y(v)], [ox + 4, Y(v)]], { tone, size: 1.5, together: true }); text(ox - 9, Y(v) + ls * 0.35, l, { size: ls, anchor: 'end', tone, place: false, together: true }); }
      if (o.xLabel) text(x + w, oy + ls * 2 + 14, o.xLabel, { size: ls + 1, anchor: 'end', tone, place: false });
      if (o.yLabel) text(ox, y - 22, o.yLabel, { size: ls + 1, anchor: 'middle', tone, place: false });
    });
    const toPx = p => [X(p[0]), Y(p[1])];
    function runs(data) { // visible pieces, split at gaps and clipped to the frame
      const out = []; let cur = null;
      for (let i = 1; i < data.length; i++) {
        const a = data[i - 1], b = data[i];
        if (!a || !b || ![a[0], a[1], b[0], b[1]].every(Number.isFinite)) { cur = null; continue; }
        const c = clipSeg(a, b, [Math.min(...XR), Math.max(...XR)], [Math.min(...YR), Math.max(...YR)]);
        if (!c) { cur = null; continue; }
        if (!cur || c[2]) { cur = [c[0]]; out.push(cur); }
        cur.push(c[1]);
        if (c[3]) cur = null;
      }
      return out;
    }
    const interp = (data, xv) => { for (let i = 1; i < data.length; i++) { const a = data[i - 1], b = data[i]; if (a && b && (xv - a[0]) * (xv - b[0]) <= 0 && a[0] !== b[0]) return a[1] + (b[1] - a[1]) * (xv - a[0]) / (b[0] - a[0]); } return NaN; };
    function series(data, po, ms) {
      const vis = data.filter(p => p && p.every(Number.isFinite)), mi = vis[Math.floor(vis.length / 2)] || null;
      return {
        data, tone: po.tone || 'blue', size: num(po.size, 3), straight: !!po.straight, label: po.label || null, marks: ms,
        start: vis[0] ? toPx(vis[0]) : null, end: vis.length ? toPx(vis[vis.length - 1]) : null, mid: mi ? toPx(mi) : null, midData: mi,
        pts: vis.map(toPx), y: xv => interp(data, xv), at: xv => [X(xv), Y(interp(data, xv))],
      };
    }
    const g = {
      box: [x, y, w, h], origin: [ox, oy], w, h, id: undefined,
      x: Object.assign(v => X(+v), { valueOf: () => x }), y: Object.assign(v => Y(+v), { valueOf: () => y }),
      at: (a, b) => Array.isArray(a) ? toPx(a) : [X(a), Y(b)],
      plot(f, po) {
        po = opt(po);
        let data;
        if (typeof f === 'function') {
          const from = num(po.from, XR[0]), to = num(po.to, XR[1]), n = Math.max(2, Math.min(400, num(po.samples, 80)));
          data = []; for (let i = 0; i < n; i++) { const xv = from + (to - from) * i / (n - 1); let yv; try { yv = +f(xv); } catch (_) { yv = NaN; } data.push([xv, yv]); }
        } else data = Array.isArray(f) ? f.map(p => Array.isArray(p) ? [+p[0], +p[1]] : null) : [];
        const straight = po.straight != null ? !!po.straight : (typeof f !== 'function' && data.length <= 4 && po.smooth !== true);
        const ms = [];
        withPiece('graph', () => {
          const rs = runs(data);
          if (!rs.length) warn('The line falls entirely outside the x and y ranges, so nothing of it is drawn.');
          for (const r of rs) {
            const o2 = { tone: po.tone || 'blue', size: num(po.size, 3) };
            if (po.dash) o2.dash = po.dash;
            ms.push(straight ? line(r.map(toPx), o2) : curve(r.map(toPx), o2));
          }
          if (po.label && rs.length) {
            const r = rs[rs.length - 1], p = toPx(r[r.length - 1]);
            ms.push(text(p[0] + 8, p[1] - 8, po.label, { size: num(po.labelSize, 16), tone: po.labelTone || po.tone || 'blue' }));
          }
        });
        return series(data, po, ms);
      },
      line(a, b, lo) {
        lo = opt(lo);
        const c = Array.isArray(a) && Array.isArray(b) ? clipSeg(a.map(Number), b.map(Number), [Math.min(...XR), Math.max(...XR)], [Math.min(...YR), Math.max(...YR)]) : null;
        if (!c) { warn('The line falls entirely outside the x and y ranges, so nothing of it is drawn.'); return null; }
        return withPiece('graph', () => line([toPx(c[0]), toPx(c[1])], Object.assign({ tone: 'grey', size: 2 }, lo)));
      },
      shift(s, dx, dy, so) {
        so = opt(so);
        if (!s || !Array.isArray(s.data)) return null;
        const moved = g.plot(s.data.map(p => p ? [p[0] + num(dx, 0), p[1] + num(dy, 0)] : p), Object.assign({ tone: s.tone, size: s.size, straight: s.straight }, so));
        if (so.arrow !== false && s.mid && moved.mid) withPiece('graph', () => arrow([s.mid, moved.mid], { tone: 'grey', size: 2, dash: true }));
        return moved;
      },
      cross(s1, s2) {
        const a = s1 && s1.data, b = s2 && s2.data;
        if (Array.isArray(a) && Array.isArray(b)) for (let i = 1; i < a.length; i++) for (let j = 1; j < b.length; j++) {
          const p = a[i - 1], q = a[i], r = b[j - 1], s = b[j];
          if (![p, q, r, s].every(v => v && v.every(Number.isFinite))) continue;
          const d = (q[0] - p[0]) * (s[1] - r[1]) - (q[1] - p[1]) * (s[0] - r[0]); if (!d) continue;
          const t = ((r[0] - p[0]) * (s[1] - r[1]) - (r[1] - p[1]) * (s[0] - r[0])) / d, u = ((r[0] - p[0]) * (q[1] - p[1]) - (r[1] - p[1]) * (q[0] - p[0])) / d;
          if (t >= 0 && t <= 1 && u >= 0 && u <= 1) { const pt = [p[0] + (q[0] - p[0]) * t, p[1] + (q[1] - p[1]) * t]; if (inX(pt[0]) && inY(pt[1])) return pt; }
        }
        warn('The two lines do not meet within the graph.');
        return null;
      },
      point(a, b, po) {
        if (Array.isArray(a)) { po = b; b = a[1]; a = a[0]; }
        po = opt(po); const px = X(+a), py = Y(+b), tone = po.tone || 'red';
        return withPiece('graph', () => {
          if (po.guides) { const gt = po.guideTone || 'grey'; line([[px, py], [px, oy]], { tone: gt, size: 1.5, dash: true }); line([[px, py], [ox, py]], { tone: gt, size: 1.5, dash: true }); }
          const d = dot(px, py, num(po.r, 6), { tone, fill: tone });
          if (po.xTick != null) text(px, oy + ls + 8, String(po.xTick === true ? compact(+a) : po.xTick), { size: ls, anchor: 'middle', tone: po.tickTone || tone });
          if (po.yTick != null) text(ox - 9, py + ls * 0.35, String(po.yTick === true ? compact(+b) : po.yTick), { size: ls, anchor: 'end', tone: po.tickTone || tone });
          if (po.label != null) text(px + 10, py - 10, String(po.label), { size: num(po.labelSize, 16), tone: po.labelTone || tone });
          return d;
        });
      },
      area(s, ao) {
        ao = opt(ao); if (!s || !s.pts || s.pts.length < 2) return null;
        const p = s.pts;
        return withPiece('graph', () => poly(p.concat([[p[p.length - 1][0], oy], [p[0][0], oy]]), { tone: ao.tone || s.tone, fill: ao.tone || s.tone, fillAlpha: num(ao.alpha, 0.2), outline: false, under: true }));
      },
      band(s1, s2, bo) {
        bo = opt(bo); if (!s1 || !s2 || !s1.pts || !s2.pts) return null;
        return withPiece('graph', () => poly(s1.pts.concat(s2.pts.slice().reverse()), { tone: bo.tone || 'sky', fill: bo.tone || 'sky', fillAlpha: num(bo.alpha, 0.2), outline: false, under: true }));
      },
    };
    return g;
  }
  // ---- timeline
  function timeline(x, y, width, events, o) {
    o = opt(o); x = num(x, 60); y = num(y, 200); width = num(width, 500);
    const evs = (Array.isArray(events) ? events : []).map(e => Array.isArray(e) ? { date: e[0], label: e[1], show: e[2] } : e && typeof e === 'object' ? { date: e.date != null ? e.date : e.at, label: e.label != null ? e.label : e.text, show: e.show } : null).filter(Boolean);
    const out = { marks: [], events: [], start: [x, y], end: [x + width, y] };
    if (!evs.length) warn('The timeline has no events.');
    const numeric = evs.every(e => typeof e.date === 'number' && Number.isFinite(e.date)) && !o.even;
    const inset = num(o.inset, 24), ds = evs.map(e => +e.date);
    const from = num(o.from, numeric ? Math.min(...ds) : 0), to = num(o.to, numeric ? Math.max(...ds) : 1);
    const at = d => numeric && to !== from ? x + inset + (+d - from) / (to - from) * (width - 2 * inset) : x + width / 2;
    let xs = evs.map((e, i) => numeric ? at(e.date) : x + inset + (evs.length > 1 ? i / (evs.length - 1) : 0.5) * (width - 2 * inset));
    const gap = num(o.minGap, 48);
    let pushed = false;
    for (let i = 1; i < xs.length; i++) if (xs[i] - xs[i - 1] < gap) { xs[i] = xs[i - 1] + gap; pushed = true; }
    if (pushed) warn('Some dates were too close, so they were spaced out.');
    const slotW = num(o.slotW, Math.max(70, Math.min(160, width / Math.max(1, evs.length)))), slotH = num(o.slotH, 54), lsz = num(o.labelSize, 17), dsz = num(o.dateSize, 14);
    withPiece('timeline', () => {
      out.marks.push(arrow([[x, y], [x + width, y]], { tone: o.tone || 'ink', size: 2.5 }));
      evs.forEach((e, i) => {
        const ex = xs[i], below = o.slots === 'below' || (o.slots === 'alternate' && i % 2 === 1);
        out.marks.push(dot(ex, y, 6, { tone: o.dotTone || 'coral', fill: o.dotTone || 'coral' }));
        const shownDate = e.show != null ? String(e.show) : String(e.date);
        out.marks.push(text(ex, below ? y - 12 : y + dsz + 12, shownDate, { size: dsz, anchor: 'middle', tone: o.dateTone || 'grey', together: true }));
        const sy = below ? y + 26 : y - 26 - slotH;
        if (e.label != null && e.label !== '') out.marks.push(text(ex, below ? sy + lsz + 4 : sy + slotH - 6, String(e.label), { size: lsz, anchor: 'middle', tone: o.tone || 'ink', fit: [slotW - 8, slotH] }));
        out.events.push({ date: e.date, label: e.label, x: ex, y, at: [ex, y], slot: { x: ex - slotW / 2, y: sy, w: slotW, h: slotH, cx: ex, cy: sy + slotH / 2 } });
      });
    });
    out.at = d => [at(d), y];
    out.slot = i => (out.events[i] || {}).slot || null;
    return out;
  }

  // ---- 3D figures
  const host = name => (typeof GLOBAL[name] === 'function' ? GLOBAL[name] : typeof REALM[name] === 'function' ? REALM[name] : null);
  const hostFlag = name => GLOBAL[name] === true || REALM[name] === true;
  const inTick = () => R.live3d.inTick || hostFlag('__mateInTick3d');
  const CAM_LIMITS = { tilt: [-80, 80], turn: [-180, 180], spin: [-2, 2], zoom: [0.5, 3], fov: [10, 100] };
  function camera(o) {
    o = opt(o); const c = {};
    for (const k of Object.keys(CAM_LIMITS)) if (typeof o[k] === 'number' && Number.isFinite(o[k])) c[k] = Math.max(CAM_LIMITS[k][0], Math.min(CAM_LIMITS[k][1], o[k]));
    if (Array.isArray(o.target) && o.target.length === 3 && o.target.every(Number.isFinite)) c.target = o.target.slice();
    return c;
  }
  function makeStage(x, y, w, h, o, legacy) {
    o = opt(o);
    if (typeof x !== 'number' || !Number.isFinite(x)) {
      if (x && typeof x === 'object' && !Array.isArray(x)) o = x;
      x = R.W * 0.52; y = R.H * 0.1; w = R.W * 0.44; h = R.H * 0.8;
      warn('figure() needs x, y, w, h; it was placed on the right half of the card.');
    }
    y = num(y, 0); w = num(w, 0); h = num(h, 0);
    if (w < MIN_STAGE || h < MIN_STAGE) { warn(`A 3D figure must be at least ${MIN_STAGE} by ${MIN_STAGE}; this one was not drawn.`); return null; }
    const id = 'st' + (++R.stages);
    const busyFn = host('__busyFor'), floatFn = host('__figuresFloat');
    let busy = 0; try { busy = busyFn ? +busyFn(x, y, w, h) || 0 : 0; } catch (_) {}
    let floats = false; try { floats = !!(floatFn && floatFn()); } catch (_) {}
    const onPaper = R.cards.some(b => x >= b[0] - 2 && y >= b[1] - 2 && x + w <= b[0] + b[2] + 2 && y + h <= b[1] + b[3] + 2);
    let wantCard = o.card === true ? true : o.card === false ? false : (busy > 0.06 || !floats);
    if (onPaper) wantCard = false;
    let card = null, cardWindow;
    if (wantCard) {
      const hook = scope.__card3d;
      if (typeof hook === 'function') { try { const r = hook(x, y, w, h); if (r && r.window != null) cardWindow = r.window; } catch (_) {} }
      if (cardWindow == null) card = [x - 12, y - 12, w + 24, h + 24];
    }
    const fields = { id, at: [x, y], w, h, ink: inkHex(), card, camera: camera(o) };
    if (cardWindow != null) fields.cardWindow = cardWindow;
    if (typeof o.look === 'string') fields.look = o.look;
    else if (!legacy) fields.look = 'studio';
    const m = mk('stage3d', fields);
    R.cards.push([x, y, w, h]);
    R.stageInfo[id] = { parts: 0, labels: 0, ticks: 0 };
    return m;
  }
  function partRecord(stage, ref) {
    if (ref == null) return null;
    if (ref.__part) return R.live3d.parts[ref.id] || null;
    let s = String(ref);
    if (/^\d+$/.test(s)) s = stage + 'p' + s; else if (/^p\d+$/.test(s)) s = stage + s;
    return R.live3d.parts[s] || null;
  }
  function motion(stage, op) { return mk('motion3d', { stage, op }); }
  function partHandle(id) {
    if (R.partHandles[id]) return R.partHandles[id];
    const rec = R.live3d.parts[id];
    const ids = () => [id].concat(rec.copies || []);
    const h = { id, name: rec.name, stage: rec.stage };
    Object.defineProperty(h, '__part', { value: true, enumerable: false });
    const val = k => { const a = R.live3d.anim[id]; return a && a[k] !== undefined ? a[k] : rec.state[k]; };
    const setters = {
      pos: v => Array.isArray(v) && v.length === 3 && v.every(Number.isFinite) ? v.slice() : undefined,
      rot: v => Array.isArray(v) && v.length === 3 && v.every(Number.isFinite) ? v.slice() : undefined,
      scale: v => typeof v === 'number' && Number.isFinite(v) && v >= 0 ? v : undefined,
      show: v => typeof v === 'boolean' ? v : undefined,
      glow: v => typeof v === 'number' && Number.isFinite(v) ? Math.max(0, Math.min(1, v)) : undefined,
      color: v => toneHex(v, REAL_TONES) || undefined,
    };
    for (const k of Object.keys(setters)) Object.defineProperty(h, k, {
      enumerable: true, get: () => val(k),
      set: v => {
        const ok = setters[k](v);
        if (ok === undefined) return;
        if (inTick()) { (R.live3d.anim[id] = R.live3d.anim[id] || {})[k] = ok; return; }
        rec.state[k] = ok;
        for (const t of ids()) {
          if (k === 'pos') motion(rec.stage, { target: t, kind: 'tween', to: ok, period: 0.35 });
          else if (k === 'rot') motion(rec.stage, { target: t, kind: 'tween', rot: ok, period: 0.35 });
          else motion(rec.stage, { target: t, kind: 'set', [k]: ok });
        }
      },
    });
    const mo = (kind, f) => { for (const t of ids()) motion(rec.stage, Object.assign({ target: t, kind }, f)); return h; };
    h.spin = o => { o = opt(o); return mo('spin', { axis: axisVec(o.axis), period: num(o.period, 4) }); };
    h.bob = o => { o = opt(o); return mo('bob', { axis: axisVec(o.axis), amount: num(o.amount, 0.1), period: num(o.period, 3) }); };
    h.orbit = o => { o = opt(o); return mo('orbit', { axis: axisVec(o.axis), center: vec3(o.center, [0, 0, 0]), period: num(o.period, 8) }); };
    h.pulse = o => { o = opt(o); return mo('pulse', { amount: Math.max(0, Math.min(0.5, num(o.amount, 0.08))), period: num(o.period, 1.2) }); };
    h.path = (points, o) => {
      o = opt(o); const p = (Array.isArray(points) ? points : []).filter(q => Array.isArray(q) && q.length === 3 && q.every(Number.isFinite));
      if (p.length < 2) { warn('path() needs at least two [x, y, z] points.'); return h; }
      return mo('path', { points: p, period: num(o.period, 6), once: !!o.once, closed: !!o.closed });
    };
    R.partHandles[id] = h;
    return h;
  }
  const ROUND = new Set(['cyl', 'capsule', 'cone', 'tube']);
  function addPart(stage, kind, o, legacy) {
    o = opt(o);
    if (kind === 'cylinder' && !legacy) kind = 'cyl';
    const info = R.stageInfo[stage];
    let name = typeof o.name === 'string' ? o.name : R.pendingName;
    R.pendingName = null;
    const parentRec = o.parent != null ? partRecord(stage, o.parent) : null;
    let pos = vec3(o.at || o.pos, [0, 0, 0]), rot = vec3(o.rot || o.rotate, [0, 0, 0]), scale3 = 1;
    const geo = {};
    for (const k of Object.keys(o)) if (!PLACE_KEYS.has(k) && typeof o[k] !== 'function') geo[k] = o[k];
    if (Array.isArray(o.scale) && o.scale.length === 3) geo.stretch = o.scale.map(v => +v || 1);
    else if (typeof o.scale === 'number' && Number.isFinite(o.scale) && o.scale > 0) scale3 = o.scale;
    const from = vec3(o.from, null), to = vec3(o.to, null);
    if (ROUND.has(kind) && from && to && !legacy) {
      const d = [to[0] - from[0], to[1] - from[1], to[2] - from[2]], L = Math.hypot(...d);
      if (L > 0) { geo.h = L; geo.axis = d.map(v => v / L); pos = from.map((v, i) => (v + to[i]) / 2); }
    }
    if ((kind === 'arrow' || kind === 'pipe') && !o.at && !o.pos && Array.isArray(o.points) && o.points.length) {
      const ps = o.points.filter(p => Array.isArray(p) && p.length === 3 && p.every(Number.isFinite));
      if (ps.length) { pos = [0, 1, 2].map(k => ps.reduce((s, p) => s + p[k], 0) / ps.length); geo.points = ps.map(p => p.map((v, k) => v - pos[k])); }
    }
    const mat = kind === 'group' ? undefined : material3d(o);
    // copies: mirror combinations x copies x around
    const placements = [{ pos, rot, mirror: null, tag: '' }];
    const mirrors = (Array.isArray(o.mirror) ? o.mirror : o.mirror ? [o.mirror] : []).map(a => String(a).toLowerCase()).filter(a => AXES[a]).slice(0, 3);
    for (const ax of mirrors) for (const p of placements.slice()) {
      const sgn = (p.mirror || [1, 1, 1]).slice(), k = 'xyz'.indexOf(ax); sgn[k] = -sgn[k];
      const np = p.pos.slice(); np[k] = -np[k];
      const nr = p.rot.map((v, j) => (j === k ? v : -v));
      placements.push({ pos: np, rot: nr, mirror: sgn, tag: 'mirror' });
    }
    if (o.copies && typeof o.copies === 'object') {
      const n = Math.max(1, Math.min(64, Math.floor(num(o.copies.count, 1)))), st = vec3(o.copies.step, [0, 0, 0]), tu = vec3(o.copies.turn, [0, 0, 0]);
      for (const p of placements.slice()) for (let c = 1; c < n; c++) placements.push({ pos: p.pos.map((v, j) => v + st[j] * c), rot: p.rot.map((v, j) => v + tu[j] * c), mirror: p.mirror, tag: p.tag || 'n' });
    }
    if (o.around && typeof o.around === 'object') {
      const n = Math.max(1, Math.min(64, Math.floor(num(o.around.count, 1)))), ax = axisVec(o.around.axis), ce = vec3(o.around.center, [0, 0, 0]), arc = num(o.around.arc, 360);
      const base = placements.slice();
      for (const p of base) for (let c = 1; c < n; c++) {
        const ang = (arc >= 360 ? arc * c / n : arc * c / Math.max(1, n - 1)) * Math.PI / 180, M = axisMatrix(ax, ang);
        const rel = mvec(M, p.pos.map((v, j) => v - ce[j]));
        placements.push({ pos: rel.map((v, j) => r4(v + ce[j])), rot: matrixEuler(mmul(M, eulerMatrix(p.rot))), mirror: p.mirror, tag: p.tag || 'n' });
      }
    }
    placements.splice(256);
    let firstId = null, num2 = 1;
    const copies = [];
    for (const p of placements) {
      const id = stage + 'p' + (++info.parts);
      const g = Object.assign({}, geo);
      if (p.mirror) g.mirror = p.mirror;
      const recipe = kind === 'group' ? undefined : JSON.stringify(canon(g));
      const nm = name == null ? undefined : p === placements[0] ? name : p.tag === 'mirror' && !placements.slice(1, placements.indexOf(p)).some(q => q.tag === 'mirror') ? name + ' mirror' : name + ' ' + (++num2);
      const fields = { id, stage, kind, three: true, pos: p.pos.map(r4), rotate3: p.rot.map(r4), scale3, material: mat, parent: parentRec ? parentRec.id : null, params: canon(g) };
      if (recipe !== undefined && !legacy) fields.recipe = recipe;
      if (nm !== undefined) fields.name = nm;
      mk('part3d', fields);
      R.live3d.parts[id] = { id, stage, name: nm, parent: fields.parent, state: { pos: fields.pos, rot: fields.rotate3, scale: scale3, show: true, glow: mat && mat.glow != null ? mat.glow : 0, color: mat && (mat.color || mat.tint) || null } };
      if (kind !== 'group') { const f = host('__shape3d'); if (f) try { f(kind, recipe || JSON.stringify(g)); } catch (_) {} }
      if (!firstId) firstId = id; else copies.push(id);
    }
    R.live3d.parts[firstId].copies = copies;
    return partHandle(firstId);
  }
  function figureHandle(stageMark, legacy) {
    const stage = stageMark.id, f = { id: stage, x: stageMark.at[0], y: stageMark.at[1], w: stageMark.w, h: stageMark.h };
    Object.defineProperty(f, '__stage', { value: stage, enumerable: false });
    const kinds = legacy ? ['sphere', 'box', 'cylinder', 'cone', 'torus', 'ring', 'capsule', 'tube', 'lathe', 'extrude', 'group']
      : ['box', 'cyl', 'cylinder', 'cone', 'tube', 'lathe', 'loft', 'sphere', 'torus', 'capsule', 'pipe', 'spring', 'gear', 'extrude', 'blob', 'poly', 'arrow', 'group'];
    const DEFAULTS = { sphere: { r: 1 }, box: { size: [1, 1, 1], radius: 0.05 }, cylinder: { r: 0.5, h: 1 }, cone: { r: 0.5, h: 1 }, torus: { r: 1, tube: 0.25 },
      ring: { inner: 0.6, outer: 1 }, capsule: { r: 0.3, h: 1 }, tube: { points: [[0, 0, 0], [0, 1, 0]], r: 0.1, closed: false }, lathe: { profile: [[0, 0], [0.5, 0], [0.5, 1], [0, 1]] }, extrude: { d: '', depth: 0.3, unit: 0.01 } };
    for (const k of kinds) f[k] = o => addPart(stage, k, legacy ? Object.assign({}, DEFAULTS[k] || {}, opt(o)) : o, legacy);
    f.surface = (fn, o) => {
      o = opt(o);
      if (typeof fn !== 'function') { R.pendingName = null; warn('surface() needs a function (u, v) => [x, y, z].'); return null; }
      const n = Math.max(2, Math.min(64, Math.floor(num(o.res, 24)))), grid = [];
      try {
        for (let i = 0; i < n; i++) { const row = []; for (let j = 0; j < n; j++) { const p = fn(i / (n - 1), j / (n - 1)); row.push(Array.isArray(p) ? p.map(Number) : [0, 0, 0]); } grid.push(row); }
      } catch (e) { R.pendingName = null; warn(`surface() function threw: ${e && e.message ? e.message : e}`); return null; }
      const oo = Object.assign({}, o); delete oo.res; oo.grid = grid;
      return addPart(stage, 'surface', oo, legacy);
    };
    f.label = (target, words, o) => {
      o = opt(o); const s = String(words == null ? '' : words).trim().slice(0, 60);
      let point = null, follow = null;
      if (Array.isArray(target) && target.length === 3 && target.every(Number.isFinite)) point = target.slice();
      else { const rec = partRecord(stage, target); if (rec) follow = rec.id; else point = [0, 0, 0]; }
      const side = o.side === 'left' || o.side === 'right' ? o.side : null;
      return mk('label3d', { id: stage + 'l' + (++R.stageInfo[stage].labels), stage, point, follow, text: s, side, size: Math.max(12, Math.min(28, num(o.size, 19))), tone: o.tone || 'ink' });
    };
    f.tick = fn => {
      if (typeof fn !== 'function') { warn('tick() needs a function, like f.tick((t, dt) => { wheel.rot = [0, 0, t * 90] }).'); return null; }
      const id = stage + 't' + (++R.stageInfo[stage].ticks);
      R.live3d.ticks[id] = fn;
      return mk('tick3d', { id, stage });
    };
    f.sliderCrank = o => {
      o = opt(o);
      const [pi, ro, cr] = [o.piston, o.rod, o.crank].map(r => partRecord(stage, r));
      const radius = num(o.radius, NaN), rodLength = num(o.rodLength, NaN), period = num(o.period, 2);
      const ok = pi && ro && cr && new Set([pi.id, ro.id, cr.id]).size === 3 && !pi.parent && !ro.parent && !cr.parent &&
        radius > 0 && rodLength > radius && rodLength <= 100 && period >= 0.25 && period <= 60;
      if (!ok) { warn('sliderCrank() needs three distinct root parts (piston, rod, crank), 0 < radius < rodLength, and a period of 0.25 to 60 seconds.'); return null; }
      return motion(stage, { kind: 'sliderCrank', target: cr.id, piston: pi.id, rod: ro.id, radius, rodLength, period });
    };
    f.move = (part, o) => {
      o = opt(o); const rec = partRecord(stage, part);
      if (!rec) { warn('move() could not find that part.'); return null; }
      const op = { target: rec.id, kind: 'tween', period: num(o.secs, 0.6) };
      if (vec3(o.to, null)) { op.to = vec3(o.to); rec.state.pos = op.to; }
      if (vec3(o.rot, null)) { op.rot = vec3(o.rot); rec.state.rot = op.rot; }
      return motion(stage, op);
    };
    f.view = f.camera = o => mk('camera3d', { stage, op: camera(o) });
    f.part = ref => { const rec = partRecord(stage, ref); if (!rec) { warn(`part(): there is no part ${ref} in ${stage}.`); return null; } return partHandle(rec.id); };
    f.build = fn => { if (typeof fn === 'function') fn(f); return f; };
    f.readout = () => f;
    return f;
  }
  function figure(x, y, w, h, o) { const m = makeStage(x, y, w, h, o, false); return m ? figureHandle(m, false) : null; }
  function scene3d(x, y, w, h, build, o) {
    if (build && typeof build === 'object' && !o) { o = build; build = null; }
    const m = makeStage(x, y, w, h, o, true);
    if (!m) return null;
    const s = figureHandle(m, true);
    if (typeof build === 'function') build(s);
    return s;
  }

  // ---- the program's scope
  const scope = Object.create(null);
  const M = Object.create(Math); M.random = () => R.rand();
  const tanTone = Object.assign(v => Math.tan(v), { toneName: 'tan', toString: () => 'tan' });
  const api = {
    W, H, PI: Math.PI, Math: M, random: () => R.rand(),
    add: (a, b) => [a[0] + b[0], a[1] + b[1]], sub: (a, b) => [a[0] - b[0], a[1] - b[1]], mul: (p, k) => [p[0] * k, p[1] * k],
    mid: (a, b) => [(a[0] + b[0]) / 2, (a[1] + b[1]) / 2], along: (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t],
    dist: (a, b) => Math.hypot(b[0] - a[0], b[1] - a[1]), angle: (a, b) => Math.atan2(b[1] - a[1], b[0] - a[0]),
    perp: (a, b) => { const dx = b[0] - a[0], dy = b[1] - a[1], L = Math.hypot(dx, dy) || 1; return [dy / L, -dx / L]; },
    rotate: (p, c, r) => { const s = Math.sin(r), k = Math.cos(r), dx = p[0] - c[0], dy = p[1] - c[1]; return [c[0] + dx * k - dy * s, c[1] + dx * s + dy * k]; },
    polar: (cx, cy, r, a) => [cx + r * Math.cos(a), cy + r * Math.sin(a)],
    lerp: (a, b, t) => a + (b - a) * t, range: n => Array.from({ length: Math.max(0, Math.min(1e5, Math.floor(+n) || 0)) }, (_, i) => i),
    seen() {}, noted() {}, step, say, __turn, line, curve, arrow, circle, ellipse, rect, poly, path, dot, text, image, highlight, molecule,
    __window: win, graph, timeline, figure, scene3d, erase, recolor, restyle, move, moveTo, scale, startOver, named, editNamed,
  };
  for (const k of ['sin', 'cos', 'asin', 'acos', 'atan', 'atan2', 'sinh', 'cosh', 'tanh', 'abs', 'min', 'max', 'sqrt', 'cbrt', 'round', 'floor', 'ceil', 'trunc', 'sign', 'pow', 'exp', 'log', 'log2', 'log10', 'hypot']) api[k] = Math[k];
  for (const t of Object.keys(TONES)) api[t] = t;
  api.tan = tanTone;
  Object.assign(scope, api);
  scope.__card3d = undefined;
  Object.defineProperty(scope, '__api', { value: Object.freeze(Object.assign({}, api)), enumerable: false });
  Object.defineProperty(scope, '__mate_g', { value: () => { if ((++R.guard & 1023) === 0) checkTime(); return true; }, enumerable: false });
  Object.defineProperty(scope, '__mate_pn', { value: n => { R.pendingName = n; }, enumerable: false });
  Object.defineProperty(scope, '__mate_pe', { value: v => { R.pendingName = null; return v; }, enumerable: false });
  const proxy = new Proxy(scope, {
    has: (t, k) => typeof k !== 'symbol' && (k in t || !(k in REALM)),
    get: (t, k) => k === Symbol.unscopables ? undefined : k in t ? t[k] : REALM[k],
    set: (t, k, v) => { try { t[k] = v; } catch (_) {} return true; },
  });

  // ---- running statements
  let lineCursor = { at: 0, line: 1 };
  const lineAt = (code, i) => {
    if (i < lineCursor.at) lineCursor = { at: 0, line: 1 };
    lineCursor = { at: i, line: lineCursor.line + countLines(code, lineCursor.at, i) };
    return lineCursor.line;
  };
  function errorText(e) {
    if (e instanceof Error || (e && typeof e === 'object' && 'message' in e)) return `${e.name || 'Error'}: ${e.message}`;
    let s; try { s = JSON.stringify(e); } catch (_) { s = String(e); }
    return `the program threw ${s === undefined ? String(e) : s}`;
  }
  function errorLine(e, fallback) {
    const stack = String(e && e.stack || '');
    const re = new RegExp(`mate-run-${R.id}-(\\d+):(\\d+)`);
    const m = re.exec(stack) || (e && e.sourceURL && re.exec(e.sourceURL + ':' + e.line));
    if (m) { const st = R.stmts[+m[1]]; if (st) return st.line + (+m[2] - headerLines()) - 1 + st.lead; }
    return e instanceof Error ? fallback : null;
  }
  function fail(info) {
    R.errorInfo = Object.assign({ kept: R.marks.length }, info);
    R.error = formatError(R.errorInfo, 0);
    R.dead = true;
  }
  // Runs the statements [start, end) spans of code. final: the text is complete (a parse error is reported, not
  // waited out). Returns 'wait' when a statement does not parse yet, else true.
  function exec(code, spans, final) {
    if (R.dead) return true;
    R.budget = opts.budgetMs || 1500;
    R.deadline = nowMs() + R.budget;
    const batch = [];
    let stop = null;
    for (const sp of spans) {
      const text = code.slice(sp.s, sp.e), t = transform(text);
      const lead = countLines(text, 0, text.length - text.replace(/^\s+/, '').length);
      const rec = { s: sp.s + (text.length - text.replace(/^\s+/, '').length), e: sp.e, n0: 0, n1: 0, line: lineAt(code, sp.s), lead: 0, call: t.call, decl: t.decl, comment: t.comment, names: t.names };
      rec.firstLine = rec.line + lead;
      if (t.empty) { batch.push({ rec, fn: null, t }); continue; }
      let fn;
      const k = R.stmts.length + batch.length;
      try { fn = new Function('__mate_s', 'with (__mate_s) {' + t.body + '\n}\n//# sourceURL=mate-run-' + R.id + '-' + k); }
      catch (e) { stop = { rec, e }; break; }
      batch.push({ rec, fn, t });
    }
    if (stop && !final) { if (!batch.length) return 'wait'; }
    for (const b of batch) {
      R.stmts.push(b.rec);
      for (const n of b.t.names) if (!(n in scope)) scope[n] = undefined;
    }
    const order = batch.filter(b => b.t.hoist).concat(batch.filter(b => !b.t.hoist));
    const counts = new Map();
    for (const b of order) {
      if (R.dead) break;
      const n0 = R.marks.length;
      if (b.fn) {
        try { b.fn.call(undefined, proxy); }
        catch (e) {
          const ln = errorLine(e, b.rec.firstLine);
          counts.set(b, [n0, R.marks.length]);
          fail({ kind: 'runtime', line: ln, message: errorText(e) });
        }
      }
      if (!counts.has(b)) counts.set(b, [n0, R.marks.length]);
    }
    for (const b of batch) { const c = counts.get(b) || [R.marks.length, R.marks.length]; b.rec.n0 = c[0]; b.rec.n1 = c[1]; }
    if (stop && !R.dead) {
      if (!final) return 'wait';
      const good = R.stmts.length ? R.stmts[R.stmts.length - 1] : null;
      fail({ kind: 'syntax', after: good ? good.firstLine + countLines(code, good.s, good.e) : 0, message: String(stop.e && stop.e.message || stop.e), stmt: stop.rec });
    }
    return true;
  }
  return { R, exec, scope, warn };
}
// "Line 3: TypeError: x is not a function. The 4 marks made before it stay." Lines are counted from `lineBase`.
function formatError(info, lineBase) {
  if (!info) return null;
  const kept = `The ${info.kept} mark${info.kept === 1 ? '' : 's'} made before it stay${info.kept === 1 ? 's' : ''}.`;
  if (info.kind === 'syntax') {
    const after = info.after - (lineBase || 0);
    return (after > 0 ? `The code does not parse after line ${after}: ` : 'The code does not parse: ') + info.message + '. ' + kept;
  }
  if (info.line != null) return `Line ${info.line - (lineBase || 0)}: ${info.message}. ${kept}`;
  return `${info.message.charAt(0).toUpperCase() + info.message.slice(1)}. ${kept}`;
}

// ---------------------------------------------------------------- the main side: running whole programs and streams
const WARN_CAP = 40;
function tidyWarnings(list) { return [...new Set(list)].slice(0, WARN_CAP); }
function spansOf(code, ends, from, final) {
  const spans = [];
  let s = from;
  for (const e of ends) { if (e <= s) continue; spans.push({ s, e }); s = e; }
  if (final && /\S/.test(code.slice(s))) spans.push({ s, e: code.length });
  return spans;
}
const linesBefore = (code, at) => (at > 0 ? countLines(code, 0, Math.min(at, code.length)) : 0);
function resultOf(c, lineBase) {
  const R = c.R, out = R.marks.slice();
  out.error = R.errorInfo ? formatError(R.errorInfo, lineBase) : null;
  out.says = R.says.slice();
  out.warnings = tidyWarnings(R.warnings.concat(editWarnings(R.marks)));
  Object.defineProperty(out, 'live3d', { value: R.live3d, enumerable: false });
  Object.defineProperty(out, 'errorInfo', { value: R.errorInfo, enumerable: false });
  Object.defineProperty(out, 'stmts', { value: R.stmts, enumerable: false });
  return out;
}
function runCode(code, w, h, options) {
  options = options || {};
  code = String(code == null ? '' : code);
  const c = makeContext(+w || 800, +h || 600, options);
  const ends = Array.isArray(options.knownEnds) ? options.knownEnds : statementEnds(code, true);
  c.exec(code, spansOf(code, ends, 0, true), true);
  return resultOf(c, linesBefore(code, options.codeStart || 0));
}
function attribute(code, w, h) {
  const r = runCode(code, w, h);
  return r.stmts.map(s => ({ s: s.s, e: s.e, n0: s.n0, n1: s.n1 }));
}
function exec(baseCode, fragment, w, h, budgetMs) {
  const c = makeContext(+w || 800, +h || 600, { budgetMs });
  const base = String(baseCode || ''), all = base + '\n' + String(fragment || '');
  c.exec(all, spansOf(all, statementEnds(base, true), 0, true), true);
  const n0 = c.R.marks.length, s0 = c.R.says.length, w0 = c.R.warnings.length, hadError = !!c.R.errorInfo;
  c.R.dead = false; c.R.errorInfo = null;
  c.exec(all, spansOf(all, statementEnds(all, true), base.length + 1, true), true);
  return { marks: c.R.marks.slice(n0), says: c.R.says.slice(s0), warnings: tidyWarnings(c.R.warnings.slice(w0)), error: c.R.errorInfo ? formatError(c.R.errorInfo, linesBefore(all, base.length + 1)) : (hadError ? null : null) };
}
// An incremental runner: each update runs the newly complete statements in a scope kept between updates.
function Session(w, h, options) {
  options = options || {};
  let c = makeContext(+w || 800, +h || 600, options), scan = statementScanner(), ran = 0, code = '', mode = 'inc', fellBack = null;
  let sent = { marks: 0, says: 0, warnings: 0, error: false };
  const lineBase = () => linesBefore(code, options.codeStart || 0);
  function fresh() { c = makeContext(+w || 800, +h || 600, options); scan = statementScanner(); ran = 0; }
  function update(all, done, knownEnds) {
    all = String(all == null ? '' : all);
    if (!all.startsWith(code.slice(0, ran))) { mode = 'full'; fellBack = 'the text already run changed'; fresh(); }
    code = all;
    const ends = Array.isArray(knownEnds) ? knownEnds : scan(all, !!done);
    const spans = spansOf(all, ends, ran, !!done);
    if (spans.length) {
      c.exec(all, spans, !!done);
      const last = c.R.stmts[c.R.stmts.length - 1];
      if (last) ran = Math.max(ran, last.e);
      if (c.R.dead) ran = all.length;
    }
    const R = c.R;
    const out = {
      marks: R.marks.slice(sent.marks), says: R.says.slice(sent.says),
      warnings: tidyWarnings(R.warnings.slice(sent.warnings)), error: null, mode,
    };
    if (R.errorInfo && !sent.error) { out.error = formatError(R.errorInfo, lineBase()); sent.error = true; }
    sent = { marks: R.marks.length, says: R.says.length, warnings: R.warnings.length, error: sent.error };
    return out;
  }
  return {
    update,
    get mode() { return mode; }, get fellBack() { return fellBack; }, get code() { return code.slice(0, ran); },
    get live3d() { return c.R.live3d; }, get stmts() { return c.R.stmts; }, get marks() { return c.R.marks; },
    get says() { return c.R.says; }, get errorInfo() { return c.R.errorInfo; }, get ran() { return ran; },
  };
}

// ---------------------------------------------------------------- roles and boxes
const POINT_ROLES = new Set(['point', 'target', 'hover', 'type', 'ring', 'frame', 'underline', 'check', 'cross', 'strike', 'scroll', 'label', 'num', 'connect', 'trace']);
const FUNCTION_ROLES = new Set(['button', 'type', 'copy', 'open', 'handoff', 'sfx', 'cheer', 'source', 'tie', 'key', 'stage', 'tourjob', 'tourtuck', 'tourasks', 'tournotch', 'tourfade']);
const ACTION_ROLES = new Set(['point', 'target', 'hover', 'type', 'copy', 'open', 'handoff', 'button', 'tourjob', 'tourtuck', 'tourasks', 'tournotch', 'tourfade']);
const IS3D = new Set(['stage3d', 'part3d', 'label3d', 'motion3d', 'camera3d', 'tick3d']);
const isCardMark = m => !!m && (m.role === 'paper' || m.role === 'photo' || (m.do === 'image' && !/^favicon:/i.test(String(m.query || ''))) ||
  IS3D.has(m.do) || m.do === 'window' || m.stage != null || m.sourcePlate === true);
const pointsAtScreen = m => !!m && !isCardMark(m) && m.do !== 'edit' && (POINT_ROLES.has(m.role) || m.do === 'highlight' || m.scrollAnchor != null);
const isSignal = m => m && m.do === 'dot' && !m.fill && m.outline === false || (m && m.do === 'dot' && m.r < 0.6 && !m.fill);
function onCardTest(cards) {
  return b => !!b && (cards || []).some(c => b[0] >= c[0] - 4 && b[1] >= c[1] - 4 && b[0] + b[2] <= c[0] + c[2] + 4 && b[1] + b[3] <= c[1] + c[3] + 4);
}
function penOf(m) { return Math.max(1, +m.size || (m.brush === 'marker' ? 5 : m.brush === 'brush' ? 6 : m.brush === 'pencil' ? 1.6 : 3)); }
function markBox(m) {
  if (!m || typeof m !== 'object') return null;
  const pad = penOf(m) / 2;
  switch (m.do) {
    case 'line': case 'arrow': case 'poly': {
      const p = m.smooth ? catmull(m.pts || [], false) : (m.pts || []);
      return boxOfPoints(p, pad + (m.do === 'arrow' ? 4 : 0));
    }
    case 'path': {
      const sh = Array.isArray(m.shift) ? m.shift : [0, 0];
      return boxOfPoints(pathPolylines(m.d).flat().map(p => [p[0] + sh[0], p[1] + sh[1]]), pad);
    }
    case 'circle': case 'dot': { if (m.do === 'dot' && Array.isArray(m.box) && m.box.length === 4) return m.box.slice(); const r = +m.r || 0; return [m.at[0] - r - pad, m.at[1] - r - pad, 2 * r + 2 * pad, 2 * r + 2 * pad]; }
    case 'ellipse': return [m.at[0] - m.rx - pad, m.at[1] - m.ry - pad, 2 * m.rx + 2 * pad, 2 * m.ry + 2 * pad];
    case 'rect': return [m.at[0] - pad, m.at[1] - pad, m.w + 2 * pad, m.h + 2 * pad];
    case 'image': case 'highlight': case 'window': case 'molecule': case 'stage3d': return [m.at[0], m.at[1], m.w, m.h];
    case 'text': return textBox(m);
    default: return null;
  }
}
const xfBox = (b, xf) => (!b || !xf || (xf[0] === 1 && !xf[1] && !xf[2]) ? b : [b[0] * xf[0] + xf[1], b[1] * xf[0] + xf[2], b[2] * xf[0], b[3] * xf[0]]);
const unionBox = boxes => { const bs = boxes.filter(Boolean); if (!bs.length) return null; const x0 = Math.min(...bs.map(b => b[0])), y0 = Math.min(...bs.map(b => b[1])); return [x0, y0, Math.max(...bs.map(b => b[0] + b[2])) - x0, Math.max(...bs.map(b => b[1] + b[3])) - y0]; };
const overlapArea = (a, b) => Math.max(0, Math.min(a[0] + a[2], b[0] + b[2]) - Math.max(a[0], b[0])) * Math.max(0, Math.min(a[1] + a[3], b[1] + b[3]) - Math.max(a[1], b[1]));

// ---------------------------------------------------------------- pen timing
const PEN_DEFAULTS = { speed: 1400, base: 0.08, min: 0.1, max: 1.1, ease: [0.3, 0.1, 0.3, 1], halo: 3, wash: 0.22, washMax: 160000 };
let PEN = Object.assign({}, PEN_DEFAULTS);
function setPen(s) {
  if (s && typeof s === 'object') for (const k of Object.keys(PEN_DEFAULTS)) {
    const v = s[k];
    if (k === 'ease') { if (Array.isArray(v) && v.length === 4 && v.every(Number.isFinite)) PEN.ease = v.slice(); continue; }
    if (typeof v === 'number' && Number.isFinite(v) && v >= 0 && (k !== 'speed' || v > 0)) PEN[k] = v;
  }
  if (PEN.max < PEN.min) PEN.max = PEN.min;
  return JSON.parse(JSON.stringify(PEN));
}
function inkLength(m) {
  switch (m.do) {
    case 'line': case 'arrow': return polyLength(m.smooth ? catmull(m.pts || [], false) : dedupe(m.pts || [])) + (m.do === 'arrow' ? 30 : 0);
    case 'poly': { const p = dedupe(m.pts || []); return polyLength(p) + (p.length > 2 && m.close !== false ? dist2(p[0], p[p.length - 1]) : 0); }
    case 'path': return pathLength(m.d);
    case 'circle': return 2 * Math.PI * m.r;
    case 'ellipse': return Math.PI * (3 * (m.rx + m.ry) - Math.sqrt((3 * m.rx + m.ry) * (m.rx + 3 * m.ry)));
    case 'rect': return 2 * (m.w + m.h);
    case 'text': { const b = textBox(m); return b ? b[2] * 1.6 * (m.lines || [1]).length : 0; }
    case 'highlight': return m.w * 0.6;
    default: return 0;
  }
}
function natural(m) {
  if (!m) return { dur: 0, adv: 0 };
  let dur;
  if (m.do === 'edit') dur = m.op && m.op.op === 'turn' ? 0 : 0.35;
  else if (IS3D.has(m.do)) dur = m.do === 'part3d' ? 0.22 : m.do === 'stage3d' ? 0.3 : 0.05;
  else if (m.do === 'dot') dur = isSignal(m) ? 0.02 : 0.16;
  else if (m.do === 'image' || m.do === 'window' || m.do === 'molecule') dur = 0.3;
  else dur = Math.max(PEN.min, Math.min(PEN.max, PEN.base + inkLength(m) / PEN.speed));
  const adv = m.together ? 0 : m.do === 'edit' && m.op && m.op.op === 'turn' ? 0 : Math.min(dur, 0.12 + dur * 0.7);
  return { dur, adv };
}

// ---------------------------------------------------------------- edits on mark data
const FONT_WORDS = { handwriting: 'hand', handwritten: 'hand', rounded: 'title', bold: 'title', plain: 'body', sans: 'body', typewriter: 'mono', code: 'mono' };
function recolorMark(m, c) {
  if (!m) return m;
  const o = c && typeof c === 'object' && !Array.isArray(c) ? c : { color: c };
  const col = o.color != null ? o.color : null;
  if (col != null) {
    if (m.fill && m.fill !== false && m.do !== 'text' && m.do !== 'dot') { m.fill = col; m.tone = o.line != null ? o.line : deeper(col); }
    else { m.tone = col; if (m.do === 'dot' && m.fill) m.fill = col; }
  }
  if (o.fill != null) m.fill = o.fill;
  if (o.line != null) m.tone = o.line;
  return m;
}
function restyleMark(m, o) {
  if (!m || !o || typeof o !== 'object') return m;
  for (const k of Object.keys(o)) {
    let v = o[k];
    if (CORE.has(k) && k !== 'text') continue;
    if (k === 'style' || k === 'font') { const s = FONT_WORDS[normName(v)] || v; if (STYLES[s]) m.style = s; continue; }
    if (k === 'size') v = Math.max(m.do === 'text' ? MIN_TEXT : 0.5, Math.min(m.do === 'text' ? 120 : 40, +v || 0));
    if (k === 'labelSize') v = Math.max(MIN_TEXT, Math.min(60, +v || 0));
    m[k] = v;
  }
  return m;
}
// Mark indices an edit target names, among marks before `before`. parts: optional id -> indices.
function resolveTarget(id, marks, before, parts) {
  const out = new Set();
  const add = i => { if (i >= 0 && i < before && i < marks.length) out.add(i); };
  const one = t => {
    t = String(t).trim();
    if (!t) return;
    let m = /^m(\d+)\s*[-–]\s*m?(\d+)$/.exec(t);
    if (m) { const a = +m[1], b = Math.min(+m[2], before - 1, marks.length - 1); for (let i = a; i <= b; i++) add(i); return; }
    if ((m = /^m(\d+)$/.exec(t))) { add(+m[1]); return; }
    if (parts && parts[t]) { parts[t].forEach(add); return; }
    for (let i = 0; i < Math.min(before, marks.length); i++) if (marks[i].id === t || (marks[i].do === 'part3d' && marks[i].name === t)) add(i);
  };
  (Array.isArray(id) ? id : String(id).split(',')).forEach(one);
  return [...out].sort((a, b) => a - b);
}
// The live state of each mark after the edits so far. apply(i) runs edit mark i; touched indices are recorded on it.
function EditModel(marks) {
  const st = [];
  const S = i => st[i] || (st[i] = { gone: false, xf: [1, 0, 0], hl: null, changed: 0 });
  let lastChange = null;
  function apply(i, parts) {
    const m = marks[i];
    if (!m || m.do !== 'edit' || !m.op) return null;
    const op = m.op, kind = op.op;
    let ids, result = { op: kind, ok: true, touched: [], error: null };
    if (kind === 'turn') return result;
    if (kind === 'startOver') ids = marks.slice(0, i).map((_, j) => j);
    else ids = resolveTarget(op.id, marks, i, parts);
    ids = ids.filter(j => marks[j].do !== 'edit' && !S(j).gone);
    if (!ids.length) {
      result.ok = false;
      result.error = kind === 'startOver' ? 'there is nothing to clear' : `nothing of that target (${Array.isArray(op.id) ? op.id.join(',') : op.id}) is left to change`;
    } else {
      if (kind === 'erase' || kind === 'startOver') ids.forEach(j => { S(j).gone = true; });
      else if (kind === 'recolor') ids.forEach(j => { recolorMark(marks[j], op); S(j).changed++; });
      else if (kind === 'restyle') ids.forEach(j => { restyleMark(marks[j], op.style); S(j).changed++; });
      else if (kind === 'highlight') ids.forEach(j => { S(j).hl = op.color || 'coral'; });
      else if (kind === 'move' || kind === 'moveTo' || kind === 'scale') {
        const boxes = ids.map(j => xfBox(markBox(marks[j]), S(j).xf)), all = unionBox(boxes);
        if (!all) { result.ok = false; result.error = 'the edit cannot tell where that is'; ids = []; }
        else ids.forEach((j, q) => {
          const xf = S(j).xf;
          if (kind === 'move') { xf[1] += op.dx; xf[2] += op.dy; }
          else if (kind === 'moveTo') { xf[1] += op.x - all[0]; xf[2] += op.y - all[1]; }
          else {
            const b = op.each === false ? all : (boxes[q] || all), cx = b[0] + b[2] / 2, cy = b[1] + b[3] / 2, k = op.k;
            xf[0] *= k; xf[1] = k * xf[1] + cx * (1 - k); xf[2] = k * xf[2] + cy * (1 - k);
          }
        });
      }
      result.touched = ids;
      if (ids.length) lastChange = { ids, op: kind };
    }
    Object.defineProperty(m, 'result', { value: result, enumerable: false, configurable: true, writable: true });
    Object.defineProperty(m, 'touched', { value: result.touched, enumerable: false, configurable: true, writable: true });
    return result;
  }
  return { apply, state: S, get last() { return lastChange; }, forget(n) { st.length = Math.min(st.length, n); } };
}
function editWarnings(marks) {
  const model = EditModel(marks.map(m => Object.assign(Object.create(null), m))), out = [];
  for (let i = 0; i < marks.length; i++) if (marks[i].do === 'edit') {
    const r = model.apply(i);
    if (r && !r.ok) out.push(`The ${r.op} edit (m${i}) did not change anything: ${r.error}.`);
  }
  return out;
}

// ---------------------------------------------------------------- layout checking (causal)
function Layout(options) {
  options = options || {};
  const W = options.w || 800, H = options.h || 600, GAP = 12;
  let items = [], warnings = [], counts = { overlaps: 0, moved: 0, covered: 0, nudged: 0 };
  const warn = s => { warnings.push(s); };
  const isContainer = (m, b) => b && ['rect', 'circle', 'ellipse'].includes(m.do) && b[2] > 40 && b[3] > 30 && b[2] * b[3] < W * H * 0.6 && (m.outline !== false || m.fill);
  function check(m, i) {
    if (!m || m.do === 'edit' || IS3D.has(m.do) && m.do !== 'stage3d') return;
    let b = markBox(m);
    if (!b) return;
    if (m.under !== true && isContainer(m, b)) {
      const clash = items.find(o => o.container && o.label && o.do === m.do && overlapArea(o.box, b) > 0 && !(overlapArea(o.box, b) >= Math.min(o.box[2] * o.box[3], b[2] * b[3]) * 0.98) &&
        Math.max(o.box[2] * o.box[3], b[2] * b[3]) / Math.min(o.box[2] * o.box[3], b[2] * b[3]) < 3);
      if (clash) {
        const spots = [[0, clash.box[1] + clash.box[3] + GAP - b[1]], [0, clash.box[1] - GAP - (b[1] + b[3])], [clash.box[0] + clash.box[2] + GAP - b[0], 0], [clash.box[0] - GAP - (b[0] + b[2]), 0]]
          .filter(([dx, dy]) => { const nb = [b[0] + dx, b[1] + dy, b[2], b[3]]; return nb[0] >= 0 && nb[1] >= 0 && nb[0] + nb[2] <= W && nb[1] + nb[3] <= H && !items.some(o => o.container && overlapArea(o.box, nb) > 0); })
          .sort((p, q) => Math.hypot(...p) - Math.hypot(...q));
        if (spots.length) {
          const [dx, dy] = spots[0];
          moveMark(m, dx, dy); b = markBox(m);
          counts.moved++;
          warn(`A ${m.do} was moved by ${Math.round(Math.hypot(dx, dy))} so it no longer covers the box labelled "${clash.label}".`);
          shift = { step: m.step, dx, dy, from: [b[0] - dx, b[1] - dy, b[2], b[3]] };
        } else { counts.covered++; warn(`A ${m.do} partly covers the box labelled "${clash.label}".`); }
      }
    } else if (shift && m.step === shift.step) {
      const c = [b[0] + b[2] / 2, b[1] + b[3] / 2];
      if (c[0] >= shift.from[0] && c[0] <= shift.from[0] + shift.from[2] && c[1] >= shift.from[1] && c[1] <= shift.from[1] + shift.from[3]) { moveMark(m, shift.dx, shift.dy); b = markBox(m); }
    }
    if (shift && m.step !== shift.step) shift = null;
    if (b[0] < -2 || b[1] < -2 || b[0] + b[2] > W + 2 || b[1] + b[3] > H + 2) warn(`A ${m.do} at [${Math.round(b[0])},${Math.round(b[1])}] runs off the card.`);
    if (m.do === 'text') {
      for (const o of items) if (o.do === 'text' && overlapArea(o.box, b) > Math.min(o.box[2] * o.box[3], b[2] * b[3]) * 0.2) { counts.overlaps++; warn(`The words "${String(o.text).slice(0, 30)}" and "${String(m.text).slice(0, 30)}" overlap.`); break; }
      const box = items.slice().reverse().find(o => o.container && b[0] >= o.box[0] - 2 && b[1] >= o.box[1] - 2 && b[0] + b[2] <= o.box[0] + o.box[2] + 2 && b[1] + b[3] <= o.box[1] + o.box[3] + 2);
      if (box && !box.label) box.label = String(m.text);
    } else if (m.fill && m.fill !== false) {
      for (const o of items) if (o.container && o.label && o.step !== m.step && overlapArea(o.box, b) > 0 && o.i !== i && !(b[0] >= o.box[0] && b[1] >= o.box[1] && b[0] + b[2] <= o.box[0] + o.box[2] && b[1] + b[3] <= o.box[1] + o.box[3])) {
        counts.covered++; warn(`A filled ${m.do} in step ${m.step} hides part of the box labelled "${o.label}" from step ${o.step}.`); break;
      }
    }
    items.push({ i, do: m.do, box: b, container: isContainer(m, b), label: null, text: m.text, step: m.step });
  }
  let shift = null;
  return {
    check, counts,
    warnings: () => warnings.slice(),
    take() { const w = warnings; warnings = []; return w; },
    forget(from) { items = items.filter(o => o.i < from); },
    reset() { items = []; warnings = []; shift = null; counts = { overlaps: 0, moved: 0, covered: 0, nudged: 0 }; this.counts = counts; },
  };
}
function moveMark(m, dx, dy) {
  if (Array.isArray(m.at)) m.at = [m.at[0] + dx, m.at[1] + dy];
  if (Array.isArray(m.pts)) m.pts = m.pts.map(p => [p[0] + dx, p[1] + dy]);
  if (m.do === 'path') { const s = Array.isArray(m.shift) ? m.shift : [0, 0]; m.shift = [s[0] + dx, s[1] + dy]; }
  if (m.base != null) m.base += dy;
}
function layoutMarks(marks, w, h) { const L = Layout({ w, h }); marks.forEach((m, i) => L.check(m, i)); return L.warnings(); }

// ---------------------------------------------------------------- describe() and stateText()
const PIECE_CALLS = new Set(['graph', 'timeline', 'molecule', 'figure', 'scene3d', 'label', 'tag', 'point', 'target', 'hover', 'frame', 'ring', 'ink', 'inkCircle',
  'write', 'num', 'underline', 'connect', 'trace', 'check', 'cross', 'strike', 'scroll', 'cheer', 'photo', 'tie', 'source', 'sources', 'typeText', 'copyText',
  'openPage', 'handOff', 'button', 'sfx', 'sticky', 'receipt', 'clipping', 'legend', 'paper', 'spotlight', 'jobTicket', 'dreamMedal', 'tourJob', 'tuckJobs',
  'showNotch', 'fadeAway', 'nextQuestions', 'named']);
function toneWord(c) {
  if (c == null || c === false) return null;
  if (c === true) return 'tone';
  if (typeof c === 'string') { const n = normName(c); if (TONES[n]) return n; if (COLOR_WORDS[n]) return n; return c; }
  return String(c);
}
function markLabel(m) {
  if (!m) return '?';
  const t = toneWord(m.tone);
  switch (m.do) {
    case 'text': return `text "${m.text}" ${m.style || 'hand'} ${Math.round(m.size || 0)}${t ? ' ' + t : ''}`;
    case 'highlight': return `highlight ${toneWord(m.tone || m.fill) || 'butter'}`;
    case 'window': return `window${m.title ? ` "${m.title}"` : ''} ${m.board || 'plain'}`;
    case 'dot': return isSignal(m) ? `signal${m.role ? ' ' + m.role : ''}` : `dot${t ? ' ' + t : ''}`;
    case 'image': return `image${m.query ? ` "${m.query}"` : ''}`;
    case 'stage3d': return `3D figure ${m.id}`;
    case 'part3d': {
      const mat = m.material || {}, bits = [m.id, m.kind];
      if (m.name) bits.push(`"${m.name}"`);
      if (m.recipe && m.recipe !== '{}') bits.push(m.recipe.length > 80 ? m.recipe.slice(0, 77) + '...' : m.recipe);
      if (mat.color) bits.push(mat.color); if (mat.mat && mat.mat !== 'gloss') bits.push(mat.mat); if (mat.tint) bits.push('tint ' + mat.tint);
      return 'part ' + bits.join(' ');
    }
    case 'label3d': return `3D label "${m.text}"`;
    case 'motion3d': return `3D motion ${m.op && m.op.kind} ${m.op && m.op.target}`;
    case 'camera3d': return '3D view'; case 'tick3d': return `3D tick ${m.id}`;
    case 'edit': return `edit ${m.op && m.op.op}`;
    default: {
      const bits = [m.do === 'line' && m.smooth ? 'curve' : m.do];
      if (m.fill && m.fill !== false) bits.push('fill ' + toneWord(m.fill === true ? m.tone : m.fill));
      if (t) bits.push(t);
      if (m.dash) bits.push('dashed');
      return bits.join(' ');
    }
  }
}
const ZONES = [['top-left', 'top', 'top-right'], ['left', 'centre', 'right'], ['bottom-left', 'bottom', 'bottom-right']];
const zoneOf = (b, W, H) => ZONES[Math.max(0, Math.min(2, Math.floor((b[1] + b[3] / 2) / H * 3)))][Math.max(0, Math.min(2, Math.floor((b[0] + b[2] / 2) / W * 3)))];
const boxText = b => '[' + b.map(v => Math.round(v)).join(',') + ']';
// Parts: groups of marks in program order (section 9.2). input: { code, stmts, marks | mark(i), W, H, from? }.
function describe(input) {
  const marks = input.marks || [], stmts = input.stmts || [], code = String(input.code || '');
  const userFns = new Set();
  for (const s of stmts) if (s.decl === 'function' || s.decl === 'class') s.names.forEach(n => userFns.add(n));
  for (const s of stmts) if (s.decl && /=\s*(\([^)]*\)|\w+)\s*=>/.test(code.slice(s.s, s.e))) s.names.forEach(n => userFns.add(n));
  const parts = [];
  let cur = null, prev = null, heading = null;
  const open = desc => { cur = { id: 'p' + (parts.length + 1), desc, marks: [] }; parts.push(cur); };
  for (const s of stmts) {
    if (input.from && s.s < input.from) continue;
    if (s.comment != null) {
      const txt = s.comment.replace(/^\/\/\s*|^\/\*\s*|\s*\*\/$/g, '').trim();
      if (!/^plan\b/i.test(txt)) { heading = txt; cur = null; }
      prev = s; continue;
    }
    const mk = [];
    for (let i = s.n0; i < s.n1; i++) if (marks[i] && marks[i].do !== 'edit') mk.push(i);
    const blank = prev && /\n[ \t]*\n/.test(code.slice(prev.e, s.s));
    const isPiece = s.call && (PIECE_CALLS.has(s.call) || userFns.has(s.call));
    const single = s.call === 'text';
    const stepChange = cur && mk.length && cur.marks.length && (marks[mk[0]].step !== marks[cur.marks[cur.marks.length - 1]].step || (marks[mk[0]].turn || 0) !== (marks[cur.marks[cur.marks.length - 1]].turn || 0));
    if (mk.length) {
      if (heading != null) { open(heading); heading = null; }
      else if (!cur || blank || isPiece || single || stepChange || cur.piece || cur.single) open(isPiece ? s.call : null);
      if (isPiece) cur.piece = true;
      if (single) cur.single = true;
      cur.marks.push(...mk);
    } else if (blank) cur = null;
    prev = s;
  }
  for (const p of parts) {
    const ms = p.marks.map(i => marks[i]);
    if (!p.desc) {
      const t = ms.find(m => m.do === 'text');
      p.desc = t ? `"${String(t.text).slice(0, 40)}"` : [...new Set(ms.map(m => m.do))].slice(0, 3).join(', ');
    }
    p.step = ms[0].step; p.turn = ms[0].turn || 0;
    delete p.piece; delete p.single;
  }
  return parts;
}
function summarize(idx, marks) {
  const out = [];
  for (const i of idx) {
    const l = markLabel(marks[i]), last = out[out.length - 1];
    if (last && last.label === l && last.to === i - 1) { last.to = i; last.n++; } else out.push({ label: l, from: i, to: i, n: 1 });
  }
  return out.map(g => g.n > 1 ? `${g.n}× ${g.label} (m${g.from}–m${g.to})` : `${g.label} (m${g.from})`).join('; ');
}
// The text description of the drawing. input: { W, H, code, stmts, marks, says, model, drawn (count), status, request,
// pointing, maxChars, drawnOnly, gone(i) }.
function stateText(input) {
  const { W, H } = input, marks = input.marks || [], says = input.says || [], drawn = input.drawn == null ? marks.length : input.drawn;
  const gone = input.gone || (() => false), boxOf = input.boxOf || (i => markBox(marks[i]));
  let parts = describe(input).map(p => {
    let ms = p.marks.filter(i => !gone(i));
    if (input.drawnOnly) ms = ms.filter(i => i < drawn);
    return Object.assign({}, p, { marks: ms, box: unionBox(ms.map(boxOf)), pending: p.marks.filter(i => i >= drawn && !gone(i)).length });
  }).filter(p => p.marks.length);
  const head = [];
  head.push(`The card is ${W} wide and ${H} tall; x grows to the right and y grows downward.`);
  if (input.request) head.push(`The user asked: ${input.request}`);
  head.push(input.status || 'Status: finished.');
  const fns = new Set();
  for (const s of input.stmts || []) if (s.decl === 'function' || s.decl === 'class') s.names.forEach(n => fns.add(n));
  if (fns.size) head.push(`Functions the program defined (call them again in later code): ${[...fns].join(', ')}.`);
  const stages = marks.filter((m, i) => m.do === 'stage3d' && !gone(i));
  if (stages.length) head.push(`3D figures already in the code: ${stages.map(m => `${m.id} ${boxText([m.at[0], m.at[1], m.w, m.h])}`).join(', ')}. Add to them with their parts; never draw a second figure for the same thing.`);
  const build = (ps, brief) => {
    const lines = [];
    let key = null;
    for (const p of ps) {
      const k = `${p.turn}/${p.step}`;
      if (k !== key) {
        key = k;
        const said = says.find(s => s.step === p.step && (s.turn || 0) === p.turn);
        const multi = marks.some(m => (m.turn || 0) > 0);
        lines.push(`${multi ? `Turn ${p.turn}, step ${p.step}` : `Step ${p.step}`}${said ? `: "${said.text}"` : ''}`);
      }
      const box = p.box ? `${zoneOf(p.box, W, H)} ${boxText(p.box)}` : '';
      lines.push(`  ${p.id} ${p.desc} ${box}${brief ? '' : ': ' + summarize(p.marks, marks)}${p.pending ? ` (${p.pending} still to draw)` : ''}`);
    }
    return lines;
  };
  const tail = [];
  if (parts.length) tail.push(`Latest part: ${parts[parts.length - 1].id}.`);
  const last = input.model && input.model.last;
  if (last) tail.push(`last changed: ${last.ids.map(i => 'm' + i).join(',')} (${last.op})`);
  if (input.pointing) tail.push(`The user is pointing at ${input.pointing}.`);
  const join = (body, omitted) => head.concat(omitted ? [`${omitted} older parts were left out to save space.`] : [], body, tail).join('\n');
  let text = join(build(parts, false));
  const max = input.maxChars;
  if (max && text.length > max) {
    text = join(build(parts, true));
    let drop = 0;
    while (text.length > max && drop < parts.length) { drop++; text = join(build(parts.slice(drop), true), drop); }
    if (text.length > max) text = text.slice(0, max);
  }
  return text;
}

// ---------------------------------------------------------------- rendering marks into SVG elements
const SVGNS = 'http://www.w3.org/2000/svg';
let DRAWINGS = 0;
const animText = (name, dur, delay, fn) => `${name} ${Math.max(0.001, dur).toFixed(3)}s cubic-bezier(${(fn || PEN.ease).join(',')}) ${(delay || 0).toFixed(3)}s both`;
const lineD = l => 'M' + l.map(p => fmt(p[0]) + ' ' + fmt(p[1])).join('L');
function Painter(host, W, H, options) {
  options = options || {};
  const doc = host ? (host.ownerDocument || GLOBAL.document) : null;
  const prefix = 'md' + (++DRAWINGS);
  const surface = options.surface || 'none';
  const el = (tag, attrs, parent) => {
    const e = doc.createElementNS(SVGNS, tag);
    for (const k in attrs) if (attrs[k] != null) e.setAttribute(k, String(attrs[k]));
    if (parent) parent.appendChild(e);
    return e;
  };
  let svg = null, layers = {}, units = new Map();
  if (doc) {
    svg = el('svg', { viewBox: `0 0 ${W} ${H}`, width: options.width || W * 2, 'data-mate': prefix });
    const defs = el('defs', { 'data-layer': 'defs' }, svg);
    const wash = el('filter', { id: prefix + '-wash', x: '-5%', y: '-5%', width: '110%', height: '110%' }, defs);
    el('feTurbulence', { type: 'fractalNoise', baseFrequency: 0.035, numOctaves: 2, seed: 3, result: 'n' }, wash);
    el('feDisplacementMap', { in: 'SourceGraphic', in2: 'n', scale: 5 }, wash);
    const grain = el('filter', { id: prefix + '-grain' }, defs);
    el('feTurbulence', { type: 'fractalNoise', baseFrequency: 0.9, numOctaves: 1, result: 'g' }, grain);
    el('feComposite', { in: 'SourceGraphic', in2: 'g', operator: 'in' }, grain);
    layers.defs = defs;
    for (const id of ['under', 'main', 'hl', 'words']) layers[id] = el('g', { id: prefix + '-' + id, 'data-layer': id }, svg);
    el('g', { id: prefix + '-measure', visibility: 'hidden' }, svg);
    if (surface === 'card') svg.style.background = '#FBF8F1';
    host.appendChild(svg);
  }
  const tone = (c, fb) => colorOf(c, fb);
  function stroke(g, lines, m, t, i, screen) {
    const w = penOf(m), col = tone(m.tone, screen ? inkHex() : TONES.ink);
    const even = screen || m.brush === 'marker' || m.taper === false;
    const d = lines.map(l => even ? evenOutline(l, w / 2) : outline(l, w)).filter(Boolean).join('');
    if (!d) return;
    const id = `${prefix}-k${i}-${g.__n = (g.__n || 0) + 1}`;
    const mask = el('mask', { id, maskUnits: 'userSpaceOnUse', x: -W, y: -H, width: 3 * W, height: 3 * H }, g);
    const pen = el('path', { d: lines.map(lineD).join(''), fill: 'none', stroke: '#FFFFFF', 'stroke-width': w + 8, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', pathLength: 1, 'stroke-dasharray': '1 2', 'stroke-dashoffset': 0 }, mask);
    if (t.anim) pen.style.animation = animText('pen', t.dur, t.delay);
    if (screen && PEN.halo) el('path', { d: lines.map(lineD).join(''), fill: 'none', stroke: col, 'stroke-opacity': 0.22, 'stroke-width': w + PEN.halo * 2, 'stroke-linecap': 'round', 'stroke-linejoin': 'round', mask: `url(#${id})` }, g);
    const p = el('path', { d, fill: col, mask: `url(#${id})` }, g);
    if (m.alpha != null) p.setAttribute('opacity', m.alpha);
    if (m.brush === 'pencil') p.setAttribute('filter', `url(#${prefix}-grain)`);
  }
  function fillShape(g, d, m, t, area) {
    if (!m.fill || m.fill === false) return;
    const col = tone(m.fill === true ? m.tone : m.fill, TONES.sky);
    const f = el('path', { d, fill: col, 'fill-opacity': m.fillAlpha != null ? m.fillAlpha : (m.outline === false ? 0.5 : 0.3) }, g);
    if (area < PEN.washMax && m.outline !== false) f.setAttribute('filter', `url(#${prefix}-wash)`);
    if (t.anim) f.style.animation = animText('fadein', Math.max(0.3, t.dur * 0.8), t.delay + t.dur * 0.25);
  }
  const hand = (pts, m, seed) => handSegments(pts, { seed, wobble: m.wobble, bow: m.bow });
  function build(m, i, t) {
    if (!doc) return null;
    const g = el('g', { 'data-k': i });
    const seed = m.id || ('m' + i), screen = pointsAtScreen(m) && surface === 'none';
    const outlineOn = m.outline !== false;
    const rot = (+m.rot || 0) * Math.PI / 180;
    const strokeLines = (lines) => {
      if (!outlineOn) return;
      if (m.dash) { const w = penOf(m), on = typeof m.dash === 'number' ? m.dash : w * 3 + 6, off = m.dashGap || w * 2 + 5; lines = lines.flatMap(l => dashes(l, on, off)); }
      stroke(g, lines, m, t, i, screen);
    };
    let layer = m.under ? 'under' : 'main';
    switch (m.do) {
      case 'line': case 'arrow': {
        let pts = dedupe(m.pts);
        if (m.do === 'arrow' && m.bend && pts.length === 2) { const a = pts[0], b = pts[1], k = m.bend === true ? 0.2 : +m.bend || 0.2, L = dist2(a, b); pts = catmull([a, [(a[0] + b[0]) / 2 - (b[1] - a[1]) / L * L * k, (a[1] + b[1]) / 2 + (b[0] - a[0]) / L * L * k], b], false); }
        else if (m.smooth) pts = catmull(pts, false);
        const base = m.wobble === 0 || m.smooth ? pts : hand(pts, m, seed);
        const lines = [base];
        if (m.do === 'arrow' && pts.length > 1) {
          const tip = pts[pts.length - 1], from = pts.length > 2 ? pts[pts.length - 2] : pts[0], L = dist2(from, tip) || 1;
          const hl = m.head || Math.max(10, penOf(m) * 4), sp = m.headAngle || 0.45, ang = Math.atan2(tip[1] - from[1], tip[0] - from[0]);
          lines.push([[tip[0] - hl * Math.cos(ang - sp), tip[1] - hl * Math.sin(ang - sp)], tip, [tip[0] - hl * Math.cos(ang + sp), tip[1] - hl * Math.sin(ang + sp)]]);
          if (m.label != null) {
            const mid = pts[Math.floor(pts.length / 2)] || tip, sz = m.labelSize || 16;
            const tx = el('text', { x: fmt(mid[0] + (m.labelDx || 0)), y: fmt(mid[1] - 8 + (m.labelDy || 0)), 'font-family': HAND, 'font-size': sz, 'text-anchor': 'middle', fill: tone(m.tone) }, g);
            tx.textContent = String(m.label);
          }
        }
        strokeLines(lines);
        break;
      }
      case 'poly': case 'rect': case 'circle': case 'ellipse': {
        let ring;
        if (m.do === 'poly') ring = dedupe(m.pts).concat(m.close === false ? [] : dedupe(m.pts).slice(0, 1));
        else if (m.do === 'rect') {
          const [x, y] = m.at, c = [x + m.w / 2, y + m.h / 2], cs = Math.cos(rot), sn = Math.sin(rot);
          ring = [[x, y], [x + m.w, y], [x + m.w, y + m.h], [x, y + m.h], [x, y]].map(p => [c[0] + (p[0] - c[0]) * cs - (p[1] - c[1]) * sn, c[1] + (p[0] - c[0]) * sn + (p[1] - c[1]) * cs]);
        } else ring = ellipsePts(m.at[0], m.at[1], m.do === 'circle' ? m.r : m.rx, m.do === 'circle' ? m.r : m.ry, rot, { seed, wobble: m.wobble });
        const b = boxOfPoints(ring) || [0, 0, 0, 0];
        fillShape(g, 'M' + ring.map(p => fmt(p[0]) + ' ' + fmt(p[1])).join('L') + 'Z', m, t, b[2] * b[3]);
        strokeLines([m.do === 'circle' || m.do === 'ellipse' || m.wobble === 0 ? ring : hand(ring, m, seed)]);
        if (!outlineOn && m.fill) layer = 'under';
        break;
      }
      case 'path': {
        const sh = Array.isArray(m.shift) ? m.shift : [0, 0];
        const lines = pathPolylines(m.d).map(l => l.map(p => [p[0] + sh[0], p[1] + sh[1]]));
        if (m.fill) { const b = boxOfPoints(lines.flat()) || [0, 0, 0, 0]; fillShape(g, lines.map(l => lineD(l) + 'Z').join(''), m, t, b[2] * b[3]); }
        strokeLines(lines);
        break;
      }
      case 'dot': {
        if (isSignal(m)) break;
        const c = el('circle', { cx: fmt(m.at[0]), cy: fmt(m.at[1]), r: fmt(m.r), fill: tone(m.fill && m.fill !== true ? m.fill : m.tone, screen ? inkHex() : TONES.ink) }, g);
        if (m.alpha != null) c.setAttribute('opacity', m.alpha);
        if (t.anim) c.style.animation = animText('pop', Math.max(0.2, t.dur), t.delay);
        break;
      }
      case 'text': {
        layer = 'words';
        const sz = m.size, lh = lineHeightOf(m), x = m.at[0], y = m.base != null ? m.base : m.at[1];
        let col = tone(m.tone, null);
        if (!col) {
          col = TONES.ink;
          if (surface === 'none' && typeof GLOBAL.__lumFor === 'function') { try { const b = textBox(m), l = GLOBAL.__lumFor(b[0], b[1], b[2], b[3]); if (typeof l === 'number' && l < 0.45) col = '#FFFFFF'; } catch (_) {} }
          else if (surface === 'sky') col = '#FFFFFF';
        }
        const a = { x: fmt(x), y: fmt(y), 'font-family': fontOf(m.style), 'font-size': fmt(sz), 'font-weight': m.weight || STYLES[m.style].weight, 'text-anchor': m.anchor || 'start', fill: col };
        if (m.style === 'caps') a['letter-spacing'] = fmt(sz * STYLES.caps.spacing);
        if (m.knockout !== false && surface !== 'none') Object.assign(a, { stroke: surface === 'card' ? '#FBF8F1' : '#FFFFFF', 'stroke-width': 4, 'stroke-linejoin': 'round', 'paint-order': 'stroke' });
        if (rot) a.transform = `rotate(${fmt(m.rot)} ${fmt(x)} ${fmt(y)})`;
        if (m.bg) { const b = textBox(m); el('rect', { x: fmt(b[0] - 6), y: fmt(b[1] - 3), width: fmt(b[2] + 12), height: fmt(b[3] + 6), rx: 6, fill: tone(m.bg, '#FFFFFF') }, g); }
        const tx = el('text', a, g);
        const lines = m.lines || [String(m.text)];
        if (lines.length === 1) tx.textContent = lines[0];
        else lines.forEach((l, k) => { const s = el('tspan', { x: fmt(x), dy: k ? fmt(lh) : 0 }, tx); s.textContent = l; });
        if (t.anim) tx.style.animation = animText('write', t.dur, t.delay);
        break;
      }
      case 'highlight': {
        layer = 'under';
        const r = el('rect', { x: fmt(m.at[0]), y: fmt(m.at[1]), width: fmt(m.w), height: fmt(m.h), rx: 3, fill: tone(m.tone || m.fill, TONES.butter), 'fill-opacity': m.alpha != null ? m.alpha : 0.45, 'data-pop': '' }, g);
        if (t.anim) r.style.animation = animText('swipe', t.dur, t.delay);
        break;
      }
      case 'image': {
        const a = { x: fmt(m.at[0]), y: fmt(m.at[1]), width: fmt(m.w), height: fmt(m.h) };
        const e = m.query ? el('photo', Object.assign(a, { 'data-query': m.query, 'data-radius': m.radius || 2, 'data-rotate': m.rot || null }), g) : el('rect', Object.assign(a, { fill: '#D9DCE2', rx: 2 }), g);
        if (t.anim) e.style.animation = animText('fadein', t.dur, t.delay);
        break;
      }
      case 'window': {
        layer = 'under';
        const e = el('window', { x: fmt(m.at[0]), y: fmt(m.at[1]), width: fmt(m.w), height: fmt(m.h), 'data-header': m.header || 28, 'data-title': m.title || '', 'data-board': m.board || 'plain',
          'data-bg': m.bg || null, 'data-tint': m.tint ? tone(m.tint) : inkHex(), 'data-tint-alpha': m.tintAlpha != null ? m.tintAlpha : null }, g);
        if (t.anim) e.style.animation = animText('fadein', t.dur, t.delay);
        break;
      }
      case 'molecule': {
        const e = el('rect', { x: fmt(m.at[0]), y: fmt(m.at[1]), width: fmt(m.w), height: fmt(m.h), fill: 'none', stroke: TONES.grey, 'stroke-dasharray': '4 4' }, g);
        if (t.anim) e.style.animation = animText('fadein', t.dur, t.delay);
        break;
      }
      case 'stage3d': {
        const e = el('scene3d', { id: m.id, x: fmt(m.at[0]), y: fmt(m.at[1]), width: fmt(m.w), height: fmt(m.h), 'data-ink': m.ink, 'data-camera': JSON.stringify(m.camera || {}),
          'data-card': m.card ? m.card.map(fmt).join(' ') : null, 'data-canvas': `${W} ${H}`, 'data-look': m.look || null }, g);
        if (t.anim) e.style.animation = animText('fadein', t.dur, t.delay);
        break;
      }
      case 'part3d': case 'label3d': case 'motion3d': case 'camera3d': case 'tick3d': {
        const a = { 'data-stage': m.stage };
        if (m.do === 'part3d') a['data-part'] = JSON.stringify({ id: m.id, kind: m.kind, params: m.params, at: m.pos, rotate: m.rotate3, scale: m.scale3, material: m.material, parent: m.parent, three: true, recipe: m.recipe, name: m.name });
        else if (m.do === 'label3d') Object.assign(a, { 'data-label': JSON.stringify({ id: m.id, point: m.point, follow: m.follow, text: m.text, side: m.side }), fill: tone(m.tone), 'font-family': HAND, 'font-size': m.size });
        else if (m.do === 'tick3d') a['data-tick'] = m.id;
        else a['data-op'] = JSON.stringify(m.op);
        const e = el(m.do, a, g);
        e.style.animation = animText('set', t.anim ? t.dur : 0.001, t.anim ? t.delay : 0);
        break;
      }
      default: break;
    }
    return { g, layer };
  }
  function place(i, m, t, xf) {
    if (!doc) return;
    const b = build(m, i, t);
    if (xf && (xf[0] !== 1 || xf[1] || xf[2])) b.g.setAttribute('transform', `matrix(${fmt3(xf[0])} 0 0 ${fmt3(xf[0])} ${fmt(xf[1])} ${fmt(xf[2])})`);
    const old = units.get(i);
    if (old && old.g.parentNode) {
      while (old.g.firstChild) old.g.firstChild.remove();
      while (b.g.firstChild) old.g.appendChild(b.g.firstChild);
      if (b.g.getAttribute('transform')) old.g.setAttribute('transform', b.g.getAttribute('transform'));
      return;
    }
    const layer = layers[b.layer];
    let before = null;
    for (const [k, u] of units) if (k > i && u.layer === b.layer && u.g.parentNode === layer && (!before || k < before.k)) before = { k, g: u.g };
    if (before) layer.insertBefore(b.g, before.g); else layer.appendChild(b.g);
    units.set(i, { g: b.g, layer: b.layer });
  }
  return {
    svg, prefix, units, el, layers, place,
    unit: i => (units.get(i) || {}).g || null,
    remove(i) { const u = units.get(i); if (u) { u.g.remove(); units.delete(i); } },
    clear() { for (const i of [...units.keys()]) this.remove(i); },
    destroy() { if (svg) svg.remove(); units.clear(); },
  };
}
const fmt3 = v => { const r = Math.round(v * 1000) / 1000; return String(r === 0 ? 0 : r); };
const xfText = xf => `matrix(${fmt3(xf[0])} 0 0 ${fmt3(xf[0])} ${fmt(xf[1])} ${fmt(xf[2])})`;

// ---------------------------------------------------------------- sounds
function soundFor(m, t, onCard) {
  const ev = [], add = (id, at) => ev.push({ id, at: +at.toFixed(3), end: +(at + 0.3).toFixed(3) });
  let texture = null;
  if (m.do === 'edit') {
    const op = m.op && m.op.op;
    if (op === 'erase') texture = 'eraser';
    if (op === 'move' || op === 'moveTo' || op === 'scale') add('slide', 0);
    if (op === 'startOver') add('page-clear', 0);
    if (op === 'highlight') add('highlighter', 0);
  } else if (m.do === 'text') texture = m.pill ? null : 'writing';
  else if (['line', 'arrow', 'poly', 'rect', 'circle', 'ellipse', 'path'].includes(m.do) && m.outline !== false) texture = onCard ? 'pencil' : 'felt';
  if (m.snd) add(String(m.snd), 0);
  if (m.role === 'type') add('type-keys', 0);
  if (m.role === 'copy') add('copy-tick', 0);
  if (m.role === 'target' || m.role === 'hover') add('target-ping', 0);
  if (m.role === 'sfx' && m.payload) add(String(m.payload), 0);
  if (m.do === 'part3d') add('build-3d', 0);
  if (m.do === 'highlight') add('highlighter', 0);
  if (m.do === 'arrow') add('pen-flick', Math.max(0, t.dur - 0.1));
  if (!texture && !ev.length) return null;
  return { texture, events: ev, delay: +Math.max(0, t.delay).toFixed(3), dur: +t.dur.toFixed(3) };
}

// ---------------------------------------------------------------- clocks
function defaultClock() {
  const perf = typeof performance !== 'undefined' && performance && performance.now ? performance : null;
  return {
    now: () => (perf ? perf.now() : Date.now()) / 1000,
    set: (fn, s) => setTimeout(fn, Math.max(0, s) * 1000),
    clear: id => clearTimeout(id),
  };
}

// ---------------------------------------------------------------- pacing to speech
const PACE = { lead: 0.06, tail: 0.3, minPace: 0.35, maxSlow: 1, rushPace: 0.15, maxSpread: 6, wps: 2.6 };
function Pacer(options) {
  const o = Object.assign({}, PACE, options || {});
  const lines = [];
  let lastStart = -Infinity, rushed = false;
  const line = k => lines[k] || (lines[k] = { k, text: '', arrive: null, start: null, len: null, cursor: 0, closed: false });
  return {
    lines, line,
    addLine(k, text, now) { const L = line(k); L.text = text; L.arrive = now; if (L.len == null) L.estimate = 0.4 + String(text).split(/\s+/).filter(Boolean).length / o.wps; return L; },
    start(k, now) { const L = line(k); if (L.start == null) { L.start = now; L.cursor = now + o.lead; } return L; },
    length(k, s) { if (Number.isFinite(s) && s >= 0) line(k).len = s; },
    started: k => !!(lines[k] && lines[k].start != null),
    // When a mark of line k (or k < 0: no line) with natural timing nat may start, and how long it takes.
    place(k, nat, now) {
      const L = k >= 0 ? line(k) : null;
      let start = Math.max(now, L ? L.cursor : now, nat.adv === 0 ? lastStart : lastStart);
      if (nat.adv === 0 && Number.isFinite(lastStart)) start = Math.max(now, lastStart);
      let f = 1;
      if (rushed) f = o.rushPace;
      else if (L) { const end = L.start + (L.len != null ? L.len : L.estimate || 2); const behind = start - end; if (behind > 0) f = Math.max(o.minPace, 1 - behind / 3); }
      if (rushed && L && start > now + 0.5) start = now + 0.05;
      const dur = nat.dur * Math.max(f, 0.4), adv = nat.adv * f;
      if (L) L.cursor = start + adv;
      lastStart = start;
      return { start, dur };
    },
    rush() { rushed = true; },
    get rushed() { return rushed; },
    reopen() { rushed = false; },
  };
}

// ---------------------------------------------------------------- a live drawing (stream + renderer + editor)
function live(spec, host, options) {
  spec = spec || {}; options = options || {};
  const W = +spec.w || 800, H = +spec.h || 600;
  const clock = options.clock || defaultClock();
  const paced = options.pace !== 'none' && options.pace !== false;
  const painter = Painter(host, W, H, { surface: spec.surface || options.surface || 'none', width: options.width });
  const layout = options.layout === false ? null : Layout({ w: W, h: H });
  const prefix = String(options.prefix || '');
  const sessOpts = { budgetMs: options.timeLimit || 1500, codeStart: prefix.length };
  let session = Session(W, H, sessOpts);
  let marks = [], info = [], model = EditModel(marks), pacer = Pacer(options);
  let next = 0, doneFeeding = false, turn = 0, turnCode = '', keptCode = '', fullText = '', timer = null, paused = false, stopped = false;
  let warnings = [], errors = [], lineCount = 0, staleFrom = Infinity;
  const screen = new Map(), cardXf = new Map(), released = new Set(), drawnLines = new Set();
  const log = { marks: [], lines: pacer.lines, paced, mode: 'inc' };
  const now = () => clock.now();
  const S = i => model.state(i);
  const motion = (begin, dur, items, fn) => {
    const f = GLOBAL.__mateMotion;
    if (typeof f === 'function') { f({ begin, dur, fn: fn || PEN.ease, items }); return; }
    for (const it of items) {
      if (!it.el) continue;
      if (it.key === 'opacity') it.el.style.opacity = String(it.to);
      else if (it.key === 'transform') it.el.setAttribute('transform', xfText(it.to));
    }
  };
  function owner(i) {
    const m = marks[i], says = session.says;
    let last = -1;
    for (let k = 0; k < says.length && says[k].at <= i; k++) last = k;
    const same = s => s && s.step === m.step && (s.turn || 0) === (m.turn || 0);
    if (last >= 0 && same(says[last])) return last;
    for (let k = last + 1; k < says.length; k++) if (same(says[k])) return k;
    const later = marks.slice(i + 1).some(o => o.step !== m.step || (o.turn || 0) !== (m.turn || 0)) || says.slice(last + 1).some(s => !same(s));
    if (later || doneFeeding) return last >= 0 ? last : (says.length ? 0 : (doneFeeding ? -1 : null));
    return null;
  }
  const effXf = i => { const xf = S(i).xf, s = screen.get(i), c = cardXf.get(i); let r = [xf[0], xf[1] + (s ? s.dx : 0), xf[2] + (s ? s.dy : 0)]; if (c) r = [c[0] * r[0], c[0] * r[1] + c[1], c[0] * r[2] + c[2]]; return r; };
  const boxNow = i => xfBox(markBox(marks[i]), effXf(i));
  const cardBoxes = () => marks.map((m, i) => (!S(i).gone && (m.do === 'window' || m.role === 'paper' || m.do === 'stage3d' || m.role === 'photo') ? boxNow(i) : null)).filter(Boolean);
  const onCard = (m, i) => isCardMark(m) || onCardTest(cardBoxes())(boxNow(i));
  function paint(i, start, dur) {
    const m = marks[i], t = { anim: true, delay: start - now(), dur };
    info[i] = Object.assign(info[i] || {}, { start, end: start + dur, dur });
    if (m.do !== 'edit') painter.place(i, m, t, S(i).xf);
    if (pointsAtScreen(m) && i >= staleFrom && painter.unit(i)) { painter.unit(i).style.opacity = '0'; screen.set(i, { dx: 0, dy: 0, hidden: true }); }
    const snd = soundFor(m, t, onCard(m, i));
    if (snd && options.onSound) options.onSound(i, JSON.stringify(snd));
    if (m.do === 'edit') { const run = () => runEdit(i); if (t.delay > 0.005) clock.set(run, t.delay); else run(); }
    if (m.do === 'molecule') errors.push('molecule() needs a structure renderer, which is not available here.');
  }
  function pump() {
    if (paused || stopped) return;
    const t = now();
    while (next < marks.length) {
      const k = owner(next);
      if (k == null) break;
      if (paced && k >= 0 && !pacer.started(k) && !pacer.rushed) break;
      const m = marks[next], nat = natural(m), pl = paced ? pacer.place(k, nat, t) : { start: t, dur: nat.dur };
      info[next] = { line: k };
      log.marks.push({ i: next, arrive: t, do: m.do, step: m.step, dur: pl.dur, adv: nat.adv, rt: pl.start, line: k });
      paint(next, pl.start, pl.dur);
      next++;
    }
    arm();
  }
  function arm() {
    if (timer != null) { clock.clear(timer); timer = null; }
    let soon = Infinity;
    for (let i = 0; i < next; i++) if (info[i] && !info[i].done) soon = Math.min(soon, info[i].end);
    if (soon < Infinity) timer = clock.set(() => { timer = null; settle(); }, Math.max(0, soon - now()) + 0.001);
  }
  function settle() {
    const t = now();
    for (let i = 0; i < next; i++) {
      const f = info[i];
      if (f && !f.done && f.end <= t + 1e-6) { f.done = true; if (options.onDraw) options.onDraw(marks[i], i, t); }
    }
    const byLine = new Map();
    for (let i = 0; i < next; i++) { const k = info[i] && info[i].line; if (k == null || k < 0) continue; if (!byLine.has(k)) byLine.set(k, []); byLine.get(k).push(i); }
    for (const [k, idx] of byLine) {
      if (!idx.every(i => info[i].done)) continue;
      if (!drawnLines.has(k)) { drawnLines.add(k); if (options.onLineDrawn) options.onLineDrawn(k); }
      for (const i of idx) if (marks[i].role === 'button' && !released.has(i)) { released.add(i); if (options.onButton) options.onButton(i, 0); }
    }
    for (let i = 0; i < next; i++) if (marks[i].role === 'button' && !released.has(i) && info[i].done && (info[i].line == null || info[i].line < 0)) { released.add(i); if (options.onButton) options.onButton(i, 0); }
    if (isFinished() && options.onDone && !log.doneSent) { log.doneSent = true; options.onDone(report()); }
    arm();
  }
  function partsMap() { const o = {}; for (const p of describe({ code: fullText, stmts: session.stmts, marks, from: prefix.length })) o[p.id] = p.marks; return o; }
  function runEdit(i) {
    const m = marks[i];
    const needParts = JSON.stringify(m.op && m.op.id || '').match(/\bp\d+\b/);
    const before = marks.map((_, j) => S(j).xf.slice());
    const r = model.apply(i, needParts ? partsMap() : null);
    if (!r || !r.ok) return;
    const t0 = now(), kind = r.op;
    if (kind === 'erase' || kind === 'startOver') {
      motion(t0, kind === 'startOver' ? 0.25 : 0.45, r.touched.map(j => ({ key: 'opacity', from: 1, to: 0, el: painter.unit(j) })).filter(x => x.el));
    } else if (kind === 'recolor' || kind === 'restyle') {
      for (const j of r.touched) if (painter.unit(j)) painter.place(j, marks[j], { anim: false, delay: 0, dur: 0 }, effXf(j));
    } else if (kind === 'move' || kind === 'moveTo' || kind === 'scale') {
      motion(t0, 0.6, r.touched.map(j => ({ key: 'transform', from: before[j], to: effXf(j), el: painter.unit(j) })).filter(x => x.el));
    } else if (kind === 'highlight') {
      const b = unionBox(r.touched.map(boxNow));
      if (b && painter.svg) {
        const g = painter.el('g', { 'data-k': 'h' + i });
        const rc = painter.el('rect', { x: fmt(b[0] - 4), y: fmt(b[1] - 2), width: fmt(b[2] + 8), height: fmt(b[3] + 4), rx: 4, fill: colorOf(m.op.color, TONES.coral), 'fill-opacity': 0.3, 'data-pop': '' }, g);
        rc.style.animation = animText('swipe', 0.4, 0);
        painter.layers.hl.appendChild(g);
      }
    }
  }
  function update(all, done) {
    if (stopped) return null;
    turnCode = String(all == null ? '' : all);
    fullText = prefix + keptCode + turnCode;
    const r = session.update(fullText, !!done);
    doneFeeding = !!done;
    const t = now();
    for (const s of r.says) { const k = lineCount++; pacer.addLine(k, s.text, t); if (options.onSay) options.onSay(Object.assign({ k }, s)); }
    for (const m of r.marks) {
      const i = marks.length;
      marks.push(m);
      if (layout && m.do !== 'edit') layout.check(m, i);
    }
    if (layout) warnings.push(...layout.take());
    warnings.push(...r.warnings);
    if (r.error) errors.push(r.error);
    pump();
    if (done) settle();
    return r;
  }
  function isFinished() { return doneFeeding && next >= marks.length && info.slice(0, next).every(f => f && f.done); }
  function report() {
    const words = [];
    const own = [];
    marks.forEach((m, i) => {
      if (S(i).gone || m.do === 'edit' || IS3D.has(m.do)) return;
      const b = boxNow(i);
      if (b && (b[0] < -4 || b[1] < -4 || b[0] + b[2] > W + 4 || b[1] + b[3] > H + 4)) own.push(`A ${m.do} at [${Math.round(b[0])},${Math.round(b[1])}] runs off the card.`);
      if (m.do === 'text') words.push([m, b]);
    });
    let overlaps = 0;
    for (let a = 0; a < words.length; a++) for (let b = a + 1; b < words.length; b++) if (overlapArea(words[a][1], words[b][1]) > 4) { overlaps++; own.push(`The words "${String(words[a][0].text).slice(0, 30)}" and "${String(words[b][0].text).slice(0, 30)}" overlap.`); }
    const c = layout ? layout.counts : {};
    const end = info.reduce((mx, f) => Math.max(mx, f && f.end || 0), 0), first = info.find(f => f && f.start != null);
    return { marks: marks.length, errors: [...new Set(errors)], warnings: tidyWarnings(warnings.concat(own)).slice(0, 12), engine: VERSION, overlaps, duration: first ? +(end - first.start).toFixed(3) : 0,
      shapeOverlaps: c.covered || 0, nudged: c.nudged || 0, covered: c.covered || 0, moved: c.moved || 0, sandboxed: false, mode: session.mode };
  }
  // ---- turns
  function continueTurn() {
    const t = now();
    const startedCount = (() => { let n = 0; while (n < next && info[n] && info[n].start <= t + 0.02) n++; return n; })();
    const stmts = session.stmts, failed = session.errorInfo;
    let j = -1;
    for (let q = 0; q < stmts.length; q++) { if (stmts[q].n1 > startedCount) break; if (failed && q === stmts.length - 1) break; j = q; }
    const keep = j >= 0 ? stmts[j].n1 : 0, cutAt = j >= 0 ? stmts[j].e : 0;
    const keptText = fullText.slice(prefix.length, Math.max(prefix.length, cutAt));
    for (let i = keep; i < marks.length; i++) painter.remove(i);
    marks.length = keep; info.length = keep; next = Math.min(next, keep);
    model.forget(keep); if (layout) { layout.forget(keep); layout.take(); }
    turn++;
    keptCode = keptText + `\n__turn(${turn}, ${keep});\n`;
    sessOpts.codeStart = prefix.length + keptCode.length;
    session = Session(W, H, sessOpts);
    const r = session.update(prefix + keptText, true);
    sessOpts.codeStart = prefix.length + keptCode.length;
    lineCount = r.says.length;
    pacer.lines.length = lineCount;
    for (let k = 0; k < lineCount; k++) { const L = pacer.line(k); if (L.start == null) L.start = t; L.cursor = Math.min(L.cursor, t); }
    pacer.reopen();
    doneFeeding = false; turnCode = ''; fullText = prefix + keptCode; warnings = []; errors = [];
    log.doneSent = false;
    return { kept: keep, keep, turn, firstLine: lineCount, visible: keep, start: t, code: keptCode };
  }
  // ---- screen marks and cards
  const isScreen = i => !S(i).gone && pointsAtScreen(marks[i]) && !onCardTest(cardBoxes())(boxNow(i));
  function setXf(i) { const u = painter.unit(i); if (u) u.setAttribute('transform', xfText(effXf(i))); }
  function dropIdx(list) { for (const i of list) { S(i).gone = true; painter.remove(i); } }
  const api = {
    get marks() { return marks; }, get code() { return keptCode + turnCode; }, get lines() { return pacer.lines; }, log, layout,
    get finished() { return isFinished(); }, get paused() { return paused; }, get rushed() { return pacer.rushed; }, sandboxed: false,
    get runMode() { return session.mode; }, get count() { return marks.length; }, get turn() { return turn; }, get says() { return session.says; },
    painter, now, update, report, continueTurn, isFinished, info, owner: i => (info[i] && info[i].line != null ? info[i].line : owner(i)),
    get stmts() { return session.stmts; }, get error() { return session.errorInfo; },
    live3d: () => session.live3d,
    lineStart(k) { pacer.start(k, now()); pump(); return true; },
    lineEnd(k, s) { pacer.length(k, s); return true; },
    spoken() {},
    finishNow() { doneFeeding = true; pacer.rush(); for (let k = 0; k < lineCount; k++) pacer.start(k, now()); pump(); settle(); },
    stop() { stopped = true; if (timer != null) clock.clear(timer); },
    pause() { paused = true; }, resume() { paused = false; pump(); },
    isReleased: i => released.has(i),
    startsIn: i => (info[i] ? info[i].start - now() : null),
    drawnBox: i => (marks[i] && !S(i).gone ? boxNow(i) : null),
    gone: i => S(i).gone,
    visibleCount: () => marks.filter((m, i) => !S(i).gone && info[i] && info[i].start <= now()).length,
    inkCount: () => marks.filter((m, i) => !S(i).gone && m.do !== 'edit' && !isSignal(m)).length,
    state(o) {
      o = o || {};
      const drawn = (() => { let n = 0; while (n < next && info[n] && info[n].start <= now() + 0.02) n++; return n; })();
      return stateText({ W, H, from: prefix.length, code: fullText, stmts: session.stmts, marks, says: session.says, model, drawn, drawnOnly: o.drawnOnly !== false, maxChars: o.maxChars || 12000,
        gone: i => S(i).gone, boxOf: boxNow, status: o.status || (isFinished() ? 'Status: finished; everything is on screen.' : 'Status: still being drawn.') });
    },
    parts: () => describe({ code: fullText, stmts: session.stmts, marks, from: prefix.length }),
    screenMarks(withOpacity) {
      const out = [];
      for (let i = 0; i < next; i++) {
        if (!isScreen(i) || !painter.unit(i) && painter.svg) continue;
        const b = boxNow(i), s = screen.get(i) || { dx: 0, dy: 0 }, b0 = markBox(marks[i]);
        const e = { id: 's' + i, anchor: [Math.round(b0[0] + b0[2] / 2), Math.round(b0[1] + b0[3] / 2)], box: b.map(v => Math.round(v * 10) / 10) };
        if (withOpacity) e.opacity = s.hidden ? 0 : (s.opacity != null ? s.opacity : 1);
        out.push(e);
      }
      return out;
    },
    hideUnvalidatedScreenMarks() {
      let n = 0;
      for (let i = Math.max(0, staleFrom); i < next; i++) {
        if (!isScreen(i)) continue;
        const s = screen.get(i) || { dx: 0, dy: 0 };
        if (s.validated || s.hidden) continue;
        s.hidden = true; screen.set(i, s); const u = painter.unit(i); if (u) u.style.opacity = '0'; n++;
      }
      return n;
    },
    scrollScreenMarks(updates) {
      let n = 0;
      for (const u of Array.isArray(updates) ? updates : []) {
        const i = +String(u && u.id || '').replace(/^s/, '');
        if (!Number.isInteger(i) || !marks[i] || !isScreen(i)) continue;
        const s = screen.get(i) || { dx: 0, dy: 0 };
        s.validated = true;
        if (u.drop) { screen.delete(i); dropIdx([i]); n++; continue; }
        if (Number.isFinite(u.dx)) s.dx += u.dx;
        if (Number.isFinite(u.dy)) s.dy += u.dy;
        screen.set(i, s);
        if (u.dx || u.dy) setXf(i);
        const el = painter.unit(i);
        if (Number.isFinite(u.opacity)) { s.opacity = u.opacity; s.hidden = u.opacity <= 0; if (el) el.style.opacity = String(u.opacity); }
        else if (s.hidden && u.opacity == null && (u.dx != null || u.dy != null)) { /* a hidden mark stays hidden until shown */ }
        n++;
      }
      return n;
    },
    dropPointing() {
      const list = [];
      for (let i = 0; i < marks.length; i++) if (isScreen(i)) list.push(i);
      dropIdx(list);
      staleFrom = marks.length;
      return { dropped: list.length, left: marks.filter((m, i) => !S(i).gone && m.do !== 'edit').length };
    },
    keepNotesOnly() {
      const cards = cardBoxes(), test = onCardTest(cards), list = [];
      for (let i = 0; i < marks.length; i++) if (!S(i).gone && marks[i].do !== 'edit' && !isCardMark(marks[i]) && !test(boxNow(i))) list.push(i);
      dropIdx(list);
      return { kept: marks.filter((m, i) => !S(i).gone && m.do !== 'edit').length, dropped: list.length };
    },
    cardsNow() {
      const roots = [];
      marks.forEach((m, i) => { if (!S(i).gone && (m.do === 'window' || m.role === 'paper' || m.do === 'stage3d' || m.role === 'photo') && !roots.some(r => r.i < i && overlapArea(r.box, boxNow(i)) >= (boxNow(i)[2] * boxNow(i)[3]) * 0.9)) roots.push({ i, box: boxNow(i) }); });
      const owned = new Set();
      return roots.map(r => {
        const ms = [];
        marks.forEach((m, i) => {
          if (S(i).gone || m.do === 'edit' || owned.has(i) || i >= next) return;
          const b = boxNow(i);
          if (i === r.i || (b && b[0] >= r.box[0] - 4 && b[1] >= r.box[1] - 4 && b[0] + b[2] <= r.box[0] + r.box[2] + 4 && b[1] + b[3] <= r.box[1] + r.box[3] + 4) || (IS3D.has(m.do) && m.stage === marks[r.i].id)) { ms.push(i); owned.add(i); }
        });
        const m = marks[r.i], z = cardXf.get(r.i);
        return { box: r.box.map(v => Math.round(v * 10) / 10), marks: ms, units: ms.length, window: m.do === 'window' ? { mark: r.i, box: r.box.map(v => Math.round(v * 10) / 10), header: m.header || 28, scale: z ? z[0] : 1, zoomed: !!z && z[0] !== 1, title: m.title || '', has3D: marks.some((o, j) => o.do === 'stage3d' && !S(j).gone && ms.includes(j)) } : null };
      });
    },
    dropMarks(list) { const l = (list || []).filter(i => marks[i] && !S(i).gone); dropIdx(l); return { closed: l.length, left: marks.filter((m, i) => !S(i).gone && m.do !== 'edit').length }; },
    moveMarks(list, dx, dy) { for (const i of list || []) { if (!marks[i]) continue; const c = cardXf.get(i) || [1, 0, 0]; cardXf.set(i, [c[0], c[1] + (+dx || 0), c[2] + (+dy || 0)]); setXf(i); } return true; },
    zoomMarks(list, to) {
      for (const i of list || []) {
        if (!marks[i]) continue;
        const from = effXf(i);
        if (Array.isArray(to) && to.length === 3 && to.every(Number.isFinite)) cardXf.set(i, to.slice()); else cardXf.delete(i);
        const u = painter.unit(i);
        if (u) motion(now(), 0.35, [{ key: 'transform', from, to: effXf(i), el: u }]);
      }
      return true;
    },
    tick3d(stage, ticks, dt) {
      const L = session.live3d;
      if (!L || !Array.isArray(ticks) || !ticks.length) return null;
      L.inTick = true; GLOBAL.__mateInTick3d = true;
      try {
        for (const [id, sec] of ticks) {
          const fn = L.ticks[id];
          if (typeof fn !== 'function' || String(id).indexOf(stage) !== 0) continue;
          const t0 = nowMs();
          try { fn(+sec || 0, +dt || 0); } catch (e) { delete L.ticks[id]; continue; }
          if (nowMs() - t0 > 4) { L.slow = L.slow || {}; if ((L.slow[id] = (L.slow[id] || 0) + 1) >= 5) delete L.ticks[id]; }
        }
      } finally { L.inTick = false; GLOBAL.__mateInTick3d = false; }
      const ids = Object.keys(L.anim).filter(id => id.indexOf(stage + 'p') === 0);
      if (!ids.length) return null;
      const out = new Float32Array(ids.length * 14);
      ids.forEach((id, q) => {
        const a = L.anim[id], o = q * 14;
        out[o] = +id.slice(stage.length + 1);
        let fl = 0;
        if (a.pos) { fl |= 1; out[o + 2] = a.pos[0]; out[o + 3] = a.pos[1]; out[o + 4] = a.pos[2]; }
        if (a.rot) { fl |= 2; out[o + 5] = a.rot[0]; out[o + 6] = a.rot[1]; out[o + 7] = a.rot[2]; }
        if (a.scale != null) { fl |= 4; out[o + 8] = a.scale; }
        if (a.show != null) { fl |= 8; out[o + 9] = a.show ? 1 : 0; }
        if (a.glow != null) { fl |= 16; out[o + 10] = a.glow; }
        if (a.color) { fl |= 32; const c = hexRgb(a.color); out[o + 11] = c[0] / 255; out[o + 12] = c[1] / 255; out[o + 13] = c[2] / 255; }
        out[o + 1] = fl;
        L.parts[id] && Object.assign(L.parts[id].state, a);
      });
      L.anim = {};
      return out;
    },
    clear() { api.stop(); painter.destroy(); },
  };
  return api;
}
// The stream without a surface (marks, pacing, callbacks only).
function Stream(spec, options) { return live(spec, null, options); }
// Draws a whole program at once: each step gets a short budget.
function render(spec, hostEl, options) {
  spec = spec || {}; options = options || {};
  const budget = spec.stepBudget || 1.2;
  const clock = spec.clock || options.clock || defaultClock();
  const d = live(spec, hostEl, Object.assign({}, options, { pace: 'speech', clock, prefix: options.prefix || '', layout: spec.layout !== false && options.layout !== false }));
  let code = spec.code;
  if (code == null && Array.isArray(spec.marks)) code = '';
  d.update(String(code || ''), true);
  // every line starts after the previous line's budget
  const steps = d.lines.length;
  let t = clock.now();
  for (let k = 0; k < steps; k++) { d.lineEnd(k, budget); d.lineStart(k); }
  d.finishNow();
  const rep = d.report();
  rep.duration = Math.max(rep.duration, steps * budget * 0.25);
  if (hostEl && hostEl.dataset) { try { hostEl.dataset.report = JSON.stringify(rep); } catch (_) {} }
  if (options.handle && typeof options.handle === 'object') Object.assign(options.handle, { state: d.state, parts: d.parts, marks: d.marks });
  return rep;
}

// ---------------------------------------------------------------- the global
GLOBAL.MateDraw = {
  version: VERSION, TONES, REAL_TONES, EDIT_BASE, LIMIT,
  runCode, Session, statementEnds, statementScanner, attribute, exec,
  Stream, Pacer, Layout, layoutMarks, render, live, setPen, natural,
  describe, stateText, markBox, recolorMark, restyleMark, pointsAtScreen, isCardMark, onCardTest, isSignal,
  geometry, toneHex, deeper, textWidth, textBox, transform, ACTION_ROLES, FUNCTION_ROLES,
};
})(typeof window !== 'undefined' ? window : globalThis);
