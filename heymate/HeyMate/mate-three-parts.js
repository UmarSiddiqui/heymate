// HeyMate's 3D part builder: turns a part kind and its recipe (JSON text) into triangle arrays for mate-stage3d.js.
// Classic script; defines only globalThis.mateThreeBuild and globalThis.mateThreeKinds. Geometry helpers that are not
// written here come from globalThis.MateThreeLib (mate-three.js, a generated slice of three.js).
(function () {
  'use strict';
  const MAX_VERTICES = 100000;
  const KINDS = ['arrow', 'blob', 'box', 'capsule', 'cone', 'cyl', 'cylinder', 'extrude', 'gear', 'lathe', 'loft',
    'pipe', 'poly', 'sphere', 'spring', 'surface', 'torus', 'tube'];
  const PI = Math.PI, TAU = 2 * Math.PI;
  const lib = () => globalThis.MateThreeLib;

  // ---------- reading recipes: never throw on bad values ----------
  const num = (value, fallback) => {
    const n = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
    return typeof n === 'number' && Number.isFinite(n) ? n : fallback;
  };
  const positive = (value, fallback) => { const n = num(value, NaN); return n > 0 ? n : fallback; };
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  const point3 = v => {
    if (!Array.isArray(v) || v.length < 3) return null;
    const p = [num(v[0], NaN), num(v[1], NaN), num(v[2], NaN)];
    return p.every(Number.isFinite) ? p : null;
  };
  const point2 = v => {
    if (!Array.isArray(v) || v.length < 2) return null;
    const p = [num(v[0], NaN), num(v[1], NaN)];
    return p.every(Number.isFinite) ? p : null;
  };
  const list = (v, max) => (Array.isArray(v) ? v.slice(0, max) : []);
  const dedupe = (points, closed) => {
    const out = [];
    for (const p of points) if (!out.length || dist(out[out.length - 1], p) > 1e-9) out.push(p);
    if (closed) while (out.length > 1 && dist(out[0], out[out.length - 1]) <= 1e-9) out.pop();
    return out;
  };

  // ---------- small vector maths on plain arrays ----------
  const sub = (a, b) => a.map((x, i) => x - b[i]);
  const add = (a, b) => a.map((x, i) => x + b[i]);
  const scale = (a, s) => a.map(x => x * s);
  const dot = (a, b) => a.reduce((s, x, i) => s + x * b[i], 0);
  const cross = (a, b) => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  const length = a => Math.sqrt(dot(a, a));
  const dist = (a, b) => length(sub(a, b));
  const unit = (a, fallback = [0, 1, 0]) => { const l = length(a); return l > 1e-12 ? scale(a, 1 / l) : fallback; };

  // ---------- triangle soup: 9 position, 6 uv numbers and a smoothing group per triangle ----------
  const soup = () => ({ p: [], uv: [], g: [], n: null });
  function tri(s, a, b, c, ua, ub, uc, group = 0, na, nb, nc) {
    const e1x = b[0] - a[0], e1y = b[1] - a[1], e1z = b[2] - a[2];
    const e2x = c[0] - a[0], e2y = c[1] - a[1], e2z = c[2] - a[2];
    const cx = e1y * e2z - e1z * e2y, cy = e1z * e2x - e1x * e2z, cz = e1x * e2y - e1y * e2x;
    const area = Math.sqrt(cx * cx + cy * cy + cz * cz);
    const l1 = Math.sqrt(e1x * e1x + e1y * e1y + e1z * e1z), l2 = Math.sqrt(e2x * e2x + e2y * e2y + e2z * e2z);
    if (!(area > 1e-10 * l1 * l2)) return;                       // zero-area triangles are left out
    s.p.push(a[0], a[1], a[2], b[0], b[1], b[2], c[0], c[1], c[2]);
    s.uv.push(ua[0], ua[1], ub[0], ub[1], uc[0], uc[1]);
    s.g.push(group);
    if (s.n) s.n.push(...na, ...nb, ...nc);
  }
  // Rows of points joined into quads. Faces point along (next column - this one) x (next row - this one).
  function grid(s, rows, uvAt, wrap, group = 0) {
    const cols = rows[0].length, quads = wrap ? cols : cols - 1;
    for (let i = 0; i + 1 < rows.length; i++) {
      for (let j = 0; j < quads; j++) {
        const k = (j + 1) % cols;
        const A = rows[i][j], B = rows[i][k], C = rows[i + 1][j], D = rows[i + 1][k];
        const ua = uvAt(i, j), ub = uvAt(i, j + 1), uc = uvAt(i + 1, j), ud = uvAt(i + 1, j + 1);
        tri(s, A, B, C, ua, ub, uc, group);
        tri(s, B, D, C, ub, ud, uc, group);
      }
    }
  }
  function append(target, source, groupOffset = 0, flip = false) {
    for (let t = 0; t < source.g.length; t++) {
      const p = source.p.slice(t * 9, t * 9 + 9), u = source.uv.slice(t * 6, t * 6 + 6);
      const order = flip ? [0, 2, 1] : [0, 1, 2];
      for (const c of order) { target.p.push(p[c * 3], p[c * 3 + 1], p[c * 3 + 2]); target.uv.push(u[c * 2], u[c * 2 + 1]); }
      target.g.push(source.g[t] + groupOffset);
    }
  }
  const flipAll = s => { const copy = soup(); append(copy, s, 0, true); s.p = copy.p; s.uv = copy.uv; if (s.n) s.n = null; };
  function signedVolume(s) {
    let v = 0;
    for (let i = 0; i < s.p.length; i += 9) {
      const a = s.p.slice(i, i + 3), b = s.p.slice(i + 3, i + 6), c = s.p.slice(i + 6, i + 9);
      v += dot(a, cross(b, c)) / 6;
    }
    return v;
  }
  // Convex shapes centred on the origin: turn every triangle to face away from the centre.
  function faceOut(s, from = 0) {
    for (let t = from; t < s.g.length; t++) {
      const i = t * 9, p = s.p;
      const a = [p[i], p[i + 1], p[i + 2]], b = [p[i + 3], p[i + 4], p[i + 5]], c = [p[i + 6], p[i + 7], p[i + 8]];
      if (dot(cross(sub(b, a), sub(c, a)), add(add(a, b), c)) >= 0) continue;
      for (let k = 0; k < 3; k++) [p[i + 3 + k], p[i + 6 + k]] = [p[i + 6 + k], p[i + 3 + k]];
      const u = s.uv, j = t * 6;
      for (let k = 0; k < 2; k++) [u[j + 2 + k], u[j + 4 + k]] = [u[j + 4 + k], u[j + 2 + k]];
    }
  }

  // ---------- welding, crease normals, packing ----------
  function weld(s) {
    const ids = new Map(), corner = new Int32Array(s.g.length * 3), points = [];
    for (let c = 0; c < corner.length; c++) {
      const x = Math.fround(s.p[c * 3]), y = Math.fround(s.p[c * 3 + 1]), z = Math.fround(s.p[c * 3 + 2]);
      const key = x + ',' + y + ',' + z;
      let id = ids.get(key);
      if (id === undefined) { id = points.length; ids.set(key, id); points.push([s.p[c * 3], s.p[c * 3 + 1], s.p[c * 3 + 2]]); }
      corner[c] = id;
    }
    const faces = [];
    for (let t = 0; t < s.g.length; t++) {
      const a = points[corner[t * 3]], b = points[corner[t * 3 + 1]], c = points[corner[t * 3 + 2]];
      const n = unit(cross(sub(b, a), sub(c, a)), [0, 0, 0]);
      const angle = (p, q, r) => Math.acos(clamp(dot(unit(sub(q, p), [1, 0, 0]), unit(sub(r, p), [1, 0, 0])), -1, 1));
      faces.push({ n, w: [angle(a, b, c), angle(b, c, a), angle(c, a, b)] });
    }
    const around = points.map(() => []);
    for (let c = 0; c < corner.length; c++) around[corner[c]].push(c);
    return { corner, points, faces, around };
  }

  function finish(s, creaseDegrees) {
    if (!s.g.length) throw Error('3D part has no surface');
    const w = weld(s), cosCrease = Math.cos(creaseDegrees * PI / 180);
    const keys = new Map(), positions = [], normals = [], uvs = [], indices = [];
    for (let c = 0; c < w.corner.length; c++) {
      const t = Math.floor(c / 3), v = w.corner[c], face = w.faces[t];
      let n;
      if (s.n) n = unit([s.n[c * 3], s.n[c * 3 + 1], s.n[c * 3 + 2]], face.n);
      else {
        n = [0, 0, 0];
        for (const other of w.around[v]) {
          const u = Math.floor(other / 3), f = w.faces[u];
          if (s.g[u] !== s.g[t] || dot(f.n, face.n) < cosCrease) continue;
          const weight = f.w[other % 3];
          n[0] += f.n[0] * weight; n[1] += f.n[1] * weight; n[2] += f.n[2] * weight;
        }
        n = unit(n, face.n);
      }
      const uv = [s.uv[c * 2], s.uv[c * 2 + 1]];
      const key = v + '|' + n.map(Math.fround).join(',') + '|' + uv.map(Math.fround).join(',');
      let index = keys.get(key);
      if (index === undefined) {
        index = positions.length / 3;
        keys.set(key, index);
        positions.push(...w.points[v]); normals.push(...n); uvs.push(...uv);
        if (index >= MAX_VERTICES) throw Error('3D part is too detailed');
      }
      indices.push(index);
    }
    return { positions, normals, uvs, indices };
  }

  // Planar texture coordinates from the bounding box, for kinds without their own.
  function planarUV(s) {
    let lo = [Infinity, Infinity], hi = [-Infinity, -Infinity];
    for (let i = 0; i < s.p.length; i += 3) for (let k = 0; k < 2; k++) { lo[k] = Math.min(lo[k], s.p[i + k]); hi[k] = Math.max(hi[k], s.p[i + k]); }
    s.uv = [];
    for (let i = 0; i < s.p.length; i += 3) s.uv.push((s.p[i] - lo[0]) / ((hi[0] - lo[0]) || 1), (s.p[i + 1] - lo[1]) / ((hi[1] - lo[1]) || 1));
  }

  // ---------- thick: a wall measured inward along the surface ----------
  function thicken(s, amount) {
    let lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity];
    for (let i = 0; i < s.p.length; i += 3) for (let k = 0; k < 3; k++) { lo[k] = Math.min(lo[k], s.p[i + k]); hi[k] = Math.max(hi[k], s.p[i + k]); }
    const extents = sub(hi, lo).filter(e => e > 1e-6);
    const t = Math.min(amount, 0.45 * Math.min(...extents));
    if (!(t > 0)) return s;
    const w = weld(s);
    const inner = w.points.map((p, v) => {
      let n = [0, 0, 0];
      for (const c of w.around[v]) n = add(n, scale(w.faces[Math.floor(c / 3)].n, w.faces[Math.floor(c / 3)].w[c % 3]));
      n = unit(n, [0, 0, 0]);
      let least = 1;
      for (const c of w.around[v]) least = Math.min(least, dot(n, w.faces[Math.floor(c / 3)].n));
      return sub(p, scale(n, t / Math.max(0.35, least)));
    });
    const out = soup(), groups = Math.max(...s.g) + 1;
    append(out, s);
    const edges = new Map();
    for (let f = 0; f < w.faces.length; f++) {
      const c = [w.corner[f * 3], w.corner[f * 3 + 1], w.corner[f * 3 + 2]];
      const u = s.uv.slice(f * 6, f * 6 + 6), uv = k => [u[k * 2], u[k * 2 + 1]];
      tri(out, inner[c[0]], inner[c[2]], inner[c[1]], uv(0), uv(2), uv(1), s.g[f] + groups);
      for (let k = 0; k < 3; k++) {
        const a = c[k], b = c[(k + 1) % 3];
        const back = a + ',' + b, forth = b + ',' + a;
        if (edges.has(forth)) edges.delete(forth); else edges.set(back, [a, b, uv(k)]);
      }
    }
    for (const [a, b, uv] of edges.values()) {                // close the open rims with a strip
      tri(out, w.points[b], w.points[a], inner[a], uv, uv, uv, 2 * groups);
      tri(out, w.points[b], inner[a], inner[b], uv, uv, uv, 2 * groups);
    }
    return out;
  }

  // ---------- revolved shapes ----------
  // profile: [[radius, y], ...] counter-clockwise when closed through the axis; revolved from +z toward +x.
  function revolve(profile, { closed, arc = 360, seg = 48 }) {
    let pts = profile.map(([r, y]) => [Math.max(0, r), y]);
    const ring = closed ? pts : [...pts, [0, pts[pts.length - 1][1]], [0, pts[0][1]]];
    let area = 0;
    for (let i = 0; i < ring.length; i++) { const a = ring[i], b = ring[(i + 1) % ring.length]; area += a[0] * b[1] - b[0] * a[1]; }
    if (area < 0) pts = pts.slice().reverse();
    const full = arc >= 359.999, a = Math.min(arc, 360) * PI / 180;
    const S = full ? seg : Math.max(3, Math.ceil(seg * arc / 360));
    const angles = Array.from({ length: full ? S : S + 1 }, (_, j) => a * j / S);
    const sin = angles.map(Math.sin), cos = angles.map(Math.cos);
    const at = ([r, y], j) => (r === 0 ? [0, y, 0] : [r * sin[j], y, r * cos[j]]);
    let ylo = Infinity, yhi = -Infinity;
    for (const p of pts) { ylo = Math.min(ylo, p[1]); yhi = Math.max(yhi, p[1]); }
    const v = y => (y - ylo) / ((yhi - ylo) || 1);
    const rows = (closed ? [...pts, pts[0]] : pts).map(p => angles.map((_, j) => at(p, j)));
    const ys = (closed ? [...pts, pts[0]] : pts).map(p => p[1]);
    const s = soup();
    grid(s, rows, (i, j) => [j / S, v(ys[i])], full);
    if (closed && !full) {                                    // flat faces where a wedge is cut
      const L = lib(), contour = dedupe(pts, true);
      const faces = L.ShapeUtils.triangulateShape(contour.map(([x, y]) => new L.Vector2(x, y)), []);
      for (const [side, j] of [[-1, 0], [1, S]]) {
        const want = scale([cos[j], 0, -sin[j]], side);
        for (const f of faces) {
          let [p, q, r] = f.map(k => at(contour[k], j));
          let [up, uq, ur] = f.map(k => [j / S, v(contour[k][1])]);
          if (dot(cross(sub(q, p), sub(r, p)), want) < 0) { [q, r] = [r, q]; [uq, ur] = [ur, uq]; }
          tri(s, p, q, r, up, uq, ur, side < 0 ? 1 : 2);
        }
      }
    }
    return s;
  }
  // Round the corners of a (radius, y) outline. Corners on the axis stay put.
  function fillet(pts, radii, closed) {
    const out = [], n = pts.length;
    for (let i = 0; i < n; i++) {
      const P = pts[i], r0 = radii[i] || 0;
      if (!(r0 > 0) || P[0] === 0 || (!closed && (i === 0 || i === n - 1))) { out.push(P); continue; }
      const A = pts[(i - 1 + n) % n], B = pts[(i + 1) % n];
      const la = dist(A, P), lb = dist(B, P), u = unit(sub(A, P), [0, 0]), w = unit(sub(B, P), [0, 0]);
      const theta = Math.acos(clamp(dot(u, w), -1, 1));
      if (theta < 1e-3 || theta > PI - 1e-3) { out.push(P); continue; }
      let d = r0 / Math.tan(theta / 2), r = r0;
      const limit = 0.49 * Math.min(la, lb);
      if (d > limit) { d = limit; r = d * Math.tan(theta / 2); }
      const C = add(P, scale(unit(add(u, w)), r / Math.sin(theta / 2)));
      const t1 = sub(add(P, scale(u, d)), C), t2 = sub(add(P, scale(w, d)), C);
      const a1 = Math.atan2(t1[1], t1[0]);
      let delta = Math.atan2(t2[1], t2[0]) - a1;
      while (delta > PI) delta -= TAU;
      while (delta < -PI) delta += TAU;
      const steps = Math.max(2, Math.ceil(Math.abs(delta) / (PI / 12)));
      for (let k = 0; k <= steps; k++) out.push([C[0] + r * Math.cos(a1 + delta * k / steps), C[1] + r * Math.sin(a1 + delta * k / steps)]);
    }
    return out;
  }
  const arcOf = recipe => clamp(num(recipe.arc, num(recipe.sweep, 360)), 1, 360);
  const segOf = (recipe, fallback = 48) => Math.round(clamp(num(recipe.seg, fallback), 6, 128));

  function cylinder(recipe) {
    const r = positive(recipe.r, 0.5), h = positive(recipe.h, 1), top = Math.max(0, num(recipe.top, r));
    const bevel = Math.max(0, num(recipe.bevel, 0)), y = h / 2;
    if (recipe.open === true) return revolve([[r, -y], [top, y]], { closed: false, arc: arcOf(recipe), seg: segOf(recipe) });
    const loop = top > 0 ? [[0, -y], [r, -y], [top, y], [0, y]] : [[0, -y], [r, -y], [0, y]];
    return revolve(fillet(loop, [0, bevel, top > 0 ? bevel : 0, 0], true), { closed: true, arc: arcOf(recipe), seg: segOf(recipe) });
  }
  function cone(recipe) {
    const r = positive(recipe.r, 0.5), h = positive(recipe.h, 1), y = h / 2;
    return revolve(fillet([[0, -y], [r, -y], [0, y]], [0, Math.max(0, num(recipe.bevel, 0)), 0], true),
      { closed: true, arc: arcOf(recipe), seg: segOf(recipe) });
  }
  function tube(recipe) {
    const r = positive(recipe.r, 1), h = positive(recipe.h, 1), y = h / 2;
    let inner = num(recipe.inner, 0.8 * r);
    if (!(inner >= 0) || inner >= r) inner = inner >= r ? 0.98 * r : 0.8 * r;
    const b = Math.max(0, num(recipe.bevel, 0));
    return revolve(fillet([[inner, -y], [r, -y], [r, y], [inner, y]], [b, b, b, b], true), { closed: true, arc: arcOf(recipe), seg: segOf(recipe) });
  }
  function arcPoints(r, from, to, steps, yOffset = 0) {         // polar angle from the -y pole
    return Array.from({ length: steps + 1 }, (_, k) => {
      const phi = from + (to - from) * k / steps;
      const rho = Math.abs(phi) < 1e-12 || Math.abs(phi - PI) < 1e-12 ? 0 : r * Math.sin(phi);
      const y = Math.abs(phi - PI / 2) < 1e-12 ? 0 : -r * Math.cos(phi);
      return [rho, y + yOffset];
    });
  }
  function sphere(recipe) {
    const r = positive(recipe.r, 0.5), seg = segOf(recipe), half = Math.max(4, Math.round(seg / 2));
    if (recipe.dome === true) return revolve(arcPoints(r, PI / 2, PI, Math.ceil(half / 2)), { closed: false, seg });
    return revolve(arcPoints(r, 0, PI, half), { closed: true, seg });
  }
  function capsule(recipe) {
    const r = positive(recipe.r, 0.3), h = Math.max(0, num(recipe.h, 1)), seg = segOf(recipe), q = Math.max(3, Math.round(seg / 4));
    const lower = arcPoints(r, 0, PI / 2, q, -h / 2), upper = arcPoints(r, PI / 2, PI, q, h / 2);
    return revolve(dedupe([...lower, ...upper]), { closed: true, seg });
  }
  function lathe(recipe) {
    let pts = list(recipe.profile, 400).map(point2).filter(Boolean).map(([r, y]) => [Math.max(0, r), y]);
    pts = dedupe(pts);
    if (pts.length < 2) pts = [[0, 0], [0.5, 0], [0.5, 1], [0, 1]];
    const closed = pts.length > 2 && pts[0][0] === 0 && pts[pts.length - 1][0] === 0;
    return revolve(pts, { closed, seg: segOf(recipe) });
  }

  // ---------- swept tubes: torus, spring, pipe, arrow ----------
  // path: [{c: centre, t: unit tangent, r: radius}]; ends 'round', 'flat' or nothing; closed loops wrap.
  function sweep(path, { closed = false, start = 'round', end = 'round', M = 20 }) {
    const rings = path.slice();
    const cap = (index, dir, kind) => {
      const base = rings[index], extra = [];
      if (kind === 'round') {
        const K = Math.max(3, Math.round(M / 4));
        for (let k = 1; k <= K; k++) {
          const a = k / K * PI / 2;
          extra.push({ c: add(base.c, scale(base.t, dir * base.r * Math.sin(a))), t: base.t, r: k === K ? 0 : base.r * Math.cos(a) });
        }
      } else if (kind === 'flat') extra.push({ c: base.c, t: base.t, r: 0 });
      return extra;
    };
    if (!closed) { rings.unshift(...cap(0, -1, start).reverse()); rings.push(...cap(rings.length - 1, 1, end)); }
    // rotation-minimising frames (double reflection)
    const t0 = rings[0].t, seed = Math.abs(t0[0]) < 0.9 ? [1, 0, 0] : [0, 1, 0];
    const normals = [unit(sub(seed, scale(t0, dot(seed, t0))))];
    const transport = (i, j, n) => {
      const v1 = sub(rings[j].c, rings[i].c), c1 = dot(v1, v1);
      if (c1 < 1e-20) return n;
      const rl = sub(n, scale(v1, 2 / c1 * dot(v1, n))), tl = sub(rings[i].t, scale(v1, 2 / c1 * dot(v1, rings[i].t)));
      const v2 = sub(rings[j].t, tl), c2 = dot(v2, v2);
      return c2 < 1e-20 ? rl : sub(rl, scale(v2, 2 / c2 * dot(v2, rl)));
    };
    for (let i = 1; i < rings.length; i++) {
      const n = transport(i - 1, i, normals[i - 1]), t = rings[i].t;
      normals.push(unit(sub(n, scale(t, dot(n, t))), normals[i - 1]));
    }
    if (closed) {
      const back = transport(rings.length - 1, 0, normals[normals.length - 1]);
      const twist = Math.atan2(dot(cross(back, normals[0]), t0), dot(back, normals[0]));
      for (let i = 1; i < rings.length; i++) {
        const a = twist * i / rings.length, t = rings[i].t, n = normals[i], b = cross(t, n);
        normals[i] = add(scale(n, Math.cos(a)), scale(b, Math.sin(a)));
      }
    }
    const cos = Array.from({ length: M }, (_, j) => Math.cos(TAU * j / M)), sin = Array.from({ length: M }, (_, j) => Math.sin(TAU * j / M));
    const rows = rings.map((ring, i) => {
      const n = normals[i], b = cross(ring.t, n);
      return cos.map((_, j) => (ring.r === 0 ? ring.c : add(ring.c, add(scale(n, ring.r * cos[j]), scale(b, ring.r * sin[j])))));
    });
    if (closed) rows.push(rows[0]);
    const s = soup();
    grid(s, rows, (i, j) => [j / M, i / (rows.length - 1)], true);
    return s;
  }
  function curvePath(points, closed, r, count) {
    const L = lib();
    const curve = new L.CatmullRomCurve3(points.map(p => new L.Vector3(...p)), closed, 'centripetal');
    curve.arcLengthDivisions = Math.max(200, points.length * 40);
    const n = clamp(count, 8, 600), out = [];
    for (let i = 0; i <= n; i++) {
      if (closed && i === n) break;
      const u = i / n, p = curve.getPointAt(u), t = curve.getTangentAt(u);
      out.push({ c: [p.x, p.y, p.z], t: unit([t.x, t.y, t.z], [1, 0, 0]), r });
    }
    return { out, curve };
  }
  const pointList = (value, max) => dedupe(list(value, max).map(point3).filter(Boolean));
  function pipe(recipe) {
    const r = positive(recipe.r, 0.1);
    let pts = pointList(recipe.points, 400);
    const closed = recipe.closed === true && pts.length >= 3;
    if (pts.length < 2) { const p = pts[0] || [0, 0, 0]; pts = [p, add(p, [0.5, 0, 0])]; }
    const { out } = curvePath(pts, closed, r, (pts.length - 1) * 16);
    return sweep(out, { closed, M: segOf(recipe, 24) });
  }
  function arrow(recipe) {
    const r = positive(recipe.r, 0.04);
    let pts = pointList(recipe.points, 400);
    if (pts.length < 2) { const p = pts[0] || [0, 0, 0]; pts = [p, add(p, [0.5, 0, 0])]; }
    const L = lib(), curve = new L.CatmullRomCurve3(pts.map(p => new L.Vector3(...p)), false, 'centripetal');
    curve.arcLengthDivisions = Math.max(200, pts.length * 40);
    const total = curve.getLength();
    const head = clamp(positive(recipe.head, 6 * r), r, 0.6 * total);
    const headR = Math.max(positive(recipe.headR, 2.5 * r), 1.05 * r);
    const tipPoint = curve.getPointAt(1), tipTangent = curve.getTangentAt(1);
    const tip = [tipPoint.x, tipPoint.y, tipPoint.z], tEnd = unit([tipTangent.x, tipTangent.y, tipTangent.z], [1, 0, 0]);
    const base = sub(tip, scale(tEnd, head)), shaft = (total - head) / total, n = clamp(Math.ceil((pts.length - 1) * 16 * shaft), 2, 600);
    const path = [];
    for (let i = 0; i < n; i++) {
      const u = shaft * i / n, p = curve.getPointAt(u), t = curve.getTangentAt(u);
      path.push({ c: [p.x, p.y, p.z], t: unit([t.x, t.y, t.z], tEnd), r });
    }
    path.push({ c: base, t: tEnd, r }, { c: base, t: tEnd, r: headR }, { c: tip, t: tEnd, r: 0 });
    return sweep(path, { start: 'round', end: 'none', M: segOf(recipe, 24) });
  }
  function torus(recipe) {
    const R = positive(recipe.r, 1), t = Math.min(positive(recipe.tube, R / 5), 0.98 * R), arc = arcOf(recipe);
    const full = arc >= 359.999, a = arc * PI / 180, n = Math.max(8, Math.ceil(segOf(recipe, 64) * arc / 360));
    const path = [];
    for (let i = 0; i < (full ? n : n + 1); i++) {
      const phi = a * i / n;
      path.push({ c: [R * Math.cos(phi), 0, -R * Math.sin(phi)], t: [-Math.sin(phi), 0, -Math.cos(phi)], r: t });
    }
    return sweep(path, { closed: full, start: 'flat', end: 'flat', M: 24 });
  }
  function spring(recipe) {
    const R = positive(recipe.r, 0.5), h = positive(recipe.h, 2), coils = clamp(positive(recipe.coils, 8), 0.25, 40);
    const wire = Math.min(positive(recipe.wire, 0.06), 0.45 * R), n = Math.min(1200, Math.ceil(coils * 32)), path = [];
    for (let i = 0; i <= n; i++) {
      const u = i / n, th = TAU * coils * u;
      path.push({ c: [R * Math.cos(th), -h / 2 + h * u, -R * Math.sin(th)],
        t: unit([-R * Math.sin(th) * TAU * coils, h, -R * Math.cos(th) * TAU * coils]), r: wire });
    }
    return sweep(path, { M: 24 });
  }

  // ---------- flat outlines given depth ----------
  function extrudeShapes(shapes, depth, bevel) {
    const L = lib(), s = soup();
    for (let { outer, holes } of shapes) {
      // three.js only normalises hole winding for counter-clockwise outlines: give it that.
      if (polygonArea(outer) < 0) outer = outer.slice().reverse();
      holes = holes.map(h => (polygonArea(h) > 0 ? h.slice().reverse() : h));
      const shape = new L.Shape(outer.map(([x, y]) => new L.Vector2(x, y)));
      for (const hole of holes) shape.holes.push(new L.Path(hole.map(([x, y]) => new L.Vector2(x, y))));
      const g = new L.ExtrudeGeometry(shape, { depth, steps: 1, curveSegments: 1, bevelEnabled: bevel > 0,
        bevelThickness: bevel, bevelSize: bevel, bevelOffset: -bevel, bevelSegments: 3 });
      const p = g.getAttribute('position').array;
      for (let i = 0; i < p.length; i += 9) {
        const v = k => [p[i + k * 3], p[i + k * 3 + 1], p[i + k * 3 + 2] - depth / 2];
        const n = unit(cross(sub(v(1), v(0)), sub(v(2), v(0))), [0, 0, 0]);
        tri(s, v(0), v(1), v(2), [0, 0], [0, 0], [0, 0], Math.abs(n[2]) > 0.9999 ? 1 + (n[2] > 0) : 0);   // flat caps alone
      }
      g.dispose();
    }
    if (signedVolume(s) < 0) flipAll(s);
    planarUV(s);
    return s;
  }
  const polygonArea = pts => pts.reduce((a, p, i) => { const q = pts[(i + 1) % pts.length]; return a + p[0] * q[1] - q[0] * p[1]; }, 0) / 2;
  function inside(p, poly) {
    let hit = false;
    for (let i = 0, j = poly.length - 1; i < poly.length; j = i++) {
      const a = poly[i], b = poly[j];
      if ((a[1] > p[1]) !== (b[1] > p[1]) && p[0] < (b[0] - a[0]) * (p[1] - a[1]) / (b[1] - a[1]) + a[0]) hit = !hit;
    }
    return hit;
  }
  // Nested outlines alternate solid and hole.
  function nest(loops) {
    loops = loops.map(l => dedupe(l, true)).filter(l => l.length >= 3 && Math.abs(polygonArea(l)) > 1e-12);
    const depth = loops.map((l, i) => loops.filter((o, j) => j !== i && inside(l[0], o)).length);
    const shapes = [];
    loops.forEach((l, i) => { if (depth[i] % 2 === 0) shapes.push({ outer: l, holes: [], index: i }); });
    loops.forEach((l, i) => {
      if (depth[i] % 2 === 0) return;
      const owner = shapes.filter(s => depth[s.index] === depth[i] - 1 && inside(l[0], s.outer));
      if (owner.length) owner[0].holes.push(l);
    });
    return shapes;
  }
  // SVG path data: M L H V C S Q T A Z, absolute and relative. Returns flattened sub-paths.
  function svgLoops(text, unitScale) {
    const tokens = String(text).slice(0, 20000).match(/[MLHVCSQTAZmlhvcsqtaz]|[-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?/g) || [];
    const loops = [];
    let i = 0, cmd = '', cur = [0, 0], start = [0, 0], loop = null, lastCtrl = null, lastCmd = '';
    const isCmd = t => /^[A-Za-z]$/.test(t);
    const take = () => { const v = Number(tokens[i++]); if (!Number.isFinite(v)) throw Error('bad'); return v; };
    const has = n => i + n <= tokens.length && tokens.slice(i, i + n).every(t => !isCmd(t));
    const line = p => { loop.push(p); cur = p; };
    const bezier = (pts) => {
      for (let k = 1; k <= 12; k++) {
        const t = k / 12, m = 1 - t;
        line(pts.length === 3
          ? [m * m * pts[0][0] + 2 * m * t * pts[1][0] + t * t * pts[2][0], m * m * pts[0][1] + 2 * m * t * pts[1][1] + t * t * pts[2][1]]
          : [0, 1].map(c => m * m * m * pts[0][c] + 3 * m * m * t * pts[1][c] + 3 * m * t * t * pts[2][c] + t * t * t * pts[3][c]));
      }
    };
    const arc = (rx, ry, rot, large, sweepFlag, end) => {
      rx = Math.abs(rx); ry = Math.abs(ry);
      if (rx < 1e-12 || ry < 1e-12) { line(end); return; }
      const phi = rot * PI / 180, cp = Math.cos(phi), sp = Math.sin(phi);
      const dx = (cur[0] - end[0]) / 2, dy = (cur[1] - end[1]) / 2;
      const x1 = cp * dx + sp * dy, y1 = -sp * dx + cp * dy;
      const lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
      if (lambda > 1) { rx *= Math.sqrt(lambda); ry *= Math.sqrt(lambda); }
      const sign = large !== sweepFlag ? 1 : -1;
      const num2 = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
      const coef = sign * Math.sqrt(Math.max(0, num2 / (rx * rx * y1 * y1 + ry * ry * x1 * x1)));
      const cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx;
      const cx = cp * cx1 - sp * cy1 + (cur[0] + end[0]) / 2, cy = sp * cx1 + cp * cy1 + (cur[1] + end[1]) / 2;
      const angle = (ux, uy) => Math.atan2(uy, ux);
      const a1 = angle((x1 - cx1) / rx, (y1 - cy1) / ry);
      let da = angle((-x1 - cx1) / rx, (-y1 - cy1) / ry) - a1;
      if (sweepFlag && da < 0) da += TAU;
      if (!sweepFlag && da > 0) da -= TAU;
      const steps = Math.max(2, Math.ceil(Math.abs(da) / (PI / 18)));
      for (let k = 1; k <= steps; k++) {
        if (k === steps) { line(end); break; }
        const a = a1 + da * k / steps, x = rx * Math.cos(a), y = ry * Math.sin(a);
        line([cp * x - sp * y + cx, sp * x + cp * y + cy]);
      }
    };
    try {
      while (i < tokens.length) {
        if (isCmd(tokens[i])) cmd = tokens[i++];
        else if (!cmd) { i++; continue; }
        const rel = cmd === cmd.toLowerCase(), C = cmd.toUpperCase();
        const pt = (x, y) => (rel ? [cur[0] + x, cur[1] + y] : [x, y]);
        if (C === 'Z') { if (loop) { loops.push(loop); loop = null; } cur = start; lastCmd = 'Z'; continue; }
        const need = { M: 2, L: 2, H: 1, V: 1, C: 6, S: 4, Q: 4, T: 2, A: 7 }[C];
        if (!need || !has(need)) { i++; continue; }
        if (C === 'M') {
          if (loop) loops.push(loop);
          cur = pt(take(), take()); start = cur; loop = [cur];
          cmd = rel ? 'l' : 'L'; lastCmd = 'M'; continue;
        }
        if (!loop) loop = [cur];
        const from = cur;
        if (C === 'L') line(pt(take(), take()));
        else if (C === 'H') { const x = take(); line([rel ? cur[0] + x : x, cur[1]]); }
        else if (C === 'V') { const y = take(); line([cur[0], rel ? cur[1] + y : y]); }
        else if (C === 'C') { const a = pt(take(), take()), b = pt(take(), take()), e = pt(take(), take()); bezier([from, a, b, e]); lastCtrl = b; }
        else if (C === 'S') {
          const a = 'CS'.includes(lastCmd) && lastCtrl ? [2 * from[0] - lastCtrl[0], 2 * from[1] - lastCtrl[1]] : from;
          const b = pt(take(), take()), e = pt(take(), take()); bezier([from, a, b, e]); lastCtrl = b;
        } else if (C === 'Q') { const a = pt(take(), take()), e = pt(take(), take()); bezier([from, a, e]); lastCtrl = a; }
        else if (C === 'T') {
          const a = 'QT'.includes(lastCmd) && lastCtrl ? [2 * from[0] - lastCtrl[0], 2 * from[1] - lastCtrl[1]] : from;
          const e = pt(take(), take()); bezier([from, a, e]); lastCtrl = a;
        } else if (C === 'A') {
          const rx = take(), ry = take(), rot = take(), large = take() !== 0, sw = take() !== 0, e = pt(take(), take());
          arc(rx, ry, rot, large, sw, e);
        }
        lastCmd = C;
      }
    } catch { /* stop at the first unusable token */ }
    if (loop) loops.push(loop);
    return loops.map(l => l.slice(0, 4000).map(([x, y]) => [x * unitScale, -y * unitScale]));
  }
  function extrude(recipe) {
    const depth = positive(recipe.depth, 0.3);
    let shapes = [];
    if (typeof recipe.d === 'string') shapes = nest(svgLoops(recipe.d, positive(recipe.unit, 0.01)));
    if (!shapes.length) {
      const outer = dedupe(list(recipe.shape, 2000).map(point2).filter(Boolean), true);
      if (outer.length >= 3 && Math.abs(polygonArea(outer)) > 1e-12) {
        const holes = list(recipe.holes, 64).map(h => dedupe(list(h, 2000).map(point2).filter(Boolean), true))
          .filter(h => h.length >= 3 && Math.abs(polygonArea(h)) > 1e-12);
        shapes = [{ outer, holes }];
      }
    }
    if (!shapes.length) shapes = [{ outer: [[0, 0], [0.5, 0], [0.25, 0.43]], holes: [] }];
    let lo = Infinity, hi = -Infinity;
    for (const s of shapes) for (const p of s.outer) { lo = Math.min(lo, p[0], p[1]); hi = Math.max(hi, p[0], p[1]); }
    const size = hi - lo;
    let bevel = recipe.bevel === false ? 0 : Math.max(0, num(recipe.bevel, depth * 0.12));
    bevel = Math.min(bevel, depth * 0.45, size * 0.1);
    return extrudeShapes(shapes, depth, bevel);
  }
  function gear(recipe) {
    const teeth = Math.round(clamp(num(recipe.teeth, 16), 5, 200)), R = positive(recipe.r, 1);
    const depth = clamp(positive(recipe.tooth, 0.16 * R), 0.02 * R, 0.4 * R), root = R - depth;
    const width = positive(recipe.w, 0.3), hole = clamp(Math.max(0, num(recipe.hole, 0)), 0, 0.8 * root);
    const bevel = Math.min(Math.max(0, num(recipe.bevel, Math.min(0.02 * R, 0.12 * width))), 0.3 * width, 0.25 * depth);
    const per = Math.round(clamp(2400 / teeth, 8, 24)), pitch = TAU / teeth, outer = [];
    const smooth = x => (x <= 0 ? 0 : x >= 1 ? 1 : x * x * (3 - 2 * x));
    for (let i = 0; i < teeth * per; i++) {
      const angle = pitch * i / per, x = Math.abs(((i % per) / per + 0.5) % 1 - 0.5) * 2;
      const radius = root + depth * (1 - smooth((x - 0.3) / 0.42));
      outer.push([radius * Math.cos(angle), radius * Math.sin(angle)]);
    }
    const holes = hole > 0 ? [Array.from({ length: 48 }, (_, k) => [hole * Math.cos(-TAU * k / 48), hole * Math.sin(-TAU * k / 48)])] : [];
    return extrudeShapes([{ outer, holes }], width, bevel);
  }

  // ---------- loft: superellipse sections along z ----------
  function loft(recipe) {
    const rows = [];
    for (const row of list(recipe.sections, 10000)) {
      if (!Array.isArray(row)) continue;
      const [z, w, h] = [num(row[0], NaN), num(row[1], NaN), num(row[2], NaN)], cy = num(row[3], 0);
      if (![z, w, h].every(Number.isFinite) || w <= 0 || h <= 0) continue;
      if (rows.length && z <= rows[rows.length - 1][0]) continue;
      rows.push([z, w, h, cy]);
    }
    let sections = rows;
    if (sections.length > 64) sections = Array.from({ length: 64 }, (_, k) => rows[Math.round(k * (rows.length - 1) / 63)]);
    if (sections.length < 2) sections = [[-0.5, 0.3, 0.2, 0], [0.5, 0.15, 0.1, 0]];
    const n = clamp(num(recipe.squareness, 2), 2, 6), M = 4 * Math.round(clamp(num(recipe.seg, 48), 8, 96) / 4);
    const ring = Array.from({ length: M }, (_, j) => {
      const t = TAU * j / M, c = Math.cos(t), s = Math.sin(t);
      const f = v => (j % (M / 4) === 0 && Math.abs(v) < 1e-9 ? 0 : Math.sign(v) * Math.pow(Math.abs(v), 2 / n));
      return [f(c), f(s)];
    });
    const points = sections.map(([z, w, h, cy]) => ring.map(([x, y]) => [x * w, cy + y * h, z]));
    const z0 = sections[0][0], z1 = sections[sections.length - 1][0];
    const s = soup();
    grid(s, points, (i, j) => [j / M, (sections[i][0] - z0) / ((z1 - z0) || 1)], true);
    for (const [index, side] of [[0, -1], [sections.length - 1, 1]]) {
      const [z, , , cy] = sections[index], centre = [0, cy, z], uv = [0.5, index ? 1 : 0];
      for (let j = 0; j < M; j++) {
        const a = points[index][j], b = points[index][(j + 1) % M];
        if (side > 0) tri(s, centre, a, b, uv, uv, uv, 1); else tri(s, centre, b, a, uv, uv, uv, 2);
      }
    }
    return s;
  }

  // ---------- box, cube-sphere and lumpy blob ----------
  // Every point of a grid on the box surface is pushed out to the rounded box (or sphere when the core is empty).
  function roundedBox(half, r, K) {
    const s = soup();
    const axisValues = (h) => {
      if (!(r > 0)) return [-h, h];
      const a = h - r, side = [];
      for (let k = 1; k <= K; k++) side.push(k === K ? h : a + r * Math.tan(PI / 4 * k / K));
      const core = a > 0 ? [-a, a] : [0];
      return [...side.slice().reverse().map(v => -v), ...core, ...side];
    };
    const values = half.map(axisValues);
    const map = p => {
      if (!(r > 0)) return p;
      const core = p.map((v, k) => clamp(v, -(half[k] - r), half[k] - r));
      return add(core, scale(unit(sub(p, core)), r));
    };
    for (let ax = 0; ax < 3; ax++) for (const sign of [-1, 1]) {
      const u = (ax + 1) % 3, v = (ax + 2) % 3;
      const rows = values[u].map(a => values[v].map(b => { const p = [0, 0, 0]; p[ax] = sign * half[ax]; p[u] = a; p[v] = b; return map(p); }));
      const from = s.g.length;
      grid(s, rows, (i, j) => [(values[u][i] + half[u]) / (2 * half[u]), (values[v][Math.min(j, values[v].length - 1)] + half[v]) / (2 * half[v])], false);
      faceOut(s, from);
    }
    return s;
  }
  function box(recipe) {
    const size = Array.isArray(recipe.size) ? recipe.size : [];
    const half = [positive(size[0], positive(recipe.w, 1)) / 2, positive(size[1], positive(recipe.h, 1)) / 2, positive(size[2], positive(recipe.d, 1)) / 2];
    let r = Math.max(0, num(recipe.r, num(recipe.bevel, 0)));
    r = Math.min(r, 0.98 * Math.min(...half));
    if (r < 1e-4 * Math.min(...half)) r = 0;
    return roundedBox(half, r, 4);
  }
  function mulberry(seed) {
    let a = (seed * 2654435761) >>> 0;
    return () => { a = (a + 0x6D2B79F5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; };
  }
  function lumpy(recipe) {
    const r = positive(recipe.r, 1), size = point3(recipe.size);
    const radii = size && size.every(v => v > 0) ? size : [r, r * (1 - clamp(num(recipe.squash, 0), 0, 0.9)), r];
    const lumps = clamp(num(recipe.lumps, 0.12), 0, 0.35), K = Math.round(clamp(num(recipe.detail, 1), 0.5, 3) * 12);
    const noise = new (lib().SimplexNoise)({ random: mulberry(Math.round(num(recipe.seed, 1))) });
    const s = roundedBox([1, 1, 1], 1, K);
    const displace = new Map();
    for (let i = 0; i < s.p.length; i += 3) {
      const d = [s.p[i], s.p[i + 1], s.p[i + 2]], key = d.join(',');
      let p = displace.get(key);
      if (!p) {
        const f = 1 + lumps * (0.7 * noise.noise3d(d[0] * 1.3, d[1] * 1.3, d[2] * 1.3) + 0.3 * noise.noise3d(d[0] * 2.6 + 7, d[1] * 2.6, d[2] * 2.6));
        p = d.map((v, k) => v * radii[k] * f);
        displace.set(key, p);
      }
      s.p[i] = p[0]; s.p[i + 1] = p[1]; s.p[i + 2] = p[2];
    }
    return s;
  }
  // Balls and sticks melted together: marching tetrahedra over a smooth-union distance field.
  function meltedBlob(balls, sticks, recipe) {
    const prims = [...balls.map(b => ({ a: b.c, b: b.c, r1: b.r, r2: b.r })), ...sticks];
    const mean = prims.reduce((s, p) => s + (p.r1 + p.r2) / 2, 0) / prims.length;
    const k = clamp(positive(recipe.blend, 0.5 * mean), 1e-4, 1.5 * mean);
    const field = (x, y, z) => {
      let d = Infinity;
      for (const p of prims) {
        const ba = [p.b[0] - p.a[0], p.b[1] - p.a[1], p.b[2] - p.a[2]], pa = [x - p.a[0], y - p.a[1], z - p.a[2]];
        const bb = dot(ba, ba), t = bb > 0 ? clamp(dot(pa, ba) / bb, 0, 1) : 0;
        const e = length(sub(pa, scale(ba, t))) - (p.r1 + (p.r2 - p.r1) * t);
        const h = Math.max(k - Math.abs(d - e), 0) / k;
        d = d === Infinity ? e : Math.min(d, e) - h * h * k / 4;
      }
      return d;
    };
    const lo = [Infinity, Infinity, Infinity], hi = [-Infinity, -Infinity, -Infinity];
    for (const p of prims) for (const c of [p.a, p.b]) for (let i = 0; i < 3; i++) {
      lo[i] = Math.min(lo[i], c[i] - Math.max(p.r1, p.r2) - k); hi[i] = Math.max(hi[i], c[i] + Math.max(p.r1, p.r2) + k);
    }
    let res = Math.round(clamp(32 * Math.sqrt(clamp(num(recipe.detail, 1), 0.5, 4)), 20, 64));
    while (res > 12 && res * res * res * prims.length > 3e7) res--;
    for (;;) {
      const s = marching(field, lo, hi, res);
      if (s.g.length * 0.6 < MAX_VERTICES * 0.9 || res <= 12) return s;
      res = Math.floor(res * 0.75);
    }
  }
  function marching(field, lo, hi, res) {
    const span = Math.max(hi[0] - lo[0], hi[1] - lo[1], hi[2] - lo[2]), h = span / res;
    const origin = lo.map(v => v - 1.5 * h), n = lo.map((v, i) => Math.ceil((hi[i] - v) / h) + 3);
    const nx = n[0] + 1, ny = n[1] + 1, nz = n[2] + 1, values = new Float64Array(nx * ny * nz);
    const index = (i, j, l) => i + nx * (j + ny * l), at = (i, j, l) => [origin[0] + i * h, origin[1] + j * h, origin[2] + l * h];
    for (let l = 0; l < nz; l++) for (let j = 0; j < ny; j++) for (let i = 0; i < nx; i++) {
      const v = field(...at(i, j, l));
      values[index(i, j, l)] = v === 0 ? 1e-9 : v;
    }
    const total = nx * ny * nz, verts = new Map(), points = [];
    const coords = id => { const i = id % nx, j = Math.floor(id / nx) % ny, l = Math.floor(id / (nx * ny)); return at(i, j, l); };
    const edge = (a, b) => {
      if (a > b) [a, b] = [b, a];
      const key = a * total + b;
      let v = verts.get(key);
      if (v === undefined) {
        const t = clamp(values[a] / (values[a] - values[b]), 0.02, 0.98), pa = coords(a), pb = coords(b);
        v = points.length; verts.set(key, v); points.push(add(pa, scale(sub(pb, pa), t)));
      }
      return v;
    };
    const TETS = [[0, 1, 3, 7], [0, 1, 5, 7], [0, 2, 3, 7], [0, 2, 6, 7], [0, 4, 5, 7], [0, 4, 6, 7]];
    const tris = [];
    for (let l = 0; l + 1 < nz; l++) for (let j = 0; j + 1 < ny; j++) for (let i = 0; i + 1 < nx; i++) {
      const c = Array.from({ length: 8 }, (_, b) => index(i + (b & 1), j + ((b >> 1) & 1), l + ((b >> 2) & 1)));
      let negative = 0;
      for (const id of c) if (values[id] < 0) negative++;
      if (negative === 0 || negative === 8) continue;
      for (const tet of TETS) {
        const ids = tet.map(t => c[t]), ins = ids.filter(id => values[id] < 0), outs = ids.filter(id => values[id] >= 0);
        if (!ins.length || !outs.length) continue;
        let faces;
        if (ins.length === 1) faces = [[edge(ins[0], outs[0]), edge(ins[0], outs[1]), edge(ins[0], outs[2])]];
        else if (ins.length === 3) faces = [[edge(outs[0], ins[0]), edge(outs[0], ins[1]), edge(outs[0], ins[2])]];
        else {
          const a = edge(ins[0], outs[0]), b = edge(ins[0], outs[1]), d = edge(ins[1], outs[1]), e = edge(ins[1], outs[0]);
          faces = [[a, b, d], [a, d, e]];
        }
        const mid = list => list.reduce((s, id) => add(s, coords(id)), [0, 0, 0]).map(v => v / list.length);
        const outward = sub(mid(outs), mid(ins));
        for (const f of faces) {
          const [p, q, r] = f.map(v => points[v]);
          tris.push(dot(cross(sub(q, p), sub(r, p)), outward) < 0 ? [f[0], f[2], f[1]] : f);
        }
      }
    }
    const grad = p => unit([0, 1, 2].map(axis => {
      const d = [0, 0, 0]; d[axis] = h * 0.25;
      return field(...add(p, d)) - field(...sub(p, d));
    }));
    const normals = points.map(grad), s = soup();
    s.n = [];
    for (const [a, b, c] of tris) tri(s, points[a], points[b], points[c], [0, 0], [0, 0], [0, 0], 0, normals[a], normals[b], normals[c]);
    planarUV(s);
    return s;
  }
  function blob(recipe) {
    const balls = [], sticks = [];
    for (const b of list(recipe.balls, 64)) {
      const c = Array.isArray(b) ? point3(b) : b && point3(b.at), r = num(Array.isArray(b) ? b[3] : b && b.r, NaN);
      if (c && r > 0) balls.push({ c, r });
    }
    for (const st of list(recipe.sticks, 64)) {
      let a, b, r1, r2;
      if (Array.isArray(st) && Array.isArray(st[0])) [a, b, r1, r2] = [point3(st[0]), point3(st[1]), num(st[2], NaN), num(st[3], NaN)];
      else if (Array.isArray(st)) [a, b, r1, r2] = [point3(st.slice(0, 3)), point3(st.slice(3, 6)), num(st[6], NaN), num(st[7], NaN)];
      else if (st && typeof st === 'object') [a, b, r1, r2] = [point3(st.from), point3(st.to), num(st.r, NaN), num(st.r2, NaN)];
      if (!(r2 > 0)) r2 = r1;
      if (a && b && r1 > 0) sticks.push({ a, b, r1, r2 });
    }
    return balls.length || sticks.length ? meltedBlob(balls, sticks, recipe) : lumpy(recipe);
  }

  // ---------- regular solids ----------
  let solids = null;
  function hull(points) {
    const faces = [], seen = new Set();
    for (let i = 0; i < points.length; i++) for (let j = i + 1; j < points.length; j++) for (let k = j + 1; k < points.length; k++) {
      let n = cross(sub(points[j], points[i]), sub(points[k], points[i]));
      if (length(n) < 1e-9) continue;
      n = unit(n);
      const d = dot(n, points[i]), side = points.map(p => dot(n, p) - d);
      if (side.every(v => v <= 1e-6)) { /* outward */ } else if (side.every(v => v >= -1e-6)) n = scale(n, -1); else continue;
      const key = n.map(v => v.toFixed(5)).join(',');
      if (seen.has(key)) continue;
      seen.add(key);
      const on = points.filter(p => Math.abs(dot(n, p) - dot(n, points[i])) < 1e-6);
      const centre = scale(on.reduce(add, [0, 0, 0]), 1 / on.length), ref = unit(sub(on[0], centre)), other = cross(n, ref);
      on.sort((p, q) => Math.atan2(dot(sub(p, centre), other), dot(sub(p, centre), ref)) - Math.atan2(dot(sub(q, centre), other), dot(sub(q, centre), ref)));
      for (let m = 1; m + 1 < on.length; m++) faces.push([on[0], on[m], on[m + 1]]);
    }
    return faces;
  }
  function poly(recipe) {
    if (!solids) {
      const g = (1 + Math.sqrt(5)) / 2, cube = [];
      for (const x of [-1, 1]) for (const y of [-1, 1]) for (const z of [-1, 1]) cube.push([x, y, z]);
      const cyc = (a, b, c) => [[a, b, c], [c, a, b], [b, c, a]];
      const signs = (a, b) => [[a, b], [a, -b], [-a, b], [-a, -b]];
      const ico = [], dode = cube.slice();
      for (const [a, b] of signs(1, g)) ico.push(...cyc(0, a, b));
      for (const [a, b] of signs(1 / g, g)) dode.push(...cyc(0, a, b));
      solids = { 4: hull([[1, 1, 1], [1, -1, -1], [-1, 1, -1], [-1, -1, 1]]), 6: hull(cube),
        8: hull([[1, 0, 0], [-1, 0, 0], [0, 1, 0], [0, -1, 0], [0, 0, 1], [0, 0, -1]]), 12: hull(dode), 20: hull(ico) };
    }
    const faces = solids[num(recipe.faces, 20)] || solids[20];
    const r = positive(recipe.r, 0.5), d = Math.round(clamp(num(recipe.detail, 0), 0, 3)) + 1, s = soup();
    const put = p => scale(unit(p), r);
    for (const [a, b, c] of faces) {
      const P = (i, j) => put(add(add(scale(a, (d - i - j) / d), scale(b, i / d)), scale(c, j / d)));
      for (let i = 0; i < d; i++) for (let j = 0; i + j < d; j++) {
        tri(s, P(i, j), P(i + 1, j), P(i, j + 1), [0, 0], [0, 0], [0, 0]);
        if (i + j + 1 < d) tri(s, P(i + 1, j), P(i + 1, j + 1), P(i, j + 1), [0, 0], [0, 0], [0, 0]);
      }
    }
    faceOut(s);
    planarUV(s);
    return s;
  }

  // ---------- open sheet through sampled points ----------
  function surface(recipe) {
    let rows = list(recipe.grid, 100000).filter(Array.isArray).map(row => row.map(point3)).filter(row => row.length && row.every(Boolean));
    const cols = rows.length ? Math.min(...rows.map(row => row.length)) : 0;
    if (rows.length * cols > MAX_VERTICES) throw Error('3D part is too detailed');
    if (rows.length < 2 || cols < 2) rows = [[[-0.5, 0, -0.5], [0.5, 0, -0.5]], [[-0.5, 0, 0.5], [0.5, 0, 0.5]]];
    const width = Math.min(...rows.map(row => row.length));
    rows = rows.map(row => row.slice(0, width));
    const s = soup();
    grid(s, rows, (i, j) => [j / (width - 1), i / (rows.length - 1)], false);
    return s;
  }

  // ---------- kinds ----------
  // [builder, crease angle, build direction (null: ignores axis), solid]
  const BUILDERS = new Map([
    ['arrow', [arrow, 50, null, true]], ['blob', [blob, 89, null, true]], ['box', [box, 50, null, true]],
    ['capsule', [capsule, 50, [0, 1, 0], true]], ['cone', [cone, 50, [0, 1, 0], true]], ['cyl', [cylinder, 50, [0, 1, 0], true]],
    ['cylinder', [cylinder, 50, [0, 1, 0], true]], ['extrude', [extrude, 40, [0, 0, 1], true]], ['gear', [gear, 40, [0, 0, 1], true]],
    ['lathe', [lathe, 62, [0, 1, 0], true]], ['loft', [loft, 50, [0, 0, 1], true]], ['pipe', [pipe, 50, null, true]],
    ['poly', [poly, 1, [0, 1, 0], true]], ['sphere', [sphere, 50, [0, 1, 0], true]], ['spring', [spring, 50, [0, 1, 0], true]],
    ['surface', [surface, 75, null, false]], ['torus', [torus, 50, [0, 1, 0], true]], ['tube', [tube, 50, [0, 1, 0], true]],
  ]);
  const isOpen = (kind, recipe) => kind === 'surface' || (kind === 'sphere' && recipe.dome === true)
    || ((kind === 'cyl' || kind === 'cylinder') && recipe.open === true);

  function parseAxis(value) {
    if (typeof value === 'string') {
      const m = /^([+-]?)([xyz])$/.exec(value.replace(/\s+/g, '').toLowerCase());
      if (!m) return null;
      const v = [0, 0, 0]; v['xyz'.indexOf(m[2])] = m[1] === '-' ? -1 : 1;
      return v;
    }
    const v = point3(value);
    return v && length(v) > 1e-9 ? unit(v) : null;
  }
  function rotation(from, to) {                                 // matrix turning unit vector `from` onto `to`
    const c = dot(from, to);
    if (c < -0.999999) {
      const axis = unit(cross(from, Math.abs(from[0]) < 0.9 ? [1, 0, 0] : [0, 0, 1]));
      return [0, 1, 2].map(i => [0, 1, 2].map(j => 2 * axis[i] * axis[j] - (i === j ? 1 : 0)));
    }
    const v = cross(from, to), k = 1 / (1 + c);
    return [
      [c + v[0] * v[0] * k, v[0] * v[1] * k - v[2], v[0] * v[2] * k + v[1]],
      [v[0] * v[1] * k + v[2], c + v[1] * v[1] * k, v[1] * v[2] * k - v[0]],
      [v[0] * v[2] * k - v[1], v[1] * v[2] * k + v[0], c + v[2] * v[2] * k],
    ];
  }

  function build(kind, recipe) {
    const [builder, crease, direction, solid] = BUILDERS.get(kind);
    let s = builder(recipe);
    if (solid && !isOpen(kind, recipe) && signedVolume(s) < 0) flipAll(s);
    const thick = num(recipe.thick, 0);
    if (thick > 0) s = thicken(s, Math.min(thick, 10));
    const mesh = finish(s, crease);
    const p = mesh.positions, n = mesh.normals, idx = mesh.indices;
    const axis = direction && parseAxis(recipe.axis);
    if (axis) {
      const m = rotation(direction, axis);
      for (const a of [p, n]) for (let i = 0; i < a.length; i += 3) {
        const x = a[i], y = a[i + 1], z = a[i + 2];
        for (let r = 0; r < 3; r++) a[i + r] = m[r][0] * x + m[r][1] * y + m[r][2] * z;
      }
    }
    const stretch = Array.isArray(recipe.stretch) ? recipe.stretch : [];
    const mirror = Array.isArray(recipe.mirror) ? recipe.mirror : [];
    const f = [0, 1, 2].map(k => { const v = num(stretch[k], 1); return (v === 0 ? 1 : v) * (num(mirror[k], 1) < 0 ? -1 : 1); });
    if (f.some(v => v !== 1)) {
      for (let i = 0; i < p.length; i += 3) {
        for (let k = 0; k < 3; k++) { p[i + k] *= f[k]; n[i + k] /= f[k]; }
        const l = Math.hypot(n[i], n[i + 1], n[i + 2]) || 1;
        for (let k = 0; k < 3; k++) n[i + k] /= l;
      }
      if (f[0] * f[1] * f[2] < 0) for (let i = 0; i < idx.length; i += 3) [idx[i + 1], idx[i + 2]] = [idx[i + 2], idx[i + 1]];
    }
    const count = p.length / 3;
    if (count > MAX_VERTICES) throw Error(`3D part "${kind}" is too detailed (${count} vertices)`);
    const positions = new Float32Array(p), normals = new Float32Array(n), uvs = new Float32Array(mesh.uvs.map(v => clamp(v, 0, 1)));
    for (const a of [positions, normals, uvs]) for (let i = 0; i < a.length; i++) if (!Number.isFinite(a[i])) throw Error(`3D part "${kind}" has non-finite geometry`);
    const picks = new Set();
    for (let k = 0; k < 3; k++) {
      let lo = 0, hi = 0;
      for (let v = 0; v < count; v++) { if (positions[v * 3 + k] < positions[lo * 3 + k]) lo = v; if (positions[v * 3 + k] > positions[hi * 3 + k]) hi = v; }
      picks.add(lo); picks.add(hi);
    }
    const stride = Math.max(1, Math.ceil(count / (600 - picks.size)));
    for (let v = 0; v < count && picks.size < 600; v += stride) picks.add(v);
    const samples = new Float32Array(picks.size * 3);
    [...picks].forEach((v, i) => samples.set(positions.subarray(v * 3, v * 3 + 3), i * 3));
    return { positions, normals, uvs, indices: new Uint32Array(idx), samples };
  }

  globalThis.mateThreeKinds = KINDS.slice();
  globalThis.mateThreeBuild = function mateThreeBuild(kind, recipeJSON) {
    if (typeof kind !== 'string' || !BUILDERS.has(kind)) throw Error(`unknown 3D part "${kind}"`);
    let recipe = null;
    try { recipe = JSON.parse(recipeJSON || '{}'); } catch { recipe = null; }
    if (!recipe || typeof recipe !== 'object' || Array.isArray(recipe)) recipe = {};
    try {
      return build(kind, recipe);
    } catch (error) {
      const message = String(error && error.message);
      if (/too detailed|non-finite/.test(message)) throw error;
      return build(kind, {});                                 // malformed input degrades to the default shape
    }
  };
})();
