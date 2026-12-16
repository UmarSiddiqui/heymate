// Native adapter tests for HeyMate/mate-draw-native.js (spec section 14, native criteria). The native file and the
// engine are booted the way mate-host.js boots them (one `with (G)` function over a private global), on a hand-wound
// host clock.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'HeyMate');
const read = f => fs.readFileSync(path.join(dir, f), 'utf8');
const SOURCES = { native: read('mate-draw-native.js'), engine: read('mate-draw-engine.js'), pieces: read('mate-draw-pieces.js') };

function boot() {
  let t = 0;
  const pending = new Map(), calls = [], ops = [];
  const host = {
    now: () => t, schedule: (id, s) => pending.set(id, t + s), cancel: id => pending.delete(id), log: s => calls.push(['log', s]),
    inkFor: () => '#15171C', busyFor: () => 0, lumFor: () => 0.9, figuresFloat: () => true, shape3d: () => {},
    caption: s => calls.push(['caption', s]), markSound: (i, j) => calls.push(['sound', i, JSON.parse(j)]),
    buttonReady: (i, s) => calls.push(['button', i, s]), markDrawn: k => calls.push(['drawn', k]),
  };
  const G = vm.createContext({ __host: host, console, Float32Array });
  G.globalThis = G;
  const native = SOURCES.native.replace(/\}\)\(this\);\s*$/, '})(G);');
  assert.notEqual(native, SOURCES.native, 'the native file ends with })(this);');
  vm.runInContext('(function (G) { with (G) {\n' + native + '\n' + SOURCES.engine + '\n} })(this)', G);
  G.mateCanvas.setPieces(SOURCES.pieces);
  const drain = () => { const s = G.__drainRender(); if (s) ops.push(...JSON.parse(s)); return s; };
  const advance = dt => {
    const end = t + dt;
    for (;;) {
      let id = null, at = Infinity;
      for (const [k, v] of pending) if (v < at) { at = v; id = k; }
      if (id == null || at > end) break;
      t = Math.max(t, at); pending.delete(id); G.__fireTimer(id); drain();
    }
    t = end;
  };
  return { G, C: G.mateCanvas, calls, ops, drain, advance, pending };
}
const PROGRAM = `step(1); say("Click Save.");
target(100, 100, 80, 30, "Save");
step(2); say("Here is a photo.");
photo(400, 100, 200, 150, "cat", "A cat");
button(400, 300, "Open", { open: "https://example.com" });
sources(400, 380, [["https://wikipedia.org", "Wikipedia"]]);
step(3); say("Type here.");
point(300, 300, "here");
typeText(300, 320, "hello");
`;
function session(opts = {}) {
  const h = boot();
  h.C.beginStream({ w: 800, h: 600, width: 800, ink: opts.ink || '#3380ff', subtitles: !!opts.subtitles });
  h.drain();
  return h;
}
const sets = h => h.ops.filter(o => o.op === 'set' && o.group !== 'defs');

test('feed analysis reports lines, action order, picture, pointing and card lines, upper-cased ink', () => {
  const h = session();
  const a = JSON.parse(h.C.feed({ code: PROGRAM, done: true }));
  assert.deepEqual(a.lines, ['Click Save.', 'Here is a photo.', 'Type here.']);
  assert.deepEqual(a.actions.map(x => `${x.role}:${x.line}`), ['target:0', 'photo:1', 'button:1', 'photo:1', 'point:2', 'point:2', 'type:2']);
  assert.equal(a.picture, true); assert.deepEqual(a.pointingLines, [0, 2]); assert.deepEqual(a.cardLines, [1]);
  assert.equal(a.error, null); assert.equal(h.G.__mateInk, '#3380FF');
});

test('pacing: nothing before line 0, beats after their lines, one button release, finished', () => {
  const h = session({ subtitles: true });
  h.C.feed({ code: PROGRAM, done: true }); h.drain(); h.advance(1);
  assert.equal(sets(h).length, 0);
  h.C.line(0); h.drain();
  assert.ok(sets(h).length > 0);
  assert.ok(sets(h).every(o => o.node.k <= 0));
  h.advance(3);
  assert.equal(h.calls.filter(c => c[0] === 'button').length, 0);
  h.C.line(1); h.advance(4);
  const buttons = h.calls.filter(c => c[0] === 'button');
  assert.equal(buttons.length, 1);
  h.C.line(2); h.advance(4); h.C.finish(); h.advance(4);
  assert.equal(h.calls.filter(c => c[0] === 'button').length, 1);
  assert.equal(h.C.isFinished(), true);
  assert.ok(h.calls.some(c => c[0] === 'caption' && c[1] === 'Click Save.'));
  assert.ok(h.calls.some(c => c[0] === 'drawn' && c[1] === 2));
  for (const c of h.calls.filter(c => c[0] === 'sound')) for (const e of c[2].events) assert.match(e.id, /^[a-z0-9-]+$/);
});

test('lines with almost no time still draw every beat and release the one button', () => {
  const h = session();
  h.C.feed({ code: PROGRAM, done: true });
  for (let k = 0; k < 3; k++) { h.C.line(k); h.C.lineLength(k, 0.01); h.advance(0.01); }
  h.C.finish(); h.advance(10);
  assert.equal(h.C.isFinished(), true);
  assert.equal(h.calls.filter(c => c[0] === 'button').length, 1);
  assert.deepEqual([...new Set(h.calls.filter(c => c[0] === 'drawn').map(c => c[1]))].sort(), [0, 1, 2]);
});

test('error lines count from the program, not the pieces', () => {
  const h = session();
  let a = JSON.parse(h.C.feed({ code: 'say("a");\nrect(1, 1, 10, 10);\nconst = 4;\n', done: true }));
  assert.match(a.error, /after line 2/);
  const g = session();
  a = JSON.parse(g.C.feed({ code: 'say("a");\nnothing();\n', done: true }));
  assert.match(a.error, /^Line 2:/);
});

test('continuing keeps earlier turns, carries the line count, and lists only new actions; an error is reported once', () => {
  const h = session();
  h.C.feed({ code: PROGRAM + 'oops();\n', done: true });
  for (let k = 0; k < 3; k++) { h.C.line(k); h.advance(4); }
  h.C.finish(); h.advance(5);
  const r = JSON.parse(h.C.continueStream({}));
  assert.equal(r.firstLine, 3);
  assert.match(r.code, /__turn\(1, \d+\);\s*$/);
  assert.ok(!r.code.includes('mate-draw-pieces') && !r.code.includes('COMPANIONS'));
  const a = JSON.parse(h.C.feed({ code: 'step(1); say("Next.");\ncheck(50, 50);\npoint(60, 60);\n', done: true }));
  assert.equal(a.error, null);
  assert.equal(a.firstLine, 3); assert.equal(a.lines.length, 4);
  assert.ok(a.actions.every(x => x.i >= r.marks)); assert.ok(a.actions.length >= 1);
  h.C.line(3); h.advance(5);
  assert.match(h.C.state(), /Click Save\./);
});

function screenSession() {
  const h = session();
  h.C.feed({ code: 'step(1); say("Look.");\nring(100, 100, 60, 40, "x");\nconst p = paper(400, 100, 300, 300);\nrect(420, 200, 50, 50);\n', done: true });
  h.C.line(0); h.advance(5); h.C.finish(); h.advance(5);
  return h;
}

test('screen marks follow scroll, hide, show and drop while cards stay byte-identical', () => {
  const h = screenSession();
  const cards = h.C.cards();
  const list = JSON.parse(h.C.screenMarks(true));
  assert.ok(list.length >= 1);
  const m = list[0], box0 = m.box;
  h.C.scrollScreenMarks([{ id: m.id, opacity: 0 }]);
  assert.equal(JSON.parse(h.C.screenMarks(true)).find(x => x.id === m.id).opacity, 0);
  h.C.scrollScreenMarks([{ id: m.id, dx: 30, dy: -20 }]);
  h.C.scrollScreenMarks([{ id: m.id, dx: -30, dy: 20, opacity: 1 }]);
  const back = JSON.parse(h.C.screenMarks(true)).find(x => x.id === m.id);
  assert.deepEqual(back.box, box0); assert.equal(back.opacity, 1); assert.deepEqual(back.anchor, m.anchor);
  assert.equal(h.C.cards(), cards);
  h.C.scrollScreenMarks([{ id: m.id, drop: true }]);
  assert.ok(!JSON.parse(h.C.screenMarks(true)).some(x => x.id === m.id));
  assert.equal(h.C.cards(), cards);
});

test('late screen marks stay hidden until validated; attached marks are untouched', () => {
  const h = screenSession();
  const kept = JSON.parse(h.C.screenMarks(true))[0];
  h.C.scrollScreenMarks([{ id: kept.id, dx: 0, dy: 0 }]);
  const r = JSON.parse(h.C.dropPointing());
  assert.ok(r.dropped >= 1);
  const c = JSON.parse(h.C.continueStream({}));
  h.C.feed({ code: 'step(1); say("Again.");\nunderline(100, 300, 80);\n', done: true });
  h.C.line(c.firstLine); h.advance(5);
  h.C.hideUnvalidatedScreenMarks();
  const late = JSON.parse(h.C.screenMarks(true));
  assert.ok(late.length >= 1 && late.every(x => x.opacity === 0));
  h.C.scrollScreenMarks([{ id: late[0].id, opacity: 1 }]);
  h.C.hideUnvalidatedScreenMarks();
  assert.equal(JSON.parse(h.C.screenMarks(true)).find(x => x.id === late[0].id).opacity, 1);
});

test('timers run on the host clock; intervals clear; a throwing timer is logged', () => {
  const h = boot();
  let n = 0, k = 0;
  h.G.setTimeout(() => n++, 500);
  const iv = h.G.setInterval(() => { k++; if (k === 3) h.G.clearInterval(iv); }, 100);
  h.G.setTimeout(() => { throw new Error('bad'); }, 50);
  h.advance(0.4); assert.equal(n, 0);
  h.advance(2);
  assert.equal(n, 1); assert.equal(k, 3);
  assert.ok(h.calls.some(c => c[0] === 'log' && /bad/.test(c[1])));
});

test('edits in place send wrap, prop and stop; child removal resends; unit removal sends remove', () => {
  const h = boot(), D = h.G.document;
  const layer = D.createElementNS('svg', 'g'); layer.setAttribute('data-layer', 'main');
  const unit = D.createElementNS('svg', 'g'), a = D.createElementNS('svg', 'path'), b = D.createElementNS('svg', 'circle');
  a.setAttribute('d', 'M0 0L10 10'); a.style.animation = 'pen 0.500s cubic-bezier(0.3,0.1,0.3,1) 0.000s both';
  unit.appendChild(a); unit.appendChild(b); layer.appendChild(unit);
  let ops = JSON.parse(h.G.__drainRender());
  assert.equal(ops.length, 1); assert.equal(ops[0].op, 'set'); assert.equal(ops[0].node.ch[0].anim.name, 'pen');
  a.style.opacity = '0.5'; a.style.animation = 'none';
  const g = D.createElementNS('svg', 'g'); unit.insertBefore(g, a); g.appendChild(a);
  ops = JSON.parse(h.G.__drainRender());
  assert.deepEqual(ops.map(o => o.op), ['prop', 'stop', 'wrap']);
  b.remove();
  ops = JSON.parse(h.G.__drainRender());
  assert.equal(ops.length, 1); assert.equal(ops[0].op, 'set'); assert.equal(ops[0].node.n, unit.n);
  unit.remove();
  ops = JSON.parse(h.G.__drainRender());
  assert.deepEqual(ops, [{ op: 'remove', n: unit.n }]);
  assert.equal(h.G.__drainRender(), '');
});

test('calls before any drawing are harmless', () => {
  const h = boot(), C = h.C;
  assert.equal(C.isFinished(), true);
  for (const f of ['state', 'keepNotesOnly', 'dropPointing', 'screenMarks', 'cards', 'timeline', 'continueStream', 'feed'])
    assert.ok(!C[f]({}), f);
  assert.ok(!C.tick3d({ stage: 'st1', ticks: [['st1t1', 0]], dt: 0 }));
  C.line(0); C.lineLength(0, 1); C.finish(); C.hideUnvalidatedScreenMarks(); C.scrollScreenMarks([]); C.closeCard({}); C.zoomCard({}); C.moveCard({}); C.markBox({ i: 0 });
  assert.equal(C.clear(), true);
});

test('fresh fingerprints: two identical sessions give identical paint, sounds and results', () => {
  const runIt = () => {
    const h = session({ subtitles: true });
    const out = [h.C.feed({ code: PROGRAM, done: true })];
    for (let k = 0; k < 3; k++) { out.push(h.C.line(k)); h.advance(3); }
    out.push(h.C.finish()); h.advance(5); out.push(h.C.state(), h.C.cards(), h.C.screenMarks(true), h.C.timeline());
    const w = boot(); out.push(w.C.renderWhole({ w: 600, h: 400, width: 600, code: 'say("x"); rect(10,10,100,50,{fill:"sky"}); text(20,40,"Hi");' })); w.drain();
    return JSON.stringify([out, h.ops, h.calls, w.ops]).replace(/"n":\d+|"(g|child|before)":\d+|md\d+-/g, '');
  };
  assert.equal(runIt(), runIt());
});

test('caps spacing keeps emoji whole in the paint stream', () => {
  const h = session();
  h.C.feed({ code: 'say("x");\ntext(10, 50, "go 🚀 now", { style: "caps" });\n', done: true });
  h.C.line(0); h.advance(3);
  const s = JSON.stringify(h.ops);
  assert.ok(s.includes('🚀'));
  assert.ok(!/[\uD800-\uDBFF](?![\uDC00-\uDFFF])|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]/.test(JSON.stringify(h.ops.map(o => o.node && o.node.text)).replace(/\\u[0-9a-f]{4}/gi, '')));
});

test('edits by own id show in the state; huge ranges stop at the last mark', () => {
  const h = session();
  h.C.feed({ code: 'say("x");\nrect(10, 10, 60, 40, { id: "box" });\nrecolor("box", "red");\n', done: true });
  h.C.line(0); h.advance(5); h.C.finish(); h.advance(5);
  const st = h.C.state();
  assert.match(st, /rect red \(m0\)/); assert.match(st, /last changed: m0 \(recolor\)/);
  const g = session();
  const t0 = Date.now();
  g.C.feed({ code: 'say("x");\nrect(10, 10, 60, 40);\ncircle(100, 100, 20);\nerase("m0-m999999999");\n', done: true });
  g.C.line(0); g.advance(5); g.C.finish(); g.advance(5);
  assert.ok(Date.now() - t0 < 2000);
  assert.match(g.C.state(), /last changed: m0,m1 \(erase\)/);
});
