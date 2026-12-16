// Builds a small gallery of real parts with the part builder and serialises one frame through the Metal bridge, the
// way a floor-less stage would send it. Usage: node fixture.mjs <out.json>
import fs from 'node:fs';
import vm from 'node:vm';

const out = process.argv[2];
if (!out) { console.error('usage: node fixture.mjs <out.json>'); process.exit(2); }
const sources = new URL('../../HeyMate/', import.meta.url);
const posted = [];
const context = vm.createContext({
  console: { ...console, log() {}, warn: console.warn, error: console.error },
  window: { webkit: { messageHandlers: { heymate: { postMessage: message => posted.push(message) } } } },
  __heymateMetalSession: 'fixture',
});
for (const file of ['three-r159.min.js', 'mate-three.js', 'mate-three-parts.js', 'mate-metal-bridge.js'])
  vm.runInContext(fs.readFileSync(new URL(file, sources), 'utf8'), context);

const gallery = [
  { kind: 'sphere', recipe: { r: 0.5 }, at: [-2.4, 0.5, 0], material: { color: '#E04B3F', roughness: 0.6 } },
  { kind: 'box', recipe: { size: [0.9, 0.9, 0.9] }, at: [-1.2, 0.45, 0], material: { color: '#3D7BE0', roughness: 0.3 } },
  { kind: 'cyl', recipe: { r: 0.4, h: 1 }, at: [0, 0.5, 0], material: { color: '#D8B460', roughness: 0.3, metalness: 1 } },
  { kind: 'torus', recipe: { r: 0.4, tube: 0.14 }, at: [1.2, 0.5, 0], material: { color: '#56B37A', roughness: 0.4 } },
  { kind: 'cone', recipe: { r: 0.45, h: 1 }, at: [2.4, 0.5, 0], material: { color: '#F2F4F6', roughness: 0.05, metalness: 1 } },
  { kind: 'sphere', recipe: { r: 0.45 }, at: [-0.6, 0.45, 1.3], material: { color: '#CFE5F4', opacity: 0.4, roughness: 0.05 } },
  { kind: 'cyl', recipe: { r: 0.4, h: 0.9 }, at: [0.6, 0.45, 1.3], material: { color: '#B8BDC3', metalness: 1, cut: [0, 0, 1, 1.3] } },
  { kind: 'sphere', recipe: { r: 0.4 }, at: [1.8, 0.4, 1.3], material: { bands: ['#E04B3F', '#FFFFFF', '#3D7BE0', '#FFFFFF'] } },
];

const result = vm.runInContext(`(() => {
  const gallery = ${JSON.stringify(gallery)};
  const scene = new THREE.Scene(), pivot = new THREE.Group();
  scene.add(pivot);
  const box = new THREE.Box3();
  for (const part of gallery) {
    let out;
    try { out = mateThreeBuild(part.kind, JSON.stringify(part.recipe)); } catch (e) { console.warn('fixture part', part.kind, e.message); continue; }
    const g = new THREE.BufferGeometry();
    g.setAttribute('position', new THREE.BufferAttribute(new Float32Array(out.positions), 3));
    if (out.normals) g.setAttribute('normal', new THREE.BufferAttribute(new Float32Array(out.normals), 3)); else g.computeVertexNormals();
    if (out.uvs) g.setAttribute('uv', new THREE.BufferAttribute(new Float32Array(out.uvs), 2));
    if (out.indices) g.setIndex(new THREE.BufferAttribute(new Uint32Array(out.indices), 1));
    g.computeBoundingBox();
    const spec = part.material, m = new THREE.MeshStandardMaterial({ roughness: 0.4, metalness: 0 });
    if (spec.color) m.color.set(spec.color);
    if (spec.roughness != null) m.roughness = spec.roughness;
    if (spec.metalness != null) m.metalness = spec.metalness;
    if (spec.opacity != null) { m.opacity = spec.opacity; m.transparent = true; }
    const mesh = new THREE.Mesh(g, m);
    mesh.position.fromArray(part.at);
    mesh.userData = { material: spec };
    pivot.add(mesh);
    mesh.updateMatrixWorld(true);
    box.union(g.boundingBox.clone().applyMatrix4(mesh.matrixWorld));
  }
  const sphere = box.getBoundingSphere(new THREE.Sphere());
  const camera = new THREE.PerspectiveCamera(35, 768 / 512, 0.05, 100);
  camera.position.copy(sphere.center).add(new THREE.Vector3(1.6, 2.2, 5.2).setLength(sphere.radius / Math.sin(17.5 * Math.PI / 180) * 0.75));
  camera.lookAt(sphere.center);
  const renderer = MateMetal.create({ getBoundingClientRect: () => ({ left: 0, top: 0, width: 768, height: 512 }) });
  renderer.stage = { pivot, centre: sphere.center, look: 'illustrated', ink: '#1F2328', labelList: [] };
  renderer.render(scene, camera);
  return pivot.children.length;
})()`, context);

const frame = posted.map(m => m.body).find(b => b && b.op === 'frame');
if (!frame || !frame.meshes.length) { console.error('fixture: no frame or no meshes'); process.exit(1); }
const ids = new Set(frame.geometries.map(g => g.id));
if (!frame.meshes.every(m => ids.has(m.geometry))) { console.error('fixture: mesh without geometry upload'); process.exit(1); }
if ('bounds' in frame) { console.error('fixture: floor-less stage sent bounds'); process.exit(1); }
fs.writeFileSync(out, JSON.stringify(frame));
console.log(`fixture: ${frame.meshes.length} meshes from ${result} parts -> ${out}`);
