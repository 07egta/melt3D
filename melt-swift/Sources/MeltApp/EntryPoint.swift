// Starts the app, or one of the windowless modes used to check it.
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import MeltCore

@main
enum EntryPoint {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.first == "--selftest" { exit(SelfTest.run() ? 0 : 1) }
        if args.first == "--snapshot" { exit(Snapshot.run(Array(args.dropFirst()))) }
        if args.first == "--icon", args.count > 1 { exit(Snapshot.icons(args[1])) }
        Str.language.tellSystem()
        if args.first == "--drive" { exit(Drive.run(Array(args.dropFirst()))) }
        if args.first == "--bench" { exit(Bench.run(Array(args.dropFirst()))) }
        Melt3DApp.main()
    }
}

enum Snapshot {
    static func run(_ args: [String]) -> Int32 {
        var files: [String] = [], select: [Int] = [], width = 1200, height = 800, window = false, library = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if a == "--select", i + 1 < args.count { select.append(Int(args[i + 1]) ?? 0); i += 1 }
            else if a == "--window" { window = true }
            else if a == "--library" { library = true }
            else if files.count == 2, a.contains("x") {
                let p = a.split(separator: "x").compactMap { Int($0) }
                if p.count == 2, p[0] > 0, p[1] > 0 { width = p[0]; height = p[1] }
            } else { files.append(a) }
            i += 1
        }
        guard files.count == 2 else {
            print("usage: Melt3D --snapshot in.meltcad out.png [WxH] [--select N] [--window] [--library]")
            return 2
        }
        do {
            // "welcome" shows the scene of a first run
            let scene = files[0] == "welcome" ? Editor.welcomeScene() : try MeltCore.Scene(data: Data(contentsOf: URL(fileURLWithPath: files[0])))
            let editor = Editor(scene)
            let all = editor.allShapes
            editor.select(Set(select.filter { all.indices.contains($0) }.map { all[$0].id }))
            guard let image = library ? contactSheet() : window ? windowImage(editor, width, height) : picture(editor, width, height) else {
                print("nothing could be rendered")
                return 1
            }
            let url = URL(fileURLWithPath: files[1])
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return 1 }
            CGImageDestinationAddImage(dest, image, nil)
            return CGImageDestinationFinalize(dest) ? 0 : 1
        } catch {
            print(error.localizedDescription)
            return 1
        }
    }

    /// The pictures of an .iconset folder.
    static func icons(_ folder: String) -> Int32 {
        for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
            let url = URL(fileURLWithPath: folder).appendingPathComponent("icon_\(name).png")
            guard let image = ShapeArt.appIcon(px), let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return 1 }
            CGImageDestinationAddImage(dest, image, nil)
            if !CGImageDestinationFinalize(dest) { return 1 }
        }
        return 0
    }

    static func picture(_ editor: Editor, _ width: Int, _ height: Int) -> CGImage? {
        guard let renderer = Renderer(), let mesh = PreviewMesh.build(editor.scene, cells: Preview.fineCells, threads: 4) else { return nil }
        renderer.setMesh(mesh)
        let size = CGSize(width: width, height: height)
        let camera = Camera().framing(ShapeGeometry.bounds(editor.allShapes.filter(\.visible)), size: size)
        let overlay = OverlayBuilder.build(editor: editor, camera: camera, size: size, env: editor.scene.env)
        return renderer.image(Frame(camera: camera, size: size, env: editor.scene.env, overlay: overlay, selection: editor.selection), width: width, height: height)
    }

    /// The first library pictures side by side.
    static func contactSheet() -> CGImage? {
        guard let folder = Library.folder(), let renderer = Renderer() else { return nil }
        let items = Library.load(folder)
        print("library items: \(items.count)")
        let picks = stride(from: 0, to: items.count, by: max(items.count / 12, 1)).prefix(12).map { items[$0] }
        guard let ctx = CGContext(data: nil, width: 1040, height: 660, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for (i, item) in picks.enumerated() {
            if let t = Library.thumbnail(item, renderer: renderer) {
                ctx.draw(t, in: CGRect(x: (i % 4) * 260, y: 440 - (i / 4) * 220, width: 260, height: 220))
            }
        }
        return ctx.makeImage()
    }

    /// The window's controls, laid out in a window that is never put on screen. The 3D picture is pasted in.
    static func windowImage(_ editor: Editor, _ width: Int, _ height: Int) -> CGImage? {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let model = AppModel(scene: editor.scene, persistent: false)
        model.editor.select(Set(editor.selection))
        let host = NSHostingView(rootView: ContentView(model: model).frame(width: CGFloat(width), height: CGFloat(height)))
        host.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return nil }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let ui = rep.cgImage else { return nil }
        let view = CGSize(width: width, height: height)
        guard let renderer = Renderer(), let mesh = PreviewMesh.build(editor.scene, cells: Preview.fineCells, threads: 4),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        renderer.setMesh(mesh)
        let free = Layout.free(view, inspector: !model.editor.selection.isEmpty, top: 0)
        let camera = Camera().framing(ShapeGeometry.bounds(editor.allShapes), size: view, free: free)
        let overlay = OverlayBuilder.build(editor: model.editor, camera: camera, size: view, env: model.editor.scene.env)
        if let three = renderer.image(Frame(camera: camera, size: view, env: editor.scene.env, overlay: overlay, selection: model.editor.selection),
                                      width: Int(view.width), height: height) {
            ctx.draw(three, in: CGRect(x: 0, y: 0, width: view.width, height: view.height))
        }
        ctx.draw(ui, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
