// mate-draw-pieces.js: heyMate's drawing pieces. The app prepends this text to every program (then a newline). It is
// one statement that defines exactly the public piece names; everything else lives inside its closure, built on the
// engine's frozen __api, so a program's own names can never change how the pieces behave.
const { INK, button, check, cheer, clipping, connect, copyText, cross, dreamMedal, fadeAway, frame, handOff, hover, ink, inkCircle,
  jobTicket, label, legend, lessonTitle, nextQuestions, num, onScreen, openPage, paper, photo, plan, point, receipt, ring, scroll, sfx,
  showNotch, source, sources, spotlight, sticky, strike, tag, target, task, tie, tourJob, trace, tuckJobs, typeText, underline,
  waitForUser, write } = (function (A, G) {
  const flag = k => { try { return G[k] === true; } catch (_) { return false; } };
  const fnOf = k => { try { return typeof G[k] === 'function' ? G[k] : null; } catch (_) { return null; } };
  const hexOk = c => typeof c === 'string' && /^#[0-9a-f]{6}$/i.test(c.trim());
  const INK_ = (() => { try { return hexOk(G.__mateInk) ? G.__mateInk.trim().toUpperCase() : '#3380FF'; } catch (_) { return '#3380FF'; } })();
  const U = (() => { try { const u = +G.__canvasUnitPoints; return u > 0 && Number.isFinite(u) ? u : 1; } catch (_) { return 1; } })();
  const S = v => v / U;                                   // a size in screen points, in canvas units
  const HOST = { pointers: flag('__hostDrawsPointers'), buttons: flag('__hostDrawsButtons'), windows: flag('__hostDrawsWindows'), marquee: flag('__hostDrawsMarquee') };
  // Companion colours for the four cursor inks; any other ink derives its own.
  const COMPANIONS = {
    '#3380FF': { gel: '#DCE9FF', rim: '#9DBFFF', paper: '#F7F9FE', wash: '#E8F0FF' },
    '#FF4C4C': { gel: '#FFE0DE', rim: '#FFAAA5', paper: '#FEF8F7', wash: '#FFECEA' },
    '#D4A017': { gel: '#FBEFC9', rim: '#E9CC78', paper: '#FEFBF2', wash: '#FAF1D8' },
    '#26C281': { gel: '#D9F5E8', rim: '#92DDB9', paper: '#F5FCF8', wash: '#E3F7EE' },
  };
  const mix = (hex, k) => { const n = parseInt(hex.slice(1), 16), c = [(n >> 16) & 255, (n >> 8) & 255, n & 255].map(v => Math.round(v + (255 - v) * k)); return '#' + c.map(v => v.toString(16).padStart(2, '0')).join('').toUpperCase(); };
  const PAL = COMPANIONS[INK_] || { gel: mix(INK_, 0.82), rim: mix(INK_, 0.55), paper: mix(INK_, 0.96), wash: mix(INK_, 0.88) };
  const num_ = (v, d) => (typeof v === 'number' && Number.isFinite(v) ? v : d);
  const str = v => (v == null ? '' : String(v));
  const pt = p => (Array.isArray(p) && Number.isFinite(+p[0]) && Number.isFinite(+p[1]) ? [+p[0], +p[1]] : p && typeof p === 'object' && Number.isFinite(+p.x) && Number.isFinite(+p.y) ? [+p.x, +p.y] : null);
  const pts = l => (Array.isArray(l) ? l.map(pt).filter(Boolean) : []);
  const boxOf = b => (Array.isArray(b) && b.length >= 4 && b.slice(0, 4).every(v => Number.isFinite(+v)) ? b.slice(0, 4).map(Number) : b && typeof b === 'object' && ['x', 'y', 'w', 'h'].every(k => Number.isFinite(+b[k])) ? [+b.x, +b.y, +b.w, +b.h] : null);
  const rr = (x, y, w, h, r) => { r = Math.max(0, Math.min(r, w / 2, h / 2)); return `M${x + r} ${y}H${x + w - r}A${r} ${r} 0 0 1 ${x + w} ${y + r}V${y + h - r}A${r} ${r} 0 0 1 ${x + w - r} ${y + h}H${x + r}A${r} ${r} 0 0 1 ${x} ${y + h - r}V${y + r}A${r} ${r} 0 0 1 ${x + r} ${y}Z`; };
  const wide = cp => (cp >= 0x1100 && cp <= 0x115F) || (cp >= 0x2E80 && cp <= 0xA4CF) || (cp >= 0xAC00 && cp <= 0xD7A3) || (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0xFF00 && cp <= 0xFF60) || cp >= 0x1F300;
  const textW = (s, size) => { let w = 0; for (const ch of str(s)) w += wide(ch.codePointAt(0)) ? 1.05 : /[A-Z]/.test(ch) ? 0.62 : /[ .,:;'|!il1]/.test(ch) ? 0.3 : 0.5; return w * size; };
  const sig = (x, y, role, extra) => A.dot(num_(x, 0), num_(y, 0), 0.1, Object.assign({ fill: false, outline: false, role }, extra || {}));
  const screenPen = { brush: 'marker', bow: 'pen', wobble: 0.35, taper: false };
  const overlaps = (a, b) => a[0] < b[0] + b[2] && b[0] < a[0] + a[2] && a[1] < b[1] + b[3] && b[1] < a[1] + a[3];
  // ---- the gel pill
  const pills = [];
  function freeSpot(box) {
    const b = box.slice(), step = b[3] + S(4);
    for (let row = 0; row < 40; row++) {
      for (const dx of [0, b[2] * 0.6, -b[2] * 0.6]) {
        const c = [b[0] + dx, b[1] + row * step, b[2], b[3]];
        if (!pills.some(p => overlaps(p, c))) return c;
      }
    }
    return b;
  }
  function pill(x, y, words, o) {
    o = o || {};
    const t = str(words);
    if (!t) return null;
    const size = Math.max(14, num_(o.size, S(15))), padX = size * 0.6, h = size * 1.6, w = textW(t, size) + 2 * padX;
    const box = freeSpot([num_(x, 0) - w / 2, num_(y, 0) - h / 2, w, h]);
    pills.push(box);
    const [bx, by] = box;
    A.path(rr(bx + 1, by + 2, w, h, h / 2), { fill: '#000000', fillAlpha: 0.12, outline: false, wobble: 0, role: o.role || 'label', together: true, under: true });
    A.path(rr(bx, by, w, h, h / 2), { fill: PAL.gel, fillAlpha: 0.96, tone: PAL.rim, size: S(1), wobble: 0, role: o.role || 'label', snd: 'gel-pop', together: !!o.together });
    A.text(bx + w / 2, by + h * 0.68, t, { size, anchor: 'middle', tone: '#15171C', style: 'body', pill: true, place: false, knockout: false, together: true, role: o.role || 'label' });
    return { box, x: bx, y: by, w, h };
  }
  function nameNear(b, words, role) {
    if (words == null || words === '') return null;
    const size = Math.max(14, S(15)), h = size * 1.6, w = textW(words, size) + size * 1.2;
    const spots = [[b[0] + b[2] / 2, b[1] - h / 2 - S(6)], [b[0] + b[2] / 2, b[1] + b[3] + h / 2 + S(6)], [b[0] + b[2] + w / 2 + S(6), b[1] + b[3] / 2], [b[0] - w / 2 - S(6), b[1] + b[3] / 2]];
    const free = spots.find(([cx, cy]) => !pills.some(p => overlaps(p, [cx - w / 2, cy - h / 2, w, h]))) || spots[0];
    return pill(free[0], free[1], words, { role: role || 'label', together: true });
  }
  const guard = f => function () { try { return f.apply(null, arguments); } catch (e) { if (/^(Too many marks|The program ran too long)/.test(e && e.message)) throw e; return null; } };
  const boxArgs = (x, y, w, h, name) => {
    if (typeof h !== 'number' && typeof w === 'number') { name = h; const r = w; return { box: [num_(x, 0) - r, num_(y, 0) - r, 2 * r, 2 * r], name }; }
    return { box: [num_(x, 0), num_(y, 0), Math.abs(num_(w, 40)), Math.abs(num_(h, 30))], name };
  };
  // ---- screen pieces
  function aim(role, x, y, w, h, name, quiet) {
    const { box, name: nm } = boxArgs(x, y, w, h, name), r = Math.max(box[2], box[3]) / 2 + S(6), c = [box[0] + box[2] / 2, box[1] + box[3] / 2];
    if (HOST.pointers) return sig(c[0], c[1], role, { ring: r, box, label: nm == null ? null : str(nm) });
    const m = A.ellipse(c[0], c[1], box[2] / 2 + S(8), box[3] / 2 + S(8), Object.assign({ tone: INK_, size: S(quiet ? 2 : 3), role, box, label: nm == null ? null : str(nm), alpha: quiet ? 0.7 : 1 }, screenPen));
    nameNear([c[0] - r, c[1] - r, 2 * r, 2 * r], nm, 'label');
    return m;
  }
  const P = {};
  P.INK = INK_;
  P.label = (x, y, text, o) => (text == null ? null : pill(x, y, text, o));
  P.tag = (x, y, text, o) => (text == null ? null : pill(x, y, text, Object.assign({ size: Math.max(14, S(13)) }, o || {})));
  P.point = (x, y, name) => {
    x = num_(x, 0); y = num_(y, 0);
    const r = S(9);
    if (HOST.pointers) sig(x, y, 'point', { ring: r, box: [x - r, y - r, 2 * r, 2 * r], label: name == null ? null : str(name) });
    else A.circle(x, y, r, Object.assign({ tone: INK_, size: S(2.5), role: 'point' }, screenPen));
    const d = A.dot(x, y, S(3.5), { tone: INK_, fill: INK_, role: 'point', together: true });
    nameNear([x - r, y - r, 2 * r, 2 * r], name);
    return d;
  };
  P.target = (x, y, w, h, name) => aim('target', x, y, w, h, name, false);
  P.hover = (x, y, w, h, name) => aim('hover', x, y, w, h, name, true);
  P.frame = (x, y, w, h, name) => {
    const b = [num_(x, 0), num_(y, 0), Math.abs(num_(w, 100)), Math.abs(num_(h, 60))], rad = S(10);
    const m = A.path(rr(b[0], b[1], b[2], b[3], rad), { tone: INK_, size: S(2), dash: S(8), fill: INK_, fillAlpha: 0.08, role: 'frame', wobble: 0, marquee: HOST.marquee ? b.concat([rad]) : undefined });
    nameNear(b, name);
    return m;
  };
  P.ring = (x, y, w, h, name) => {
    const { box: b, name: nm } = boxArgs(x, y, w, h, name), pad = S(7), c = [b[0] + b[2] / 2, b[1] + b[3] / 2];
    let m;
    const o = Object.assign({ tone: INK_, size: S(3), role: 'ring' }, screenPen);
    if (b[2] > b[3] * 1.8 && b[3] < S(90)) m = A.path(rr(b[0] - pad, b[1] - pad, b[2] + 2 * pad, b[3] + 2 * pad, (b[3] + 2 * pad) / 2), o);
    else if (b[2] < S(260) && b[3] < S(260)) m = A.ellipse(c[0], c[1], b[2] / 2 * 1.2 + pad, b[3] / 2 * 1.2 + pad, o);
    else m = A.path(rr(b[0] - pad, b[1] - pad, b[2] + 2 * pad, b[3] + 2 * pad, S(14)), o);
    nameNear([b[0] - pad, b[1] - pad, b[2] + 2 * pad, b[3] + 2 * pad], nm);
    return m;
  };
  P.ink = (points, o) => {
    o = o || {}; const p = pts(points);
    if (p.length < 2) return o.label != null && p.length ? pill(p[0][0], p[0][1] - S(20), o.label) : null;
    const opt = Object.assign({ tone: INK_, size: S(3) }, screenPen, o);
    delete opt.label; delete opt.arrow; delete opt.curve;
    const m = o.arrow ? A.arrow(p, opt) : o.curve ? A.curve(p, opt) : A.line(p, opt);
    if (o.label != null) { const e = p[p.length - 1]; pill(e[0], e[1] - S(22), o.label); }
    return m;
  };
  P.inkCircle = (x, y, r, o) => A.circle(num_(x, 0), num_(y, 0), Math.abs(num_(r, S(30))), Object.assign({ tone: INK_, size: S(3) }, screenPen, o || {}));
  P.write = (x, y, text, o) => {
    o = o || {};
    const size = Math.max(14, num_(o.size, S(22)));
    let tone = INK_;
    const f = fnOf('__inkFor');
    if (f) { try { const c = f(num_(x, 0), num_(y, 0) - size, textW(text, size), size * 1.2); if (hexOk(c)) tone = c; } catch (_) {} }
    return A.text(num_(x, 0), num_(y, 0), str(text), Object.assign({ size, tone, knockout: false }, o));
  };
  P.num = (x, y, n) => {
    const r = S(13); x = num_(x, 0); y = num_(y, 0);
    A.circle(x, y, r, { tone: INK_, fill: INK_, fillAlpha: 1, size: S(1.5), wobble: 0, role: 'num' });
    return A.text(x, y + r * 0.42, str(n), { size: Math.max(14, r * 1.15), anchor: 'middle', tone: '#FFFFFF', style: 'body', weight: 700, knockout: false, place: false, together: true, role: 'num' });
  };
  P.underline = (x, y, w) => A.line([[num_(x, 0), num_(y, 0)], [num_(x, 0) + num_(w, 80), num_(y, 0)]], Object.assign({ tone: INK_, size: S(3), role: 'underline' }, screenPen));
  P.connect = (from, to, o) => {
    o = o || {}; const a = pt(from) || (boxOf(from) ? [boxOf(from)[0] + boxOf(from)[2] / 2, boxOf(from)[1] + boxOf(from)[3] / 2] : null), b = pt(to) || (boxOf(to) ? [boxOf(to)[0] + boxOf(to)[2] / 2, boxOf(to)[1] + boxOf(to)[3] / 2] : null);
    if (!a || !b) return null;
    const m = A.arrow([a, b], Object.assign({ tone: INK_, size: S(3), bend: o.bend == null ? 0.18 : o.bend, role: 'connect' }, screenPen));
    if (o.label != null) pill((a[0] + b[0]) / 2, (a[1] + b[1]) / 2 - S(18), o.label);
    return m;
  };
  P.trace = (points, o) => {
    o = o || {}; const p = pts(points);
    if (p.length < 2) return null;
    const opt = Object.assign({ tone: INK_, size: S(3), role: 'trace', close: o.close }, screenPen);
    if (o.straight) { opt.wobble = 0; opt.smooth = false; opt.bow = 0; }
    if (o.fill === true) { opt.fill = INK_; opt.fillAlpha = 0.14; }
    return A.poly(p, opt);
  };
  P.check = (x, y) => { x = num_(x, 0); y = num_(y, 0); const s = S(14); return A.line([[x - s, y], [x - s * 0.3, y + s * 0.7], [x + s, y - s * 0.8]], Object.assign({ tone: '#26C281', size: S(4), role: 'check' }, screenPen)); };
  P.cross = (x, y) => { x = num_(x, 0); y = num_(y, 0); const s = S(12); A.line([[x - s, y - s], [x + s, y + s]], Object.assign({ tone: '#FF4C4C', size: S(4), role: 'cross' }, screenPen)); return A.line([[x + s, y - s], [x - s, y + s]], Object.assign({ tone: '#FF4C4C', size: S(4), role: 'cross' }, screenPen)); };
  P.strike = (x, y, w) => A.line([[num_(x, 0), num_(y, 0)], [num_(x, 0) + num_(w, 80), num_(y, 0)]], Object.assign({ tone: '#FF4C4C', size: S(3), role: 'strike' }, screenPen));
  P.scroll = (x, y, dir) => {
    x = num_(x, 0); y = num_(y, 0); const s = S(36), d = { up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0] }[str(dir).toLowerCase()] || [0, 1];
    return A.arrow([[x - d[0] * s / 2, y - d[1] * s / 2], [x + d[0] * s / 2, y + d[1] * s / 2]], Object.assign({ tone: INK_, size: S(3), role: 'scroll', head: S(10) }, screenPen));
  };
  let cheered = false;
  P.cheer = (x, y, face) => {
    if (cheered) return null; cheered = true;
    return A.text(num_(x, 0), num_(y, 0), str(face || '🎉'), { size: Math.max(28, S(34)), anchor: 'middle', role: 'cheer', snd: 'boing', knockout: false, place: false });
  };
  // ---- signals for the host
  P.typeText = (x, y, text) => { const m = sig(x, y, 'type', { payload: str(text) }); A.text(num_(x, 0), num_(y, 0) - S(8), '⌨', { size: Math.max(14, S(16)), anchor: 'middle', tone: INK_, knockout: false, place: false, together: true }); return m; };
  P.copyText = (x, y, text) => sig(x, y, 'copy', { payload: str(text) });
  P.openPage = (x, y, url) => sig(x, y, 'open', { payload: str(url) });
  P.handOff = (x, y, task) => sig(x, y, 'handoff', { payload: JSON.stringify({ task: str(task) }) });
  const KINDS = ['open', 'copy', 'ask', 'handOff', 'card'];
  P.button = (x, y, text, action) => {
    let box;
    if (Array.isArray(x) || (x && typeof x === 'object')) { action = text; text = y; const b = boxOf(x) || [0, 0, 0, 0]; const size = 14, w = textW(text, size) + 32, h = 30; box = [b[0] + (b[2] - w) / 2, b[1] + b[3] + 10, w, h]; }
    else { const size = 14, w = textW(text, size) + 32; box = [num_(x, 0), num_(y, 0), w, 30]; }
    action = action && typeof action === 'object' ? action : {};
    const kind = KINDS.find(k => action[k] != null) || 'ask';
    const payload = JSON.stringify({ text: str(text), kind, value: action[kind] == null ? str(text) : action[kind] });
    const m = sig(box[0] + box[2] / 2, box[1] + box[3] / 2, 'button', { box, payload, snd: 'button-appear' });
    if (!HOST.buttons) {
      A.path(rr(box[0], box[1], box[2], box[3], box[3] / 2), { fill: PAL.gel, fillAlpha: 1, tone: PAL.rim, size: 1, wobble: 0, together: true });
      A.text(box[0] + box[2] / 2, box[1] + box[3] * 0.68, str(text), { size: 14, anchor: 'middle', style: 'ui', tone: '#15171C', knockout: false, place: false, together: true, pill: true });
    }
    return { box, mark: m };
  };
  const SFX = ['ding', 'nope', 'stamp', 'tada', 'sparkle', 'whoosh', 'boing'];
  P.sfx = name => (SFX.includes(str(name)) ? sig(0, 0, 'sfx', { payload: str(name) }) : null);
  P.tourJob = (x, y, w, h, text) => sig(num_(x, 0), num_(y, 0), 'tourjob', { box: [num_(x, 0), num_(y, 0), num_(w, 0), num_(h, 0)], payload: str(text) });
  P.tuckJobs = text => sig(0, 0, 'tourtuck', { payload: str(text) });
  P.showNotch = apps => sig(0, 0, 'tournotch', { payload: Array.isArray(apps) ? JSON.stringify(apps.map(str)) : str(apps || 'notch') });
  P.fadeAway = () => sig(0, 0, 'tourfade', { payload: '' });
  P.nextQuestions = list => sig(0, 0, 'tourasks', { payload: JSON.stringify((Array.isArray(list) ? list : []).map(q => (q && typeof q === 'object' ? { text: str(q.text), plan: str(q.plan) } : { text: str(q), plan: '' }))) });
  P.lessonTitle = P.plan = P.task = P.waitForUser = P.onScreen = () => undefined;
  // ---- card pieces
  P.paper = (x, y, w, h, o) => {
    o = o || {}; x = num_(x, 40); y = num_(y, 40); w = Math.abs(num_(w, 600)); h = Math.abs(num_(h, 400));
    const head = 28;
    if (HOST.windows) {
      const m = A.__window(x, y, w, h, { role: 'paper', header: head, title: o.title || '', board: o.board || (o.grid ? 'grid' : 'dots'), snd: 'paper-place' });
      __card3d = (fx, fy, fw, fh) => ({ window: m.__i != null ? m.__i : 0 });
    } else {
      A.rect(x, y, w, h, { fill: PAL.paper, fillAlpha: 1, tone: '#D7D2C8', size: 1.2, wobble: 0.3, role: 'paper', snd: 'paper-place' });
      A.rect(x, y, w, head, { fill: PAL.wash, fillAlpha: 1, outline: false, role: 'paper', together: true });
      if (o.title) A.text(x + w / 2, y + 19, str(o.title).toLowerCase(), { size: 14, anchor: 'middle', style: 'ui', tone: '#7D8088', role: 'paper', knockout: false, place: false, together: true });
    }
    let top = y + head + 16;
    if (o.heading) { A.text(x + 24, top + 26, str(o.heading), { style: 'title', size: 28, place: false }); top += 40; }
    if (o.subtitle) { A.text(x + 24, top + 18, str(o.subtitle), { size: 18, tone: 'grey', place: false }); top += 28; }
    return { x: x + 20, y: top, w: w - 40, h: Math.max(0, y + h - top - 16) };
  };
  P.photo = (x, y, w, h, query, caption, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0); w = Math.abs(num_(w, 200)); h = Math.abs(num_(h, 160));
    const tilt = num_(o.tilt, -2), pad = 10, capH = caption != null ? 34 + (o.subtitle ? 18 : 0) : pad;
    let q = str(query);
    if (o.web) q = 'web: ' + q; else if (o.noPeople) q = 'nopeople: ' + q; else if (o.from) q = `page: ${o.from} :: ${q}`;
    A.rect(x - pad, y - pad, w + 2 * pad, h + pad + capH, { fill: '#FFFFFF', fillAlpha: 1, tone: '#D9D4CB', size: 1, wobble: 0, rot: tilt, role: 'photo', snd: 'photo-drop' });
    A.image(x, y, w, h, { query: q, role: 'photo', rot: tilt, together: true });
    A.rect(x + w / 2 - 30, y - pad - 8, 60, 18, { fill: 'butter', fillAlpha: 0.6, outline: false, rot: tilt + 4, role: 'photo', snd: 'tape', together: true });
    if (caption != null) A.text(x + w / 2, y + h + 26, str(caption), { size: 18, anchor: 'middle', rot: tilt, role: 'photo', place: false, fit: [w, 24] });
    if (o.subtitle) A.text(x + w / 2, y + h + 44, str(o.subtitle), { size: 14, anchor: 'middle', tone: 'grey', rot: tilt, role: 'photo', place: false, fit: [w, 18] });
    return { box: [x - pad, y - pad, w + 2 * pad, h + pad + capH] };
  };
  P.tie = (from, to) => {
    const end = v => pt(v) || (boxOf(v) ? [boxOf(v)[0] + boxOf(v)[2] / 2, boxOf(v)[1] + boxOf(v)[3] / 2] : null);
    const a = end(from), b = end(to);
    if (!a || !b) return null;
    let tip = b;
    const bb = boxOf(to);
    if (bb) { const dx = a[0] - b[0], dy = a[1] - b[1], k = Math.min(Math.abs(bb[2] / 2 / (dx || 1e-9)), Math.abs(bb[3] / 2 / (dy || 1e-9)), 1); tip = [b[0] + dx * k, b[1] + dy * k]; }
    return A.arrow([a, tip], { tone: 'grey', size: 2, role: 'tie', tieTo: bb || null, bend: 0.12 });
  };
  const hostOf = site => str(site).replace(/^https?:\/\//i, '').replace(/^www\./i, '').split(/[/?#]/)[0];
  P.source = (x, y, site, name) => {
    x = num_(x, 0); y = num_(y, 0); const h = hostOf(site);
    A.image(x, y - 12, 14, 14, { query: 'favicon: ' + h, role: 'source' });
    return A.text(x + 20, y, str(name || h), { size: 14, tone: 'grey', style: 'body', role: 'source', place: false, knockout: false, together: true });
  };
  P.sources = (x, y, list, o) => {
    if (!Array.isArray(list)) return null;
    o = o || {}; x = num_(x, 0); y = num_(y, 0);
    const items = list.filter(Array.isArray), size = num_(o.size, 14);
    const w = Math.min(num_(o.maxWidth, 600), items.reduce((s, it) => s + textW(str(it[1] || hostOf(it[0])), size) + 40, 0) + 16);
    A.rect(x - 8, y - 20, w, 30, { fill: '#FFFFFF', fillAlpha: 0.9, outline: false, sourcePlate: true, role: 'source' });
    let cx = x;
    for (const it of items) { P.source(cx, y, it[0], it[1]); cx += textW(str(it[1] || hostOf(it[0])), size) + 40; }
    return { box: [x - 8, y - 20, w, 30] };
  };
  const STICKY = { butter: '#FFE98A', mint: '#BFEFD0', peach: '#FFD3C2', lilac: '#D9D1FA', sky: '#C7E3FF', white: '#FFFFFF', newsprint: '#EFEBE0' };
  P.sticky = (x, y, text, colour, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0);
    const s = Math.abs(num_(o.size, 160)), tilt = num_(o.tilt, -2) * Math.PI / 180, cut = s * 0.16, c = [x + s / 2, y + s / 2];
    const rot = p => [c[0] + (p[0] - c[0]) * Math.cos(tilt) - (p[1] - c[1]) * Math.sin(tilt), c[1] + (p[0] - c[0]) * Math.sin(tilt) + (p[1] - c[1]) * Math.cos(tilt)];
    const fill = STICKY[str(colour).toLowerCase()] || STICKY.butter;
    const body = [[x, y], [x + s, y], [x + s, y + s - cut], [x + s - cut, y + s], [x, y + s]].map(rot);
    A.poly(body, { fill, fillAlpha: 1, tone: '#00000022', size: 1, wobble: 0, role: 'paper', snd: 'sticky-press' });
    const fold = [[x + s, y + s - cut], [x + s - cut, y + s - cut], [x + s - cut, y + s]].map(rot);
    A.poly(fold, { fill: '#000000', fillAlpha: 0.1, outline: false, wobble: 0, role: 'paper', together: true, fold: true });
    if (text != null && text !== '') A.text(c[0], c[1], str(text), { size: num_(o.textSize, 22), anchor: 'middle', rot: o.tilt == null ? -2 : o.tilt, fit: [s - 24, s - 30], role: 'paper', place: false, knockout: false });
    return { x, y, w: s, h: s, box: [x, y, s, s], fold };
  };
  P.receipt = (x, y, title, items, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0); const list = Array.isArray(items) ? items : [], w = num_(o.w, 220), h = 70 + list.length * 26;
    A.path(`M${x} ${y}H${x + w}V${y + h}` + Array.from({ length: 10 }, (_, i) => `L${x + w - (i + 0.5) * w / 10} ${y + h - 6}L${x + w - (i + 1) * w / 10} ${y + h}`).join('') + 'Z', { fill: '#FFFFFF', fillAlpha: 1, tone: '#D9D4CB', size: 1, wobble: 0, role: 'paper', snd: 'paper-place' });
    if (title != null) A.text(x + w / 2, y + 32, str(title), { size: 20, anchor: 'middle', style: 'mono', role: 'paper', place: false, knockout: false });
    list.forEach((it, i) => A.text(x + 16, y + 64 + i * 26, Array.isArray(it) ? it.map(str).join('  ') : str(it), { size: 16, style: 'mono', role: 'paper', place: false, knockout: false, fit: [w - 32, 24] }));
    return { box: [x, y, w, h] };
  };
  P.clipping = (x, y, w, title, body, source, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0); w = Math.abs(num_(w, 300)); const h = num_(o.h, 200);
    A.rect(x, y, w, h, { fill: '#F4F0E6', fillAlpha: 1, tone: '#CFC8B8', size: 1, rot: -1, role: 'paper', snd: 'paper-place' });
    if (title != null) A.text(x + 16, y + 36, str(title), { style: 'serif', size: 22, role: 'paper', place: false, fit: [w - 32, 30] });
    if (body != null) A.text(x + 16, y + 70, str(body), { style: 'serif', size: 15, wrap: w - 32, role: 'paper', place: false, baseline: 'auto' });
    if (source != null) A.text(x + w - 16, y + h - 14, str(source), { size: 13, anchor: 'end', tone: 'grey', style: 'ui', role: 'paper', place: false });
    return { box: [x, y, w, h] };
  };
  P.legend = (x, y, list, o) => {
    if (!Array.isArray(list)) return 0;
    o = o || {}; x = num_(x, 0); y = num_(y, 0); const size = num_(o.size, 16);
    let width = 0;
    list.forEach((it, i) => {
      if (!Array.isArray(it)) return;
      A.rect(x, y + i * (size + 10) - size * 0.8, size, size * 0.8, { fill: it[0] || 'grey', fillAlpha: 0.8, outline: false });
      A.text(x + size + 8, y + i * (size + 10), str(it[1]), { size, place: false, together: true });
      width = Math.max(width, size + 8 + textW(it[1], size));
    });
    return width;
  };
  P.spotlight = (x, y, w, h, o) => {
    if (typeof x !== 'number') return null;
    o = o || {}; const pad = num_(o.pad, 8), r = num_(o.r, 12);
    return A.path(`M-4000 -4000H8000V8000H-4000Z` + rr(x - pad, y - pad, num_(w, 100) + 2 * pad, num_(h, 60) + 2 * pad, r), { fill: '#000000', fillAlpha: num_(o.alpha, 0.45), outline: false, wobble: 0, role: 'stage', under: true });
  };
  const ICONS = { search: '🔍', reviews: '⭐', page: '📄', people: '👥', mail: '✉️', chart: '📈', list: '📋', map: '🗺️', code: '💻', calendar: '📅', chat: '💬', spark: '✨' };
  P.jobTicket = (x, y, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0);
    const steps = Array.isArray(o.steps) ? o.steps : [], w = num_(o.w, 280), h = num_(o.h, 120 + steps.length * 24 + (o.photo ? 110 : 0));
    A.rect(x, y, w, h, { fill: '#FFFFFF', fillAlpha: 1, tone: o.color || '#D7D2C8', size: 1.2, wobble: 0.2, role: 'paper', snd: 'paper-place' });
    A.text(x + 18, y + 38, ICONS[o.icon] || ICONS.spark, { size: 22, place: false, knockout: false, together: true });
    A.text(x + 50, y + 38, str(o.title), { size: 20, style: 'title', place: false, fit: [w - 66, 28] });
    steps.forEach((s, i) => A.text(x + 22, y + 70 + i * 24, '• ' + str(s), { size: 15, style: 'body', place: false, fit: [w - 40, 22] }));
    let yy = y + 76 + steps.length * 24;
    if (o.photo) { A.image(x + 18, yy, w - 36, 96, { query: (o.web ? 'web: ' : '') + str(o.photo), role: 'photo' }); yy += 106; }
    if (o.time) A.text(x + w - 16, y + h - 12, str(o.time), { size: 14, anchor: 'end', tone: 'grey', style: 'ui', place: false });
    let btn = null;
    if (o.button) btn = P.button([x, y, w, h], typeof o.button === 'string' ? o.button : str(o.button.text || 'Go'), o.button && typeof o.button === 'object' ? o.button : { ask: str(o.title) });
    else if (o.handOff) P.handOff(x + w / 2, y + h / 2, o.handOff);
    return { box: [x, y, w, h], button: btn };
  };
  P.dreamMedal = (x, y, big, o) => {
    o = o || {}; x = num_(x, 0); y = num_(y, 0); const r = 60;
    A.circle(x, y, r, { fill: o.color || 'sun', fillAlpha: 0.9, tone: 'orange', size: 3, snd: 'badge-pop' });
    A.text(x, y + 12, str(big), { size: 34, anchor: 'middle', style: 'title', place: false, knockout: false, together: true });
    if (o.caption != null) A.text(x, y + r + 28, str(o.caption), { size: 18, anchor: 'middle', place: false });
    return { box: [x - r, y - r, 2 * r, 2 * r + 36] };
  };
  const out = {};
  for (const k of Object.keys(P)) out[k] = typeof P[k] === 'function' ? guard(P[k]) : P[k];
  return out;
})(__api, typeof globalThis !== 'undefined' ? globalThis : this);
