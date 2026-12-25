#if targetEnvironment(macCatalyst)
// Walks through the iPad app in the sizes an iPad has, checks what can be checked, and takes pictures.
import SwiftUI
import UIKit
import MeltCore
import simd

@MainActor
final class Rehearsal {
    private let model: AppModel
    private let folder = URL(fileURLWithPath: PadLook.folder ?? NSTemporaryDirectory())
    private var host: UIViewController?
    private var problems = 0

    init(_ model: AppModel) { self.model = model }

    private func check(_ ok: Bool, _ what: String) {
        print((ok ? "ok   " : "FAIL ") + what)
        if !ok { problems += 1 }
    }
    private func under<T: UIView>(_ v: UIView, _ kind: T.Type) -> [T] { v.subviews.flatMap { ($0 as? T).map { [$0] } ?? under($0, kind) } }
    private func rest(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }

    /// A view as large as an iPad's screen, however small the window on this Mac is.
    private func show(_ view: AnyView, _ size: CGSize, bars: Bool = true) async {
        guard let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first?.rootViewController }).first else { return }
        host?.willMove(toParent: nil); host?.view.removeFromSuperview(); host?.removeFromParent()
        // still pictures: a window that is covered on this Mac does not go on with its animations
        UIView.setAnimationsEnabled(false)
        let h = UIHostingController(rootView: view.transaction { $0.disablesAnimations = true; $0.animation = nil })
        root.addChild(h); root.view.addSubview(h.view); h.didMove(toParent: root)
        if bars { h.additionalSafeAreaInsets = UIEdgeInsets(top: max(24 - root.view.safeAreaInsets.top, 0), left: 0, bottom: 20, right: 0) }
        let k = min(root.view.bounds.width / size.width, root.view.bounds.height / size.height, 1)
        h.view.bounds = CGRect(origin: .zero, size: size)
        h.view.transform = CGAffineTransform(scaleX: k, y: k)
        h.view.center = CGPoint(x: size.width * k / 2, y: size.height * k / 2)
        host = h
        await rest(0.9)
    }
    private func picture(_ name: String) async {
        guard let v = host?.view else { return }
        // the drawing on the graphics chip is not in such a picture, so it is laid over the view for a moment
        var cover: UIImageView?
        if let three = model.viewport, three.isDescendant(of: v), let r = Renderer(), let mesh = PreviewMesh.build(model.editor.scene, cells: Preview.fineCells, threads: 4) {
            r.setMesh(mesh)
            let s = three.bounds.size
            if let cg = r.image(three.picture, width: Int(s.width * 2), height: Int(s.height * 2)) {
                let i = UIImageView(image: UIImage(cgImage: cg)); i.frame = three.bounds
                three.insertSubview(i, at: 0); cover = i
            }
        }
        // the system stops drawing an app in the background: such a picture shows how things were, not how they are
        if UIApplication.shared.applicationState == .background { check(false, "\(name): the window is in sight") }
        await rest(0.15)
        let f = UIGraphicsImageRendererFormat(); f.scale = 2
        let data = UIGraphicsImageRenderer(bounds: v.bounds, format: f).pngData { _ in v.drawHierarchy(in: v.bounds, afterScreenUpdates: true) }
        cover?.removeFromSuperview()
        try? data.write(to: folder.appendingPathComponent(name + ".png"))
    }

    func run() async {
        await rest(0.5)
        check(SelfTest.run(), "every check of the logic holds on this system too")
        print("     the heavy sums are done in \(Engine.isOn ? "Rust" : "Swift")")
        check(Device.touch && !Str.touches.isEmpty, "this is the version for fingers")
        let whole = CGSize(width: 1194, height: 834)
        await show(AnyView(PadView(model: model)), whole)
        guard let v = model.viewport else { check(false, "the 3D view is there"); exit(1) }
        check(v.bounds.size == whole, "the 3D view fills the screen (\(v.bounds.size))")
        model.showAll(); await rest(0.4)
        await picture("01-wide")
        let e = model.editor, ball = e.allShapes[0].id
        func seen(_ id: UUID) -> CGPoint { model.camera.project(ShapeGeometry.middle(e.shape(id)!), size: v.bounds.size) ?? .zero }

        // fingers through the same door as real touches
        let f = v.fingers
        f.down(1, seen(ball)); f.up(1); await rest(0.4)
        check(e.selection == [ball], "a tap takes the ball")
        await picture("02-chosen")
        if let g = Gizmo(editor: e, camera: model.camera, size: v.bounds.size), let end = g.ends[2] {
            let z = e.shape(ball)!.pos.z
            f.down(1, end)
            for i in 1...8 { f.move([1: CGPoint(x: end.x, y: end.y - CGFloat(i) * 9)]) }
            await rest(0.3)
            check(e.shape(ball)!.pos.z > z + 3 && v.label != nil, "the arrow lifts it, and the measure is shown (\(v.label ?? "-"))")
            await picture("03-lifting")
            f.up(1); model.undo()
        }
        model.tool = .size; await rest(0.2); await picture("04-size-handles"); model.tool = .all

        // dragged out of its tile
        let n = e.allShapes.count, free = v.free
        model.pull(.Star, to: CGPoint(x: free.midX, y: free.midY)); model.pull(.Star, to: CGPoint(x: free.midX + 60, y: free.midY + 60)); model.endPull()
        check(e.allShapes.count == n + 1, "a tile can be pulled into the view")
        model.pull(.Star, to: CGPoint(x: free.midX, y: free.midY)); model.endPull(keep: !model.isOverPanel(CGPoint(x: 60, y: 300)))
        check(e.allShapes.count == n + 1, "and put back")
        model.undo()

        // a strip that is all tiles still has to scroll
        let right = CGPoint(x: 12, y: 3), down = CGPoint(x: 3, y: 12)
        check(TileTouchView.leaves(right, scrolls: .vertical) && !TileTouchView.leaves(down, scrolls: .vertical), "an upright strip scrolls along and gives shapes sideways")
        check(TileTouchView.leaves(down, scrolls: .horizontal) && !TileTouchView.leaves(right, scrolls: .horizontal), "a lying strip the other way round")
        check(TileTouchView.leaves(right, scrolls: nil) && TileTouchView.leaves(down, scrolls: nil), "a list that does not scroll gives them either way")

        e.updateSelected { $0.op = .Subtract }; e.select([]); model.undo()
        for (name, size) in [("10-upright", CGSize(width: 834, height: 1194)), ("20-mini", CGSize(width: 744, height: 1133)), ("30-compact", CGSize(width: 390, height: 1100)), ("40-low", CGSize(width: 600, height: 760))] {
            e.select([])
            await show(AnyView(PadView(model: model)), size)
            let v = model.viewport!
            model.showAll(); await rest(0.4)
            check(v.bounds.size == size, "\(name): the 3D view fills the screen")
            let tiles = under(host!.view, TileTouchView.self), list = tiles.first.flatMap { t in sequence(first: t as UIView, next: \.superview).first { $0 is UIScrollView } as? UIScrollView }
            let way: Axis = size.width < 700 ? .horizontal : .vertical
            check(tiles.count > 4 && tiles.allSatisfy { $0.scrolls == way && $0.bounds.width > 60 && $0.bounds.height > 60 }, "\(name): \(tiles.count) tiles to put a finger on")
            if let t = tiles.first, let pan = t.gestureRecognizers?.first(where: { $0 is UIPanGestureRecognizer }), let list {
                let c = t.convert(CGPoint(x: t.bounds.midX, y: t.bounds.midY), to: host!.view)
                check(host!.view.hitTest(c, with: nil) === t, "\(name): a touch reaches the tile")
                check(t.gestureRecognizer(pan, shouldBeRequiredToFailBy: list.panGestureRecognizer), "\(name): and its list waits for it")
            } else { check(false, "\(name): the tiles are in a list that scrolls") }
            await picture(name)
            e.select([ball]); model.frame(); await rest(0.6)
            let c = model.camera.project(ShapeGeometry.middle(e.shape(ball)!), size: size) ?? .zero
            check(v.free.contains(c), "\(name): what is chosen is beside the panels (\(Int(c.x)), \(Int(c.y)))")
            await picture(name + "-chosen")
        }

        // the tutorial from the first word to the last
        e.select([])
        let before = Str.language
        for (name, size) in [("50-tour", whole), ("55-tour-upright", CGSize(width: 834, height: 1194)), ("57-tour-mini", CGSize(width: 744, height: 1133)), ("60-tour-compact", CGSize(width: 390, height: 844))] {
            // as at the first start: the tutorial is there before the view has its size
            model.startTour()
            await show(AnyView(PadView(model: model)), size)
            await picture(name + "-welcome")
            for s in [Tour.Step.add, .move, .melt, .look, .save] {
                model.tour.go(s); await rest(0.9)
                check(model.tour.step == s, "\(name): step \(s)")
                if s != .save { check(model.tour.path(size) != nil, "\(name): \(s) shows a hand") }
                if s == .move, let c = e.selectedShapes.first.flatMap({ model.camera.project(ShapeGeometry.middle($0), size: size) }), let room = model.viewport?.practiceRoom {
                    check(room.contains(c), "\(name): the new shape is in sight (\(Int(c.x)), \(Int(c.y)))")
                }
                if s == .move && Layout.room(size.width) == .narrow {
                    for l in Language.allCases {
                        model.setLanguage(l); await rest(0.25)
                        guard let r = model.tour.frame(.card) else { check(false, "\(name): the card is there"); break }
                        check(r.maxX < size.width - Layout.inspector - Layout.margin && r.minX > Layout.margin + Layout.strip, "\(name) \(l.name): the card is between the panels (\(Int(r.minX)) to \(Int(r.maxX)))")
                        check(r.maxY <= TourView.bottom(size.width), "\(name) \(l.name): and ends above the shapes (\(Int(r.maxY)))")
                    }
                    model.setLanguage(before); await rest(0.25)
                }
                await picture(name + "-\(s)")
            }
            model.endTour()
        }

        // the sheets, and the help
        await show(AnyView(LibraryView(model: model)), CGSize(width: 820, height: 760), bars: false); await rest(2.5); await picture("70-library")
        await show(AnyView(LibraryView(model: model)), CGSize(width: 390, height: 760), bars: false); await rest(2); await picture("71-library-compact")
        await show(AnyView(HelpView().background(Theme.sheet)), CGSize(width: 440, height: 640), bars: false); await picture("72-help")
        await show(AnyView(PadView(model: model)), whole)
        host?.overrideUserInterfaceStyle = .dark
        e.select([e.allShapes[0].id]); model.showAll(); await rest(0.8); await picture("80-dark")

        // files, in a folder of our own
        let file = folder.appendingPathComponent("a.meltcad")
        check(model.write(to: file) && model.url == file && !model.isEdited, "a document is written")
        e.updateSelected { $0.pos.x += 12 }
        check(model.isEdited, "a change is noticed")
        check(model.write(to: file), "and written over it")
        let back = try? MeltCore.Scene(data: Files.read(file))
        check(back.map { $0.groups.flatMap(\.shapes).map(\.pos) == e.allShapes.map(\.pos) } ?? false, "it reads back the same")
        check(Files.outbox("a/b.stl")?.lastPathComponent == "a-b.stl", "a name cannot lead out of its folder")
        try? FileManager.default.removeItem(at: file)

        // closed by the system and opened again; in the same folder, never where somebody's own work is kept
        AppModel.supportDir = folder.appendingPathComponent("support")
        func again() -> AppModel? { let m = AppModel(persistent: true); return m.resume() ? m : nil }
        func same(_ a: AppModel?, _ b: AppModel) -> Bool { a.map { $0.editor.allShapes.map(\.pos) == b.editor.allShapes.map(\.pos) } ?? false }
        AppModel.forgetLink()
        check(again() == nil, "with nothing left behind it starts afresh")
        let first = AppModel(persistent: true)
        _ = first.resume()
        first.editor.perform { $0.groups[0].shapes[0].pos.x += 21 }
        first.keep()
        var next = again()
        check(same(next, first) && next?.url == nil && next?.isEdited == true, "work that was never saved is there again")
        AppModel(persistent: true).keep()
        next = again()
        check(same(next, first), "and an app that is only starting does not put its own in the place")
        check(first.write(to: file), "then it is saved"); first.keep()
        next = again()
        check(same(next, first) && next?.url?.lastPathComponent == file.lastPathComponent && next?.isEdited == false, "the file that was open is open again")
        AppModel(persistent: true).keep()
        check(same(again(), first), "a start does not forget it either")
        first.editor.perform { $0.groups[0].shapes[0].pos.x += 7 }
        first.keep()
        next = again()
        check(same(next, first) && next?.url?.lastPathComponent == file.lastPathComponent && next?.isEdited == true, "with what was changed since")
        AppModel.forgetLink()
        try? FileManager.default.removeItem(at: file); try? FileManager.default.removeItem(at: AppModel.supportDir)

        print(problems == 0 ? "every step worked" : "\(problems) steps failed")
        exit(problems == 0 ? 0 : 1)
    }
}
#endif
