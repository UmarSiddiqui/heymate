// mate-stage3d.js: turns the 3D placeholder elements the drawing paints (scene3d, part3d, label3d, motion3d,
// camera3d, tick3d) into live three.js stages. Parts arrive on their beats, grow in, get framed by the camera,
// animate, carry labels, can be turned, zoomed and picked, and are drawn by the native Metal bridge in the app
// or by WebGL in a browser.
(function () {
  'use strict';
  const DEG = Math.PI / 180;
  const TAGS = ['scene3d', 'part3d', 'label3d', 'motion3d', 'camera3d', 'tick3d'];
  const SVG_NS = 'http://www.w3.org/2000/svg';
  const MAX_STAGES = 4, MAX_PARTS = 256, MAX_VERTICES = 1000000, GROW_MS = 650, VISIT_GAP_MS = 400;

  const SHADER_VERTEX = `
    uniform mat3 mateNormalMatrix;
    varying vec3 mateWorldPosition;
    varying vec3 mateNormal;
    varying vec2 mateUV;
    void main() {
      vec4 world = modelMatrix * vec4(position, 1.0);
      mateWorldPosition = world.xyz;
      mateNormal = normalize(mateNormalMatrix * normal);
      mateUV = uv;
      gl_Position = projectionMatrix * viewMatrix * world;
    }
  `;
  const SHADER_FRAGMENT = `
// Written in the subset that reads the same in MSL and GLSL; mate-stage3d.js carries it translated
// (vec2/vec3/vec4 become vec2/vec3/vec4) for the browser path.
vec3 mate_front(vec3 toEye) {
    vec3 flatView = vec3(toEye.x, 0.0, toEye.z);
    float flatLength = length(flatView);
    return flatLength > 0.0001 ? flatView / flatLength : vec3(0.0, 0.0, 1.0);
}
vec3 mate_right(vec3 front) {
    return normalize(vec3(front.z, 0.0, -front.x));
}
vec3 mate_key_light(vec3 front, vec3 right) {
    return normalize(right * -0.55 + vec3(0.0, 0.9, 0.0) + front * 0.6);
}
vec3 mate_rim_light(vec3 front, vec3 right) {
    return normalize(right * 0.5 + vec3(0.0, 0.35, 0.0) - front * 0.95);
}
vec3 mate_illustrated(vec3 base, vec3 N, vec3 V, vec3 L, float roughness, float metalness, float aa) {
    float ndl = dot(N, L);
    float lit = smoothstep(-0.06, 0.10, ndl);
    vec3 cool = vec3(0.80, 0.86, 1.08);
    vec3 own = mix(base, base * cool, 0.35 * metalness);
    vec3 shade = own * cool * 0.62;
    shade = mix(shade, shade * 0.80, 1.0 - smoothstep(-0.75, -0.15, ndl));
    vec3 color = mix(shade, own * (0.94 + 0.06 * max(ndl, 0.0)), lit);
    float rim = pow(1.0 - clamp(dot(N, V), 0.0, 1.0), 3.0) * lit;
    color = color + (vec3(1.0) - color) * 0.22 * rim;
    vec3 H = normalize(L + V);
    float spread = mix(0.012, 0.16, clamp(roughness, 0.0, 1.0)) * (1.0 + metalness);
    float spot = smoothstep(1.0 - spread - aa, 1.0 - spread + aa, dot(N, H));
    float strength = mix(0.85, 0.2, clamp(roughness, 0.0, 1.0));
    return mix(color, vec3(1.0), spot * strength * lit);
}
vec3 mate_room(vec3 dir, float roughness) {
    float soft = 0.06 + 0.5 * roughness;
    vec3 room = mix(vec3(0.10, 0.10, 0.11), vec3(0.42, 0.44, 0.47), smoothstep(-0.3 - soft, soft, dir.y));
    room = mix(room, vec3(0.86, 0.88, 0.91), smoothstep(0.4 - soft, 0.75 + soft, dir.y));
    float box = smoothstep(0.82 - soft, 0.88 + soft * 0.5, dot(dir, normalize(vec3(-0.6, 0.55, 0.6))));
    float strip = (1.0 - smoothstep(0.05, 0.1 + soft, abs(dir.x - 0.85))) * smoothstep(-0.4, -0.1, dir.y);
    return room + vec3(2.2, 2.2, 2.1) * box * (1.0 - roughness * 0.6) + vec3(1.2, 1.25, 1.35) * strip * (1.0 - roughness * 0.5);
}
vec3 mate_studio(vec3 base, vec3 N, vec3 V, vec3 L, vec3 rimL, vec3 front, vec3 right, float roughness, float metalness) {
    float rough = clamp(roughness, 0.05, 1.0);
    float a2 = rough * rough * rough * rough;
    float ndl = max(dot(N, L), 0.0);
    float ndv = max(dot(N, V), 0.0001);
    vec3 H = normalize(L + V);
    float ndh = max(dot(N, H), 0.0);
    float lobe = ndh * ndh * (a2 - 1.0) + 1.0;
    float d = a2 / (3.14159 * lobe * lobe);
    vec3 f0 = mix(vec3(0.04), base, metalness);
    vec3 fresnel = f0 + (vec3(1.0) - f0) * pow(1.0 - ndv, 5.0);
    vec3 sky = mix(vec3(0.30, 0.29, 0.28), vec3(0.95, 0.97, 1.0), 0.5 + 0.5 * N.y);
    vec3 diffuse = base * (1.0 - metalness) * (sky * 0.55 + vec3(1.0, 0.97, 0.92) * ndl * 0.8);
    vec3 R = reflect(-V, N);
    vec3 env = mate_room(vec3(dot(R, right), R.y, dot(R, front)), rough) * fresnel * mix(0.3, 1.0, metalness);
    vec3 spec = vec3(min(d, 40.0) * ndl * 0.12) * fresnel;
    float rim = pow(1.0 - ndv, 2.0) * max(dot(N, rimL), 0.0);
    vec3 color = diffuse + env + spec + vec3(0.55, 0.65, 0.85) * rim * 0.35;
    return color / (vec3(1.0) + color * 0.18);
}
vec3 mate_encode(vec3 linearColor) {
    vec3 x = clamp(linearColor, vec3(0.0), vec3(1.0));
    vec3 low = x * 12.92;
    vec3 high = 1.055 * pow(x, vec3(1.0 / 2.4)) - 0.055;
    return mix(low, high, step(vec3(0.0031308), x));
}
    uniform vec3 eye;
    uniform vec4 style;
    uniform vec3 baseColor;
    uniform vec3 emissive;
    uniform vec4 surface;
    uniform vec4 flags;
    uniform vec3 bands[16];
    varying vec3 mateWorldPosition;
    varying vec3 mateNormal;
    varying vec2 mateUV;
    void main() {
      vec3 base = baseColor;
      int count = int(surface.w);
      if (count > 0) {
        int band = int(clamp(floor((1.0 - mateUV.y) * float(count)), 0.0, float(count - 1)));
        for (int i = 0; i < 16; i++) if (i == band) base = bands[i];
      }
      vec3 V = normalize(eye - mateWorldPosition);
      vec3 N = normalize(mateNormal);
      if (flags.y > 0.5) {
        N = normalize(cross(dFdx(mateWorldPosition), dFdy(mateWorldPosition)));
        if (dot(N, V) < 0.0) N = -N;
      } else if (!gl_FrontFacing) N = -N;
      float aa = clamp(length(fwidth(N)) * 0.5, 0.002, 0.1);
      float roughness = max(surface.x, clamp(length(fwidth(N)) * 0.8, 0.0, 0.5));
      vec3 front = mate_front(eye);
      vec3 right = mate_right(front);
      vec3 L = mate_key_light(front, right);
      vec3 color = style.x > 0.5
        ? mate_illustrated(base, N, V, L, roughness, surface.y, aa)
        : mate_studio(base, N, V, L, mate_rim_light(front, right), front, right, roughness, surface.y);
      gl_FragColor = vec4(mate_encode(color + emissive), surface.z);
    }
  `;

  const PRESETS = {
    steel: { color: '#B8BDC3', roughness: 0.32, metalness: 1 },
    aluminium: { color: '#D3D6DA', roughness: 0.45, metalness: 1 },
    titanium: { color: '#A9A59D', roughness: 0.5, metalness: 1 },
    chrome: { color: '#F2F4F6', roughness: 0.05, metalness: 1 },
    brass: { color: '#D8B460', roughness: 0.3, metalness: 1 },
    copper: { color: '#D2895B', roughness: 0.3, metalness: 1 },
    gold: { color: '#F1C65A', roughness: 0.22, metalness: 1 },
    iron: { color: '#76787B', roughness: 0.62, metalness: 0.85 },
    metal: { color: '#B0B4B9', roughness: 0.38, metalness: 0.9 },
    black: { color: '#1E1F22', roughness: 0.5, metalness: 0 },
    rubber: { color: '#2B2C2F', roughness: 0.95, metalness: 0 },
    wood: { color: '#A8774A', roughness: 0.78, metalness: 0 },
    ceramic: { color: '#F3F1EC', roughness: 0.18, metalness: 0 },
    paper: { color: '#FAF5EA', roughness: 0.95, metalness: 0 },
    gloss: { color: '#D8D9DC', roughness: 0.2, metalness: 0 },
    paint: { color: '#D8D9DC', roughness: 0.32, metalness: 0 },
    plastic: { color: '#D8D9DC', roughness: 0.42, metalness: 0 },
    soft: { color: '#D8D9DC', roughness: 0.66, metalness: 0 },
    matte: { color: '#D8D9DC', roughness: 0.9, metalness: 0 },
    glass: { color: '#CFE5F4', roughness: 0.05, metalness: 0, opacity: 0.35 },
    water: { color: '#5AA8E4', roughness: 0.1, metalness: 0, opacity: 0.55 },
    glow: { color: '#FFB347', roughness: 0.4, metalness: 0, glow: 1.2 },
  };
  PRESETS.alu = PRESETS.aluminum = PRESETS.aluminium;

  const stages = new Map();
  let root = null, handle = {}, observer = null, seen = new Set(), loopWaiting = false, lastFrame = null;
  let inspecting = false, envMap = null, arrivals = 0;

  const T = () => globalThis.THREE;
  const now = () => globalThis.performance.now();
  const warn = (...a) => { try { console.warn('[MateStage3D]', ...a); } catch (e) { /* no console */ } };
  const finite = v => typeof v === 'number' && Number.isFinite(v);
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));
  const num = (v, d) => (finite(+v) && v !== null && v !== '' ? +v : d);
  const isNative = () => globalThis.__heymateNativeMetal === true;
  const unitPx = () => { const u = globalThis.__mateUnitPx; return finite(u) && u > 0 ? u : 1; };
  const attr = (el, k) => { const v = el.getAttribute ? el.getAttribute(k) : null; return v == null ? null : v; };
  function parse(text) {
    if (text == null) return {};
    try { const v = JSON.parse(text); return v && typeof v === 'object' ? v : {}; } catch (e) { return {}; }
  }
  const vec3 = v => (Array.isArray(v) && v.length >= 3 && v.slice(0, 3).every(x => finite(+x) && x !== null) ? new (T().Vector3)(+v[0], +v[1], +v[2]) : null);
  const cleanName = name => String(name == null ? '' : name).replace(/ (mirror|\d+)$/, '');
  function allVisible(o) { for (; o; o = o.parent) if (!o.visible) return false; return true; }
  function setColor(color, value) {
    if (value == null || value === '') return false;
    try { color.set(value); return true; } catch (e) { return false; }
  }
  function eachMaterial(obj, fn) {
    obj.traverse(o => { if (!o.material) return; for (const m of Array.isArray(o.material) ? o.material : [o.material]) fn(m, o); });
  }

  // ---------------------------------------------------------------- beat time from the CSS animation text
  function delayOf(el) {
    const text = el.style && typeof el.style.animation === 'string' ? el.style.animation : '';
    const times = [...text.matchAll(/(-?\d*\.?\d+)(ms|s)\b/g)];
    if (times.length < 2) return 0;
    const v = parseFloat(times[1][1]) * (times[1][2] === 'ms' ? 0.001 : 1);
    return finite(v) && v > 0 ? v : 0;
  }

  // ---------------------------------------------------------------- materials
  function standardMaterial(spec) {
    const THREE = T();
    spec = spec && typeof spec === 'object' ? spec : {};
    let preset = 'gloss', tint = spec.color != null ? spec.color : spec.tint;
    if (typeof spec.mat === 'string' && spec.mat) {
      const [name, colour] = spec.mat.split(':');
      const key = name.trim().toLowerCase();
      if (PRESETS[key]) { preset = key; if (tint == null && colour) tint = colour.trim(); }
      else if (tint == null) tint = spec.mat.trim();
    }
    const p = PRESETS[preset];
    const m = new THREE.MeshStandardMaterial({ color: p.color, roughness: p.roughness, metalness: p.metalness });
    setColor(m.color, tint);
    if (finite(+spec.roughness) && spec.roughness !== null) m.roughness = clamp(+spec.roughness, 0, 1);
    if (finite(+spec.metalness) && spec.metalness !== null) m.metalness = clamp(+spec.metalness, 0, 1);
    if (spec.double || spec.cut) m.side = THREE.DoubleSide;
    if (spec.flat) m.flatShading = true;
    const opacity = finite(+spec.opacity) && spec.opacity !== null ? clamp(+spec.opacity, 0, 1) : (p.opacity != null ? p.opacity : 1);
    m.opacity = opacity;
    if (opacity < 1) { m.transparent = true; m.depthWrite = false; }
    const glow = spec.glow === true ? 1 : finite(+spec.glow) && spec.glow !== null && spec.glow !== false ? +spec.glow : p.glow;
    if (glow || spec.emissive) {
      if (!setColor(m.emissive, typeof spec.emissive === 'string' ? spec.emissive : null)) m.emissive.copy(m.color);
      const k = finite(+spec.emissiveIntensity) && spec.emissiveIntensity !== null ? +spec.emissiveIntensity : glow ? Math.max(glow, 0.6) : 0.8;
      m.emissiveIntensity = k;
    }
    return m;
  }

  function illustratedMaterial(std, mesh, stage) {
    const THREE = T();
    const uniforms = {
      eye: { value: new THREE.Vector3() },
      style: { value: new THREE.Vector4(1, 0, 0, 0) },
      baseColor: { value: new THREE.Color() },
      emissive: { value: new THREE.Color() },
      surface: { value: new THREE.Vector4() },
      flags: { value: new THREE.Vector4() },
      bands: { value: Array.from({ length: 16 }, () => new THREE.Color()) },
      mateNormalMatrix: { value: new THREE.Matrix3() },
    };
    const m = new THREE.ShaderMaterial({ uniforms, vertexShader: SHADER_VERTEX, fragmentShader: SHADER_FRAGMENT,
      side: std.side, transparent: std.transparent, depthWrite: std.depthWrite, opacity: std.opacity });
    m.extensions = Object.assign(m.extensions || {}, { derivatives: true });
    m.clipping = true;
    m.toneMapped = false;
    m.userData.mateShader = true;
    m.color = std.color.clone();
    m.emissive = std.emissive.clone();
    m.emissiveIntensity = std.emissiveIntensity;
    m.roughness = std.roughness;
    m.metalness = std.metalness;
    std.dispose();
    mesh.onBeforeRender = (renderer, scene, camera) => {
      const u = m.uniforms, spec = mesh.userData.material || {};
      if (camera && camera.matrixWorld) u.eye.value.setFromMatrixPosition(camera.matrixWorld);
      u.style.value.x = stage.look === 'illustrated' ? 1 : 0;
      u.baseColor.value.copy(m.color);
      u.emissive.value.copy(m.emissive || new THREE.Color(0, 0, 0)).multiplyScalar(finite(m.emissiveIntensity) ? m.emissiveIntensity : 1);
      const list = Array.isArray(spec.bands) ? spec.bands : Array.isArray(spec.colors) ? spec.colors : [];
      let count = 0;
      for (const c of list.slice(0, 16)) if (setColor(u.bands.value[count], c)) count++;
      u.surface.value.set(m.roughness, m.metalness, m.opacity, count);
      u.flags.value.set(0, spec.flat ? 1 : 0, spec.double ? 1 : 0, 0);
      u.mateNormalMatrix.value.getNormalMatrix(mesh.matrixWorld);
    };
    return m;
  }

  // ---------------------------------------------------------------- stage creation
  function studioEnvironment(renderer) {
    const THREE = T();
    if (envMap) return envMap;
    const room = new THREE.Scene();
    const walls = new THREE.Mesh(new THREE.BoxGeometry(10, 6, 10), new THREE.MeshBasicMaterial({ color: 0x55585e, side: THREE.BackSide }));
    room.add(walls);
    const panel = (w, h, x, y, z, k) => {
      const p = new THREE.Mesh(new THREE.PlaneGeometry(w, h), new THREE.MeshBasicMaterial({ color: new THREE.Color(k, k, k), side: THREE.DoubleSide }));
      p.position.set(x, y, z); p.lookAt(0, 0, 0); room.add(p);
    };
    panel(4, 2, -3, 2.8, 3, 6); panel(1, 4, 4.5, 0.5, 0, 3); panel(6, 6, 0, 2.95, 0, 2);
    const pm = new THREE.PMREMGenerator(renderer);
    const target = pm.fromScene(room, 0.04);
    envMap = target && target.texture;
    if (typeof pm.dispose === 'function') pm.dispose();
    room.traverse(o => { if (o.geometry) o.geometry.dispose(); if (o.material) o.material.dispose(); });
    return envMap;
  }

  function createStage(el) {
    const THREE = T(), doc = globalThis.document;
    const id = String(attr(el, 'id') != null ? attr(el, 'id') : el.id);
    const u = unitPx();
    const x = num(attr(el, 'x'), 0) * u, y = num(attr(el, 'y'), 0) * u;
    const w = Math.max(1, num(attr(el, 'width'), 300) * u), h = Math.max(1, num(attr(el, 'height'), 300) * u);
    const canvas = doc.createElement('canvas');
    Object.assign(canvas.style, { position: 'absolute', left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px', pointerEvents: 'none' });
    const labels = doc.createElement('div');
    Object.assign(labels.style, { position: 'absolute', left: x + 'px', top: y + 'px', width: w + 'px', height: h + 'px', pointerEvents: 'none', overflow: 'visible' });
    const leader = doc.createElementNS(SVG_NS, 'svg');
    leader.setAttribute('width', w); leader.setAttribute('height', h);
    Object.assign(leader.style, { position: 'absolute', left: '0px', top: '0px', overflow: 'visible', pointerEvents: 'none' });
    labels.appendChild(leader);
    root.appendChild(canvas);
    root.appendChild(labels);

    const look = attr(el, 'data-look') || 'illustrated';
    const stage = {
      id, el, canvas, labels, leader, renderer: null, scene: null, pivot: null, camera: null, w, h,
      yaw: 0, tilt: 15 * DEG, spin: 0.7, zoom: 1, target: undefined, holdUntil: 0,
      parts: new Map(), pending: [], motions: [], labelList: [], ticks: [],
      centre: new THREE.Vector3(), radius: 1, look, ink: attr(el, 'data-ink') || '#1F2328', floor: null,
      suppressed: false, vertices: 0, visited: new Set(), lastVisit: -Infinity, probe: null, pulses: new Map(),
    };
    let renderer;
    if (isNative()) {
      renderer = globalThis.MateMetal.create(canvas);
      renderer.stage = stage;
      labels.style.display = 'none';
    } else {
      renderer = new THREE.WebGLRenderer({ canvas, alpha: true, antialias: true });
    }
    const dpr = (globalThis.window && globalThis.window.devicePixelRatio) || 1;
    renderer.setPixelRatio(Math.min(2, dpr));
    renderer.setSize(w, h, false);
    renderer.outputColorSpace = THREE.SRGBColorSpace;
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    if (!renderer.shadowMap) renderer.shadowMap = {};
    renderer.shadowMap.enabled = true;
    renderer.shadowMap.type = THREE.PCFSoftShadowMap;
    stage.renderer = renderer;

    const scene = new THREE.Scene();
    const hemi = new THREE.HemisphereLight(0xffffff, 0x8a877f, 1.1);
    const key = new THREE.DirectionalLight(0xffffff, 2.2);
    key.castShadow = true;
    key.shadow.mapSize.set(1024, 1024);
    const rim = new THREE.DirectionalLight(0xdde6ff, 0.9);
    const floor = new THREE.Mesh(new THREE.PlaneGeometry(1, 1), new THREE.ShadowMaterial({ opacity: 0.16 }));
    floor.rotation.x = -Math.PI / 2;
    floor.receiveShadow = true;
    const pivot = new THREE.Group();
    scene.add(hemi, key, key.target, rim, floor, pivot);
    Object.assign(stage, { scene, pivot, floor, key, rim });
    if (!isNative() && look !== 'illustrated') {
      scene.environment = studioEnvironment(renderer);
      renderer.localClippingEnabled = true;
    }
    stage.camera = new THREE.PerspectiveCamera(35, w / h, 0.01, 1000);
    applyCamera(stage, parse(attr(el, 'data-camera')));
    placeLights(stage, new THREE.Box3(new THREE.Vector3(-1, -1, -1), new THREE.Vector3(1, 1, 1)));
    stages.set(id, stage);
    ensureLoop();
    return stage;
  }

  function applyCamera(stage, spec) {
    if (!spec || typeof spec !== 'object') return;
    const f = v => finite(v);
    if (f(spec.tilt)) stage.tilt = clamp(spec.tilt, -80, 80) * DEG;
    if (f(spec.turn)) stage.yaw = clamp(spec.turn, -180, 180) * DEG;
    if (f(spec.spin)) stage.spin = clamp(spec.spin, -2, 2);
    if (f(spec.zoom)) stage.zoom = clamp(spec.zoom, 0.5, 3);
    if (f(spec.fov)) { stage.camera.fov = clamp(spec.fov, 10, 100); stage.camera.updateProjectionMatrix(); }
    if (Array.isArray(spec.target) && spec.target.length >= 3 && spec.target.slice(0, 3).every(f)) stage.target = new (T().Vector3)(spec.target[0], spec.target[1], spec.target[2]);
  }

  function placeLights(stage, box) {
    const THREE = T(), c = stage.centre, r = stage.radius;
    stage.floor.position.set(c.x, box.min.y - r * 0.002, c.z);
    stage.floor.scale.setScalar(r * 10);
    stage.key.position.set(c.x - r * 1.6, c.y + r * 2.6, c.z + r * 2.0);
    stage.key.target.position.copy(c);
    const sc = stage.key.shadow.camera;
    sc.left = sc.bottom = -r * 1.6; sc.right = sc.top = r * 1.6; sc.near = r * 0.1; sc.far = r * 8;
    sc.updateProjectionMatrix();
    stage.rim.position.set(c.x + r * 1.2, c.y + r * 1.4, c.z - r * 3);
    void THREE;
  }

  // ---------------------------------------------------------------- parts and framing
  function addPart(stage, data, due) {
    const THREE = T();
    if (stage.parts.size >= MAX_PARTS) { warn('part limit reached; ignoring', data.id); return; }
    const id = String(data.id != null ? data.id : 'part' + stage.parts.size);
    if (stage.parts.has(id)) return;
    const spec = data.material && typeof data.material === 'object' ? data.material : {};
    let obj;
    try {
      if (data.kind === 'group') obj = new THREE.Group();
      else {
        const recipe = typeof data.recipe === 'string' ? data.recipe : data.recipe != null ? JSON.stringify(data.recipe) : JSON.stringify(data.params != null ? data.params : {});
        const out = globalThis.mateThreeBuild(String(data.kind), recipe || '{}');
        if (!out || !out.positions || !out.positions.length) throw Error('no geometry');
        const count = out.positions.length / 3;
        if (stage.vertices + count > MAX_VERTICES) throw Error('figure exceeds ' + MAX_VERTICES + ' vertices');
        const g = new THREE.BufferGeometry();
        g.setAttribute('position', new THREE.BufferAttribute(new Float32Array(out.positions), 3));
        if (out.normals && out.normals.length === out.positions.length) g.setAttribute('normal', new THREE.BufferAttribute(new Float32Array(out.normals), 3));
        if (out.uvs && out.uvs.length === count * 2) g.setAttribute('uv', new THREE.BufferAttribute(new Float32Array(out.uvs), 2));
        if (out.colors && out.colors.length === out.positions.length) g.setAttribute('color', new THREE.BufferAttribute(new Float32Array(out.colors), 3));
        if (out.indices && out.indices.length) g.setIndex(new THREE.BufferAttribute(new Uint32Array(out.indices), 1));
        if (!g.attributes.normal) g.computeVertexNormals();
        g.computeBoundingBox();
        g.computeBoundingSphere();
        const mesh = new THREE.Mesh(g, null);
        let material = standardMaterial(spec);
        if (g.attributes.color) material.vertexColors = true;
        if (stage.look === 'illustrated' && !isNative()) material = illustratedMaterial(material, mesh, stage);
        mesh.material = material;
        mesh.castShadow = mesh.receiveShadow = true;
        stage.vertices += count;
        obj = mesh;
      }
    } catch (e) {
      warn('part ' + id + ' failed:', e && e.message || e);
      obj = new THREE.Group();
    }
    obj.name = data.name != null && data.name !== '' ? String(data.name) : id;
    const at = vec3(data.at);
    if (at) obj.position.copy(at);
    const rot = vec3(data.rotate);
    if (rot) obj.rotation.set(rot.x * DEG, rot.y * DEG, rot.z * DEG);
    obj.userData = { id, base: obj.position.clone(), baseRot: obj.rotation.clone(), scale: +data.scale || 1, grow: due, material: spec };
    obj.scale.setScalar(1e-4);
    const parent = data.parent != null && stage.parts.get(String(data.parent)) || stage.pivot;
    parent.add(obj);
    stage.parts.set(id, obj);
    frame(stage);
  }

  function frame(stage) {
    const THREE = T(), saved = [];
    for (const p of stage.parts.values()) { saved.push([p, p.scale.clone()]); p.scale.setScalar(p.userData.scale || 1); }
    stage.pivot.updateMatrixWorld(true);
    const box = new THREE.Box3();
    for (const p of stage.parts.values()) {
      if (!p.isMesh || !p.geometry || !p.geometry.boundingBox) continue;
      box.union(p.geometry.boundingBox.clone().applyMatrix4(p.matrixWorld));
    }
    for (const [p, s] of saved) p.scale.copy(s);
    stage.pivot.updateMatrixWorld(true);
    if (box.isEmpty()) return;
    const sphere = box.getBoundingSphere(new THREE.Sphere());
    stage.centre.copy(sphere.center);
    stage.radius = Math.max(1e-3, sphere.radius);
    placeLights(stage, box);
  }

  // ---------------------------------------------------------------- labels
  function addLabel(stage, data, el) {
    const doc = globalThis.document;
    const size = finite(+data.size) && data.size !== null ? +data.size : finite(+attr(el, 'font-size')) && attr(el, 'font-size') !== null ? +attr(el, 'font-size') : 19;
    const div = doc.createElement('div');
    div.textContent = String(data.text == null ? '' : data.text);
    Object.assign(div.style, {
      position: 'absolute', left: '0px', top: '0px', font: `600 ${(0.8 * size).toFixed(1)}px -apple-system, system-ui, sans-serif`,
      color: '#1F2328', background: '#FFFFFF', borderRadius: '999px', padding: '3px 10px', whiteSpace: 'nowrap', overflow: 'hidden',
      textOverflow: 'ellipsis', maxWidth: Math.max(10, stage.w - 12) + 'px', boxSizing: 'border-box', opacity: '0',
      transition: 'opacity 0.3s', boxShadow: '0 1px 4px rgba(0,0,0,0.18)', transform: 'translate(0, -50%)',
    });
    const path = doc.createElementNS(SVG_NS, 'path');
    path.setAttribute('fill', 'none');
    path.setAttribute('stroke', stage.ink);
    path.setAttribute('stroke-width', '1.5');
    path.setAttribute('stroke-opacity', '0.6');
    path.style.display = 'none';
    stage.labels.appendChild(div);
    stage.leader.appendChild(path);
    const explicit = data.side === 'left' || data.side === 'right' ? data.side : null;
    stage.labelList.push({ div, path, data: Object.assign({}, data, { size }), side: explicit || 'right', explicit, anchorX: 0, anchorY: 0, order: null, y: null });
  }

  function updateLabels(stage) {
    const THREE = T(), w = stage.w, h = stage.h, v = new THREE.Vector3(), box = new THREE.Box3();
    const shown = { left: [], right: [] };
    for (const l of stage.labelList) {
      const follow = l.data.follow;
      let part = null;
      if (follow != null && follow !== '') {
        part = stage.parts.get(String(follow));
        if (!part || !allVisible(part)) { l.div.style.opacity = '0'; l.path.style.display = 'none'; continue; }
      }
      if (part && part.isMesh && part.geometry && part.geometry.boundingBox) box.copy(part.geometry.boundingBox).applyMatrix4(part.matrixWorld).getCenter(v);
      else if (part) part.getWorldPosition(v);
      else { const p = vec3(l.data.point); if (p) v.copy(p); else v.set(0, 0, 0); }
      v.project(stage.camera);
      l.anchorX = (v.x + 1) / 2 * w;
      l.anchorY = (1 - v.y) / 2 * h;
      if (l.order == null) l.order = l.anchorY;
      if (l.explicit) l.side = l.explicit;
      else {
        const band = w * 0.04;
        if (l.anchorX < w / 2 - band) l.side = 'left';
        else if (l.anchorX > w / 2 + band) l.side = 'right';
      }
      shown[l.side].push(l);
    }
    for (const side of ['left', 'right']) {
      const list = shown[side].sort((a, b) => a.order - b.order), gap = 32, targets = [];
      let prev = -Infinity;
      for (const l of list) { const t = Math.max(clamp(l.anchorY, 16, h - 16), prev + gap); targets.push(t); prev = t; }
      let next = Infinity;
      for (let i = list.length - 1; i >= 0; i--) { targets[i] = Math.min(targets[i], h - 16, next - gap); next = targets[i]; }
      list.forEach((l, i) => {
        const target = targets[i];
        l.y = l.y == null || !finite(l.y) ? target : l.y + (target - l.y) * 0.25;
        const size = l.data.size || 19;
        const estimate = String(l.data.text || '').length * size * 0.8 * 0.56 + 22;
        const width = Math.min(l.div.offsetWidth || estimate, w - 12);
        const x = side === 'left' ? Math.max(w * 0.14, width + 6) : Math.min(w - w * 0.14, w - width - 6);
        l.div.style.left = x + 'px';
        l.div.style.top = l.y + 'px';
        l.div.style.transform = side === 'left' ? 'translate(-100%, -50%)' : 'translate(0, -50%)';
        l.div.style.opacity = '1';
        const x0 = side === 'left' ? x + 4 : x - 4;
        l.path.setAttribute('d', `M${x0.toFixed(1)} ${l.y.toFixed(1)} L${l.anchorX.toFixed(1)} ${l.anchorY.toFixed(1)}`);
        l.path.style.display = '';
      });
    }
  }

  // ---------------------------------------------------------------- motions and ticks
  function axisOf(m) {
    const a = vec3(m.axis) || new (T().Vector3)(0, 1, 0);
    return a.lengthSq() > 0 ? a.normalize() : a.set(0, 1, 0);
  }

  function applyColorTo(obj, value) {
    eachMaterial(obj, mat => { if (mat.color) setColor(mat.color, value); });
  }

  function runMotions(stage, t) {
    const THREE = T();
    stage.pulses.clear();
    for (const m of stage.motions) {
      if (!m || typeof m !== 'object') continue;
      const time = (t - (finite(m.start) ? m.start : t)) / 1000;
      if (m.kind === 'sliderCrank') { sliderCrank(stage, m, time); continue; }
      const target = stage.parts.get(String(m.target));
      if (!target) continue;
      const u = target.userData, period = num(m.period, 6) || 6, axis = axisOf(m), phase = 2 * Math.PI * time / period;
      switch (m.kind) {
        case 'spin': {
          const base = new THREE.Quaternion().setFromEuler(u.baseRot);
          target.quaternion.copy(base).multiply(new THREE.Quaternion().setFromAxisAngle(axis, phase));
          break;
        }
        case 'bob':
          target.position.copy(u.base).addScaledVector(axis, num(m.amount, 0.1) * Math.sin(phase));
          break;
        case 'pulse':
          stage.pulses.set(target, 1 + num(m.amount, 0.08) * Math.sin(phase));
          break;
        case 'orbit': {
          const c = vec3(m.center) || new THREE.Vector3();
          target.position.copy(u.base).sub(c).applyAxisAngle(axis, phase).add(c);
          break;
        }
        case 'path': {
          const pts = (Array.isArray(m.points) ? m.points : []).map(vec3).filter(Boolean);
          if (pts.length < 2) break;
          const segments = m.closed ? pts.length : pts.length - 1;
          let f = time / period;
          f = m.once ? clamp(f, 0, 1) : f - Math.floor(f);
          const s = f * segments, i = Math.min(segments - 1, Math.floor(s));
          target.position.lerpVectors(pts[i], pts[(i + 1) % pts.length], s - i);
          break;
        }
        case 'tween': {
          if (m.finished) break;
          if (!m._from) { m._from = target.position.clone(); m._fromQ = target.quaternion.clone(); }
          const dur = num(m.period, 0.35) || 0.35, k = clamp(time / dur, 0, 1), e = 1 - Math.pow(1 - k, 3);
          const to = vec3(m.to), rot = vec3(m.rot);
          if (to) target.position.lerpVectors(m._from, to, e);
          let toQ = null;
          if (rot) { toQ = new THREE.Quaternion().setFromEuler(new THREE.Euler(rot.x * DEG, rot.y * DEG, rot.z * DEG)); target.quaternion.slerpQuaternions(m._fromQ, toQ, e); }
          if (k >= 1) {
            m.finished = true;
            if (to) u.base.copy(to);
            if (toQ) u.baseRot.setFromQuaternion(toQ);
          }
          break;
        }
        case 'set': {
          if (m.applied) break;
          m.applied = true;
          if (finite(+m.scale) && m.scale !== null) u.scale = +m.scale;
          if (m.show != null) target.visible = !!m.show;
          if (finite(+m.glow) && m.glow !== null) eachMaterial(target, mat => { if (mat.emissive && mat.color) { mat.emissive.copy(mat.color); mat.emissiveIntensity = +m.glow; } });
          if (m.color != null) applyColorTo(target, m.color);
          break;
        }
        default: break;
      }
    }
  }

  function sliderCrank(stage, m, time) {
    const crank = stage.parts.get(String(m.target)), piston = stage.parts.get(String(m.piston)), rod = stage.parts.get(String(m.rod));
    if (!crank || !piston || !rod || !crank.visible || !piston.visible || !rod.visible) return;
    const r = num(m.radius, 0.3), L = Math.max(num(m.rodLength, 1), Math.abs(r) + 1e-6), period = num(m.period, 2) || 2;
    const theta = 2 * Math.PI * time / period;
    crank.rotation.set(0, 0, theta);
    const c = crank.position, pinX = -r * Math.sin(theta), pinY = r * Math.cos(theta);
    const rise = Math.sqrt(L * L - pinX * pinX);
    piston.position.set(c.x, c.y + pinY + rise, c.z);
    rod.position.set(c.x + pinX + (piston.position.x - (c.x + pinX)) / 2, c.y + pinY + rise / 2, c.z);
    rod.rotation.set(0, 0, Math.atan2(pinX, rise));
  }

  function runTicks(stage, t, dt) {
    if (!handle || typeof handle.tick3d !== 'function' || !stage.ticks.length) return;
    let result;
    try { result = handle.tick3d(stage.id, stage.ticks.map(k => [k.id, (t - k.start) / 1000]), dt); }
    catch (e) { warn('tick failed:', e && e.message || e); return; }
    if (!result || !result.length) return;
    for (let i = 0; i + 14 <= result.length; i += 14) {
      const part = stage.parts.get(stage.id + 'p' + result[i]);
      if (!part) continue;
      const flags = result[i + 1] | 0, u = part.userData;
      if (flags & 1) { part.position.set(result[i + 2], result[i + 3], result[i + 4]); u.base.copy(part.position); }
      if (flags & 2) { part.rotation.set(result[i + 5] * DEG, result[i + 6] * DEG, result[i + 7] * DEG); u.baseRot.copy(part.rotation); }
      if (flags & 4) u.scale = result[i + 8];
      if (flags & 8) part.visible = result[i + 9] !== 0;
      if (flags & 16) eachMaterial(part, mat => { if (mat.emissive && mat.color) { mat.emissive.copy(mat.color); mat.emissiveIntensity = result[i + 10]; } });
      if (flags & 32) eachMaterial(part, mat => { if (mat.color) mat.color.setRGB(result[i + 11], result[i + 12], result[i + 13], T().SRGBColorSpace); });
    }
  }

  function grow(stage, t) {
    for (const p of stage.parts.values()) {
      const u = p.userData;
      const k = inspecting ? 1 : clamp((t - u.grow) / GROW_MS, 0, 1), e = 1 - Math.pow(1 - k, 3);
      p.scale.setScalar(Math.max(1e-4, e * (u.scale || 1) * (inspecting ? 1 : stage.pulses.get(p) || 1)));
    }
  }

  // ---------------------------------------------------------------- camera, clipping, picking
  function placeCamera(stage, t, dt) {
    const cam = stage.camera;
    if (!(t < stage.holdUntil)) stage.yaw += dt * stage.spin * 0.5;
    const target = stage.target || stage.centre, r = stage.radius;
    const halfV = cam.fov * DEG / 2, halfH = Math.atan(Math.tan(halfV) * cam.aspect);
    const dist = Math.max(r * 1.05, r / Math.sin(Math.min(halfV, halfH)) * 1.08 / stage.zoom);
    cam.near = Math.max(1e-3, dist * 0.01);
    cam.far = dist + r * 20;
    cam.updateProjectionMatrix();
    cam.position.set(
      target.x + Math.sin(stage.yaw) * Math.cos(stage.tilt) * dist,
      target.y + Math.sin(stage.tilt) * dist,
      target.z + Math.cos(stage.yaw) * Math.cos(stage.tilt) * dist);
    cam.lookAt(target);
    cam.updateMatrixWorld(true);
  }

  function cutPlane(stage, spec, plane) {
    const THREE = T();
    if (spec.cutFacing && spec.cut) {
      const v = stage.camera.position.clone().sub(stage.centre);
      if (v.lengthSq() === 0) v.set(0, 0, 1);
      v.normalize();
      return plane.set(v.clone().negate(), v.dot(stage.centre));
    }
    if (Array.isArray(spec.cut) && spec.cut.length >= 4 && spec.cut.slice(0, 4).every(x => finite(+x))) {
      return plane.set(new THREE.Vector3(-spec.cut[0], -spec.cut[1], -spec.cut[2]), +spec.cut[3]);
    }
    return null;
  }

  function updateClipping(stage) {
    if (!stage.renderer.localClippingEnabled) return;
    const THREE = T();
    for (const p of stage.parts.values()) {
      if (!p.isMesh || !p.material) continue;
      const spec = p.userData.material || {}, mat = p.material;
      const plane = cutPlane(stage, spec, (mat.clippingPlanes && mat.clippingPlanes[0]) || new THREE.Plane());
      if (plane) { if (!mat.clippingPlanes || mat.clippingPlanes[0] !== plane) mat.clippingPlanes = [plane]; mat.clipShadows = true; }
      else if (mat.clippingPlanes && mat.clippingPlanes.length) mat.clippingPlanes = [];
    }
  }

  function keptHit(stage, obj, point) {
    if (!allVisible(obj)) return false;
    if (!isNative() && !stage.renderer.localClippingEnabled) return true;
    const spec = (obj.userData && obj.userData.material) || {};
    if (!spec.cut) return true;
    if (spec.cutFacing) {
      const v = stage.camera.position.clone().sub(stage.centre);
      if (v.lengthSq() === 0) return true;
      v.normalize();
      return point.dot(v) <= stage.centre.dot(v);
    }
    if (Array.isArray(spec.cut) && spec.cut.length >= 4 && spec.cut.slice(0, 4).every(x => finite(+x)))
      return point.x * spec.cut[0] + point.y * spec.cut[1] + point.z * spec.cut[2] <= +spec.cut[3];
    return true;
  }

  function partOf(stage, obj) {
    for (let o = obj; o && o !== stage.pivot; o = o.parent) {
      const id = o.userData && o.userData.id;
      if (id != null && stage.parts.get(id) === o) return o;
    }
    return null;
  }

  // ---------------------------------------------------------------- page tracking
  function findScene(stage) {
    for (const el of root.querySelectorAll('scene3d')) if (el.getAttribute('id') === stage.id) return el;
    return null;
  }

  function syncRect(stage) {
    if (!root || typeof root.querySelectorAll !== 'function') return true;
    const el = findScene(stage);
    if (!el) { dispose(stage); return false; }
    stage.el = el;
    const parent = el.parentNode;
    if (parent) {
      if (!stage.probe) {
        const probe = globalThis.document.createElementNS(SVG_NS, 'rect');
        probe.setAttribute('fill', 'none');
        probe.setAttribute('stroke', 'none');
        probe.setAttribute('pointer-events', 'none');
        probe.setAttribute('visibility', 'hidden');
        stage.probe = probe;
      }
      const probe = stage.probe;
      for (const k of ['x', 'y', 'width', 'height', 'transform']) {
        const v = el.getAttribute(k);
        if (v == null) { if (probe.hasAttribute(k)) probe.removeAttribute(k); }
        else if (probe.getAttribute(k) !== v) probe.setAttribute(k, v);
      }
      if (probe.parentNode !== parent || parent.lastChild !== probe) parent.appendChild(probe);
    }
    const r = stage.probe ? stage.probe.getBoundingClientRect() : null;
    if (!r || !(r.width > 0 && r.height > 0)) {
      stage.suppressed = true;
      stage.canvas.style.display = 'none';
      stage.labels.style.visibility = 'hidden';
      if (typeof stage.renderer.setVisible === 'function') stage.renderer.setVisible(false);
      return false;
    }
    stage.suppressed = false;
    stage.canvas.style.display = '';
    stage.labels.style.visibility = '';
    if (typeof stage.renderer.setVisible === 'function') stage.renderer.setVisible(true);
    const base = root.getBoundingClientRect ? root.getBoundingClientRect() : { left: 0, top: 0 };
    const left = r.left - base.left, top = r.top - base.top;
    for (const s of [stage.canvas.style, stage.labels.style]) { s.left = left + 'px'; s.top = top + 'px'; s.width = r.width + 'px'; s.height = r.height + 'px'; }
    if (Math.abs(r.width - stage.w) > 0.5 || Math.abs(r.height - stage.h) > 0.5) {
      stage.w = r.width; stage.h = r.height;
      stage.renderer.setSize(stage.w, stage.h, false);
      stage.camera.aspect = stage.w / stage.h;
      stage.camera.updateProjectionMatrix();
      stage.leader.setAttribute('width', stage.w);
      stage.leader.setAttribute('height', stage.h);
      for (const l of stage.labelList) l.div.style.maxWidth = Math.max(10, stage.w - 12) + 'px';
    }
    return true;
  }

  function buildName(p) {
    const name = String(p.name || '');
    if (name === p.userData.id || / (\d+|mirror)$/.test(name)) return '';
    return name.replace(/([a-z0-9])([A-Z])/g, '$1 $2').replace(/_/g, ' ').toLowerCase().trim();
  }

  function buildVisit(stage, t) {
    if (inspecting || !handle || typeof handle.onBuild !== 'function' || t - stage.lastVisit < VISIT_GAP_MS) return;
    const THREE = T();
    for (const p of stage.parts.values()) {
      if (!p.isMesh || stage.visited.has(p)) continue;
      if (t < p.userData.grow || !allVisible(p)) continue;
      const scale = p.scale.clone();
      p.scale.setScalar(p.userData.scale || 1);
      p.updateMatrixWorld(true);
      const v = p.geometry.boundingBox ? p.geometry.boundingBox.getCenter(new THREE.Vector3()).applyMatrix4(p.matrixWorld) : p.getWorldPosition(new THREE.Vector3());
      p.scale.copy(scale);
      p.updateMatrixWorld(true);
      v.project(stage.camera);
      if (!(Math.abs(v.x) <= 1 && Math.abs(v.y) <= 1 && Math.abs(v.z) <= 1)) return;
      const r = stage.canvas.getBoundingClientRect();
      try {
        handle.onBuild(r.left + (v.x + 1) / 2 * r.width, r.top + (1 - v.y) / 2 * r.height, buildName(p));
        stage.visited.add(p);
        stage.lastVisit = t;
      } catch (e) { warn('build visit failed:', e && e.message || e); }
      return;
    }
  }

  function dispose(stage) {
    stages.delete(stage.id);
    try {
      if (stage.scene) stage.scene.traverse(o => {
        if (o.geometry) o.geometry.dispose();
        if (o.material) for (const m of Array.isArray(o.material) ? o.material : [o.material]) m.dispose();
      });
    } catch (e) { /* already gone */ }
    try { stage.renderer.dispose(); } catch (e) { /* ignore */ }
    for (const el of [stage.canvas, stage.labels, stage.probe]) if (el && typeof el.remove === 'function') el.remove();
  }

  // ---------------------------------------------------------------- elements
  function keyOf(el, tag) {
    if (el.__n != null) return 'n' + el.__n;
    for (const k of ['id', 'data-part', 'data-label', 'data-op', 'data-tick']) { const v = attr(el, k); if (v != null) return tag + ':' + v; }
    return tag + ':?';
  }

  function consume(list) {
    const items = [];
    for (const el of list) {
      if (!el || el.nodeType !== 1) continue;
      const tag = String(el.tagName || '').toLowerCase();
      if (TAGS.includes(tag)) items.push([el, tag]);
    }
    items.sort((a, b) => (a[1] === 'scene3d' ? 0 : 1) - (b[1] === 'scene3d' ? 0 : 1));
    for (const [el, tag] of items) {
      const key = keyOf(el, tag);
      if (seen.has(key)) continue;
      if (tag === 'scene3d') {
        seen.add(key);
        const id = attr(el, 'id') != null ? attr(el, 'id') : el.id;
        if (id == null || stages.has(String(id))) continue;
        if (stages.size >= MAX_STAGES) { warn('stage limit reached; ignoring', id); continue; }
        createStage(el);
        continue;
      }
      const stage = stages.get(String(attr(el, 'data-stage')));
      if (!stage) continue;
      seen.add(key);
      const t = now(), at = t + delayOf(el) * 1000, seq = ++arrivals;
      let run = null;
      if (tag === 'part3d') { const data = parse(attr(el, 'data-part')); run = () => addPart(stage, data, at); }
      else if (tag === 'label3d') { const data = parse(attr(el, 'data-label')); run = () => addLabel(stage, data, el); }
      else if (tag === 'motion3d') { const op = parse(attr(el, 'data-op')); run = () => stage.motions.push(Object.assign({ start: now() }, op)); }
      else if (tag === 'camera3d') { const op = parse(attr(el, 'data-op')); run = () => applyCamera(stage, op); }
      else if (tag === 'tick3d') { const id = attr(el, 'data-tick'); run = () => stage.ticks.push({ id, start: now() }); }
      if (run) stage.pending.push({ at, seq, run });
    }
  }

  function descendants(el) {
    if (!el) return [];
    if (typeof el.querySelectorAll === 'function') return Array.from(el.querySelectorAll(TAGS.join(',')));
    const out = [];
    const walk = e => { for (const c of Array.from(e.children || [])) { out.push(c); walk(c); } };
    walk(el);
    return out;
  }

  // ---------------------------------------------------------------- frame loop
  function step(stage, t, dt) {
    if (!syncRect(stage)) return;
    if (stage.pending.length) {
      stage.pending.sort((a, b) => a.at - b.at || a.seq - b.seq);
      while (stage.pending.length && (inspecting || stage.pending[0].at <= t)) {
        const item = stage.pending.shift();
        try { item.run(); } catch (e) { warn('queued item failed:', e && e.message || e); }
      }
    }
    if (!inspecting) { runMotions(stage, t); runTicks(stage, t, dt); }
    grow(stage, t);
    placeCamera(stage, t, inspecting ? 0 : dt);
    stage.scene.updateMatrixWorld(true);
    updateClipping(stage);
    buildVisit(stage, t);
    updateLabels(stage);
    stage.renderer.render(stage.scene, stage.camera);
  }

  function tick() {
    loopWaiting = false;
    const t = now(), dt = lastFrame == null ? 0 : clamp((t - lastFrame) / 1000, 0, 0.1);
    lastFrame = t;
    for (const stage of Array.from(stages.values())) {
      if (stages.get(stage.id) !== stage) continue;
      try { step(stage, t, dt); } catch (e) { warn('frame failed:', e && e.message || e); }
    }
    if (stages.size) ensureLoop(); else lastFrame = null;
  }

  function ensureLoop() {
    if (loopWaiting || typeof globalThis.requestAnimationFrame !== 'function') return;
    loopWaiting = true;
    globalThis.requestAnimationFrame(tick);
  }

  // ---------------------------------------------------------------- public API
  globalThis.MateStage3D = {
    attach(rootElement, h) {
      root = rootElement;
      handle = h || {};
      if (observer) { try { observer.disconnect(); } catch (e) { /* ignore */ } observer = null; }
      if (typeof globalThis.MutationObserver === 'function' && root) {
        observer = new globalThis.MutationObserver(records => {
          const added = [];
          for (const r of records) for (const n of Array.from(r.addedNodes || [])) { if (n.nodeType !== 1) continue; added.push(n, ...descendants(n)); }
          if (added.length) consume(added);
        });
        try { observer.observe(root, { childList: true, subtree: true }); } catch (e) { /* fake roots */ }
      }
      consume(descendants(root));
      ensureLoop();
    },
    reset() {
      for (const stage of Array.from(stages.values())) dispose(stage);
      if (envMap && typeof envMap.dispose === 'function') envMap.dispose();
      envMap = null;
      seen = new Set();
    },
    get stages() { return stages; },
    get rects() {
      const out = [];
      for (const s of stages.values()) {
        if (s.suppressed) continue;
        const r = s.canvas.getBoundingClientRect();
        out.push([r.left, r.top, r.width, r.height]);
      }
      return out;
    },
    stageAt(x, y) {
      for (const s of stages.values()) {
        if (s.suppressed) continue;
        const r = s.canvas.getBoundingClientRect();
        if (x >= r.left && x <= r.left + r.width && y >= r.top && y <= r.top + r.height) return s;
      }
      return null;
    },
    turn(stage, dx, dy) {
      if (!stage || !finite(dx) || !finite(dy)) return;
      stage.yaw -= dx * 0.01;
      stage.tilt = clamp(stage.tilt + dy * 0.01, -75 * DEG, 75 * DEG);
      stage.holdUntil = now() + 3000;
    },
    zoom(stage, delta) {
      if (!stage || !finite(delta)) return;
      stage.zoom = clamp(stage.zoom * Math.exp(-delta * 0.002), 0.5, 3);
      stage.holdUntil = now() + 3000;
    },
    pick(stage, x, y) {
      if (!stage) return null;
      const THREE = T(), r = stage.canvas.getBoundingClientRect();
      if (!(r.width > 0 && r.height > 0)) return null;
      const ndc = new THREE.Vector2((x - r.left) / r.width * 2 - 1, -((y - r.top) / r.height * 2 - 1));
      stage.scene.updateMatrixWorld(true);
      stage.camera.updateMatrixWorld(true);
      const ray = new THREE.Raycaster();
      ray.setFromCamera(ndc, stage.camera);
      for (const hit of ray.intersectObject(stage.pivot, true)) {
        if (!keptHit(stage, hit.object, hit.point)) continue;
        const part = partOf(stage, hit.object);
        if (part) return cleanName(part.name);
      }
      return null;
    },
    inspect() { inspecting = true; },
    inspectionParts() {
      const names = [];
      for (const s of stages.values()) {
        if (s.suppressed) continue;
        for (const p of s.parts.values()) {
          if (!p.isMesh || !allVisible(p)) continue;
          const name = cleanName(p.name);
          if (!names.includes(name)) names.push(name);
        }
      }
      return names;
    },
  };
})();
