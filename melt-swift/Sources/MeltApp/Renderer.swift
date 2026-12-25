// Metal drawing: backdrop, soft clay shading, floor grid with shadow, and flat handles on top.
// Shaders are compiled from text at run time because there is no Xcode to build .metal files.
import Foundation
import Metal
import CoreGraphics
import MeltCore
import simd

struct OverlayVertex { var pos: V2; var pad = V2(); var color: V4 }

private struct Uniforms {
    var viewProj = simd_float4x4(1)
    var invViewProj = simd_float4x4(1)
    var lightViewProj = simd_float4x4(1)
    var eye = V4(), skyTop = V4(), skyBottom = V4(), backdrop = V4()
    var lightDir0 = V4(), lightColor0 = V4(), lightDir1 = V4(), lightColor1 = V4(), lightDir2 = V4(), lightColor2 = V4()
    /// exposure, ambient, shadow strength, grid on
    var params = V4()
    /// viewport w, h, ground fade radius, floor on
    var view = V4()
    var center = V4()
}

struct Frame {
    var camera: Camera
    /// Size in points; the overlay is given in the same units.
    var size: CGSize
    var env: MeltCore.Environment
    var overlay: [OverlayVertex] = []
    var selection: Set<UUID> = []
    /// What a press would take: a lighter outline.
    var hovered: Set<UUID> = []
    /// No backdrop: a cut-out picture.
    var clear = false
}

final class Renderer {
    let device: MTLDevice
    let queue: MTLCommandQueue
    static let samples = 4
    static let color = MTLPixelFormat.bgra8Unorm
    static let depth = MTLPixelFormat.depth32Float

    private var backdrop: MTLRenderPipelineState!, mesh: MTLRenderPipelineState!, ground: MTLRenderPipelineState!
    private var outline: MTLRenderPipelineState!, overlay: MTLRenderPipelineState!, shadowPipe: MTLRenderPipelineState!
    private var depthWrite: MTLDepthStencilState!, depthRead: MTLDepthStencilState!, depthNone: MTLDepthStencilState!
    private var shadowMap: MTLTexture!
    private var vertexBuffer: MTLBuffer?, indexBuffer: MTLBuffer?
    private var indexCount = 0
    private var owners: [UUID] = []
    private(set) var meshBox = Box3()

    init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        do { try build() } catch { FileHandle.standardError.write(Data("Metal: \(error)\n".utf8)); return nil }
    }

    private func build() throws {
        let lib = try device.makeLibrary(source: shaderSource, options: nil)
        func pipeline(_ v: String, _ f: String?, blend: Bool = false, samples: Int = Renderer.samples, color: Bool = true) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = lib.makeFunction(name: v)
            d.fragmentFunction = f.flatMap { lib.makeFunction(name: $0) }
            d.rasterSampleCount = samples
            d.depthAttachmentPixelFormat = Renderer.depth
            if color {
                let c = d.colorAttachments[0]!
                c.pixelFormat = Renderer.color
                c.isBlendingEnabled = blend
                c.sourceRGBBlendFactor = .sourceAlpha
                c.destinationRGBBlendFactor = .oneMinusSourceAlpha
                c.sourceAlphaBlendFactor = .one
                c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        backdrop = try pipeline("full_v", "backdrop_f")
        mesh = try pipeline("mesh_v", "mesh_f")
        outline = try pipeline("outline_v", "outline_f")
        ground = try pipeline("ground_v", "ground_f", blend: true)
        overlay = try pipeline("overlay_v", "overlay_f", blend: true)
        shadowPipe = try pipeline("shadow_v", nil, samples: 1, color: false)
        func state(_ compare: MTLCompareFunction, _ write: Bool) -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            return device.makeDepthStencilState(descriptor: d)!
        }
        depthWrite = state(.lessEqual, true); depthRead = state(.lessEqual, false); depthNone = state(.always, false)
        let t = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Renderer.depth, width: 1024, height: 1024, mipmapped: false)
        t.usage = [.renderTarget, .shaderRead]
        t.storageMode = .private
        shadowMap = device.makeTexture(descriptor: t)
    }

    func setMesh(_ m: PreviewMesh) {
        owners = m.owners
        meshBox = m.box
        indexCount = m.indices.count
        if m.indices.isEmpty { vertexBuffer = nil; indexBuffer = nil; return }
        vertexBuffer = m.vertices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
        indexBuffer = m.indices.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
    }

    /// Toward where shadows come from: high up, leaning with the key light, so they read as soft contact shadows.
    static func shadowWay(_ env: MeltCore.Environment) -> V3 { norm((env.lights.first?.dir ?? V3(0, 0, 1)) + V3(0, 0, 1.6)) }
    /// How far the soft edge reaches, for a model with a diagonal of 1.
    static let shadowSoftness: Float = 0.6 * 1.3 * 2 * 0.03
    private func uniforms(_ f: Frame) -> Uniforms {
        var u = Uniforms()
        let c = f.camera
        let near = max(c.distance * 0.02, 0.5), far = c.distance * 8 + 2000
        u.viewProj = perspective(Camera.fov, Float(f.size.width / max(f.size.height, 1)), near, far) * look(c.eye, c.right, c.up, c.forward)
        u.invViewProj = u.viewProj.inverse
        func v4(_ v: V3, _ w: Float = 0) -> V4 { V4(v.x, v.y, v.z, w) }
        u.eye = v4(c.eye)
        u.skyTop = v4(f.env.skyTop, f.env.floor && !f.clear && c.eye.z > 0 ? 1 : 0); u.skyBottom = v4(f.env.skyBottom); u.backdrop = v4(f.env.backdrop)
        let lights = f.env.lights
        func light(_ i: Int) -> (V4, V4) {
            lights.indices.contains(i) ? (v4(lights[i].dir), v4(lights[i].color, lights[i].power)) : (V4(0, 0, 1, 0), V4())
        }
        (u.lightDir0, u.lightColor0) = light(0)
        (u.lightDir1, u.lightColor1) = light(1)
        (u.lightDir2, u.lightColor2) = light(2)
        u.params = V4(f.env.exposure, f.env.ambient, f.env.shadow, f.env.grid ? 1 : 0)

        var box = meshBox
        if box.isEmpty { box.add(V3(-20, -20, 0)); box.add(V3(20, 20, 40)) }
        box.add(V3(box.center.x, box.center.y, 0))
        let radius = max(len(box.size) * 0.6, 20)
        let dir = Renderer.shadowWay(f.env)
        let r = norm(cross3(-dir, V3(0, 1, 0))), up = cross3(r, -dir)
        u.lightViewProj = ortho(radius * 1.3, radius * 0.1, radius * 4) * look(box.center + dir * radius * 2, r, up, -dir)
        u.view = V4(Float(f.size.width), Float(f.size.height), max(radius * 4, 250), f.env.floor ? 1 : 0)
        u.center = v4(box.center, radius)
        return u
    }

    /// Draws a frame into a pass that already has its colour and depth targets.
    func encode(_ f: Frame, into cmd: MTLCommandBuffer, pass: MTLRenderPassDescriptor) {
        var u = uniforms(f)
        let shadowPass = MTLRenderPassDescriptor()
        shadowPass.depthAttachment.texture = shadowMap
        shadowPass.depthAttachment.loadAction = .clear
        shadowPass.depthAttachment.storeAction = .store
        shadowPass.depthAttachment.clearDepth = 1
        if let e = cmd.makeRenderCommandEncoder(descriptor: shadowPass) {
            if let vb = vertexBuffer, let ib = indexBuffer {
                e.setRenderPipelineState(shadowPipe)
                e.setDepthStencilState(depthWrite)
                e.setVertexBuffer(vb, offset: 0, index: 0)
                e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
                e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0)
            }
            e.endEncoding()
        }
        guard let e = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        func setU() {
            e.setVertexBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
            e.setFragmentBytes(&u, length: MemoryLayout<Uniforms>.stride, index: 1)
        }
        setU()
        e.setFragmentTexture(shadowMap, index: 0)
        if !f.clear {
            e.setRenderPipelineState(backdrop)
            e.setDepthStencilState(depthNone)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if let vb = vertexBuffer, let ib = indexBuffer {
            var flags = owners.map { f.selection.contains($0) ? Float(1) : f.hovered.contains($0) ? 0.5 : 0 }
            if flags.isEmpty { flags = [0] }
            let fb = device.makeBuffer(bytes: flags, length: flags.count * 4)
            e.setDepthStencilState(depthWrite)
            e.setVertexBuffer(vb, offset: 0, index: 0)
            e.setVertexBuffer(fb, offset: 0, index: 2)
            if flags.contains(where: { $0 > 0 }) {
                // a slightly swollen copy seen from the inside: only its rim shows around the mesh
                e.setRenderPipelineState(outline)
                e.setCullMode(.back)
                e.setFrontFacing(.clockwise)
                e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0)
                e.setCullMode(.none)
            }
            e.setRenderPipelineState(mesh)
            e.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint32, indexBuffer: ib, indexBufferOffset: 0)
        }
        if f.env.floor || f.env.grid {
            e.setRenderPipelineState(ground)
            e.setDepthStencilState(depthRead)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
        }
        if !f.overlay.isEmpty {
            e.setRenderPipelineState(overlay)
            e.setDepthStencilState(depthNone)
            let buffer = f.overlay.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count) }
            e.setVertexBuffer(buffer, offset: 0, index: 0)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: f.overlay.count)
        }
        e.endEncoding()
    }

    /// Renders without a window.
    func image(_ f: Frame, width: Int, height: Int) -> CGImage? {
        func texture(_ format: MTLPixelFormat, samples: Int, mode: MTLStorageMode) -> MTLTexture? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples > 1 ? .type2DMultisample : .type2D
            d.sampleCount = samples
            d.usage = .renderTarget
            d.storageMode = mode
            return device.makeTexture(descriptor: d)
        }
        guard let ms = texture(Renderer.color, samples: Renderer.samples, mode: .private),
              let z = texture(Renderer.depth, samples: Renderer.samples, mode: .private),
              let out = texture(Renderer.color, samples: 1, mode: .shared),
              let cmd = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = ms
        pass.colorAttachments[0].resolveTexture = out
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        encode(f, into: cmd, pass: pass)
        cmd.commit()
        cmd.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        out.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        let info = CGBitmapInfo(rawValue: (f.clear ? CGImageAlphaInfo.premultipliedFirst : .noneSkipFirst).rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider,
                       decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

private func look(_ eye: V3, _ r: V3, _ u: V3, _ f: V3) -> simd_float4x4 {
    simd_float4x4(rows: [V4(r.x, r.y, r.z, -dot3(r, eye)), V4(u.x, u.y, u.z, -dot3(u, eye)),
                         V4(f.x, f.y, f.z, -dot3(f, eye)), V4(0, 0, 0, 1)])
}
/// View space here looks along +z.
private func perspective(_ fov: Float, _ aspect: Float, _ n: Float, _ f: Float) -> simd_float4x4 {
    let y = 1 / tan(fov / 2)
    return simd_float4x4(rows: [V4(y / aspect, 0, 0, 0), V4(0, y, 0, 0), V4(0, 0, f / (f - n), -n * f / (f - n)), V4(0, 0, 1, 0)])
}
private func ortho(_ half: Float, _ n: Float, _ f: Float) -> simd_float4x4 {
    simd_float4x4(rows: [V4(1 / half, 0, 0, 0), V4(0, 1 / half, 0, 0), V4(0, 0, 1 / (f - n), -n / (f - n)), V4(0, 0, 0, 1)])
}
