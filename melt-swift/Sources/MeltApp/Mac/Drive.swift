#if os(macOS)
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
    /// SwiftUI takes drags only in the app in front. This one believes it is, and leaves the real front to the user.
    private final class Stage: NSApplication {
        override var isActive: Bool { true }
        /// The mouse event on its way and where it should arrive. While somebody swipes to another desktop
        /// the windows slide, and events come out of the queue beside their place: those are not let through.
        static var expected: (number: Int, at: NSPoint)?
        static var astray = false
        override func sendEvent(_ e: NSEvent) {
            if let want = Stage.expected, e.eventNumber == want.number, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(e.type) {
                Stage.expected = nil
                Stage.astray = abs(e.locationInWindow.x - want.at.x) > 3 || abs(e.locationInWindow.y - want.at.y) > 3
                if Stage.astray { return }
            }
            super.sendEvent(e)
        }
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
        /// Somebody may be using this Mac meanwhile: the window hears nothing of the real pointer and cannot be seen.
        /// A corner of it stays on the screen, or it would not be drawn.
        static func hide(_ w: NSWindow) {
            w.ignoresMouseEvents = true
            w.isOpaque = false
            w.alphaValue = 0.01
            w.level = .floating
            w.setFrameOrigin(corner(w.frame.size))
            w.orderFront(nil)
        }
        private static func corner(_ size: NSSize) -> NSPoint { NSPoint(x: 8 - size.width, y: 8 - size.height) }

        init(_ scene: MeltCore.Scene, width: Int, height: Int) {
            model = AppModel(scene: scene, persistent: false)
            host = NSHostingView(rootView: AnyView(ContentView(model: model).frame(width: CGFloat(width), height: CGFloat(height))))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            window = Plain(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            model.window = window
            Rig.hide(window)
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
            window.setFrame(NSRect(origin: Rig.corner(size), size: size), display: true)
            await rest(0.5)
            // with the screen locked the way to aim depends on the size of the window
            if locked { calibrate(); await click(CGPoint(x: size.width * 0.5, y: 60)) }
        }
        private var woke: UInt64 = 0, number = 0
        var strayed = 0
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
            // believed when it says the same twice: the windows slide while somebody swipes to another desktop
            var last: (CGFloat, NSPoint)?
            for _ in 0..<20 {
                guard let a = back(NSPoint(x: 100, y: 100)), let b = back(NSPoint(x: 1000, y: 600)), abs(b.x - a.x) > 1 else { return }
                let s = 900 / (b.x - a.x), d = NSPoint(x: 100 - a.x * s, y: 100 - a.y * s)
                if let l = last, abs(l.0 - s) < 1e-6, hypot(l.1.x - d.x, l.1.y - d.y) < 0.5, abs(s - 1) > 1e-6 || hypot(d.x, d.y) < 0.5 { (scale, shift) = (s, d); return }
                last = (s, d)
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            }
        }
        private func aim(_ p: NSPoint) -> NSPoint { NSPoint(x: (p.x * scale + shift.x), y: (p.y * scale + shift.y)) }
        /// Points are measured from the top left, like in a screenshot.
        func send(_ type: NSEvent.EventType, _ p: CGPoint, clicks: Int = 1, _ flags: NSEvent.ModifierFlags = []) async {
            let at = aim(NSPoint(x: p.x, y: window.contentView!.bounds.height - p.y))
            for attempt in 0..<60 {
                number += 1
                guard let e = NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: number, clickCount: clicks, pressure: 1) else { return }
                Stage.expected = (number, NSPoint(x: p.x, y: window.contentView!.bounds.height - p.y)); Stage.astray = false
                // through the queue, like real ones: gestures ignore events that are handed to the window directly
                NSApp.postEvent(e, atStart: false)
                for _ in 0..<100 where Stage.expected != nil { await rest(0.004) }
                if !Stage.astray { break }
                strayed += 1
                if attempt == 59 { Drive.check(false, "the pointer gets to where it is sent") }
                await rest(0.05)
            }
            events += 1
            await rest(0.012)
        }
        func type(_ key: String) async {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                           context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: key == "q" ? 12 : 0) else { return }
            Drive.check(model.key(e), "the key \(key.uppercased()) is taken")
            await rest(0.05)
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
        func has(_ label: String) -> Bool { !elements(label).isEmpty }
        private func element(_ label: String, _ nth: Int) -> (frame: CGRect, it: NSObject)? {
            let hits = elements(label)
            if hits.count <= nth { Drive.check(false, "there is a control called \"\(label)\""); return nil }
            return hits[nth]
        }
        private func elements(_ label: String) -> [(frame: CGRect, it: NSObject)] {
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
            return hits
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
        /// The pointer rests somewhere, with no button down.
        func hover(_ p: CGPoint) {
            guard let v = model.viewport, let e = NSEvent.mouseEvent(with: .mouseMoved, location: NSPoint(x: p.x, y: window.contentView!.bounds.height - p.y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return }
            v.mouseMoved(with: e)
        }
        func gizmo() -> Gizmo? { Gizmo(editor: model.editor, camera: model.camera, size: model.viewport!.bounds.size) }
        /// The handle that a picture shows under the pointer.
        var glow: GizmoPart?
        /// A place where the shape itself is under the pointer and no handle is.
        func clay(_ id: UUID) -> CGPoint {
            let size = model.viewport!.bounds.size, g = gizmo(), c = screen(ShapeGeometry.middle(model.editor.shape(id)!))
            for r in stride(from: 0.0, to: 160, by: 6) {
                for a in stride(from: 0.0, to: 6.28, by: 0.3) {
                    let p = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
                    if g?.hit(p) == nil && model.editor.pick(model.camera.ray(p, size: size))?.id == id { return p }
                }
            }
            Drive.check(false, "the shape can be reached between its handles")
            return c
        }
        /// A place on an arrow, a square or a curve where nothing else is in front of it.
        func handle(_ part: GizmoPart) -> CGPoint? {
            guard let g = gizmo() else { return nil }
            switch part {
            case .axis(let i): return g.ends[i].flatMap { e in stride(from: 1.0, to: 0.1, by: -0.02).map { CGPoint(x: g.at.x + (e.x - g.at.x) * $0, y: g.at.y + (e.y - g.at.y) * $0) }.first { g.hit($0) == part } }
            case .plane(let i): return g.planes[i].map { CGPoint(x: ($0[0].x + $0[2].x) / 2, y: ($0[0].y + $0[2].y) / 2) }.flatMap { g.hit($0) == part ? $0 : nil }
            case .arc(let i): return g.arcs[i].first { g.hit($0) == part }
            case .face(let k): return g.faces.isEmpty ? nil : g.faces[k].flatMap { g.hit($0) == part ? $0 : nil }
            case .middle: return g.at
            }
        }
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
            let overlay = OverlayBuilder.build(editor: model.editor, camera: model.camera, size: size, env: model.viewport!.shownEnv, active: glow)
            let all = CGRect(x: 0, y: 0, width: w, height: h)
            if let three = r.image(Frame(camera: model.camera, size: size, env: model.viewport!.shownEnv, overlay: overlay, selection: model.editor.selection), width: w, height: h) { ctx.draw(three, in: all) }
            ctx.draw(ui, in: all)
            let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
            guard let image = ctx.makeImage(), let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(d, image, nil)
            CGImageDestinationFinalize(d)
        }
    }

    /// The menu bar exists only in the running app: starts that, without the user's files and out of sight.
    private static func menus(_ app: AppDelegate) async {
        let m = app.model, e = m.editor
        await rig(m)
        func items(_ menu: NSMenu?) -> [NSMenuItem] {
            guard let menu else { return [] }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            return menu.items.flatMap { [$0] + items($0.submenu) }
        }
        func item(_ title: String) -> NSMenuItem? { items(NSApp.mainMenu).first { $0.title == title } }
        func choose(_ title: String) async {
            if let i = item(title), let menu = i.menu { menu.performActionForItem(at: menu.index(of: i)) } else { check(false, "there is a menu item called \"\(title)\"") }
            await rest(0.2)
        }
        let before = Str.language
        // only an app bundle says which languages it has
        if Bundle.main.bundleIdentifier != nil {
            let own = items(NSApp.mainMenu).filter { $0.action == #selector(NSApplication.hideOtherApplications(_:)) || $0.action == #selector(NSApplication.terminate(_:)) }.map(\.title)
            let quit = ["Quit", "終了", "退出", "종료", "beenden", "Quitter", "Salir"][Language.allCases.firstIndex(of: before)!]
            check(own.contains { $0.contains(quit) }, "the system's own menu items are in \(before.name): \(own.joined(separator: ", "))")
        }
        for l in Language.allCases {
            m.setLanguage(l); await rest(0.3)
            let all = Set(items(NSApp.mainMenu).map(\.title))
            let missing = [Str.new, Str.save, Str.undo, Str.copy, Str.paste, Str.mirror, Str.openRecent, Str.tutorial, Str.handles, Str.side(.back), Str.format(.stl) + "…"].filter { !all.contains($0) }
            check(missing.isEmpty, "\(l.name): the menus speak it too\(missing.isEmpty ? "" : ", but not " + missing.joined(separator: ", "))")
        }
        m.setLanguage(before)
        e.select([]); await rest(0.3)
        check(item(Str.duplicate)?.isEnabled == false && item(Str.mirror)?.isEnabled == false, "with nothing selected there is nothing to copy")
        let ball = e.allShapes[0].id, n = e.allShapes.count
        e.select([ball]); await rest(0.3)
        check(item(Str.duplicate)?.isEnabled == true, "with a shape selected there is")
        await choose(Str.duplicate); check(e.allShapes.count == n + 1, "Duplicate")
        await choose(Str.undo); check(e.allShapes.count == n, "Undo")
        await choose(Str.redo); check(e.allShapes.count == n + 1, "Redo")
        await choose(Str.mirror); check(e.allShapes.count == n + 2, "Mirrored copy")
        await choose(Str.copy); await choose(Str.paste); check(e.allShapes.count == n + 3, "Copy and Paste")
        await choose(Str.takeOut); check(e.allShapes.count == n + 2, "Cut")
        await choose(Str.selectAll); check(e.selection.count == n + 2, "Select All")
        await choose(Str.side(.back)); await rest(0.3); check(dot3(m.camera.back, V3(0, 1, 0)) > 0.99, "Look from the back")
        await choose(Str.tool(.turn) + "  (E)"); check(m.tool == .turn, "the handles")
        check(item(Str.tool(.turn) + "  (E)")?.state == .on, "and the tick is on them")
        func rest(_ s: Double) async { try? await Task.sleep(nanoseconds: UInt64(s * 1e9)) }
        func rig(_ m: AppModel) async {
            // without a place in the Dock, and so without a window of its own: it gets one that nobody sees
            NSApp.setActivationPolicy(.prohibited)
            let w = Plain(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 776), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ContentView(model: m))
            Rig.hide(w)
            await rest(0.5)
        }
    }

    nonisolated static func run(_ args: [String]) -> Int32 {
        MainActor.assumeIsolated {
            setbuf(stdout, nil)
            if args.dropFirst().first == "menus" {
                AppDelegate.rehearsal = { app in
                    Task { @MainActor in
                        await menus(app)
                        print(failed == 0 ? "every step worked" : "\(failed) steps failed")
                        exit(failed == 0 ? 0 : 1)
                    }
                }
                Melt3DApp.main()
            }
            let app = Stage.shared
            app.setActivationPolicy(.prohibited)
            // gestures only work in a window that was there before the app started running
            let rig = Rig(Editor.welcomeScene(), width: 1200, height: 776)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            Task { @MainActor in exit(await steps(rig, args)) }
            app.run()
        }
        return 1
    }
    /// Everything, or the parts named after the folder. They need nothing from each other, so they can run side by side.
    private static func steps(_ rig: Rig, _ args: [String]) async -> Int32 {
        let folder = args.first, parts = args.count > 1 ? Array(args.dropFirst()) : ["hands", "panels", "tutorial", "looks"]
        await rig.rest(1.5)
        rig.calibrate()
        // the first click after that is lost, so it goes to a place where it does nothing
        await rig.click(CGPoint(x: 820, y: 110))
        if rig.locked { print("     the screen is locked: sliders and tiles are worked like a screen reader does, not pulled") }
        for part in parts {
            rig.model.newForTest(); rig.model.editor.load(Editor.welcomeScene()); await rig.rest(0.3)
            rig.model.viewport?.frameShapes(animated: false)
            if part != "hands" { await rig.readNames() }
            switch part {
            case "hands": await hands(rig, folder)
            case "panels": await panels(rig, folder)
            case "tutorial": await tutorial(rig, folder)
            case "looks": await looks(rig, folder)
            default: check(false, "there is a part called \(part)")
            }
        }
        if rig.strayed > 0 { print("     \(rig.strayed) mouse events were sent again: the desktop was sliding") }
        print(failed == 0 ? "every step worked" : "\(failed) steps failed")
        return failed == 0 ? 0 : 1
    }

    /// The pointer in the 3D view: taking, moving, and every handle.
    private static func hands(_ rig: Rig, _ folder: String?) async {
        let e = rig.model.editor, ball = e.allShapes[0].id, box = e.allShapes[1].id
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
        check(len(moved) > 5 && abs(moved.z) < 1e-3, "dragging the box slides it on the floor (\(moved.x), \(moved.y))")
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
        let a = rig.clay(box)
        await rig.drag(a, CGPoint(x: a.x, y: a.y - 80), .shift)
        check(e.shape(box)!.pos.z > was.z + 3, "Shift + drag lifts it")
        rig.model.undo()

        // the handles, one by one
        rig.model.frame(); await rig.rest(0.5)
        await rig.shoot("03-handles", folder)
        for k in 0..<6 {
            let i = k / 2, side: Float = k % 2 == 1 ? 1 : -1
            guard let g = rig.gizmo(), let h = rig.handle(.face(k)) else { check(false, "side \(k) has a cube that can be reached"); continue }
            let old = ShapeGeometry.half(e.shape(box)!) * 2, far = g.center - g.local[i] * side * old[i] / 2, l = max(hypot(h.x - g.at.x, h.y - g.at.y), 1)
            await rig.drag(h, CGPoint(x: h.x + (h.x - g.at.x) / l * 50, y: h.y + (h.y - g.at.y) / l * 50))
            let new = ShapeGeometry.half(e.shape(box)!) * 2
            check(new[i] > old[i] + 3 && abs(new[(i + 1) % 3] - old[(i + 1) % 3]) < 0.01 && abs(new[(i + 2) % 3] - old[(i + 2) % 3]) < 0.01,
                  "\(Str.extent(i)): pulling a cube changes only that (\(old[i]) to \(new[i]))")
            let stays = rig.gizmo()!.center - g.local[i] * side * new[i] / 2
            check(len(stays - far) < 0.01, "the other side stays where it was (off by \(len(stays - far)) mm)")
            if k == 1 { rig.glow = .face(1); await rig.shoot("03-stretched", folder); rig.glow = nil }
            rig.model.undo()
        }
        for i in 0..<3 {
            if let h = rig.handle(.axis(i)) {
                await rig.drag(h, CGPoint(x: h.x + (i == 2 ? 0 : 50), y: h.y - (i == 2 ? 50 : 0)))
                let d = e.shape(box)!.pos - was
                check(abs(d[i]) > 3 && abs(d[(i + 1) % 3]) < 0.01 && abs(d[(i + 2) % 3]) < 0.01, "arrow \(i) moves it that way only (\(d))")
                rig.model.undo()
            } else { check(false, "arrow \(i) can be reached") }
            if let h = rig.handle(.arc(i)) {
                await rig.drag(h, CGPoint(x: h.x + 30, y: h.y + 40))
                check(abs(e.shape(box)!.rot[i]) > 5, "curved arrow \(i) turns it (\(e.shape(box)!.rot))")
                if i == 2 { rig.glow = .arc(2); await rig.shoot("03-turned", folder); rig.glow = nil }
                rig.model.undo()
            } else { check(false, "curved arrow \(i) can be reached") }
            if let h = rig.handle(.plane(i)) {
                await rig.drag(h, CGPoint(x: h.x + 40, y: h.y + 20), .control)
                let p = e.shape(box)!.pos
                check(len(p - was) > 3 && p == p.rounded(.toNearestOrAwayFromZero), "square \(i) moves it, with Ctrl by whole millimetres (\(p))")
                rig.model.undo()
            } else { check(false, "square \(i) can be reached") }
        }
        if let g = rig.gizmo() {
            let old = ShapeGeometry.half(e.shape(box)!)
            await rig.drag(g.at, CGPoint(x: g.at.x + 40, y: g.at.y - 40))
            let k = ShapeGeometry.half(e.shape(box)!) / old
            check(abs(k.x - exp(0.5)) < 0.01 && abs(k.x - k.y) < 0.01 && abs(k.x - k.z) < 0.01, "the white dot grows all sides (\(k.x) times)")
            rig.model.undo()
        }
        for t in GizmoTool.allCases {
            if t != .select { rig.model.tool = t }
            else {
                await rig.type("q")
                check(e.tool == .select && rig.gizmo() == nil, "Q puts the handles away")
            }
            await rig.shoot("03-tool-\(t.rawValue)", folder)
        }
        await rig.type("a")
        check(e.tool == .all && rig.gizmo() != nil, "A brings them back")

        // one finger on empty space slides the view, a click on it lets go
        let start = rig.model.camera, empty = CGPoint(x: 820, y: 110)
        let held = rig.screen(ShapeGeometry.middle(e.shape(box)!))
        await rig.drag(empty, CGPoint(x: 700, y: 130))
        let slid = rig.screen(ShapeGeometry.middle(e.shape(box)!))
        check(rig.model.camera.yaw == start.yaw && rig.model.camera.pitch == start.pitch && rig.model.camera.distance == start.distance && e.undoStack.isEmpty, "dragging empty space does not turn the view")
        check(abs(slid.x - held.x + 120) < 12 && abs(slid.y - held.y - 20) < 12, "it slides the picture along with the finger (\(slid.x - held.x), \(slid.y - held.y))")
        // two fingers turn it, about the same spot
        let target = rig.model.camera.target
        for _ in 0..<10 { rig.scroll(CGPoint(x: 600, y: 300), 6, 2); await rig.rest(0.01) }
        check(abs(rig.model.camera.yaw - start.yaw) > 0.3 && rig.model.camera.pitch != start.pitch, "two fingers turn the view (\(rig.model.camera.yaw - start.yaw))")
        check(len(rig.model.camera.target - target) < 1e-4 && rig.model.camera.distance == start.distance, "and neither slide nor zoom it")
        // so does the right button of a mouse
        let before = rig.model.camera
        await rig.send(.rightMouseDown, empty)
        for i in 1...10 { await rig.send(.rightMouseDragged, CGPoint(x: empty.x - 6 * CGFloat(i), y: empty.y)) }
        await rig.send(.rightMouseUp, CGPoint(x: empty.x - 60, y: empty.y)); await rig.rest(0.1)
        check(abs(rig.model.camera.yaw - before.yaw) > 0.3 && len(rig.model.camera.target - before.target) < 1e-4, "the right button of a mouse turns it too")
        await rig.click(empty)
        check(e.selection.isEmpty, "a click on nothing deselects")
        await rig.rest(0.4)
        let there = rig.model.camera.target
        await rig.drag(CGPoint(x: 1100, y: 300), CGPoint(x: 1000, y: 300))
        check(len(rig.model.camera.target - there) > 1, "where the inspector was, the view can be held again")
        let far = rig.model.camera
        rig.scroll(CGPoint(x: 600, y: 300), 0, 3, lines: true)
        check(rig.model.camera != far, "the wheel zooms")

        // the right button
        rig.model.frame(); await rig.rest(0.5)
        let names = rig.model.viewport!.menu(at: rig.clay(box)).items.map(\.title)
        check(names.contains(Str.duplicate) && names.contains(Str.delete) && e.selection == [box], "a right click on a shape takes it and offers what can be done (\(names.filter { !$0.isEmpty }.joined(separator: ", ")))")
        check(rig.model.viewport!.menu(at: empty).items.count == 2, "a right click on nothing offers to show or take everything")

        // the words beside the pointer go away with what they were about
        let view = rig.model.viewport!
        func words(_ what: String, _ change: () -> Void) {
            guard let arrow = rig.handle(.axis(2)) else { check(false, "the arrow can be reached"); return }
            rig.hover(arrow)
            let said = view.label
            change()
            check(said != nil && view.label == nil, "\(what) takes the words beside the pointer away (\(said ?? "none"))")
        }
        words("turning the view") { rig.scroll(CGPoint(x: 600, y: 300), 0, 8) }
        words("moving it with the keys") { rig.model.nudge(3, 0) }
        words("other handles") { rig.model.tool = .turn }
        rig.model.tool = .all
        words("deselecting") { e.select([]) }
        rig.model.undo()

        // the fixed sides
        for (key, side) in [("1", V3(0, -1, 0)), ("3", V3(1, 0, 0)), ("7", V3(0, 0, 1))] {
            await rig.type(key); await rig.rest(0.4)
            check(dot3(rig.model.camera.back, side) > 0.99, "and shows it from that side")
        }
        rig.model.look(from: .start); await rig.rest(0.4)
        check(abs(rig.model.camera.yaw - Camera().yaw) < 1e-3 && abs(rig.model.camera.pitch - Camera().pitch) < 1e-3, "and it goes back to how it was at the start")
        let near = rig.model.camera.distance
        for _ in 0..<3 { rig.model.zoom(0.8) }
        await rig.rest(0.4)
        check(abs(rig.model.camera.distance / near - 0.512) < 0.01, "three quick presses zoom three steps (\(rig.model.camera.distance / near))")
    }

    /// The cards around it: sliders, tiles, the inspector, a library model.
    private static func panels(_ rig: Rig, _ folder: String?) async {
        let e = rig.model.editor, ball = e.allShapes[0].id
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
        check((0..<3).allSatisfy { !rig.has(Str.extent($0)) }, "width, depth and height are pulled on the shape, not in the panel")
        let blend = e.shape(ball)!.blend
        await rig.slide(Str.meltThis, from: blend / 30, to: blend / 30 + 0.4)
        check(e.shape(ball)!.blend > blend + 3, "the melt of one shape works (\(blend) to \(e.shape(ball)!.blend))")
        if !rig.locked, let r = rig.find(Str.meltThis) {
            // the panel goes away under the pointer, so nobody ever hears the button come up
            let f = CGFloat(e.shape(ball)!.blend / 30), y = r.midY
            func x(_ f: CGFloat) -> CGFloat { r.minX + 8 + (r.width - 16) * f }
            await rig.drag(CGPoint(x: x(f), y: y), CGPoint(x: x(f - 0.2), y: y), steps: 10, release: false)
            e.select([]); await rig.rest(0.6)
            await rig.send(.leftMouseUp, CGPoint(x: x(f - 0.2), y: y)); await rig.rest(0.2)
            e.select([ball]); await rig.rest(0.6)
            let undos = e.undoStack.count, was = e.shape(ball)!.blend
            await rig.slide(Str.meltThis, from: was / 30, to: was / 30 - 0.3)
            check(abs(e.shape(ball)!.blend - (was - 9)) < 1.1 && e.undoStack.count == undos + 1, "after a slide that was cut off, the next is one step and follows the pointer (\(was) to \(e.shape(ball)!.blend), \(e.undoStack.count - undos) steps)")
        }
        await rig.press(Str.details)
        await rig.shoot("09-inspector", folder)
        await rig.press(Str.details)
        let n = e.allShapes.count
        await rig.press(Str.delete)
        check(e.allShapes.count == n - 1, "the bin deletes")
        rig.model.undo(); await rig.rest(0.5)
        await rig.press(Str.mirror); await rig.rest(0.4)
        check(e.allShapes.count == n + 1 && e.selection.count == 1, "the mirror button makes the other half of a pair")
        await rig.shoot("09-mirrored", folder)
        rig.model.undo()

        // a library model moves as one piece; a double click takes one part
        if let f = Library.folder(), let dog = Library.load(f).first {
            rig.model.newForTest(); await rig.rest(0.2)
            rig.model.insert(dog.placed); await rig.rest(0.8)
            let all = e.selection
            check(e.chosenModel?.name == dog.title, "the panel can call it by its name")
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

    }

    /// The tutorial, done by hand the way it shows.
    private static func tutorial(_ rig: Rig, _ folder: String?) async {
        let m = rig.model, tour = m.tour, e = m.editor
        m.startTour(); await rig.rest(0.5)
        check(tour.step == .welcome, "the tutorial opens with a welcome")
        await rig.shoot("20-tour-welcome", folder)
        // the languages are offered in this card, so it has to follow the choice itself
        let spoken = Str.language
        for l in Language.allCases where l != spoken {
            await rig.press(l.name); await rig.rest(0.3)
            check(Str.language == l && rig.has(Str.tourStart), "\(l.name): the welcome changes at once")
        }
        m.setLanguage(spoken); await rig.rest(0.3)
        await rig.press(Str.tourStart); await rig.rest(0.4)
        check(tour.step == .add, "Start goes to the first step")
        await rig.shoot("21-tour-add", folder)
        await rig.pressTile(.Sphere); await rig.rest(1.6)
        check(tour.step == .move, "adding a ball goes on by itself")
        await rig.shoot("22-tour-move", folder)
        for (step, name) in [(Tour.Step.move, "moving it"), (.melt, "melting"), (.look, "turning the view")] {
            if rig.locked && step == .melt { await rig.slide(Str.melt, from: 0, to: 0.4) } else if tour.step == step, let (a, b) = tour.path(m.viewport!.bounds.size) {
                if step != .look { await rig.drag(a, b) } else { for _ in 0..<20 { rig.scroll(a, Int32((b.x - a.x) / 20), 0); await rig.rest(0.01) } }
            } else { check(false, "the tutorial shows \(name)") }
            await rig.rest(0.2)
            // the praise lasts a second, and a slow pull may use that up
            check(tour.praised || tour.step?.rawValue == step.rawValue + 1, "\(name) as shown is praised")
            await rig.rest(1.4)
            check(tour.step?.rawValue == step.rawValue + 1, "\(name) goes on by itself")
            // the middle of the movement it shows
            if folder != nil { await rig.rest((4.3 - Date().timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.8)).truncatingRemainder(dividingBy: 2.8)) }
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
            check(rig.find(Str.melt) != nil && rig.find(Str.kind(.Sphere)) != nil && rig.find(Str.meltThis) != nil, "\(l.name): the names change at once")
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
        // its card covers no handle, whatever the language
        let top = rig.gizmo().map { g in (g.ends.compactMap { $0?.y } + g.arcs.flatMap { $0.map(\.y) }).min() ?? 0 } ?? 0
        check(top > TourView.bottom(900) - 4, "the handles are below the tutorial's card (\(top))")
        for l in Language.allCases {
            m.setLanguage(l); await rig.rest(0.3)
            if let r = rig.find(Str.tourNext) { check(r.maxY + 16 <= TourView.bottom(900), "\(l.name): the card ends above them (\(r.maxY + 16))") }
        }
        m.setLanguage(before); await rig.rest(0.3)
        // the bar and the buttons beside it
        if let melt = rig.find(Str.melt), let out = rig.find(Str.zoomOut) { check(melt.maxX + 60 < out.minX, "the melt bar leaves room for the buttons (\(melt.maxX), \(out.minX))") }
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
            Rig.hide(w)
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
            Rig.hide(w)
            await rig.rest(1.5)
            if let folder, let frame = whole.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                frame.cacheDisplay(in: frame.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("60-window-\(Int(size.width)).png"))
            }
            w.orderOut(nil)
        }
    }
}
#endif
