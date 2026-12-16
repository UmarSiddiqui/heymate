// Part builder (HeyMate/mate-three-parts.js) and geometry kernel (HeyMate/mate-three.js) tests.
// Run: node --test scripts/three_parts_tests.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import test from 'node:test';
import vm from 'node:vm';

const sources = new URL('../HeyMate/', import.meta.url);
const kernelSource = fs.readFileSync(new URL('mate-three.js', sources), 'utf8');
const builderSource = fs.readFileSync(new URL('mate-three-parts.js', sources), 'utf8');
const context = vm.createContext({ console });
vm.runInContext(kernelSource, context);
vm.runInContext(builderSource, context);
const build = (kind, recipe) => context.mateThreeBuild(kind, recipe === undefined ? '{}' : JSON.stringify(recipe));
const PI = Math.PI;

// Weld coincident points (with a tolerance) and count how often each undirected edge is used.
function analyse(part) {
  const p = part.positions, idx = part.indices, cell = 1e-5, grid = new Map(), id = [];
  const welded = [];
  for (let v = 0; v < p.length / 3; v++) {
    const q = [p[v * 3], p[v * 3 + 1], p[v * 3 + 2]], key = q.map(x => Math.round(x / cell));
    let found = -1;
    for (let dx = -1; dx <= 1 && found < 0; dx++) for (let dy = -1; dy <= 1 && found < 0; dy++) for (let dz = -1; dz <= 1 && found < 0; dz++) {
      for (const w of grid.get([key[0] + dx, key[1] + dy, key[2] + dz].join()) || []) {
        if (Math.hypot(q[0] - welded[w][0], q[1] - welded[w][1], q[2] - welded[w][2]) < cell) { found = w; break; }
      }
    }
    if (found < 0) { found = welded.length; welded.push(q); const k = key.join(); grid.set(k, [...(grid.get(k) || []), found]); }
    id.push(found);
  }
  const edges = new Map();
  let volume = 0, agree = 0;
  for (let t = 0; t < idx.length; t += 3) {
    const [a, b, c] = [idx[t], idx[t + 1], idx[t + 2]];
    for (const [x, y] of [[a, b], [b, c], [c, a]]) {
      const key = Math.min(id[x], id[y]) + ',' + Math.max(id[x], id[y]);
      edges.set(key, (edges.get(key) || 0) + 1);
    }
    const P = k => [p[k * 3], p[k * 3 + 1], p[k * 3 + 2]], A = P(a), B = P(b), C = P(c);
    const e1 = A.map((v, i) => B[i] - v), e2 = A.map((v, i) => C[i] - v);
    const n = [e1[1] * e2[2] - e1[2] * e2[1], e1[2] * e2[0] - e1[0] * e2[2], e1[0] * e2[1] - e1[1] * e2[0]];
    volume += (A[0] * (B[1] * C[2] - B[2] * C[1]) - A[1] * (B[0] * C[2] - B[2] * C[0]) + A[2] * (B[0] * C[1] - B[1] * C[0])) / 6;
    for (const k of [a, b, c]) if (n[0] * part.normals[k * 3] + n[1] * part.normals[k * 3 + 1] + n[2] * part.normals[k * 3 + 2] > 0) agree++;
  }
  const open = [...edges.values()].filter(count => count === 1).length;
  return { open, volume, facing: agree / idx.length };
}
function extent(part) {
  const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity];
  for (let i = 0; i < part.positions.length; i += 3) for (let k = 0; k < 3; k++) {
    lo[k] = Math.min(lo[k], part.positions[i + k]); hi[k] = Math.max(hi[k], part.positions[i + k]);
  }
  return { lo, hi };
}
const near = (a, b, tolerance, message) => assert.ok(Math.abs(a - b) <= tolerance, `${message}: ${a} vs ${b}`);

// [kind, recipe, expected volume or [min, max]]
const helix = (R, h, n) => n * Math.hypot(2 * PI * R, h / n);
const SOLIDS = [
  ['box', { w: 1, h: 2, d: 0.5 }, 1],
  ['box', { size: [1, 1, 1], bevel: 0.1 }, 0.8 ** 3 + 2 * 0.1 * 3 * 0.64 + PI * 0.01 * 2.4 + 4 / 3 * PI * 0.001],
  ['cyl', { r: 0.5, h: 1 }, PI * 0.25],
  ['cyl', { r: 0.5, top: 0.3, h: 1, bevel: 0.05 }, [0.97 * PI / 3 * (0.25 + 0.15 + 0.09), PI / 3 * (0.25 + 0.15 + 0.09)]],
  ['cyl', { r: 0.5, h: 1, arc: 90 }, PI * 0.25 / 4],
  ['cone', { r: 0.5, h: 1, bevel: 0.05 }, [0.97 * PI * 0.25 / 3, PI * 0.25 / 3]],
  ['tube', { r: 1, inner: 0.7, h: 1 }, PI * (1 - 0.49)],
  ['tube', { r: 1, inner: 0.7, h: 1, bevel: 0.05, axis: 'x' }, [0.97 * PI * 0.51, PI * 0.51]],
  ['arrow', { points: [[0, 0, 0], [1, 0.4, 0], [2, 0, 0.3]], r: 0.04 }, [0.004, 0.03]],
  ['arrow', { points: [[1, 1, 1], [1, 1, 1]] }, [0.001, 0.02]],
  ['lathe', { profile: [[0, 0], [0.5, 0], [0.5, 1], [0.2, 1.4], [0, 1.4]] }, PI * 0.25 + PI / 3 * 0.4 * (0.25 + 0.1 + 0.04)],
  ['sphere', { r: 0.5 }, 4 / 3 * PI * 0.125],
  ['sphere', { r: 1, dome: true, thick: 0.1 }, 2 / 3 * PI * (1 - 0.729)],
  ['torus', { r: 1 }, 2 * PI * PI * 1 * 0.04],
  ['torus', { r: 1, tube: 0.2, arc: 180 }, PI * PI * 0.04],
  ['capsule', { r: 0.3, h: 1 }, PI * 0.09 + 4 / 3 * PI * 0.027],
  ['pipe', { points: [[0, 0, 0], [1, 0, 0]], r: 0.1 }, PI * 0.01 + 4 / 3 * PI * 0.001],
  ['pipe', { points: [[1, 0, 0], [0, 0, 1], [-1, 0, 0], [0, 0, -1]], r: 0.05, closed: true }, [PI * 0.0025 * 5.5, PI * 0.0025 * 6.6]],
  ['spring', { r: 0.5, h: 2, coils: 4, wire: 0.05 }, PI * 0.0025 * helix(0.5, 2, 4) + 4 / 3 * PI * 0.05 ** 3],
  ['gear', { r: 1, teeth: 12, w: 0.3, hole: 0.2 }, [PI * (0.84 ** 2 - 0.04) * 0.3, PI * (1 - 0.04) * 0.4]],
  ['extrude', { shape: [[0, 0], [1, 0], [1, 1], [0, 1]], depth: 0.5 }, [0.5, 0.62]],
  ['blob', { r: 1, lumps: 0.2, seed: 3 }, [4 / 3 * PI * 0.7, 4 / 3 * PI * 1.4]],
  ['blob', { balls: [[0, 0, 0, 0.5], [0.6, 0, 0, 0.4]], sticks: [[0, 0, 0, 0, 1, 0, 0.2]] }, [4 / 3 * PI * 0.125, 1.5]],
  ['blob', { balls: [{ at: [0, 0, 0], r: 0.5 }, { at: [0.5, 0.3, 0], r: 0.3 }] }, [4 / 3 * PI * 0.125, 4 / 3 * PI * 0.152 * 1.3]],
  ['poly', { faces: 12, r: 0.5, detail: 1 }, [0.3, 4 / 3 * PI * 0.125]],
  ['box', { size: [1, 1, 1], stretch: [2, 1, -0.5], mirror: [-1, 1, 1] }, 1],
  ['cyl', { r: 0.5, h: 1, open: true, thick: 0.1 }, PI * (0.25 - 0.16)],
  ['sphere', { r: 1, thick: 0.2 }, 4 / 3 * PI * (1 - 0.512)],
];

test('kind list and unknown kinds', () => {
  assert.deepEqual([...context.mateThreeKinds].sort(), ['arrow', 'blob', 'box', 'capsule', 'cone', 'cyl', 'cylinder', 'extrude',
    'gear', 'lathe', 'loft', 'pipe', 'poly', 'sphere', 'spring', 'surface', 'torus', 'tube']);
  for (const kind of ['ring', 'toString', 'constructor', '__proto__']) assert.throws(() => build(kind), { message: `unknown 3D part "${kind}"` });
});

test('solids are closed, face outward and hold their volume', () => {
  for (const [kind, recipe, expected] of SOLIDS) {
    const name = kind + ' ' + JSON.stringify(recipe), result = analyse(build(kind, recipe));
    assert.equal(result.open, 0, name + ' has open edges');
    assert.ok(result.facing >= 0.995, name + ' facing ' + result.facing);
    if (Array.isArray(expected)) assert.ok(result.volume >= expected[0] && result.volume <= expected[1], `${name} volume ${result.volume}`);
    else near(result.volume, expected, expected * 0.02, name + ' volume');
  }
});

test('sheets stay open only at their rims', () => {
  const rims = (part, n) => assert.equal(analyse(part).open, n);
  rims(build('cyl', { r: 0.5, h: 1, open: true }), 96);
  rims(build('sphere', { r: 0.5, dome: true }), 48);
  rims(build('surface', { grid: [[[0, 0, 0], [1, 0, 0], [2, 0, 0]], [[0, 1, 0], [1, 1, 0], [2, 1, 0]], [[0, 2, 0], [1, 2, 0], [2, 2, 0]]] }), 8);
});

test('sizes, axes and centring', () => {
  const b = extent(build('box', { w: 1, h: 2, d: 0.5 }));
  assert.deepEqual([...b.lo, ...b.hi].map(v => Math.round(v * 1e6) / 1e6), [-0.5, -1, -0.25, 0.5, 1, 0.25]);
  const c = extent(build('cyl', { r: 0.3, h: 2, axis: 'x' }));
  near(c.hi[0] - c.lo[0], 2, 1e-5, 'cylinder length'); near(c.hi[1], 0.3, 1e-3, 'cylinder radius');
  const k = extent(build('cone', { r: 0.5, h: 1, axis: '-y' }));
  near(k.lo[1], -0.5, 1e-5, 'cone'); near(k.hi[1], 0.5, 1e-5, 'cone');
  const g = extent(build('gear', { r: 1, w: 0.3, bevel: 0.02 }));
  near(g.hi[0], 1, 0.01, 'gear rim'); near(g.hi[2] - g.lo[2], 0.34, 1e-4, 'gear width');
  const p = extent(build('pipe', { points: [[0, 0, 0], [1, 0, 0]], r: 0.1 }));
  near(p.lo[0], -0.1, 1e-4, 'pipe start'); near(p.hi[0], 1.1, 1e-4, 'pipe end');
  const t = extent(build('torus', { r: 1 }));
  near(t.hi[0], 1.2, 1e-3, 'torus outer'); near(t.hi[1], 0.2, 1e-3, 'torus tube');
  near(extent(build('torus', { r: 1, tube: 0.1 })).hi[1], 0.1, 1e-3, 'explicit tube');
});

test('loft sections, squareness, axis and absurd input', () => {
  for (const squareness of [2, 4, 6]) {
    const sections = [[-1, 0.5, 0.3, 0], [0, 0.6, 0.4, 0.1], [1, 0.2, 0.1, 0.2]];
    const part = build('loft', { sections, squareness }), r = analyse(part);
    assert.equal(r.open, 0); assert.ok(r.facing >= 0.995 && r.volume > 0);
    for (const [z, w, h, cy] of sections) {
      const ring = [];
      for (let i = 0; i < part.positions.length; i += 3) if (Math.abs(part.positions[i + 2] - z) < 1e-6) ring.push([...part.positions.subarray(i, i + 3)]);
      near(Math.max(...ring.map(q => q[0])), w, 1e-5, 'half width');
      near(Math.max(...ring.map(q => q[1])), cy + h, 1e-5, 'top'); near(Math.min(...ring.map(q => q[1])), cy - h, 1e-5, 'bottom');
    }
    const turned = build('loft', { sections, squareness, axis: 'x', mirror: [-1, 1, 1] }), e = extent(turned);
    near(e.hi[0] - e.lo[0], 2, 1e-5, 'turned length'); near(analyse(turned).volume, r.volume, r.volume * 1e-4, 'turned volume');
  }
  near(analyse(build('loft', { sections: [[0, 0.5, 0.25], [2, 0.5, 0.25]] })).volume, PI * 0.125 * 2, PI * 0.25 * 0.02, 'elliptic cylinder');
  const absurd = Array.from({ length: 10000 }, (_, i) => [i, 1 + (i % 3), 1]);
  for (const sections of [['x', null, [1, 2]], [[0, 1, 1], [0, 1, 1]], [[1, 1, 1], [0, 1, 1]], absurd]) {
    const part = build('loft', { sections, seg: 1e9 });
    assert.ok(part.positions.length / 3 < 9000 && part.positions.every(Number.isFinite));
    assert.equal(analyse(part).open, 0);
  }
});

test('determinism, packing and bad recipes', () => {
  for (const [kind, recipe] of SOLIDS) {
    const a = build(kind, recipe), b = build(kind, recipe);
    assert.deepEqual(a.positions, b.positions); assert.deepEqual(a.indices, b.indices);
    assert.ok([a.positions, a.normals, a.samples].every(x => x.constructor.name === "Float32Array") && a.indices.constructor.name === "Uint32Array");
    assert.equal(a.positions.length, a.normals.length);
    assert.ok(a.samples.length <= 1800);
    const count = a.positions.length / 3;
    assert.ok(a.indices.every(i => i < count));
    for (let i = 0; i < a.normals.length; i += 3) near(Math.hypot(a.normals[i], a.normals[i + 1], a.normals[i + 2]), 1, 1e-4, 'unit normal');
  }
  const bad = [['pipe', { points: [] }], ['pipe', { points: [[1, 1, 1], [1, 1, 1]] }], ['arrow', { points: 7 }], ['lathe', { profile: [3] }],
    ['extrude', { d: 'M 0 0 L 10 0 L' }], ['extrude', { d: 'M0 0 A 0 0 0 0 1 50 0 L 50 50 Z' }], ['surface', { grid: [[[0, 0, 0], [1, 0, 0]]] }],
    ['blob', { balls: [[0, 0, 0, -1]] }], ['gear', { teeth: 'many' }], ['box', null], ['sphere', 'nonsense']];
  for (const [kind, recipe] of bad) {
    const part = context.mateThreeBuild(kind, recipe === 'nonsense' ? '{oops' : JSON.stringify(recipe));
    assert.ok(part.positions.length > 0 && part.positions.every(Number.isFinite), kind + ' ' + JSON.stringify(recipe));
  }
});

test('svg outlines with holes, and the detail ceiling', () => {
  const d = 'M0 0 H80 V80 H0 Z M40 20 A20 20 0 0 1 40 60 A20 20 0 0 1 40 20 Z';
  const holed = build('extrude', { d, depth: 0.3 }), plain = build('extrude', { d: 'M0 0 H80 V80 H0 Z', depth: 0.3 });
  const e = extent(holed);
  near(e.hi[0] - e.lo[0], 0.8, 0.01, 'svg width');
  const r = analyse(holed);
  assert.equal(r.open, 0);
  near(analyse(plain).volume - r.volume, PI * 0.04 * 0.33, 0.006, 'hole volume (with bevel)');
  const big = Array.from({ length: 400 }, (_, i) => Array.from({ length: 400 }, (_, j) => [i, 0, j]));
  assert.throws(() => build('surface', { grid: big }), /too detailed/);
});

test('kernel exports exactly what the builder uses and matches its build', () => {
  const used = new Set(builderSource.match(/\b(?:L|lib\(\))\.([A-Z]\w+)/g).map(s => s.replace(/^.*\./, '')));
  used.add('SimplexNoise');
  assert.deepEqual(Object.keys(context.MateThreeLib).sort(), [...used].sort());
  const kernel = new URL('three-kernel/', import.meta.url);
  if (!fs.existsSync(new URL('node_modules/three/package.json', kernel))) return;
  execFileSync(process.execPath, ['build.mjs', '--check'], { cwd: kernel.pathname, stdio: 'pipe' });
});
