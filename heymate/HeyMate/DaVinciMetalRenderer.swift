import Foundation
import Metal
import simd

/// A frame or geometry that the web stage sent and the native renderer refuses.
nonisolated enum NativeMetalError: Error, LocalizedError {
    case invalid(String)

    var errorDescription: String? {
        switch self {
        case .invalid(let message): return message
        }
    }
}

/// Device, queue and pipelines for HeyMate's 3D figure shader (DaVinciShaders.txt). Shared by every stage.
@MainActor
final class DaVinciMetalContext {
    let device: MTLDevice
    let queue: MTLCommandQueue
    fileprivate let idPipeline: MTLRenderPipelineState
    fileprivate let clearIDPipeline: MTLRenderPipelineState
    fileprivate let opaquePipeline: MTLRenderPipelineState
    fileprivate let clearPipeline: MTLRenderPipelineState
    fileprivate let compositePipeline: MTLRenderPipelineState
    fileprivate let depthWrite: MTLDepthStencilState
    fileprivate let depthTest: MTLDepthStencilState
    fileprivate let noDepth: MTLDepthStencilState
    fileprivate static let samples = 4

    init(source: String) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
            throw NativeMetalError.invalid("Metal is unavailable")
        }
        let library: MTLLibrary
        do { library = try device.makeLibrary(source: source, options: nil) } catch {
            throw NativeMetalError.invalid("Metal shader failed to compile: \(error.localizedDescription)")
        }
        func function(_ name: String) throws -> MTLFunction {
            guard let function = library.makeFunction(name: name) else { throw NativeMetalError.invalid("Metal shader lacks \(name)") }
            return function
        }
        func pipeline(_ vertex: String, _ fragment: String, colors: [MTLPixelFormat], depth: Bool, samples: Int = 1,
                      blend: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = try function(vertex)
            d.fragmentFunction = try function(fragment)
            d.rasterSampleCount = samples
            for (index, format) in colors.enumerated() {
                let attachment = d.colorAttachments[index]!
                attachment.pixelFormat = format
                guard blend else { continue }
                attachment.isBlendingEnabled = true
                if index == 0 {   // premultiplied "over"
                    attachment.sourceRGBBlendFactor = .one; attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                    attachment.sourceAlphaBlendFactor = .one; attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                } else {          // coverage: whatever touched the pixel
                    attachment.rgbBlendOperation = .max; attachment.alphaBlendOperation = .max
                    attachment.sourceRGBBlendFactor = .one; attachment.destinationRGBBlendFactor = .one
                    attachment.sourceAlphaBlendFactor = .one; attachment.destinationAlphaBlendFactor = .one
                }
            }
            if depth { d.depthAttachmentPixelFormat = .depth32Float }
            do { return try device.makeRenderPipelineState(descriptor: d) } catch {
                throw NativeMetalError.invalid("Metal pipeline \(fragment) failed: \(error.localizedDescription)")
            }
        }
        func depthState(compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw NativeMetalError.invalid("Metal depth state failed") }
            return state
        }
        let samples = Self.samples
        self.device = device
        self.queue = queue
        idPipeline = try pipeline("dv_vertex", "dv_id_fragment", colors: [.r32Uint], depth: true)
        clearIDPipeline = try pipeline("dv_vertex", "dv_clear_id_fragment", colors: [.r32Uint], depth: true)
        opaquePipeline = try pipeline("dv_vertex", "dv_fragment", colors: [.rgba16Float, .r8Unorm], depth: true, samples: samples)
        clearPipeline = try pipeline("dv_vertex", "dv_fragment", colors: [.rgba16Float, .r8Unorm], depth: true, samples: samples, blend: true)
        compositePipeline = try pipeline("dv_screen_vertex", "dv_composite", colors: [.bgra8Unorm], depth: false)
        depthWrite = try depthState(compare: .lessEqual, write: true)
        depthTest = try depthState(compare: .lessEqual, write: false)
        noDepth = try depthState(compare: .always, write: false)
    }
}

/// Draws one 3D stage's frames (payloads from mate-metal-bridge.js) into a BGRA texture.
@MainActor
final class DaVinciMetalRenderer {
    let context: DaVinciMetalContext

    private struct Geometry {
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
        let centre: SIMD3<Float>
    }
    // Must match DVFrame and DVPart in the shader.
    private struct Frame {
        var viewProjection: simd_float4x4
        var eye: SIMD4<Float>
        var front: SIMD4<Float>
        var right: SIMD4<Float>
        var style: SIMD4<Int32>
        var lines: SIMD4<Float>
        var ink: SIMD4<Float>
    }
    private struct Part {
        var model: simd_float4x4
        var normalMatrix: simd_float4x4
        var color: SIMD4<Float>
        var emissive: SIMD4<Float>
        var surface: SIMD4<Float>
        var flags: SIMD4<Int32>
        var cut: SIMD4<Float>
        var bands: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                    SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    }
    private struct Mesh {
        let geometry: Geometry
        var part: Part
        let clear: Bool
        let twoSided: Bool
        let distance: Float
    }
    private struct Targets {
        let width: Int, height: Int
        let ids, idDepth, clearIDs, clearDepth, color, coverage, depth, resolvedColor, resolvedCoverage: MTLTexture
    }

    private var geometries: [String: Geometry] = [:]
    private var targets: Targets?
    private static let maxGeometries = 1024, maxMeshes = 4096, maxFloats = 6_000_000, maxIndices = 12_000_000

    init(context: DaVinciMetalContext) {
        self.context = context
    }

    /// Numbers from a web payload as floats: all finite and within Float range, and exactly `count` of them if given.
    static func floats(_ value: Any?, count: Int? = nil) throws -> [Float] {
        guard let array = value as? [Any] else { throw NativeMetalError.invalid("Expected a list of numbers") }
        if let count, array.count != count { throw NativeMetalError.invalid("Expected \(count) numbers, got \(array.count)") }
        var result = [Float]()
        result.reserveCapacity(array.count)
        for item in array {
            guard let number = item as? NSNumber else { throw NativeMetalError.invalid("Expected a number") }
            let double = number.doubleValue
            guard double.isFinite, abs(double) <= Double(Float.greatestFiniteMagnitude) else {
                throw NativeMetalError.invalid("Number out of range")
            }
            result.append(Float(double))
        }
        return result
    }

    private static func indexList(_ value: Any?, vertexCount: Int) throws -> [UInt32] {
        guard let array = value as? [Any] else { throw NativeMetalError.invalid("Expected a list of indices") }
        guard array.count <= maxIndices, array.count % 3 == 0 else { throw NativeMetalError.invalid("Bad index count") }
        var result = [UInt32]()
        result.reserveCapacity(array.count)
        for item in array {
            guard let number = item as? NSNumber else { throw NativeMetalError.invalid("Expected an index") }
            let double = number.doubleValue
            guard double.isFinite, double >= 0, double < Double(vertexCount), double.rounded() == double else {
                throw NativeMetalError.invalid("Index out of range")
            }
            result.append(UInt32(double))
        }
        return result
    }

    /// Validates and uploads geometries. Ids already known are ignored; nothing is stored if any item is bad.
    func ingest(_ items: [[String: Any]]) throws {
        guard items.count <= Self.maxGeometries else { throw NativeMetalError.invalid("Too many geometries") }
        var fresh: [(String, [Float], [UInt32], SIMD3<Float>)] = []
        var pending = Set<String>()
        for item in items {
            guard let id = item["id"] as? String, !id.isEmpty, id.count <= 256 else { throw NativeMetalError.invalid("Bad geometry id") }
            if geometries[id] != nil || pending.contains(id) { continue }
            let positions = try Self.floats(item["positions"])
            guard !positions.isEmpty, positions.count % 3 == 0, positions.count <= Self.maxFloats else {
                throw NativeMetalError.invalid("Bad geometry positions")
            }
            let count = positions.count / 3
            let normals = try Self.floats(item["normals"], count: positions.count)
            let uvs = try Self.floats(item["uvs"] ?? [Any]())
            let colors = try Self.floats(item["colors"] ?? [Any]())
            guard uvs.isEmpty || uvs.count == count * 2, colors.isEmpty || colors.count == count * 3 else {
                throw NativeMetalError.invalid("Bad geometry attributes")
            }
            var indices = try Self.indexList(item["indices"] ?? [Any](), vertexCount: count)
            if indices.isEmpty {
                guard count % 3 == 0 else { throw NativeMetalError.invalid("Unindexed geometry is not whole triangles") }
                indices = (0..<UInt32(count)).map { $0 }
            }
            var packed = [Float](repeating: 0, count: count * 12)
            var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude), high = -low
            for v in 0..<count {
                let p = SIMD3(positions[v * 3], positions[v * 3 + 1], positions[v * 3 + 2])
                low = simd_min(low, p); high = simd_max(high, p)
                for k in 0..<3 { packed[v * 12 + k] = positions[v * 3 + k]; packed[v * 12 + 3 + k] = normals[v * 3 + k] }
                if !uvs.isEmpty { packed[v * 12 + 6] = uvs[v * 2]; packed[v * 12 + 7] = uvs[v * 2 + 1] }
                for k in 0..<3 { packed[v * 12 + 8 + k] = colors.isEmpty ? 1 : colors[v * 3 + k] }
            }
            fresh.append((id, packed, indices, (low + high) / 2))
            pending.insert(id)
        }
        for (id, packed, indices, centre) in fresh {
            guard let vertices = context.device.makeBuffer(bytes: packed, length: packed.count * 4, options: .storageModeShared),
                  let indexBuffer = context.device.makeBuffer(bytes: indices, length: indices.count * 4, options: .storageModeShared) else {
                throw NativeMetalError.invalid("Could not allocate geometry")
            }
            geometries[id] = Geometry(vertices: vertices, indices: indexBuffer, indexCount: indices.count, centre: centre)
        }
    }

    private static func matrix(_ v: [Float]) -> simd_float4x4 {
        simd_float4x4(columns: (SIMD4(v[0], v[1], v[2], v[3]), SIMD4(v[4], v[5], v[6], v[7]),
                                SIMD4(v[8], v[9], v[10], v[11]), SIMD4(v[12], v[13], v[14], v[15])))
    }

    private func mesh(_ item: [String: Any], index: Int, eye: SIMD3<Float>) throws -> Mesh {
        guard let id = item["geometry"] as? String, let geometry = geometries[id] else {
            throw NativeMetalError.invalid("Mesh refers to an unknown geometry")
        }
        let model = Self.matrix(try Self.floats(item["model"], count: 16))
        let n = try Self.floats(item["normal"], count: 9)
        let normalMatrix = simd_float4x4(columns: (SIMD4(n[0], n[1], n[2], 0), SIMD4(n[3], n[4], n[5], 0), SIMD4(n[6], n[7], n[8], 0), SIMD4(0, 0, 0, 1)))
        let color = try Self.floats(item["color"], count: 3)
        let emissive: [Float] = try item["emissive"] == nil ? [0, 0, 0] : Self.floats(item["emissive"], count: 3)
        let cut: [Float] = try item["cut"] == nil ? [0, 0, 0, 0] : Self.floats(item["cut"], count: 4)
        func unitValue(_ key: String, _ fallback: Float) throws -> Float {
            guard let value = item[key], !(value is NSNull) else { return fallback }
            return min(1, max(0, try Self.floats([value], count: 1)[0]))
        }
        let roughness = try unitValue("roughness", 0.5), metalness = try unitValue("metalness", 0), opacity = try unitValue("opacity", 1)
        let bandList = item["bands"] as? [Any] ?? []
        guard bandList.count <= 16 else { throw NativeMetalError.invalid("Too many bands") }
        var bands = [SIMD4<Float>](repeating: SIMD4(1, 1, 1, 1), count: 16)
        for (k, band) in bandList.enumerated() {
            let c = try Self.floats(band, count: 3)
            bands[k] = SIMD4(c[0], c[1], c[2], 1)
        }
        let flag = { (key: String) -> Int32 in (item[key] as? Bool ?? false) ? 1 : 0 }
        let hasCut = cut[0] != 0 || cut[1] != 0 || cut[2] != 0
        let part = Part(model: model, normalMatrix: normalMatrix, color: SIMD4(color[0], color[1], color[2], opacity),
                        emissive: SIMD4(emissive[0], emissive[1], emissive[2], 0), surface: SIMD4(roughness, metalness, opacity, Float(bandList.count)),
                        flags: SIMD4(flag("vertexColors"), flag("flat"), flag("double"), Int32(index + 1)),
                        cut: SIMD4(cut[0], cut[1], cut[2], cut[3]),
                        bands: (bands[0], bands[1], bands[2], bands[3], bands[4], bands[5], bands[6], bands[7],
                                bands[8], bands[9], bands[10], bands[11], bands[12], bands[13], bands[14], bands[15]))
        let centre = model * SIMD4(geometry.centre, 1)
        return Mesh(geometry: geometry, part: part, clear: opacity < 0.999, twoSided: flag("double") != 0 || hasCut,
                    distance: simd_distance(SIMD3(centre.x, centre.y, centre.z), eye))
    }

    private func texture(_ format: MTLPixelFormat, _ width: Int, _ height: Int, samples: Int = 1, read: Bool = true) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        d.storageMode = .private
        d.usage = read ? [.renderTarget, .shaderRead] : [.renderTarget]
        if samples > 1 { d.textureType = .type2DMultisample; d.sampleCount = samples }
        guard let texture = context.device.makeTexture(descriptor: d) else { throw NativeMetalError.invalid("Could not allocate render target") }
        return texture
    }

    private func targets(width: Int, height: Int) throws -> Targets {
        if let targets, targets.width == width, targets.height == height { return targets }
        let s = DaVinciMetalContext.samples
        let made = Targets(width: width, height: height,
                           ids: try texture(.r32Uint, width, height), idDepth: try texture(.depth32Float, width, height),
                           clearIDs: try texture(.r32Uint, width, height), clearDepth: try texture(.depth32Float, width, height, read: false),
                           color: try texture(.rgba16Float, width, height, samples: s, read: false),
                           coverage: try texture(.r8Unorm, width, height, samples: s, read: false),
                           depth: try texture(.depth32Float, width, height, samples: s, read: false),
                           resolvedColor: try texture(.rgba16Float, width, height), resolvedCoverage: try texture(.r8Unorm, width, height))
        targets = made
        return made
    }

    /// Validates the payload, uploads its new geometry and encodes every pass of the frame into `command`.
    func encode(_ payload: [String: Any], into output: MTLTexture, command: MTLCommandBuffer, scale: Float) throws {
        if let items = payload["geometries"] {
            guard let list = items as? [[String: Any]] else { throw NativeMetalError.invalid("Bad geometry list") }
            try ingest(list)
        }
        let vp = try Self.floats(payload["viewProjection"], count: 16)
        let e = try Self.floats(payload["eye"], count: 3)
        let ink: [Float] = try payload["ink"] == nil ? [0.02, 0.02, 0.025] : Self.floats(payload["ink"], count: 3)
        let illustrated = payload["illustrated"] as? Bool ?? true
        var centre = SIMD3<Float>(0, 0, 0)
        if let bounds = payload["bounds"], !(bounds is NSNull) {
            let b = try Self.floats(bounds, count: 5)
            centre = SIMD3(b[0], b[1], b[2])
        }
        guard let list = (payload["meshes"] ?? [Any]()) as? [[String: Any]], list.count <= Self.maxMeshes else {
            throw NativeMetalError.invalid("Bad mesh list")
        }
        let eye = SIMD3(e[0], e[1], e[2])
        var opaque: [Mesh] = [], clear: [Mesh] = []
        for (index, item) in list.enumerated() {
            let m = try mesh(item, index: index, eye: eye)
            if m.clear { clear.append(m) } else { opaque.append(m) }
        }
        clear.sort { $0.distance > $1.distance }
        guard output.width > 0, output.height > 0, output.width <= 4096, output.height <= 4096 else {
            throw NativeMetalError.invalid("Bad output size")
        }
        let t = try targets(width: output.width, height: output.height)

        // OpenGL clip depth (-w..w) to Metal (0..w).
        let depthFix = simd_float4x4(columns: (SIMD4(1, 0, 0, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0.5, 0), SIMD4(0, 0, 0.5, 1)))
        var toEye = eye - centre
        toEye.y = 0
        let front = simd_length(toEye) > 1e-4 ? simd_normalize(toEye) : SIMD3<Float>(0, 0, 1)
        let right = SIMD3<Float>(front.z, 0, -front.x)
        let inkWidth = illustrated ? min(2.2 * scale, 7) : min(1.4 * scale, 5)
        var frame = Frame(viewProjection: depthFix * Self.matrix(vp), eye: SIMD4(eye, 1), front: SIMD4(front, 0), right: SIMD4(right, 0),
                          style: SIMD4(illustrated ? 1 : 0, 0, 0, 0), lines: SIMD4(inkWidth, max(1, inkWidth * 0.5), 0.42, 0),
                          ink: SIMD4(ink[0], ink[1], ink[2], 1))

        func draw(_ encoder: MTLRenderCommandEncoder, _ meshes: [Mesh]) {
            encoder.setFrontFacing(.counterClockwise)
            encoder.setVertexBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 1)
            for var m in meshes {
                encoder.setCullMode(m.twoSided ? .none : .back)
                encoder.setVertexBuffer(m.geometry.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&m.part, length: MemoryLayout<Part>.stride, index: 2)
                encoder.setFragmentBytes(&m.part, length: MemoryLayout<Part>.stride, index: 2)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: m.geometry.indexCount, indexType: .uint32,
                                              indexBuffer: m.geometry.indices, indexBufferOffset: 0)
            }
        }
        func pass(colors: [(MTLTexture, MTLTexture?)], depth: MTLTexture?, depthStore: Bool) -> MTLRenderPassDescriptor {
            let d = MTLRenderPassDescriptor()
            for (index, (texture, resolve)) in colors.enumerated() {
                let a = d.colorAttachments[index]!
                a.texture = texture; a.loadAction = .clear; a.clearColor = MTLClearColorMake(0, 0, 0, 0)
                a.resolveTexture = resolve
                a.storeAction = resolve == nil ? .store : .multisampleResolve
            }
            if let depth {
                d.depthAttachment.texture = depth; d.depthAttachment.loadAction = .clear; d.depthAttachment.clearDepth = 1
                d.depthAttachment.storeAction = depthStore ? .store : .dontCare
            }
            return d
        }
        func encoder(_ descriptor: MTLRenderPassDescriptor, _ label: String) throws -> MTLRenderCommandEncoder {
            guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { throw NativeMetalError.invalid("Could not encode \(label)") }
            encoder.label = label
            return encoder
        }

        // 1. Which opaque part covers each pixel (and its depth).
        let ids = try encoder(pass(colors: [(t.ids, nil)], depth: t.idDepth, depthStore: true), "part ids")
        ids.setRenderPipelineState(context.idPipeline); ids.setDepthStencilState(context.depthWrite)
        draw(ids, opaque); ids.endEncoding()
        // 2. The nearest clear part in front of the opaque ones.
        let clearIDs = try encoder(pass(colors: [(t.clearIDs, nil)], depth: t.clearDepth, depthStore: false), "clear part ids")
        clearIDs.setRenderPipelineState(context.clearIDPipeline); clearIDs.setDepthStencilState(context.depthWrite)
        clearIDs.setFragmentTexture(t.idDepth, index: 0)
        draw(clearIDs, clear); clearIDs.endEncoding()
        // 3. Shaded colour: opaque parts, then clear parts back to front without hiding anything.
        let main = try encoder(pass(colors: [(t.color, t.resolvedColor), (t.coverage, t.resolvedCoverage)], depth: t.depth, depthStore: false), "shading")
        main.setRenderPipelineState(context.opaquePipeline); main.setDepthStencilState(context.depthWrite)
        draw(main, opaque)
        main.setRenderPipelineState(context.clearPipeline); main.setDepthStencilState(context.depthTest)
        draw(main, clear)
        main.endEncoding()
        // 4. Ink outline, seams and cut edges over the colour; sRGB encoding into the output.
        let d = MTLRenderPassDescriptor()
        d.colorAttachments[0].texture = output; d.colorAttachments[0].loadAction = .clear
        d.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0); d.colorAttachments[0].storeAction = .store
        let composite = try encoder(d, "outline")
        composite.setRenderPipelineState(context.compositePipeline); composite.setDepthStencilState(context.noDepth)
        composite.setFragmentBytes(&frame, length: MemoryLayout<Frame>.stride, index: 0)
        composite.setFragmentTexture(t.resolvedColor, index: 0); composite.setFragmentTexture(t.resolvedCoverage, index: 1)
        composite.setFragmentTexture(t.ids, index: 2); composite.setFragmentTexture(t.clearIDs, index: 3)
        composite.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        composite.endEncoding()
    }
}
