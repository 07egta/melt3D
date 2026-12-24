// Works the real window with made-up mouse events and checks what happens. The window stays off screen,
// so this can run while somebody uses the Mac.
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import MeltCore
import simd

@MainActor
enum Drive {
    private static var failed = 0
    private static func check(_ ok: Bool, _ what: String) {
        print("\(ok ? "ok  " : "FAIL") \(what)")
        if !ok { failed += 1 }
    }

    private final class Plain: NSWindow {
        // it behaves like the front window without taking the keyboard from anybody
        override var canBecomeKey: Bool { true }
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
    }
    private final class Times: @unchecked Sendable {
        private let lock = NSLock()
        private var asked: [Int: UInt64] = [:], waits: [Double] = []
        func note(_ g: Int, _ done: Bool) {
            let now = DispatchTime.now().uptimeNanoseconds
            lock.withLock { if !done { asked[g] = now } else if let t = asked[g] { waits.append(Double(now - t) / 1e6) } }
        }
        var sorted: [Double] { lock.withLock { waits.sorted() } }
    }
    @MainActor
    private final class Rig {
        let model: AppModel
        let window: NSWindow
        let host: NSHostingView<AnyView>
        var slowest = 0.0, events = 0, total = 0.0

        init(_ scene: MeltCore.Scene, width: Int, height: Int) {
            model = AppModel(scene: scene, persistent: false)
            host = NSHostingView(rootView: AnyView(ContentView(model: model).frame(width: CGFloat(width), height: CGFloat(height))))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            window = Plain(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            model.window = window
            // far away from every screen, and never in front of what the user is doing
            window.orderBack(nil)
            host.layoutSubtreeIfNeeded()
            // how long the main thread works each time it wakes up
            let watch = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [unowned self] _, what in
                MainActor.assumeIsolated {
                    let now = DispatchTime.now().uptimeNanoseconds
                    if what == .afterWaiting { woke = now } else if woke > 0 {
                        let ms = Double(now - woke) / 1e6
                        slowest = max(slowest, ms); total += ms; woke = 0
                    }
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), watch, .commonModes)
        }
        func resize(_ size: CGSize) async {
            host.rootView = AnyView(ContentView(model: model).frame(width: size.width, height: size.height))
            window.setFrame(NSRect(origin: .zero, size: size), display: true)
            await rest(0.5)
        }
        private var woke: UInt64 = 0, number = 0
        func rest(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func measure() { slowest = 0; total = 0; events = 0; woke = DispatchTime.now().uptimeNanoseconds }
        func report(_ what: String) {
            print(String(format: "     main thread, per %@: busy for %.1f ms in all, %.1f ms at a time at most", what, total / Double(max(events, 1)), slowest))
        }
        /// Swallows the first click after it, so it is only done at the start.
        /// With the screen locked, places come back out of the event queue scaled and shifted: how to aim then.
        private var scale = 1.0, shift = NSPoint.zero
        func calibrate() {
            func back(_ p: NSPoint) -> NSPoint? {
                guard let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
                NSApp.postEvent(e, atStart: true)
                return NSApp.nextEvent(matching: .leftMouseDragged, until: Date().addingTimeInterval(0.2), inMode: .default, dequeue: true)?.locationInWindow
            }
            guard let a = back(NSPoint(x: 100, y: 100)), let b = back(NSPoint(x: 1000, y: 600)), abs(b.x - a.x) > 1 else { return }
            scale = 900 / (b.x - a.x)
            shift = NSPoint(x: 100 - a.x * scale, y: 100 - a.y * scale)
        }
        private func aim(_ p: NSPoint) -> NSPoint { NSPoint(x: (p.x * scale + shift.x), y: (p.y * scale + shift.y)) }
        /// Points are measured from the top left, like in a screenshot.
        func send(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) async {
            let at = aim(NSPoint(x: p.x, y: window.contentView!.bounds.height - p.y))
            number += 1
            guard let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: clicks, pressure: 1) else { return }
            // through the queue, like real ones: gestures ignore events that are handed to the window directly
            NSApp.postEvent(e, atStart: false)
            events += 1
            await rest(0.012)
        }
        func click(_ p: CGPoint, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) async {
            for n in 1...clicks { await send(.leftMouseDown, p, clicks: n, flags); await rest(0.02); await send(.leftMouseUp, p, clicks: n, flags) }
            await rest(0.1)
        }
        func drag(_ a: CGPoint, _ b: CGPoint, steps: Int = 40, _ flags: NSEvent.ModifierFlags = [], release: Bool = true) async {
            await send(.leftMouseDown, a, flags)
            for i in 1...steps {
                let f = CGFloat(i) / CGFloat(steps)
                await send(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), flags)
                await rest(0.008)
            }
            if release { await send(.leftMouseUp, b, flags); await rest(0.1) }
        }
        /// SwiftUI names its controls only while a screen reader is there: be one.
        func readNames() async {
            NSApp.perform(Selector(("accessibilitySetValue:forAttribute:")), with: NSNumber(value: true), with: "AXEnhancedUserInterface")
            await rest(0.5)
        }
        /// Where a control is, by the name a screen reader says.
        func find(_ label: String, _ nth: Int = 0) -> CGRect? { element(label, nth)?.frame }
        private func element(_ label: String, _ nth: Int) -> (frame: CGRect, it: NSObject)? {
            var hits: [(frame: CGRect, it: NSObject)] = []
            func look(_ e: Any, _ depth: Int) {
                // the elements SwiftUI makes answer to these names without declaring the protocol
                guard depth < 60, let o = e as? NSObject else { return }
                func value(_ k: String) -> Any? { o.responds(to: Selector((k))) ? o.value(forKey: k) : nil }
                if value("accessibilityLabel") as? String == label, let f = value("accessibilityFrame") as? NSValue {
                    let r = window.convertFromScreen(f.rectValue), h = window.contentView!.bounds.height
                    let flipped = CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
                    if r.width > 1, !hits.contains(where: { $0.frame == flipped }) { hits.append((flipped, o)) }
                }
                for c in value("accessibilityChildren") as? [Any] ?? [] { look(c, depth + 1) }
            }
            look(host, 0)
            if hits.count <= nth { Drive.check(false, "there is a control called \"\(label)\""); return nil }
            return hits[nth]
        }
        func press(_ label: String, _ nth: Int = 0) async {
            if let r = find(label, nth) { await click(CGPoint(x: r.midX, y: r.midY)) }
        }
        /// SwiftUI takes no drags while the screen is locked: its controls are then worked the way a screen reader does.
        var locked: Bool { abs(scale - 1) > 1e-6 }
        private func assist(_ label: String, _ nth: Int, _ action: String) async {
            if let e = element(label, nth)?.it, e.responds(to: Selector((action))) { e.perform(Selector((action))) } else { Drive.check(false, "\(label) can be worked by a screen reader") }
            await rest(0.03)
        }
        func pressTile(_ kind: Kind) async {
            if locked { await assist(Str.kind(kind), 0, "accessibilityPerformPress"); await rest(0.1) } else { await press(Str.kind(kind)) }
        }
        func pullTile(_ kind: Kind, to p: CGPoint) async {
            if locked { model.pull(kind, to: CGPoint(x: 600, y: 400)); model.pull(kind, to: p); model.endPull(keep: !model.isOverPanel(p)); await rest(0.1); return }
            if let r = find(Str.kind(kind)) { await drag(CGPoint(x: r.midX, y: r.midY), p) }
        }
        /// Pulls a slider's knob from where it stands (0...1) to another place.
        func slide(_ label: String, _ nth: Int = 0, from: Float, to: Float, knob: CGFloat = 16) async {
            if locked {
                for _ in 0..<Int((abs(to - from) * 20).rounded()) { await assist(label, nth, to > from ? "accessibilityPerformIncrement" : "accessibilityPerformDecrement") }
                return
            }
            guard let r = find(label, nth) else { return }
            func x(_ f: Float) -> CGFloat { r.minX + knob / 2 + (r.width - knob) * CGFloat(min(max(f, 0), 1)) }
            await drag(CGPoint(x: x(from), y: r.midY), CGPoint(x: x(to), y: r.midY))
        }
        func scroll(_ p: CGPoint, _ dx: Int32, _ dy: Int32, lines: Bool = false) {
            guard let c = CGEvent(scrollWheelEvent2Source: nil, units: lines ? .line : .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0), let e = NSEvent(cgEvent: c) else { return }
            model.viewport?.scrollWheel(with: e)
        }
        func gizmo() -> Gizmo? { Gizmo(editor: model.editor, camera: model.camera, size: model.viewport!.bounds.size) }
        func screen(_ p: V3) -> CGPoint { model.camera.project(p, size: model.viewport!.bounds.size) ?? .zero }

        func shoot(_ name: String, _ folder: String?) async {
            guard let folder else { return }
            await rest(0.6)
            let size = host.bounds.size, w = Int(size.width) * 2, h = Int(size.height) * 2
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            rep.size = size
            host.cacheDisplay(in: host.bounds, to: rep)
            guard let ui = rep.cgImage, let r = Renderer(), let mesh = PreviewMesh.build(model.editor.scene, cells: Preview.fineCells, threads: 4),
                  let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            r.setMesh(mesh)
            let overlay = OverlayBuilder.build(editor: model.editor, camera: model.camera, size: size, hover: nil)
            let all = CGRect(x: 0, y: 0, width: w, height: h)
            if let three = r.image(Frame(camera: model.camera, size: size, env: model.viewport!.shownEnv, overlay: overlay, selection: model.editor.selection), width: w, height: h) { ctx.draw(three, in: all) }
            ctx.draw(ui, in: all)
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            guard let image = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(d, image, nil)
            CGImageDestinationFinalize(d)
        }
    }

    nonisolated static func run(_ args: [String]) -> Int32 {
        MainActor.assumeIsolated {
            setbuf(stdout, nil)
            let app = NSApplication.shared
            app.setActivationPolicy(.accessory)
            // gestures only work in a window that was there before the app started running
            let rig = Rig(Editor.welcomeScene(), width: 1200, height: 776)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            Task { @MainActor in exit(await steps(rig, args)) }
            app.run()
        }
        return 1
    }
    private static func steps(_ rig: Rig, _ args: [String]) async -> Int32 {
        let folder = args.first
        await rig.rest(1.5)
        rig.calibrate()
        if rig.locked { print("     the screen is locked: sliders and tiles are worked like a screen reader does, not pulled") }
        let e = rig.model.editor
        let ball = e.allShapes[0].id, box = e.allShapes[1].id
        await rig.shoot("01-start", folder)
        check(rig.model.viewport?.bounds.size == rig.host.bounds.size, "the 3D view fills the window (\(rig.model.viewport?.frame ?? .zero))")

        // how long the window stands still when a shape is taken
        for n in ["first", "second"] {
            rig.measure(); e.select([ball]); await rig.rest(0.8); rig.report("\(n) selection"); e.select([]); await rig.rest(0.5)
        }

        // grab the box and move it
        let times = Times()
        rig.model.preview.clock = { times.note($0, $1) }
        let was = e.shape(box)!.pos
        let from = rig.screen(was + V3(6, -10, 8))
        let to = CGPoint(x: from.x + 120, y: from.y + 60)
        rig.measure()
        await rig.drag(from, to)
        let moved = e.shape(box)!.pos - was
        check(len(moved) > 5 && moved.z == 0, "dragging the box slides it on the floor (\(moved.x), \(moved.y))")
        check(e.selection == [box] && e.undoStack.count == 1, "the drag selects it and is one undo step")
        let sorted = times.sorted
        if !sorted.isEmpty {
            print(String(format: "     picture after a move: middle %.1f ms, worst %.1f ms, %d pictures for 40 moves, %.0f cells", sorted[sorted.count / 2], sorted.last!, sorted.count, rig.model.preview.coarseCells))
        }
        rig.report("move")
        await rig.shoot("02-box-moved", folder)
        rig.model.undo()
        check(len(e.shape(box)!.pos - was) < 0.001, "undo puts it back")

        // up and down, and off the grid
        rig.model.frame(); await rig.rest(0.5)
        let a = rig.screen(was + V3(6, -10, 8))
        await rig.drag(a, CGPoint(x: a.x, y: a.y - 80), .shift)
        check(e.shape(box)!.pos.z > was.z + 3, "Shift + drag lifts it")
        rig.model.undo()

        // the handles: each side out and in, all sides, up, and a turn
        rig.model.frame(); await rig.rest(0.5)
        for i in 0..<3 {
            guard let h = rig.gizmo()?.stretch(i) else { check(false, "side \(i) has a handle"); continue }
            let old = ShapeGeometry.half(e.shape(box)!) * 2, far = rig.gizmo()!.center - rig.gizmo()!.axes[i] * rig.gizmo()!.side(i) * old[i] / 2
            await rig.drag(h.at, CGPoint(x: h.at.x + h.dir.x * 60, y: h.at.y + h.dir.y * 60))
            let new = ShapeGeometry.half(e.shape(box)!) * 2
            check(new[i] > old[i] + 3 && abs(new[(i + 1) % 3] - old[(i + 1) % 3]) < 0.01 && abs(new[(i + 2) % 3] - old[(i + 2) % 3]) < 0.01,
                  "\(Str.extent(i)): pulling its handle changes only that (\(old[i]) to \(new[i]))")
            let g = rig.gizmo()!, stays = g.center - g.axes[i] * g.side(i) * new[i] / 2
            check(len(stays - far) < 0.6, "the other side stays where it was (off by \(len(stays - far)) mm)")
            if i == 0 { await rig.shoot("03-stretched", folder) }
            rig.model.undo()
        }
        if let h = rig.gizmo()?.scaleHandle {
            let old = ShapeGeometry.half(e.shape(box)!)
            await rig.drag(h, CGPoint(x: h.x + 40, y: h.y - 40))
            let k = ShapeGeometry.half(e.shape(box)!) / old
            check(k.x > 1.1 && abs(k.x - k.y) < 0.01 && abs(k.x - k.z) < 0.01, "the corner handle grows all sides (\(k.x) times)")
            rig.model.undo()
        } else { check(false, "there is a corner handle") }
        if let l = rig.gizmo()?.lift {
            await rig.drag(l.to, CGPoint(x: l.to.x, y: l.to.y - 50))
            check(e.shape(box)!.pos.z > was.z + 3, "the arrow lifts it")
            rig.model.undo()
        } else { check(false, "there is an arrow") }
        if let arc = rig.gizmo()?.arc(2), arc.count > 8 {
            await rig.drag(arc[6], CGPoint(x: arc[6].x + 70, y: arc[6].y))
            check(abs(e.shape(box)!.rot.z) > 5, "the arc at its foot turns it (\(e.shape(box)!.rot.z)°)")
            rig.model.undo()
        } else { check(false, "there is an arc") }

        await rig.readNames()

        // empty space turns the view, a click on it lets go
        let yaw = rig.model.camera.yaw, empty = CGPoint(x: 820, y: 110)
        await rig.drag(empty, CGPoint(x: 700, y: 130))
        check(rig.model.camera.yaw != yaw && e.undoStack.isEmpty, "dragging empty space turns the view only")
        await rig.click(empty)
        check(e.selection.isEmpty, "a click on nothing deselects")
        await rig.rest(0.4)
        let turned = rig.model.camera.yaw
        await rig.drag(CGPoint(x: 1100, y: 300), CGPoint(x: 1000, y: 300))
        check(rig.model.camera.yaw != turned, "where the inspector was, the view can be turned again")
        let far = rig.model.camera
        rig.scroll(CGPoint(x: 600, y: 300), 0, 3, lines: true)
        check(rig.model.camera != far, "the wheel zooms")

        // the right button
        rig.model.frame(); await rig.rest(0.5)
        let names = rig.model.viewport!.menu(at: rig.screen(was + V3(6, -10, 8))).items.map(\.title)
        check(names.contains(Str.duplicate) && names.contains(Str.delete) && e.selection == [box], "a right click on a shape takes it and offers what can be done (\(names.filter { !$0.isEmpty }.joined(separator: ", ")))")
        check(rig.model.viewport!.menu(at: empty).items.count == 2, "a right click on nothing offers to show or take everything")
        e.select([]); await rig.rest(0.4)

        // the melt slider: from its knob to the right
        rig.model.frame(); await rig.rest(0.4)
        let melt = e.scene.melt.amount
        rig.measure()
        await rig.slide(Str.melt, from: melt / 3, to: melt / 3 + 0.45, knob: 30)
        // worked like a screen reader does, most of the time goes into finding the control
        if !rig.locked { rig.report("slider step") }
        check(e.scene.melt.amount > melt + 1, "the melt slider goes from \(melt) to \(e.scene.melt.amount)")
        if !rig.locked { check(e.undoStack.count == 1, "one slide is one undo step") }
        await rig.shoot("04-melted", folder)
        await rig.press(Str.gooey)
        check(e.scene.melt.mode == .Gooey, "a click on Gooey changes the style")
        await rig.slide(Str.drip, from: 0, to: 0.3)
        check(e.scene.melt.drip > 3, "the drip slider works (\(e.scene.melt.drip))")
        await rig.shoot("05-gooey", folder)
        while e.canUndo { rig.model.undo() }

        // tiles: click, and pull into the view
        let count = e.allShapes.count
        await rig.pressTile(.Star)
        check(e.allShapes.count == count + 1 && e.selectedShapes.first?.kind == .Star, "a click on a tile adds that shape")
        await rig.rest(0.4)
        await rig.shoot("06-star", folder)
        let undos = e.undoStack.count
        do {
            await rig.pullTile(.Torus, to: CGPoint(x: 520, y: 520))
            check(e.selectedShapes.first?.kind == .Torus, "a tile can be pulled into the view")
            if let ring = e.selectedShapes.first {
                let p = rig.screen(ring.pos)
                check(hypot(p.x - 520, p.y - 520) < 12, "it lands under the pointer (off by \(Int(hypot(p.x - 520, p.y - 520))) points)")
            }
            check(e.undoStack.count == undos + 1, "pulling is one undo step")
            await rig.shoot("07-ring-pulled", folder)
            await rig.pullTile(.Torus, to: CGPoint(x: 130, y: 200))
            check(e.undoStack.count == undos + 1, "dropped on the panel, nothing is added")
        }

        // the inspector: cut, colour, sizes, the bin
        e.select([ball]); await rig.rest(0.4)
        await rig.press(Str.cut)
        check(e.shape(ball)?.op == .Subtract, "the Cut button cuts")
        await rig.shoot("08-cut", folder)
        await rig.press(Str.add)
        check(e.shape(ball)?.op == .Add, "the Add button undoes it")
        await rig.press("\(Str.color) 6")
        check(len(e.shape(ball)!.material.color - Editor.palette[5]) < 0.01, "a click on blue paints it blue")
        for i in 0..<3 {
            let old = ShapeGeometry.half(e.shape(ball)!) * 2
            await rig.slide(Str.extent(i), from: (old[i] - 1) / 99, to: (old[i] - 1) / 99 + 0.25)
            let new = ShapeGeometry.half(e.shape(ball)!) * 2
            check(new[i] > old[i] + 10 && abs(new[(i + 1) % 3] - old[(i + 1) % 3]) < 0.3, "the \(Str.extent(i)) slider stretches that way only (\(old[i]) to \(new[i]))")
        }
        let blend = e.shape(ball)!.blend
        await rig.slide(Str.meltThis, from: blend / 30, to: blend / 30 + 0.4)
        check(e.shape(ball)!.blend > blend + 3, "the melt of one shape works (\(blend) to \(e.shape(ball)!.blend))")
        await rig.press(Str.details)
        await rig.shoot("09-inspector", folder)
        await rig.press(Str.details)
        let n = e.allShapes.count
        await rig.press(Str.delete)
        check(e.allShapes.count == n - 1, "the bin deletes")
        rig.model.undo()

        // a library model moves as one piece; a double click takes one part
        if let f = Library.folder(), let dog = Library.load(f).first {
            rig.model.newForTest(); await rig.rest(0.2)
            rig.model.insert(dog.group); await rig.rest(0.8)
            let all = e.selection
            check(all.count == dog.group.shapes.count, "a library model arrives selected whole (\(dog.name), \(all.count) parts)")
            await rig.shoot("10-library-model", folder)
            e.select([]); await rig.rest(0.4)
            // a place on the screen where it really is
            let view = rig.model.viewport!.bounds.size
            var hit: CGPoint?
            for y in stride(from: 200.0, to: 600, by: 20) where hit == nil {
                for x in stride(from: 300.0, to: 900, by: 20) where hit == nil {
                    let p = CGPoint(x: x, y: y), q = CGPoint(x: x + 12, y: y + 12)
                    if e.pick(rig.model.camera.ray(p, size: view)) != nil, e.pick(rig.model.camera.ray(q, size: view)) != nil { hit = q }
                }
            }
            if let hit {
                await rig.click(hit)
                check(e.selection == all, "a click takes the whole model")
                await rig.click(CGPoint(x: 820, y: 80))
                await rig.click(hit, clicks: 2)
                check(e.selection.count == 1, "a double click takes one part")
            } else { check(false, "the model can be seen") }
        }
        rig.model.newForTest(); await rig.rest(0.3)
        await rig.shoot("11-empty", folder)

        await tutorial(rig, folder)
        await looks(rig, folder)
        print(failed == 0 ? "every step worked" : "\(failed) steps failed")
        return failed == 0 ? 0 : 1
    }

    /// The tutorial, done by hand the way it shows.
    private static func tutorial(_ rig: Rig, _ folder: String?) async {
        let m = rig.model, tour = m.tour, e = m.editor
        m.startTour(); await rig.rest(0.5)
        check(tour.step == .welcome, "the tutorial opens with a welcome")
        await rig.shoot("20-tour-welcome", folder)
        await rig.press(Str.tourStart); await rig.rest(0.4)
        check(tour.step == .add, "Start goes to the first step")
        await rig.shoot("21-tour-add", folder)
        await rig.pressTile(.Sphere); await rig.rest(1.6)
        check(tour.step == .move, "adding a ball goes on by itself")
        await rig.shoot("22-tour-move", folder)
        for (step, name) in [(Tour.Step.move, "moving it"), (.melt, "melting"), (.look, "turning the view")] {
            if rig.locked && step == .melt { await rig.slide(Str.melt, from: 0, to: 0.4) } else if tour.step == step, let (a, b) = tour.path(m.viewport!.bounds.size) { await rig.drag(a, b) } else { check(false, "the tutorial shows \(name)") }
            await rig.rest(0.2)
            // the praise lasts a second, and a slow pull may use that up
            check(tour.praised || tour.step?.rawValue == step.rawValue + 1, "\(name) as shown is praised")
            await rig.rest(1.4)
            check(tour.step?.rawValue == step.rawValue + 1, "\(name) goes on by itself")
            await rig.shoot("2\(step.rawValue + 1)-tour", folder)
        }
        check(e.allShapes.count == 2, "both balls are still there")
        await rig.press(m.tourHidesWork ? Str.tourMine : Str.tourKeep); await rig.rest(0.3)
        check(!tour.running, "the last button ends the tutorial")
    }

    /// Every language, a small window and the dark look.
    private static func looks(_ rig: Rig, _ folder: String?) async {
        let m = rig.model, before = Str.language
        m.newForTest(); m.editor.load(Editor.welcomeScene()); await rig.rest(0.3)
        m.editor.select([m.editor.allShapes[1].id])
        for l in Language.allCases {
            m.setLanguage(l); await rig.rest(0.3)
            // both by the name it now has: nothing may keep the old language
            check(rig.find(Str.melt) != nil && rig.find(Str.kind(.Sphere)) != nil && rig.find(Str.extent(0)) != nil, "\(l.name): the names change at once")
            await rig.shoot("30-language-\(l.rawValue)", folder)
        }
        m.setLanguage(before)
        // the smallest window
        let size = rig.window.contentView!.bounds.size
        await rig.resize(CGSize(width: 900, height: 600))
        m.viewport?.frameShapes(animated: false)
        await rig.shoot("35-small", folder)
        m.startTour(); await rig.rest(0.4)
        await rig.press(Str.tourStart); await rig.rest(0.4)
        await rig.pressTile(.Sphere); await rig.rest(1.6)
        check(m.tour.step == .move, "the tutorial works in the smallest window")
        await rig.shoot("36-small-tour", folder)
        m.endTour()
        await rig.resize(size)
        m.newForTest(); m.editor.load(Editor.welcomeScene()); m.editor.select([m.editor.allShapes[1].id]); await rig.rest(0.3)
        m.viewport?.frameShapes(animated: false)
        rig.window.appearance = NSAppearance(named: .darkAqua); await rig.rest(0.4)
        await rig.shoot("40-dark", folder)
        rig.window.appearance = nil
        // the sheets, in the same window
        for (view, name) in [(AnyView(LibraryView(model: m)), "50-library"), (AnyView(HelpView()), "51-help")] {
            let sheet = NSHostingView(rootView: view)
            sheet.setFrameSize(sheet.fittingSize)
            let w = Plain(contentRect: sheet.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            w.backgroundColor = .windowBackgroundColor
            w.contentView = sheet
            w.orderBack(nil)
            await rig.rest(3)
            if let folder, let rep = sheet.bitmapImageRepForCachingDisplay(in: sheet.bounds) {
                sheet.cacheDisplay(in: sheet.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name + ".png"))
            }
            w.orderOut(nil)
        }
        // with its title bar and buttons, wide and at its smallest
        for size in [NSSize(width: 1280, height: 800), NSSize(width: 900, height: 600)] {
            let whole = NSHostingView(rootView: ContentView(model: m))
            whole.sceneBridgingOptions = .all
            let w = Plain(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            w.contentView = whole
            w.setContentSize(size)
            w.orderBack(nil)
            await rig.rest(1.5)
            if let folder, let frame = whole.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("60-window-\(Int(size.width)).png"))
            }
            w.orderOut(nil)
        }
    }
}
