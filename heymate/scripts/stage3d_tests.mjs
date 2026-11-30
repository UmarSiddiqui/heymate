import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import test from 'node:test';

const sources = new URL('../HeyMate/', import.meta.url);

function stageHarness(width = 300, height = 500, look = null, nativeMetal = false, labelData = [{follow:'blade',text:'Fan blade',side:'left'}], cameraSpec = {spin:0}) {
  const messages = [], errors = [];
  let now = 1000, nextFrame;
  class Element {
    constructor(tag, attrs = {}) { this.tagName = tag; this.nodeType = 1; this.attrs = attrs; this.style = {}; this.children = []; this.id = attrs.id; }
    getAttribute(key) { return this.attrs[key]; }
    setAttribute(key, value) { this.attrs[key] = value; }
    appendChild(child) { this.children.push(child); }
    remove() {}
    getBoundingClientRect() { return { left: parseFloat(this.style.left) || 0, top: parseFloat(this.style.top) || 0, width, height }; }
  }
  const context = vm.createContext({ console: { ...console, error: (...args) => errors.push(args) }, performance: { now: () => now },
    window: { devicePixelRatio: 1, webkit: { messageHandlers: { heymate: { postMessage: message => messages.push(message) } } } },
    __heymateNativeMetal: nativeMetal,
    document: { createElement: tag => new Element(tag), createElementNS: (_, tag) => new Element(tag) },
    MutationObserver: class { observe() {} disconnect() {} },
    requestAnimationFrame: callback => { nextFrame = callback; return 1; }
  });
  vm.runInContext(fs.readFileSync(new URL('three-r159.min.js', sources), 'utf8'), context);
  vm.runInContext(`
    THREE.WebGLRenderer = class {
      constructor() { this.shadowMap = {}; }
      setPixelRatio() {} setSize() {} dispose() {}
      render(scene, camera) { scene.updateMatrixWorld(true); camera.updateMatrixWorld(true); }
    };
    globalThis.__envMaps = 0;
    THREE.PMREMGenerator = class { fromScene() { globalThis.__envMaps++; return { texture: null }; } };
    globalThis.mateThreeBuild = () => ({ positions: new Float32Array([-1,-1,-1, 1,-1,-1, 0,1,1]) });
  `, context);
  vm.runInContext(fs.readFileSync(new URL('mate-metal-bridge.js', sources), 'utf8'), context);
  if (nativeMetal) vm.runInContext(`THREE.WebGLRenderer = class { constructor() { throw Error('Native stage created WebGL'); } };`, context);
  vm.runInContext(fs.readFileSync(new URL('mate-stage3d.js', sources), 'utf8'), context);
  const root = new Element('root');
  root.children.push(new Element('scene3d', { id: 'stage', x: 20, y: 30, width, height, 'data-camera': JSON.stringify(cameraSpec), 'data-look': look }));
  const part = data => new Element('part3d', { 'data-stage': 'stage', 'data-part': JSON.stringify(data) });
  // Same beat: parent must exist before its child.
  root.children.push(part({ id: 'group', kind: 'group', at: [4,0,0], scale: 2 }));
  root.children.push(part({ id: 'blade', name: 'fanBlade', kind: 'box', parent: 'group', at: [1,0,0] }));
  root.children.push(part({ id: 'p3', name: 'shaft', kind: 'box', at: [-3,0,0] }));
  for (const data of labelData) root.children.push(new Element('label3d', { 'data-stage': 'stage', 'data-label': JSON.stringify(data) }));
  const points = [];
  context.MateStage3D.attach(root, { onBuild: (x,y,name) => points.push({ x,y,name }) });
  return { points, messages, errors, context, stage: context.MateStage3D.stages.get('stage'), tick(time) { now = time; nextFrame(); },
    command(tag, data) {
      root.children.push(new Element(tag, {'data-stage':'stage', 'data-op':JSON.stringify(data)}));
      context.MateStage3D.attach(root, {onBuild: (x,y,name) => points.push({x,y,name})});
    } };
}

test('requested three-quarter camera survives construction and follow-up edits', () => {
  const h = stageHarness(600, 500, 'studio', true, [], {spin:0, turn:35, tilt:20, zoom:1.1});
  h.tick(1100);
  assert.ok(Math.abs(h.stage.yaw - 35 * Math.PI / 180) < 1e-6);
  assert.equal(h.stage.zoom, 1.1);
  h.command('camera3d', {turn:-40, tilt:25, zoom:1.2, fov:42, spin:0});
  h.tick(1800); h.tick(2800);
  assert.ok(Math.abs(h.stage.yaw + 40 * Math.PI / 180) < 1e-6);
  assert.equal(h.stage.zoom, 1.2);
  assert.equal(h.stage.camera.fov, 42);
  assert.ok(Math.abs(h.stage.camera.projectionMatrix.elements[5] - 1 / Math.tan(42 * Math.PI / 360)) < 1e-6);
});

test('recoloring a named assembly changes its children without rebuilding or touching neighbours', () => {
  const h = stageHarness(600, 500, 'studio', true, []); h.tick(1800);
  const blade = h.stage.parts.get('blade'), shaft = h.stage.parts.get('p3');
  const geometry = blade.geometry, material = blade.material, neighbour = shaft.material.color.getHex();
  const camera = h.stage.camera.matrixWorld.clone();
  h.command('motion3d', {target:'group', kind:'set', color:'#2563eb'}); h.tick(1900);
  assert.equal(blade.material.color.getHexString(), '2563eb');
  assert.equal(shaft.material.color.getHex(), neighbour);
  assert.equal(blade.geometry, geometry); assert.equal(blade.material, material);
  assert.deepEqual(h.stage.camera.matrixWorld.elements, camera.elements);
});

test('automatic labels use projected part sides and follow camera orbit', () => {
  const h = stageHarness(600, 500, null, true, [
    {follow:'p3',text:'Left part'}, {follow:'blade',text:'Right part'},
    {follow:'blade',text:'Explicit side',side:'left'},
  ]);
  h.tick(2000);
  assert.deepEqual(Array.from(h.stage.labelList, l => l.side), ['left','right','left']);
  h.stage.yaw = Math.PI;
  h.tick(2100);
  assert.deepEqual(Array.from(h.stage.labelList, l => l.side), ['right','left','left']);
});

test('long labels stay inside a narrow stage beside source content', () => {
  const h = stageHarness(240, 400, null, true, [
    {follow:'p3',text:'Authentication server',side:'left'},
    {follow:'blade',text:'Authorization response',side:'right'},
  ]);
  h.tick(1800);
  for (const label of h.stage.labelList) label.div.offsetWidth = 160;
  h.tick(2000);
  for (const label of h.stage.labelList) {
    const width = label.div.offsetWidth;
    const x = parseFloat(label.div.style.left), left = label.side === 'left' ? x - width : x;
    assert.ok(left >= 0 && left + width <= 240, 'label clipped outside stage');
  }
});

test('same-beat grouped parts retain parent and final-size bounds', () => {
  const h = stageHarness(); h.tick(1100);
  assert.equal(h.stage.parts.get('blade').parent, h.stage.parts.get('group'));
  assert.ok(h.stage.radius > 5, 'bounds must include full-size group, not its near-zero growing scale');
});

test('first build visit uses framed camera and groups do not consume visits', () => {
  const h = stageHarness(); h.tick(1100);
  assert.equal(h.points.length, 1);
  assert.equal(h.points[0].name, 'fan blade');
  assert.ok(Number.isFinite(h.points[0].x) && Number.isFinite(h.points[0].y));
  assert.ok(h.points[0].x >= 20 && h.points[0].x <= 320);
  assert.ok(h.points[0].y >= 30 && h.points[0].y <= 530);
  h.tick(1600);
  assert.equal(h.points.length, 2);
  assert.equal(h.points[1].name, 'shaft');
});

test('portrait camera fits model sphere and explicit zero spin stays still', () => {
  const h = stageHarness(160, 500); h.tick(1100); h.tick(2000);
  assert.equal(h.stage.spin, 0);
  assert.equal(h.stage.yaw, 0);
  const camera = h.stage.camera;
  const halfHorizontal = Math.atan(Math.tan(camera.fov * Math.PI / 360) * camera.aspect);
  const distance = camera.position.distanceTo(h.stage.centre);
  assert.ok(distance * Math.sin(halfHorizontal) >= h.stage.radius);
});

test('illustrated stages execute translated native fragment; studio keeps separate material path', () => {
  const illustrated = stageHarness(300, 500, 'illustrated'); illustrated.tick(1800);
  const mesh = illustrated.stage.parts.get('blade'), material = mesh.material;
  assert.ok(material.isShaderMaterial && material.userData.mateShader);
  assert.equal(material.toneMapped, false, 'native shader already encodes sRGB');
  assert.ok(material.fragmentShader.includes('smoothstep(-0.1, 0.12, facing)'));
  assert.ok(material.fragmentShader.includes('0.012 + 0.03 * roughness + 0.05 * metalness'));
  mesh.onBeforeRender(null, null, illustrated.stage.camera);
  assert.equal(material.uniforms.style.value.x, 1);
  assert.equal(material.uniforms.baseColor.value.r, material.color.r);
  material.color.set('#FF0000'); material.emissive = material.color.clone(); material.emissiveIntensity = 0.3;
  mesh.onBeforeRender(null, null, illustrated.stage.camera);
  assert.equal(material.uniforms.baseColor.value.r, 1);
  assert.equal(material.uniforms.baseColor.value.g, 0);
  assert.equal(material.uniforms.emissive.value.r, 0.3);
  const studio = stageHarness(300, 500, 'studio'); studio.tick(1800);
  assert.ok(studio.stage.parts.get('blade').material.isMeshStandardMaterial);
  assert.equal(illustrated.context.__envMaps, 0, 'illustrated shading does not need a reflection map');
  assert.equal(studio.context.__envMaps, 1);
});

test('browser fragment keeps the shared shading from davinci.metal', () => {
  const source = fs.readFileSync(new URL('native-shaders/davinci.metal', import.meta.url), 'utf8');
  const marker = '// ---- shared with mate-stage3d.js ----';
  const endMarker = '// ---- end shared ----';
  const start = source.indexOf(marker);
  const end = source.indexOf(endMarker);
  assert.ok(start >= 0 && end > start);
  let shared = source.slice(start, end + endMarker.length);
  for (const [from, to] of [['float4x4','mat4'],['float3x3','mat3'],['float4','vec4'],['float3','vec3'],['float2','vec2'],['dfdx','dFdx'],['dfdy','dFdy']]) {
    shared = shared.replace(new RegExp('\\b' + from + '\\b', 'g'), to);
  }
  const illustrated = stageHarness(300, 500, 'illustrated'); illustrated.tick(1800);
  assert.ok(illustrated.stage.parts.get('blade').material.fragmentShader.includes(shared));
});


test('native stage bypasses WebGL and transfers geometry once with GPU backpressure', () => {
  const h = stageHarness(300, 500, 'illustrated', true);
  h.tick(1800);
  const first = h.messages[0].body;
  assert.equal(first.op, 'frame');
  assert.equal(first.meshes.length, 2);
  assert.equal(first.geometries.length, 2);
  assert.equal(first.viewProjection.length, 16);
  assert.equal(first.labels.length, 1);
  assert.equal(first.labels[0].text, 'Fan blade');
  assert.ok(Number.isFinite(first.labels[0].ax) && Number.isFinite(first.labels[0].ay));
  assert.equal(first.meshes[0].normal.length, 9);
  assert.equal(first.meshes[0].model[12], 6, 'parent scale and translation lost');
  h.tick(1900);
  assert.equal(h.messages.length, 1, 'frame queue must stay bounded');
  h.context.MateMetal.presented(first.id, null);
  h.stage.parts.get('blade').material.color.set('#FF0000');
  h.tick(2000);
  assert.equal(h.messages.length, 2);
  assert.equal(h.messages[1].body.geometries.length, 0);
  assert.deepEqual(Array.from(h.messages[1].body.meshes[0].color), [1,0,0]);
  h.context.MateStage3D.reset();
  assert.equal(h.messages.at(-1).body.op, 'remove');
});

test('native studio sends physical shader style; hidden geometry survives being shown again', () => {
  const h = stageHarness(300, 500, 'studio', true); h.tick(1800);
  const first = h.messages[0].body;
  assert.equal(first.illustrated, false);
  const mesh = h.stage.parts.get('blade');
  mesh.visible = false;
  h.context.MateMetal.presented(first.id); h.tick(1900);
  assert.equal(h.messages[1].body.meshes.length, 1);
  mesh.visible = true;
  mesh.userData.material = { cut: [1,0,0,0], bands: ['#FF0000', '#FFFFFF'] };
  h.context.MateMetal.presented(first.id); h.tick(2000);
  const restored = h.messages[2].body;
  assert.equal(restored.meshes.length, 2);
  assert.equal(restored.geometries.length, 0);
  assert.deepEqual(Array.from(restored.meshes[0].cut), [1,0,0,0]);
  assert.equal(restored.meshes[0].bands.length, 2);
});

test('native Metal startup failure acknowledges the frame and stops that stage', () => {
  const h = stageHarness(300, 500, 'illustrated', true);
  h.tick(1800);
  const first = h.messages[0].body;
  h.context.MateMetal.presented(first.id, 'Metal unavailable', true);
  assert.equal(h.stage.renderer.inFlight, false);
  assert.deepEqual(h.errors, [['[Metal3D]', 'Metal unavailable']]);
  h.tick(1900);
  h.tick(2000);
  assert.equal(h.messages.filter(message => message.body.op === 'frame').length, 1);
});

test('bundled Metal source stays byte-identical to davinci.metal', () => {
  assert.deepEqual(fs.readFileSync(new URL('DaVinciShaders.txt', sources)),
    fs.readFileSync(new URL('native-shaders/davinci.metal', import.meta.url)));
});


test('native picking excludes removed cut surfaces and hidden parents', () => {
  const h = stageHarness(300, 500, 'illustrated', true); h.tick(1800);
  const st = h.stage, mesh = st.parts.get('blade');
  const v = mesh.getWorldPosition(new h.context.THREE.Vector3()).project(st.camera);
  const x = 20 + (v.x + 1) / 2 * st.w, y = 30 + (1 - v.y) / 2 * st.h;
  assert.equal(h.context.MateStage3D.pick(st, x, y), 'fanBlade');
  mesh.userData.material = {cut:[1,0,0,-100]};
  assert.notEqual(h.context.MateStage3D.pick(st, x, y), 'fanBlade');
  mesh.userData.material = {};
  st.parts.get('group').visible = false;
  assert.notEqual(h.context.MateStage3D.pick(st, x, y), 'fanBlade');
});

test('browser figures clip the same camera-facing half as native figures', () => {
  const h = stageHarness(300, 500, 'studio');
  h.tick(1800);
  const stage = h.stage, blade = stage.parts.get('blade');
  blade.userData.material = { cut: [0,0,1,0], cutFacing: true };
  h.tick(2000);
  assert.equal(stage.renderer.localClippingEnabled, true);
  const [plane] = blade.material.clippingPlanes;
  const near = stage.camera.position, far = stage.centre.clone().multiplyScalar(2).sub(near);
  assert.ok(plane.distanceToPoint(near) < 0);
  assert.ok(plane.distanceToPoint(far) > 0);
});

test('airplane token prefixes produce same meshes and hierarchy as complete program', () => {
  const context = vm.createContext({console});
  vm.runInContext(fs.readFileSync(new URL('mate-draw-engine.js', sources), 'utf8'), context);
  const program = fs.readFileSync(new URL('airplane-metal-test.js', import.meta.url), 'utf8');
  const expected = context.MateDraw.runCode(program, 1512, 982);
  assert.equal(expected.error, null);
  const session = context.MateDraw.Session(1512, 982);
  const received = [], partialCounts = [], says = [];
  for (let end = 120; ; end += 120) {
    const done = end >= program.length;
    const result = session.update(program.slice(0, end), done);
    assert.equal(result.error, null);
    received.push(...result.marks);
    says.push(...result.says);
    partialCounts.push(received.filter(m => m.do === 'part3d' && m.kind !== 'group').length);
    if (done) break;
  }
  const parts = marks => marks.filter(m => m.do === 'part3d').map(m => ({
    id:m.id, kind:m.kind, parent:m.parent, recipe:m.recipe, pos:m.pos, rotate:m.rotate3
  }));
  assert.equal(received.filter(m => m.do === 'part3d' && m.kind !== 'group').length, 52);
  assert.ok(partialCounts.some(n => n > 0 && n < 52), 'meshes must arrive before final prefix');
  assert.deepEqual(JSON.parse(JSON.stringify(parts(received))), JSON.parse(JSON.stringify(parts(expected))));
  assert.equal(says.length, 4);
});

test('slider-crank keeps both rod ends on their pins for a full revolution', () => {
  const h = stageHarness(300, 500, 'studio', true);
  h.tick(1800);
  const stage = h.stage, { Vector3 } = h.context.THREE;
  const crank = stage.parts.get('p3'), piston = stage.parts.get('blade'), rod = stage.parts.get('group');
  stage.pivot.add(piston);
  rod.userData.scale = 1;
  const radius = 0.3, rodLength = 1.2;
  stage.motions.push({ kind: 'sliderCrank', target: 'p3', piston: 'blade', rod: 'group', radius, rodLength, period: 2, start: 1800 });
  const lower = new Vector3(), upper = new Vector3(), crankPin = new Vector3();
  for (let ms = 1800; ms <= 3800; ms += 125) {
    h.context.MateMetal.presented(h.messages[0].body.id);
    h.tick(ms);
    lower.set(0, -rodLength / 2, 0).applyQuaternion(rod.quaternion).add(rod.position);
    upper.set(0, rodLength / 2, 0).applyQuaternion(rod.quaternion).add(rod.position);
    crankPin.set(0, radius, 0).applyQuaternion(crank.quaternion).add(crank.position);
    assert.ok(lower.distanceTo(crankPin) < 1e-6, 'rod detached from crank pin');
    assert.ok(upper.distanceTo(piston.position) < 1e-6, 'rod detached from piston pin');
    assert.equal(piston.position.x, crank.position.x);
    assert.equal(piston.position.z, crank.position.z);
  }
});

test('camera zoom keeps scene identity and bounds magnification', () => {
  const h = stageHarness();
  h.tick(1800);
  const stage = h.stage, blade = stage.parts.get('blade');
  const distance = () => stage.camera.position.distanceTo(stage.centre);
  const original = distance();
  h.context.MateStage3D.zoom(stage, -240);
  h.tick(1900);
  assert.ok(distance() < original);
  h.context.MateStage3D.zoom(stage, -100000);
  h.tick(2000);
  const near = distance();
  assert.ok(near > stage.radius);
  h.context.MateStage3D.zoom(stage, -100000);
  h.tick(2100);
  assert.ok(Math.abs(distance() - near) < 1e-6);
  assert.equal(stage.parts.get('blade'), blade);
});

test('inspection settles named parts, pauses playback, and preserves manual camera controls', () => {
  const h = stageHarness(600, 500, 'studio', true, [], { spin: 1 });
  h.context.MateStage3D.inspect();
  h.tick(1000); h.tick(1900);
  const { stage } = h;
  assert.deepEqual(Array.from(h.context.MateStage3D.inspectionParts()), ['fanBlade', 'shaft']);
  const yaw = stage.yaw;
  const distance = stage.camera.position.distanceTo(stage.centre);
  h.tick(2100);
  assert.equal(stage.yaw, yaw);
  assert.equal(h.points.length, 0);
  h.context.MateStage3D.turn(stage, 25, 5);
  h.context.MateStage3D.zoom(stage, -240);
  h.tick(2200);
  assert.notEqual(stage.yaw, yaw);
  assert.ok(stage.camera.position.distanceTo(stage.centre) < distance);
  stage.parts.get('group').visible = false;
  assert.deepEqual(Array.from(h.context.MateStage3D.inspectionParts()), ['shaft']);
});
