import MetalKit
import SwiftUI

/// Values the interface controls.
struct MeltScene: Equatable {
    var distance: Float = 1.6
    var melt: Float = 0.4
}

/// Must match `Uniforms` in MeltShader.swift, field by field.
struct MeltUniforms {
    var resolution: SIMD2<Float>
    var distance: Float
    var melt: Float
}

final class MeltRenderer: NSObject, MTKViewDelegate {
    var scene = MeltScene()
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState

    init(device: MTLDevice, pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
        guard let queue = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        let library = try device.makeLibrary(source: meltShaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "fullScreen")
        descriptor.fragmentFunction = library.makeFunction(name: "drawScene")
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        self.device = device
        self.queue = queue
        self.pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        super.init()
    }

    /// Records one frame into any render target.
    func makeFrame(pass: MTLRenderPassDescriptor, size: CGSize) -> MTLCommandBuffer? {
        guard let commands = queue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        var uniforms = MeltUniforms(
            resolution: SIMD2(Float(size.width), Float(size.height)),
            distance: scene.distance,
            melt: scene.melt
        )
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MeltUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return commands
    }

    /// Draw again at the new size, or the old picture would be stretched.
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        #if os(macOS)
        view.needsDisplay = true
        #else
        view.setNeedsDisplay()
        #endif
    }

    func draw(in view: MTKView) {
        guard let pass = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let commands = makeFrame(pass: pass, size: view.drawableSize) else { return }
        commands.present(drawable)
        commands.commit()
    }
}

#if os(macOS)
typealias PlatformViewRepresentable = NSViewRepresentable
#else
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

/// Shows the Metal picture inside SwiftUI. It redraws only when `scene` changes.
struct MeltView: PlatformViewRepresentable {
    var scene: MeltScene

    func makeCoordinator() -> MeltRenderer? {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        do {
            return try MeltRenderer(device: device)
        } catch {
            print("Metal setup failed: \(error)") // Shader mistakes are reported here.
            return nil
        }
    }

    private func makeView(_ renderer: MeltRenderer?) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer?.device)
        view.colorPixelFormat = .bgra8Unorm
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.delegate = renderer
        #if !os(macOS)
        view.contentMode = .redraw
        #endif
        return view
    }

    #if os(macOS)
    func makeNSView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateNSView(_ view: MTKView, context: Context) {
        context.coordinator?.scene = scene
        view.needsDisplay = true
    }
    #else
    func makeUIView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateUIView(_ view: MTKView, context: Context) {
        context.coordinator?.scene = scene
        view.setNeedsDisplay()
    }
    #endif
}
