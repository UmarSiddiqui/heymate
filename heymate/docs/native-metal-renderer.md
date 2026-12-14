# Native Metal drawing renderer

HeyMate renders both `scene3d()` and `figure()` stages through Metal. `Explainer.swift` initializes `DaVinciMetalOverlay` and injects the native bridge before loading the drawing stage. If native initialization fails, the explanation stops and logs the failure instead of switching its 3D stages to WebGL. Standalone browser fixtures keep a WebGL renderer for web-only development.

## Rendering path

The drawing engine generates geometry, times speech beats, computes transforms, frames the camera, poses motion, places cards and labels, and answers ray picks. Three.js supplies CPU geometry and math; the native path never creates a `WebGLRenderer`. The WebKit message bridge sends each mesh once, then sends current matrices, colors, bands, clipping planes and label anchors. One outstanding GPU command per stage bounds the frame queue.

`DaVinciMetalRenderer.swift` owns buffers, pipeline states, MSAA and depth targets, sorting and draw encoding. `DaVinciMetalOverlay.swift` presents each stage with an event-driven `MTKView` and a native label layer, and returns nil from hit testing so card dragging and picking stay in the web host. Drawable dimensions are bounded to 4096 per axis and 4,194,304 pixels.

## Verification

Run without installing or launching HeyMate:

```bash
./scripts/verify_native_metal.sh
./scripts/typecheck.sh --tests
```

The first command runs bridge and math regressions, typechecks the overlay code and renders the production pipelines on the local GPU with Metal API validation. PNGs are written under `../output/metal/`.

Use `./script/build_and_run.sh --verify` for a local installation, as described in `local-development.md`.

The drawing overlay exposes an accessible **Clear** button (`drawing-clear`) that dismisses the overlay, releases native stages, cancels pending drawing work and clears the pointing target.
