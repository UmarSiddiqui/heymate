// mate-metal-bridge.js: a renderer stand-in for mate-stage3d.js. Each render() serialises the stage's scene into one
// `metal3d` frame message that Swift draws with Metal. One frame is in flight per stage until Swift answers through
// MateMetal.presented(id, error, unavailable).
(function () {
  'use strict';
  const renderers = new Map();
  let serial = 0;

  function post(body) {
    const w = globalThis.window || globalThis;
    const handler = w && w.webkit && w.webkit.messageHandlers && w.webkit.messageHandlers.heymate;
    if (handler) handler.postMessage({ type: 'metal3d', body });
  }
  const finite = v => typeof v === 'number' && Number.isFinite(v);

  function linear(value) {
    const THREE = globalThis.THREE, c = new THREE.Color(0.1, 0.1, 0.1);
    try { if (value != null) c.set(value); } catch (e) { /* keep default */ }
    return [c.r, c.g, c.b];
  }

  function cutFor(spec, stage, eye) {
    const THREE = globalThis.THREE;
    if (spec.cutFacing && spec.cut) {
      const centre = stage.centre || new THREE.Vector3();
      const n = new THREE.Vector3(eye[0], eye[1], eye[2]).sub(centre);
      if (n.lengthSq() > 0) n.normalize(); else n.set(0, 0, 1);
      return [n.x, n.y, n.z, n.dot(centre)];
    }
    if (Array.isArray(spec.cut) && spec.cut.length >= 4 && spec.cut.slice(0, 4).every(v => finite(+v))) return spec.cut.slice(0, 4).map(Number);
    return [0, 0, 0, 0];
  }

  class MetalRenderer {
    constructor(canvas) {
      this.canvas = canvas;
      this.id = (globalThis.__heymateMetalSession || 'metal') + '-' + (++serial);
      this.shadowMap = {};
      this.inFlight = false;
      this.unavailable = false;
      this.stage = null;
      this.visible = true;
      this.sent = new Set();
      renderers.set(this.id, this);
    }
    setPixelRatio() {}
    setSize() {}
    setVisible(visible) {
      visible = !!visible;
      if (!visible && this.visible) post({ op: 'hide', id: this.id });
      this.visible = visible;
    }
    dispose() {
      renderers.delete(this.id);
      post({ op: 'remove', id: this.id });
    }
    render(scene, camera) {
      if (this.unavailable) return;
      const THREE = globalThis.THREE;
      scene.updateMatrixWorld();
      camera.updateMatrixWorld();
      if (this.inFlight || !this.stage) return;
      const r = this.canvas.getBoundingClientRect();
      if (!r || !(r.width > 0 && r.height > 0)) return;
      const stage = this.stage;
      const viewProjection = new THREE.Matrix4().multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse);
      const eyeV = new THREE.Vector3().setFromMatrixPosition(camera.matrixWorld), eye = [eyeV.x, eyeV.y, eyeV.z];
      const meshes = [], geometries = [], normal = new THREE.Matrix3();
      if (stage.pivot) stage.pivot.traverseVisible(o => {
        if (!o.isMesh || !o.geometry) return;
        const m = Array.isArray(o.material) ? o.material[0] : o.material;
        if (!m) return;
        const opacity = finite(m.opacity) ? m.opacity : 1;
        if (!(opacity > 0)) return;
        const g = o.geometry, spec = (o.userData && o.userData.material) || {};
        const color = m.color ? [m.color.r, m.color.g, m.color.b] : [1, 1, 1];
        const k = finite(m.emissiveIntensity) ? m.emissiveIntensity : 1;
        const emissive = m.emissive ? [m.emissive.r * k, m.emissive.g * k, m.emissive.b * k] : [0, 0, 0];
        const bandList = Array.isArray(spec.bands) ? spec.bands : Array.isArray(spec.colors) ? spec.colors : [];
        normal.getNormalMatrix(o.matrixWorld);
        meshes.push({
          geometry: g.uuid,
          model: Array.from(o.matrixWorld.elements),
          normal: Array.from(normal.elements),
          color, emissive,
          roughness: finite(m.roughness) ? m.roughness : 0.5,
          metalness: finite(m.metalness) ? m.metalness : 0,
          opacity,
          vertexColors: !!(g.attributes && g.attributes.color),
          flat: !!spec.flat,
          double: !!spec.double,
          bands: bandList.slice(0, 16).map(linear),
          cut: cutFor(spec, stage, eye),
        });
        if (!this.sent.has(g.uuid)) {
          this.sent.add(g.uuid);
          const a = g.attributes || {}, arr = attr => (attr ? Array.from(attr.array) : []);
          geometries.push({ id: g.uuid, positions: arr(a.position), normals: arr(a.normal), uvs: arr(a.uv), colors: arr(a.color), indices: g.index ? Array.from(g.index.array) : [] });
        }
      });
      const labels = [];
      for (const l of stage.labelList || []) {
        if (!l || !l.div || l.div.style.opacity !== '1') continue;
        const data = l.data || {};
        labels.push({ text: String(data.text == null ? '' : data.text), x: parseFloat(l.div.style.left) || 0, y: parseFloat(l.div.style.top) || 0,
          side: l.side, ax: l.anchorX, ay: l.anchorY, size: Math.round(0.8 * (finite(data.size) ? data.size : 19)) });
      }
      const body = {
        op: 'frame', id: this.id, rect: [r.left, r.top, r.width, r.height],
        viewProjection: Array.from(viewProjection.elements), eye,
        illustrated: stage.look === 'illustrated', ink: linear(stage.ink),
        meshes, geometries, labels,
      };
      if (stage.floor && stage.centre) body.bounds = [stage.centre.x, stage.centre.y, stage.centre.z, stage.radius, stage.floor.position.y];
      this.inFlight = true;
      post(body);
    }
  }

  globalThis.MateMetal = {
    create(canvas) { return new MetalRenderer(canvas); },
    presented(id, error, unavailable = false) {
      const r = renderers.get(id);
      if (r) {
        r.inFlight = false;
        if (unavailable) r.unavailable = true;
      }
      if (error) console.error('[Metal3D]', error);
    },
  };
})();
