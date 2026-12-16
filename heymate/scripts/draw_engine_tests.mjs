// Engine behaviour tests for HeyMate/mate-draw-engine.js (spec section 14, engine criteria).
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'HeyMate');
const engineSource = fs.readFileSync(path.join(dir, 'mate-draw-engine.js'), 'utf8');
function load(globals = {}) {
  const ctx = vm.createContext(Object.assign({ console, Float32Array }, globals));
  vm.runInContext(engineSource, ctx);
  return { ctx, M: ctx.MateDraw };
}
const { M } = load();
const plain = v => JSON.parse(JSON.stringify(v));
const G = M.geometry;

// Point-in-polygon for filled outline pieces: used to check that outlines never fold or spike.
function pieces(d) { return G.pathPolylines(d); }
function signedArea(p) { let a = 0; for (let i = 0; i < p.length; i++) { const q = p[(i + 1) % p.length]; a += p[i][0] * q[1] - q[0] * p[i][1]; } return a / 2; }

test('seeded generator is repeatable, seed-specific and pinned', () => {
  const a = G.rng('mate'), b = G.rng('mate'), c = G.rng('other');
  const sa = [a(), a(), a()], sb = [b(), b(), b()], sc = [c(), c(), c()];
  assert.deepEqual(sa, sb);
  assert.notDeepEqual(sa, sc);
  assert.ok(sa.every(v => v >= 0 && v < 1));
  const r = G.rng(1);
  assert.deepEqual([r(), r(), r()].map(v => v.toFixed(6)), ['0.443715', '0.589646', '0.496839']);
});

test('outlines never fold: every piece winds the same way at many pen widths', () => {
  const shapes = [
    [[0, 0], [100, 0], [0, 4]],                     // hairpin
    [[0, 0], [50, 0], [51, 2], [52, 0], [100, 0]],   // tiny notch
    [[0, 0], [100, 0], [100, 100], [0, 100], [0, 0]],// box corners
    [[0, 0], [200, 0], [200, 3], [0, 3], [0, 0]],    // very thin rectangle
  ];
  for (const s of shapes) for (const w of [1, 3, 8, 20]) for (const d of [G.outline(s, w), G.evenOutline(s, w / 2)]) {
    assert.ok(d);
    for (const p of pieces(d)) assert.ok(signedArea(p.slice(0, -1)) >= -1e-6, `folded piece at width ${w}`);
  }
});

test('screen pen keeps the full half-width outside a corner and ticks do not spike', () => {
  const half = 4, d = G.evenOutline([[0, 0], [100, 0], [100, 100]], half);
  const far = Math.max(...pieces(d).flat().filter(p => p[0] >= 100 - 1e-6 && p[1] <= 1e-6).map(p => Math.hypot(p[0] - 100, p[1])));
  assert.ok(far >= half - 0.2, 'outer corner keeps its half-width');
  const tick = G.outline([[0, 0], [50, 50], [100, 0.5]], 10);
  const ys = pieces(tick).flat().map(p => p[1]);
  assert.ok(Math.max(...ys) <= 50 + 10, 'no needle past the apex');
});

test('smooth curves pass through their points without overshoot; ends exact; closed closes', () => {
  const p = [[0, 0], [10, 0], [200, 0], [205, 100], [210, 0]];
  const c = G.catmull(p, false);
  assert.deepEqual(plain(c[0]), [0, 0]); assert.deepEqual(plain(c[c.length - 1]), [210, 0]);
  const ys = c.map(q => q[1]), xs = c.map(q => q[0]);
  assert.ok(Math.min(...ys) > -20 && Math.max(...ys) < 115 && Math.min(...xs) >= -5 && Math.max(...xs) < 230);
  const closed = G.catmull([[0, 0], [50, 0], [50, 50], [0, 50]], true);
  assert.deepEqual(plain(closed[closed.length - 1]), plain(closed[0]));
  assert.ok(G.catmull([[0, 0], [0, 0], [10, 10], [10, 10]], false).every(q => q.every(Number.isFinite)));
});

test('dashes and gaps are exact, single point gives none', () => {
  const ds = G.dashes([[0, 0], [100, 0]], 10, 5);
  assert.equal(ds.length, 7);
  for (const d of ds) assert.ok(Math.abs(d[d.length - 1][0] - d[0][0] - 10) < 1e-9);
  for (let i = 1; i < ds.length; i++) assert.ok(Math.abs(ds[i][0][0] - ds[i - 1][ds[i - 1].length - 1][0] - 5) < 1e-9);
  assert.equal(G.dashes([[3, 3]], 10, 5).length, 0);
});

test('path data has no -0 and degenerate outlines are null', () => {
  assert.equal(G.outline([[5, 5], [5, 5]], 4), null);
  assert.equal(G.evenOutline([[5, 5]], 2), null);
  assert.ok(!/-0(\.0)?(?![\d.])/.test(G.outline([[0, 0], [0.01, 100], [-0.01, 200]], 3)));
  assert.equal(G.fmt(-0.01), '0');
});

test('statement ends handle every streaming scenario', () => {
  const one = code => assert.equal(M.statementEnds(code, true).length, 1, code);
  one('const f = x =>\n  x * 2;');
  one('const ok = a <\n  b;');
  one('const {\n  a,\n  b } = obj;');
  one('const r = /[;}"(]/g;');
  one('const s = `a${`b;${1}`};`;');
  one('const v = a / b / c;');
  one('try { a(); } catch (e) { b(); } finally { c(); }');
  one('const z = 1\n  * 2;');
  const scan = M.statementScanner();
  const first = scan('if (a) { x(); } e');
  const grown = scan('if (a) { x(); } else { y(); }\nz();\n');
  assert.ok(first.length <= 1);
  assert.equal(grown.length, 2);
  assert.equal('if (a) { x(); } else { y(); }\nz();\n'.slice(0, grown[0]), 'if (a) { x(); } else { y(); }');
});

test('runtime errors name the program line, also inside helpers; thrown values read well; syntax keeps the prefix', () => {
  let r = M.runCode('rect(0, 0, 10, 10);\nconst x = null;\nx.y = 1;\n', 800, 600);
  assert.match(r.error, /^Line 3: TypeError/); assert.equal(r.length, 1); assert.match(r.error, /1 mark made before it stays/);
  r = M.runCode('function helper() {\n  return nothing.here;\n}\nrect(0,0,5,5);\nhelper();\n', 800, 600);
  assert.match(r.error, /^Line 2:/);
  r = M.runCode('throw "boom";', 800, 600);
  assert.match(r.error, /boom/); assert.doesNotMatch(r.error, /Line/);
  r = M.runCode('rect(0, 0, 10, 10);\ncircle(5, 5, 5);\nconst = ;\n', 800, 600);
  assert.equal(r.length, 2); assert.match(r.error, /does not parse after line 2/);
});

test('bracket-led lines start statements, whole and streamed (inc mode); names persist across chunks and turns', () => {
  const code = 'const a = [10, 20]\n[a[0], a[1]].forEach(v => dot(v, v, 3))\n(rect(0, 0, 5, 5))\n`x`\n';
  const whole = M.runCode(code, 800, 600);
  assert.equal(whole.error, null); assert.equal(whole.length, 3);
  const s = M.Session(800, 600);
  let n = 0;
  for (let i = 1; i <= code.length; i += 7) n += s.update(code.slice(0, i), false).marks.length;
  n += s.update(code, true).marks.length;
  assert.equal(n, 3); assert.equal(s.mode, 'inc');
  const t = M.Session(800, 600);
  t.update('const size = 4; class Pin { constructor() {} }\nfunction f() { return size; }\n', false);
  const r = t.update('const size = 4; class Pin { constructor() {} }\nfunction f() { return size; }\ndot(f(), 1, 2);\nconst size2 = size;\n__turn(1, 1);\nconst size = 9; class Pin {}\ndot(size, 1, 2);\n', true);
  assert.equal(r.error, null); assert.equal(t.mode, 'inc');
  assert.equal(r.marks.filter(m => m.do === 'dot').length, 2);
});

test('attribute spans and exec fragments', () => {
  const code = 'rect(0,0,10,10);\n// a note\ncircle(1,1,1); dot(1,1,1);\n';
  const a = M.attribute(code, 800, 600);
  assert.deepEqual(plain(a.map(s => s.n1 - s.n0)), [1, 0, 1, 1]);
  assert.equal(code.slice(a[1].s, a[1].e), '// a note');
  const e = M.exec('const k = 3; rect(0,0,10,10);', 'circle(k, k, k);', 800, 600);
  assert.equal(e.marks.length, 1); assert.equal(e.marks[0].do, 'circle'); assert.equal(e.error, null);
});

test('graph clips, splits at gaps, warns when outside, and maps pixels exactly', () => {
  const r = M.runCode(`const g = graph(100, 100, 500, 300, { x: [0, 10], y: [0, 10] });
g.plot([[0, 1], [2, 2], [3, NaN], [4, 3], [6, 4], [12, 20]], { tone: 'blue', straight: true });
g.plot([[20, 20], [30, 30]]);
const l = g.line([-5, 5], [15, 5]);`, 800, 600);
  const blue = r.filter(m => m.tone === 'blue' && m.do === 'line');
  assert.equal(blue.length, 2);
  for (const m of blue) for (const p of m.pts) assert.ok(p[0] >= 100 - 1e-9 && p[0] <= 600 + 1e-9 && p[1] >= 100 - 1e-9 && p[1] <= 400 + 1e-9);
  assert.ok(r.warnings.some(w => /falls entirely outside/.test(w)));
  const line = r.filter(m => m.tone === 'grey' && m.do === 'line').pop();
  assert.deepEqual(plain(line.pts), [[100, 250], [600, 250]]);
  assert.ok(r.every(m => m.piece === 'graph'));
});

test('wide characters take one em; link punctuation stays out', () => {
  assert.equal(M.textWidth('漢', 20), 20);
  let r = M.runCode('text(10, 50, "See https://a.io/x.");', 800, 600);
  assert.equal(r[0].link, 'https://a.io/x'); assert.equal(r[0].lines[0], 'See https://a.io/x.'); assert.equal(r[0].text, 'See https://a.io/x.');
  r = M.runCode('text(10, 50, "Read https://www.example.com/a/very/long/path/to/an/article.");', 800, 600);
  assert.equal(r[0].link, 'https://www.example.com/a/very/long/path/to/an/article');
  assert.equal(r[0].lines[0], 'Read example.com….');
});

test('surface() that throws warns and does not name the next part', () => {
  const r = M.runCode('const f = figure(100, 100, 300, 300);\nconst bad = f.surface(() => { throw new Error("nope") });\nf.box({ size: [1, 1, 1] });\n', 800, 600);
  assert.ok(r.warnings.some(w => /surface\(\) function threw: nope/.test(w)));
  const box = r.find(m => m.do === 'part3d');
  assert.equal(box.name, undefined);
});

test('path timing follows the true pen length', () => {
  const t = d => M.natural({ do: 'path', d }).dur;
  M.setPen({ speed: 100, base: 0, min: 0, max: 100 });
  assert.ok(Math.abs(t('M0 0 h100 v100') - 2) < 0.02);
  assert.ok(Math.abs(t('M0 0 A50 50 0 0 1 100 0') - Math.PI * 50 / 100) < 0.02);
  assert.ok(t('M0 0 C0 100 100 100 100 0') < (300 / 100) - 0.5);
  assert.ok(Math.abs(t('M0 0 l100 0') - 1) < 0.01);
  M.setPen({ speed: 900, base: 0.12, min: 0.12, max: 1.6 });
});

test('setPen ignores invalid settings', () => {
  const before = M.setPen();
  const after = M.setPen({ speed: NaN, base: -1, min: 'x', ease: [1, 2], max: Infinity });
  assert.deepEqual(after, before);
});

test('continued turns report only their own layout warnings; rebase forgets cut marks', () => {
  const L = M.Layout({ w: 800, h: 600 });
  const marks = M.runCode('rect(100, 100, 200, 120);\ntext(120, 160, "Cache");\nrect(100, 240, 200, 120);\nrect(180, 110, 200, 120);', 800, 600);
  L.check(marks[0], 0); L.check(marks[1], 1); L.check(marks[2], 2);
  L.forget(2); L.take();
  L.check(marks[3], 3);
  assert.equal(marks[3].at[0], 180);
  assert.ok(marks[3].at[1] >= 100 + 120 && marks[3].at[1] < 100 + 120 + 30, 'moved straight down just below Cache');
  assert.ok(L.take().some(w => /no longer covers the box labelled "Cache"/.test(w)));
  assert.equal(L.take().length, 0);
});

test('a 3D stage is a card mark, never a screen pointer', () => {
  const st = M.runCode('figure(100, 100, 300, 300);', 800, 600)[0];
  assert.equal(st.do, 'stage3d');
  assert.equal(M.isCardMark(st), true); assert.equal(M.pointsAtScreen(st), false);
});

test('describe: a continuation line starting with * is not a heading', () => {
  const code = 'const k = 2\n  * 3;\nrect(0, 0, k, k);\ncircle(5, 5, 5);\n';
  const r = M.runCode(code, 800, 600);
  const parts = M.describe({ code, stmts: r.stmts, marks: r });
  assert.equal(parts.length, 1);
});

test('markBox handles relative paths and hugs curves', () => {
  const b = M.markBox({ do: 'path', d: 'm10 10 l50 0 l0 20', size: 0.001 });
  assert.ok(Math.abs(b[0] - 10) < 1 && Math.abs(b[2] - 50) < 2 && Math.abs(b[3] - 20) < 2, JSON.stringify(b));
  const c = M.markBox({ do: 'path', d: 'M0 0 C0 100 100 100 100 0', size: 0.001 });
  assert.ok(c[3] < 80 && c[3] > 70, JSON.stringify(c));
});

test('sliderCrank: one bounded motion, invalid calls ignored, never a tick', () => {
  const r = M.runCode(`const f = figure(100, 100, 300, 300);
const piston = f.box({ size: [1, 1, 1] }); const rod = f.cyl({ r: 0.1, h: 2 }); const crank = f.group({});
f.sliderCrank({ piston, rod, crank, radius: 0.5, rodLength: 2, period: 2 });
f.sliderCrank({ piston, rod, crank, radius: 3, rodLength: 2, period: 2 });
f.sliderCrank({ piston, rod: piston, crank, radius: 0.5, rodLength: 2, period: 2 });
f.sliderCrank({ piston, rod, crank, radius: 0.5, rodLength: 2, period: 0.1 });
f.sliderCrank({});`, 800, 600);
  const motions = r.filter(m => m.do === 'motion3d');
  assert.equal(motions.length, 1); assert.equal(motions[0].op.kind, 'sliderCrank');
  assert.equal(r.filter(m => m.do === 'tick3d').length, 0);
});

test('loft recipe keeps sections and squareness and takes the variable name', () => {
  const r = M.runCode('const f = figure(0, 0, 300, 300);\nconst hull = f.loft({ sections: [[0, 1, 0.5], [1, 0.8, 0.4]], squareness: 0.7 });', 800, 600);
  const p = r.find(m => m.do === 'part3d');
  assert.equal(p.name, 'hull');
  assert.deepEqual(JSON.parse(p.recipe), { sections: [[0, 1, 0.5], [1, 0.8, 0.4]], squareness: 0.7 });
});

test('figure camera keeps spin exactly, including 0, and passes turn and zoom', () => {
  const a = M.runCode('figure(0, 0, 300, 300, { spin: 0, turn: 30, zoom: 1.5 });', 800, 600)[0];
  assert.deepEqual(plain(a.camera), { spin: 0, turn: 30, zoom: 1.5 });
  const b = M.runCode('figure(0, 0, 300, 300, { spin: 0.37, zoom: 9 });', 800, 600)[0];
  assert.equal(b.camera.spin, 0.37); assert.equal(b.camera.zoom, 3);
});

test('a named red on a 3D part is vivid red', () => {
  const r = M.runCode('const f = figure(0, 0, 300, 300);\nconst s = f.sphere({ r: 1, mat: "red" });\ns.color = "red";', 800, 600);
  const hex = r.find(m => m.do === 'part3d').material.tint;
  const [R, Gc, B] = [1, 3, 5].map(i => parseInt(hex.slice(i, i + 2), 16));
  assert.ok(R > 200 && Gc < 80 && B < 80);
  assert.equal(r.find(m => m.do === 'motion3d').op.color, '#E23439');
});

test('streaming a large 3D program in 120-character chunks matches running it whole', () => {
  const code = fs.readFileSync(path.join(dir, '..', 'scripts', 'airplane-metal-test.js'), 'utf8');
  const whole = M.runCode(code, 1512, 982);
  assert.equal(whole.error, null);
  const s = M.Session(1512, 982), got = [];
  let early = 0;
  for (let i = 120; i < code.length; i += 120) { const u = s.update(code.slice(0, i), false); got.push(...u.marks); early += u.marks.filter(m => m.do === 'part3d').length; }
  got.push(...s.update(code, true).marks);
  const pick = l => l.filter(m => m.do === 'part3d').map(m => [m.id, m.kind, m.parent, m.recipe, m.pos, m.rotate3]);
  assert.deepEqual(plain(pick(got)), plain(pick(whole)));
  assert.ok(early > 0);
  assert.equal(s.mode, 'inc');
});

test('edits by own id, huge ranges and state text', () => {
  const r = M.runCode('rect(10, 10, 50, 50, { id: "box" });\nrecolor("box", "red");\nerase("m0-m999999999");', 800, 600);
  assert.equal(r.length, 3);
  const model = (() => { const m = r.slice(); return m; })();
  const t0 = Date.now();
  const st = M.stateText({ W: 800, H: 600, code: '', stmts: [], marks: r });
  assert.ok(Date.now() - t0 < 500);
  assert.equal(typeof st, 'string');
  assert.ok(model.length);
});
