// Pieces tests for HeyMate/mate-draw-pieces.js (spec section 14, pieces criteria), run through the engine.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

const dir = path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'HeyMate');
const engineSource = fs.readFileSync(path.join(dir, 'mate-draw-engine.js'), 'utf8');
const pieces = fs.readFileSync(path.join(dir, 'mate-draw-pieces.js'), 'utf8');
const NAMES = 'INK, button, check, cheer, clipping, connect, copyText, cross, dreamMedal, fadeAway, frame, handOff, hover, ink, inkCircle, jobTicket, label, legend, lessonTitle, nextQuestions, num, onScreen, openPage, paper, photo, plan, point, receipt, ring, scroll, sfx, showNotch, source, sources, spotlight, sticky, strike, tag, target, task, tie, tourJob, trace, tuckJobs, typeText, underline, waitForUser, write'.split(', ');
const plain = v => JSON.parse(JSON.stringify(v));
function engine(globals = {}) {
  const ctx = vm.createContext(Object.assign({ console }, globals));
  vm.runInContext(engineSource, ctx);
  return ctx.MateDraw;
}
const run = (program, globals, w = 1200, h = 800) => {
  const M = engine(globals);
  const r = M.runCode(pieces + '\n' + program, w, h, { codeStart: pieces.length + 1 });
  return { r, M, marks: plain(r.slice()) };
};
const BOX = engine();
const pills = marks => marks.filter(m => m.do === 'path' && m.snd === 'gel-pop').map(m => {
  const b = BOX.markBox(Object.assign({}, m, { size: 0.001 }));
  return [b[0] + 0.5, b[1] + 0.5, b[0] + b[2] - 0.5, b[1] + b[3] - 0.5];
});

test('the pieces are one statement defining exactly the public names', () => {
  const M = engine();
  assert.equal(M.statementEnds(pieces.replace(/^(\/\/.*\n)+/, ''), true).length, 1);
  for (const n of NAMES) assert.equal(M.runCode(pieces + `\nif (typeof ${n} === 'undefined') throw new Error('missing');`, 800, 600).error, null, n);
  for (const leak of ['pill', 'PAL', 'guard', 'freeSpot', 'A', 'P', 'S', 'U', 'HOST']) {
    assert.equal(M.runCode(pieces + `\nif (typeof ${leak} !== 'undefined') throw new Error('leak');`, 800, 600).error, null, leak);
  }
  assert.equal(M.runCode(pieces + '\nlessonTitle("x"); plan("y"); task("z"); waitForUser(); onScreen();', 800, 600).length, 0);
});

test('programs that declare helper-like names do not change pill placement', () => {
  const base = 'label(200, 200, "Alpha"); label(200, 200, "Beta");';
  const a = run(base).marks;
  const b = run('const pills = [[0,0,9999,9999]]; var placed = []; let PAL = {}; function freeSpot() { return [0,0,0,0]; }\n' + base).marks;
  assert.equal(JSON.stringify(a), JSON.stringify(b));
});

test('twelve labelled rings in a tight grid give twelve non-overlapping pills', () => {
  const prog = Array.from({ length: 12 }, (_, i) => `ring(${100 + (i % 4) * 70}, ${100 + Math.floor(i / 4) * 50}, 40, 30, "item ${i}");`).join('\n');
  const ps = pills(run(prog).marks);
  assert.equal(ps.length, 12);
  for (let i = 0; i < ps.length; i++) for (let j = i + 1; j < ps.length; j++) {
    const a = ps[i], b = ps[j];
    assert.ok(!(a[0] < b[2] && b[0] < a[2] && a[1] < b[3] && b[1] < a[3]), `pills ${i} and ${j} overlap`);
  }
});

test('trace with fill tints in exactly the ink hex', () => {
  const m = run('trace([[10,10],[200,10],[200,100]], { fill: true });', { __mateInk: '#26c281' }).marks.find(x => x.role === 'trace');
  assert.equal(m.fill, '#26C281');
});

test('a tilted sticky keeps its fold on the sheet', () => {
  const { marks } = run('sticky(300, 200, "Remember", "mint", { tilt: 8 });');
  const body = marks.find(m => m.do === 'poly' && m.snd === 'sticky-press'), fold = marks.find(m => m.fold);
  const inside = (p, poly) => { let c = false; for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) { const a = poly[i], b = poly[j]; if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) c = !c; } return c; };
  const cx = fold.pts.reduce((s, p) => s + p[0], 0) / 3, cy = fold.pts.reduce((s, p) => s + p[1], 0) / 3;
  assert.ok(inside([cx, cy], body.pts));
  for (const p of fold.pts) assert.ok(body.pts.some(q => Math.hypot(q[0] - p[0], q[1] - p[1]) < 1e-6) || inside(p, body.pts));
});

test('pill width follows characters; CJK is much wider', () => {
  const w = text => { const p = pills(run(`label(300, 300, "${text}");`).marks)[0]; return p[2] - p[0]; };
  assert.ok(w('abcdefghijkl') > w('abcd'));
  assert.ok(w('漢字漢字漢字漢字') > 1.5 * w('abcdefgh'));
});

test('odd inputs draw what they can and later statements still run', () => {
  const odd = ['label(10, 10, null)', 'ink([], { label: "x" })', 'ink(null)', 'trace(null)', 'tie(null, [1, 2])', 'sources(1, 2, "nope")', 'legend(1, 2, 7)',
    'receipt(10, 10, "T", null)', 'button({}, "Go", { open: "https://x.io" })', 'button(null)', 'sticky(10, 10)', 'spotlight({ pad: 4 })', 'nextQuestions("x")',
    'photo()', 'paper()', 'jobTicket()', 'dreamMedal()', 'connect(null, null)', 'point()', 'target()', 'frame({})', 'clipping()', 'cheer()', 'sfx("unknown")'];
  const { r } = run(odd.join(';\n') + ';\ntext(5, 50, "after");');
  assert.equal(r.error, null);
  assert.ok(plain(r.slice()).some(m => m.do === 'text' && m.text === 'after'));
});

test('host hooks: target signal, one open button, paper window, card hook, upper-case ink', () => {
  const flags = { __hostDrawsPointers: true, __hostDrawsButtons: true, __hostDrawsWindows: true, __hostDrawsMarquee: true, __mateInk: '#d4a017' };
  const { marks, r } = run('target(100, 100, 80, 30, "Save");\nbutton(300, 300, "Visit", { open: "https://example.com" });\nconst p = paper(400, 100, 500, 400, { title: "Notes" });\nif (typeof __card3d !== "function") throw new Error("no hook");\ntext(10, 700, INK);', flags);
  assert.equal(r.error, null);
  const targets = marks.filter(m => m.role === 'target');
  assert.equal(targets.length, 1); assert.equal(targets[0].do, 'dot'); assert.deepEqual(targets[0].box, [100, 100, 80, 30]);
  const buttons = marks.filter(m => m.role === 'button');
  assert.equal(buttons.length, 1); assert.equal(JSON.parse(buttons[0].payload).kind, 'open');
  assert.ok(marks.some(m => m.do === 'window' && m.role === 'paper'));
  assert.equal(marks[marks.length - 1].text, '#D4A017');
});

test('fresh fingerprints: screen, card and tour pieces under three host settings are stable', () => {
  const sets = {
    screen: 'point(100,100,"a"); target(200,100,60,30,"b"); hover(300,100,60,30); frame(50,200,300,120,"c"); ring(400,200,90,30,"d"); underline(10,400,80); check(50,450); cross(90,450); strike(10,500,60); scroll(200,500,"up"); connect([10,10],[90,90],{label:"e"}); write(400,400,"hi"); num(500,500,3); ink([[1,1],[50,60]],{arrow:true});',
    card: 'const p = paper(40,40,600,500,{title:"t",heading:"H",subtitle:"s"}); sticky(700,60,"note","peach"); photo(700,300,160,120,"cat","Cat",{subtitle:"x"}); receipt(40,600,"R",["a","b"]); clipping(300,600,240,"T","body","src"); legend(600,600,[["red","hot"]]); sources(40,560,[["https://a.org","A"]]); dreamMedal(900,600,"1st",{caption:"c"});',
    tour: 'tourJob(10,10,100,50,"x"); tuckJobs("y"); showNotch(["Mail"]); fadeAway(); nextQuestions([{text:"q",plan:"p"}]); jobTicket(100,100,{title:"Job",steps:["a","b"],time:"2 min",button:"Go"}); typeText(10,10,"t"); copyText(1,1,"c"); openPage(1,1,"https://x.io"); handOff(1,1,"do it"); sfx("tada"); cheer(500,500);',
  };
  const hosts = [{}, { __mateInk: '#D4A017', __canvasUnitPoints: 2 }, { __hostDrawsWindows: true, __hostDrawsMarquee: true }];
  const strip = m => JSON.stringify(m, (k, v) => (k === 'scrollAnchor' ? undefined : typeof v === 'number' ? Math.round(v * 10) / 10 : v));
  for (const [name, prog] of Object.entries(sets)) for (const g of hosts) {
    const a = run(prog, g), b = run(prog, g);
    assert.equal(a.r.error, null, name);
    assert.ok(a.marks.length > 0, name);
    assert.equal(a.marks.map(strip).join('\n'), b.marks.map(strip).join('\n'), name);
  }
});
