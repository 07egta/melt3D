// Pictures of shapes for tiles, lists, melt styles and the app icon, drawn by the app's own renderer.
import SwiftUI
import MeltCore
import simd

final class ShapeArt: ObservableObject {
    static let shared = ShapeArt()
    private struct Key: Hashable { var name: String; var color: SIMD3<Int> }
    @Published private var images: [Key: PlatformImage] = [:]
    private var asked: Set<Key> = []
    private let queue = DispatchQueue(label: "melt.art", qos: .userInitiated)
    private lazy var renderer = Renderer()

    func image(_ kind: Kind, _ color: V3) -> PlatformImage? {
        let q = SIMD3<Int>(Int((color.x * 24).rounded()), Int((color.y * 24).rounded()), Int((color.z * 24).rounded()))
        return image(Key(name: kind.rawValue, color: q)) { ShapeArt.scene(kind, V3(Float(q.x), Float(q.y), Float(q.z)) / 24) }
    }
    func image(_ mode: BlendMode) -> PlatformImage? {
        image(Key(name: "blend" + mode.rawValue, color: .zero), wide: true) { ShapeArt.scene(mode) }
    }
    func hero() -> PlatformImage? { image(Key(name: "hero", color: .zero), wide: true, scale: 4) { ShapeArt.hero } }
    private func image(_ key: Key, wide: Bool = false, scale: Int = 1, _ scene: @escaping () -> MeltCore.Scene) -> PlatformImage? {
        if let i = images[key] { return i }
        if asked.insert(key).inserted {
            queue.async { [weak self] in
                guard let self, let r = self.renderer else { return }
                let w = (wide ? 192 : 144) * scale, h = (wide ? 112 : 144) * scale
                guard let cg = ShapeArt.draw(scene(), r, w, h, yaw: wide ? 0 : 0.55, pitch: wide ? 0.12 : 0.42, cells: scale > 1 ? 200 : 72) else { return }
                let i = platformImage(cg, points: CGSize(width: w / 3, height: h / 3))
                DispatchQueue.main.async { self.images[key] = i }
            }
        }
        return nil
    }

    /// A scene without backdrop, close up.
    static func draw(_ scene: MeltCore.Scene, _ r: Renderer, _ w: Int, _ h: Int, yaw: Float, pitch: Float, cells: Double = 72, margin: CGFloat = 0.10) -> CGImage? {
        guard let mesh = PreviewMesh.build(scene, cells: cells, threads: 4) else { return nil }
        r.setMesh(mesh)
        let size = CGSize(width: w, height: h)
        let c = Camera(yaw: yaw, pitch: pitch).framing(mesh.box, size: size).fitted(to: mesh.points, size: size, margin: margin)
        return r.image(Frame(camera: c, size: size, env: scene.env, clear: true), width: w, height: h)
    }

    private static func scene(_ kind: Kind, _ color: V3) -> MeltCore.Scene {
        var s = Editor.emptyScene()
        s.env.grid = false
        var a = Shape(kind, pos: V3(), material: Material(color: color, roughness: 0.38))
        if kind == .Torus { a.rot = V3(60, 0, 0) }
        if kind == .Star { a.rot = V3(78, 0, 0) }
        if kind == .Box || kind == .Cylinder { a.round = 3 }
        a.pos.z = ShapeGeometry.bounds(a).size.z * 0.5
        s.groups[0].shapes = [a]
        return s
    }
    static func scene(_ mode: BlendMode) -> MeltCore.Scene {
        var s = Editor.emptyScene()
        s.env.grid = false; s.env.floor = false
        s.melt.mode = mode
        func ball(_ x: Float, _ r: Float, _ c: V3) -> Shape {
            var b = Shape(.Sphere, pos: V3(x, 0, 14), material: Material(color: c, roughness: 0.35))
            b.size.x = r; b.blend = mode == .Smooth ? 12 : mode == .Round ? 9 : 2.5
            return b
        }
        if mode == .Gooey { s.melt.drip = 7 }
        s.groups[0].shapes = [ball(-13, 11, Editor.palette[1]), ball(13, 11, Editor.palette[0])]
        return s
    }

    private static var hero: MeltCore.Scene {
        var s = Editor.emptyScene()
        s.env.grid = false; s.env.floor = false
        func ball(_ at: V3, _ r: Float, _ c: V3) -> Shape {
            var b = Shape(.Sphere, pos: at, material: Material(color: c, roughness: 0.25))
            b.size.x = r; b.blend = 13
            return b
        }
        s.groups[0].shapes = [ball(V3(-12, 0, 36), 19, Editor.palette[1]), ball(V3(14, 0, 14), 13.5, Editor.palette[0])]
        return s
    }

    /// The app icon: two balls melting into each other on a warm plate. `full` fills the square: the iPad cuts the corners itself.
    static func appIcon(_ px: Int, full: Bool = false) -> CGImage? {
        guard let r = Renderer(), let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                      bitmapInfo: (full ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast).rawValue) else { return nil }
        let p = CGFloat(px), whole = CGRect(x: 0, y: 0, width: p, height: p), plate = full ? whole : whole.insetBy(dx: p * 0.098, dy: p * 0.098)
        let path = full ? CGPath(rect: whole, transform: nil) : RoundedRectangle(cornerRadius: p * 0.18, style: .continuous).path(in: plate).cgPath
        ctx.setShadow(offset: CGSize(width: 0, height: -p * 0.012), blur: p * 0.03, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.32))
        ctx.addPath(path); ctx.setFillColor(CGColor(srgbRed: 0.14, green: 0.12, blue: 0.20, alpha: 1)); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0)
        ctx.addPath(path); ctx.clip()
        let colors = [CGColor(srgbRed: 0.27, green: 0.23, blue: 0.38, alpha: 1), CGColor(srgbRed: 0.10, green: 0.09, blue: 0.15, alpha: 1)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
        }
        if let blob = draw(hero, r, px, px, yaw: 0, pitch: 0.1, cells: 260, margin: 0.16) {
            ctx.draw(blob, in: plate.insetBy(dx: p * 0.02, dy: p * 0.02))
        }
        return ctx.makeImage()
    }
}

/// A shape as it will look, with a flat drawing until the picture is ready.
struct ShapePicture: View {
    let kind: Kind
    let color: V3
    @ObservedObject private var art = ShapeArt.shared
    var body: some View {
        if let i = art.image(kind, color) {
            Image(platform: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else {
            Circle().fill(Color(.sRGB, red: Double(color.x), green: Double(color.y), blue: Double(color.z)).opacity(0.35)).padding(6)
        }
    }
}
