// Runs every figure program in models/ through the real drawing engine and 3D stage and writes the native Metal
// frame payload for each. Usage: node models.mjs <out-dir> [yaw-degrees]
import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';

const here = new URL('./', import.meta.url), sources = new URL('../../HeyMate/', import.meta.url);
const out = process.argv[2];
if (!out) { console.error('usage: node models.mjs <out-dir> [yaw-degrees]'); process.exit(2); }
const yaw = Number.isFinite(+process.argv[3]) ? +process.argv[3] : 32;
fs.mkdirSync(out, { recursive: true });
const read = name => fs.readFileSync(new URL(name, sources), 'utf8');
const W = 1512, H = 982;

class Element {
  constructor(tag, attrs = {}) { this.tagName = tag; this.nodeType = 1; this.attrs = { ...attrs }; this.style = {}; this.children = []; this.id = attrs.id; }
  getAttribute(key) { return this.attrs[key] == null ? null : this.attrs[key]; }
  setAttribute(key, value) { this.attrs[key] = value; }
  removeAttribute(key) { delete this.attrs[key]; }
  appendChild(child) { this.children.push(child); child.parentNode = this; return child; }
  remove() {}
  getBoundingClientRect() {
    const left = parseFloat(this.style.left) || 0, top = parseFloat(this.style.top) || 0;
    const width = parseFloat(this.style.width) || +this.attrs.width || 0, height = parseFloat(this.style.height) || +this.attrs.height || 0;
    return { left, top, width, height, right: left + width, bottom: top + height };
  }
}

function payloadFor(name, code) {
  const draw = vm.createContext({ console });
  vm.runInContext(read('mate-draw-engine.js'), draw);
  const result = draw.MateDraw.runCode(code, W, H);
  if (result.error) throw Error(`${name}: ${result.error}`);
  const marks = JSON.parse(JSON.stringify(Array.from(result)));

  let now = 0, frameCallback = null;
  const posted = [];
  const stageContext = vm.createContext({
    console: { ...console, log() {}, warn() {} },
    performance: { now: () => now },
    window: { devicePixelRatio: 2, webkit: { messageHandlers: { heymate: { postMessage: message => posted.push(message.body) } } } },
    document: { createElement: tag => new Element(tag), createElementNS: (_, tag) => new Element(tag) },
    MutationObserver: class { observe() {} disconnect() {} },
    requestAnimationFrame: callback => { frameCallback = callback; return 1; },
    __heymateNativeMetal: true, __heymateMetalSession: 'models',
  });
  for (const file of ['three-r159.min.js', 'mate-three.js', 'mate-three-parts.js', 'mate-metal-bridge.js', 'mate-stage3d.js']) {
    vm.runInContext(read(file), stageContext);
  }
  const root = new Element('root');
  const json = value => JSON.stringify(value ?? {});
  for (const m of marks) {
    if (m.do === 'stage3d' || m.do === 'scene3d') {
      const [x, y] = m.at ?? [m.x, m.y];
      root.appendChild(new Element('scene3d', { id: m.id, x, y, width: m.w ?? m.width, height: m.h ?? m.height,
        'data-ink': m.ink, 'data-camera': json(m.camera), 'data-look': m.look }));
    } else if (m.do === 'part3d') {
      root.appendChild(new Element('part3d', { 'data-stage': m.stage, 'data-part': JSON.stringify({ id: m.id, kind: m.kind, params: m.params,
        at: m.pos, rotate: m.rotate3, scale: m.scale3, material: m.material, parent: m.parent, three: m.three, recipe: m.recipe, name: m.name }) }));
    } else if (m.do === 'motion3d' || m.do === 'camera3d') {
      root.appendChild(new Element(m.do, { 'data-stage': m.stage, 'data-op': json(m.op ?? m) }));
    }
  }
  stageContext.MateStage3D.attach(root, {});
  const geometries = new Map();
  const step = () => {
    frameCallback();
    for (const body of posted.splice(0)) {
      if (body.op !== 'frame') continue;
      for (const g of body.geometries) geometries.set(g.id, g);
      stageContext.last = body;
      stageContext.MateMetal.presented(body.id);
    }
  };
  for (now = 16; now < 6000; now += 16) step();
  for (const stage of stageContext.MateStage3D.stages.values()) { stage.spin = 0; stage.yaw = yaw * Math.PI / 180; }
  now += 16; step();
  const last = stageContext.last;
  if (!last) throw Error(`${name}: no frame`);
  return { ...last, geometries: [...geometries.values()] };
}

for (const file of fs.readdirSync(new URL('models/', here)).filter(f => f.endsWith('.js')).sort()) {
  const name = path.basename(file, '.js');
  const payload = payloadFor(name, fs.readFileSync(new URL('models/' + file, here), 'utf8'));
  fs.writeFileSync(path.join(out, name + '.json'), JSON.stringify(payload));
  console.log(name, payload.meshes.length);
}
