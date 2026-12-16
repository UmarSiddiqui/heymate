// The slice of three.js that HeyMate/mate-three-parts.js uses. Every export here must be used by the builder
// (scripts/three_parts_tests.mjs checks both directions). Build with `npm run build`; check with `npm run check`.
// Classes come from their own source modules so the library's load-time registration code (window.__THREE__) is
// not bundled: loading this file must only define MateThreeLib.
export { Vector2 } from 'three/src/math/Vector2.js';
export { Vector3 } from 'three/src/math/Vector3.js';
export { Shape } from 'three/src/extras/core/Shape.js';
export { Path } from 'three/src/extras/core/Path.js';
export { ShapeUtils } from 'three/src/extras/ShapeUtils.js';
export { ExtrudeGeometry } from 'three/src/geometries/ExtrudeGeometry.js';
export { CatmullRomCurve3 } from 'three/src/extras/curves/CatmullRomCurve3.js';
export { SimplexNoise } from 'three/addons/math/SimplexNoise.js';
