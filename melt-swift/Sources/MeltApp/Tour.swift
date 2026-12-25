// The tutorial: five things to do with one's own hands. A second pointer shows each movement until it is done.
import SwiftUI
import MeltCore
import simd

final class Tour: ObservableObject {
    enum Step: Int, CaseIterable { case welcome, add, move, melt, look, save }
    /// Places in the window that a step points at.
    enum Spot { case tile, melt, card }
    private struct Mark { var shapes = 0, amount: Float = 0, yaw: Float = 0; var spots: [UUID: V3] = [:] }

    @Published private(set) var step: Step?
    /// The step was just done: praise first, then go on.
    @Published private(set) var praised = false
    private weak var model: AppModel?
    private var mark = Mark()
    private var views: [Spot: [WeakView]] = [:]
    private struct WeakView { weak var view: PlatformView? }

    var running: Bool { step != nil }
    static let practiced = "tourDone"

    func begin(_ m: AppModel, at first: Step = .welcome) { model = m; praised = false; go(first) }
    func end() { step = nil; praised = false }

    func go(_ s: Step) {
        guard let model else { return }
        praised = false
        let e = model.editor
        // a step skipped by hand still leaves the scene the next one needs
        if s.rawValue >= Step.move.rawValue && e.allShapes.count < 2 { model.add(.Sphere) }
        if s == .melt, let box = e.allShapes.first, let ball = e.allShapes.last, len(ball.pos - box.pos) > 34 {
            // too far apart to melt: bring it back
            let way = V3(ball.pos.x - box.pos.x, ball.pos.y - box.pos.y, 0)
            let at = box.pos + norm(len(way) > 1 ? way : V3(-1, 0, 0)) * 28
            e.update([ball.id]) { $0.pos = V3(at.x.rounded(), at.y.rounded(), $0.pos.z) }
        }
        // nothing chosen: its panel would sit under the card that points at Export
        if s == .save { e.select([]) }
        mark = Mark(shapes: e.allShapes.count, amount: e.scene.melt.amount, yaw: model.camera.yaw,
                    spots: Dictionary(uniqueKeysWithValues: e.allShapes.map { ($0.id, $0.pos) }))
        step = s
        model.viewport?.forgetPointer()
    }
    func next() { if let s = step, let n = Step(rawValue: s.rawValue + 1) { go(n) } }
    func back() { if let s = step, s.rawValue > 1, let n = Step(rawValue: s.rawValue - 1) { go(n) } }

    /// Called after every change of the scene or the view.
    func look() {
        guard let step, !praised, let model else { return }
        let e = model.editor
        let done: Bool
        switch step {
        case .welcome, .save: done = false
        case .add: done = e.allShapes.count > mark.shapes && !e.inGesture
        case .move: done = !e.inGesture && e.allShapes.contains { s in mark.spots[s.id].map { len($0 - s.pos) > 4 } ?? false }
        case .melt: done = !e.inGesture && abs(e.scene.melt.amount - mark.amount) > 0.25
        case .look: done = abs(model.camera.yaw - mark.yaw) > 0.4
        }
        if !done { return }
        // this may be called while views are being updated
        DispatchQueue.main.async { [weak self] in
            guard let self, self.step == step, !self.praised else { return }
            self.praised = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                if let self, self.step == step, self.praised { self.next() }
            }
        }
    }

    // MARK: where things are

    /// Another layout of the window brings another view for the same spot; the one that is on screen counts.
    func place(_ spot: Spot, _ view: PlatformView) {
        views[spot] = (views[spot] ?? []).filter { $0.view != nil && $0.view !== view } + [WeakView(view: view)]
    }
    /// In points from the top left of the 3D view, which fills the window.
    func frame(_ spot: Spot) -> CGRect? {
        guard let all = model?.viewport, let v = views[spot]?.last(where: { $0.view?.window != nil })?.view else { return nil }
        let r = v.convert(v.bounds, to: all)
        #if os(macOS)
        return CGRect(x: r.minX, y: all.bounds.height - r.maxY, width: r.width, height: r.height)
        #else
        return r
        #endif
    }
    /// The way the pointer has to go in this step.
    func path(_ size: CGSize) -> (from: CGPoint, to: CGPoint)? {
        guard let model, let step else { return nil }
        let e = model.editor
        switch step {
        case .welcome, .save: return nil
        case .add: return frame(.tile).map { r in let c = CGPoint(x: r.midX, y: r.midY - 4); return (c, c) }
        case .melt:
            guard let r = frame(.melt) else { return nil }
            let knob = pt(30), x = r.minX + knob / 2 + (r.width - knob) * CGFloat(min(e.scene.melt.amount / 3, 1))
            return (CGPoint(x: x, y: r.midY), CGPoint(x: min(x + r.width * 0.45, r.maxX - knob / 2), y: r.midY))
        case .move:
            guard let ball = e.allShapes.last, let box = e.allShapes.first else { return nil }
            let way = box.pos - ball.pos, i = abs(way.x) >= abs(way.y) ? 0 : 1, cam = model.camera
            // the arrow that leads to the box, where nothing else is in front of it
            if e.selection == [ball.id], let g = Gizmo(editor: e, camera: cam, size: size) {
                for k in stride(from: Float(0.95), to: 0.2, by: -0.05) {
                    let p = g.center + g.axes[i] * (g.length * k)
                    if let a = cam.project(p, size: size), g.hit(a) == .axis(i), let b = cam.project(p + Gizmo.axis(i) * (way[i] * 0.45), size: size) { return (a, b) }
                }
            }
            guard let a = cam.project(ball.pos, size: size), let b = cam.project(ball.pos + way * V3(0.45, 0.45, 0), size: size) else { return nil }
            return (a, b)
        case .look where Device.touch:
            guard let r = model.viewport?.practiceRoom else { return nil }
            return (CGPoint(x: r.midX + min(r.width * 0.36, 150), y: r.maxY - 34), CGPoint(x: r.midX - min(r.width * 0.36, 150), y: r.maxY - 48))
        case .look: return (CGPoint(x: size.width * 0.72, y: size.height * 0.36), CGPoint(x: size.width * 0.52, y: size.height * 0.33))
        }
    }
}

/// Tells the tutorial where a control is.
struct TourSpot: PlatformViewRepresentable {
    let tour: Tour
    let spot: Tour.Spot
    private func make() -> PlatformView { let v = PlatformView(); tour.place(spot, v); return v }
    #if os(macOS)
    func makeNSView(context: Context) -> NSView { make() }
    func updateNSView(_ v: NSView, context: Context) { tour.place(spot, v) }
    #else
    func makeUIView(context: Context) -> UIView { make() }
    func updateUIView(_ v: UIView, context: Context) { tour.place(spot, v) }
    #endif
}

struct TourView: View {
    let model: AppModel
    @ObservedObject var tour: Tour
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        GeometryReader { geo in
            if let step = tour.step {
                ZStack(alignment: .topLeading) {
                    shade(step, geo.size)
                    if step == .welcome {
                        TourWelcome(model: model, tour: tour).frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        if !tour.praised { ghost(geo.size) }
                        let (side, off, width) = place(step, geo.size)
                        card(step, width).padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side).offset(off)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.28), value: tour.step)
    }

    /// How far down the card at the top reaches.
    static func bottom(_ width: CGFloat) -> CGFloat { !Device.touch ? 244 : Layout.room(width) == .narrow ? 360 : 300 }
    /// Beside what the step is about, never on top of it, and how wide it may get there.
    private func place(_ s: Tour.Step, _ size: CGSize) -> (Alignment, CGSize, CGFloat) {
        // below the buttons at the top
        let top = max(model.viewport?.safeAreaInsets.top ?? 0, 52), room = Layout.room(size.width), full = pt(344)
        switch s {
        case .add where room != .compact:
            return (.topLeading, CGSize(width: (room == .wide ? Layout.side : Layout.strip) + Layout.margin + 6, height: (tour.frame(.tile)?.minY ?? 100) - 20), full)
        case .save where room != .compact: return (.topTrailing, CGSize(width: 0, height: top), full)
        case _ where room == .narrow:
            // between the shapes and the panel of the selection, whose buttons it would cover
            let left = Layout.strip + Layout.margin
            return (.topLeading, CGSize(width: left - 4, height: top), min(full, size.width - Layout.inspector - Layout.margin - left - 24))
        default: return (.top, CGSize(width: 0, height: top), full)
        }
    }

    private func hole(_ s: Tour.Step) -> CGRect? {
        switch s {
        case .add: return tour.frame(.tile)?.insetBy(dx: -3, dy: -3)
        case .melt: return tour.frame(.melt)?.insetBy(dx: -10, dy: -2)
        default: return nil
        }
    }
    @ViewBuilder
    private func shade(_ s: Tour.Step, _ size: CGSize) -> some View {
        if s == .welcome {
            Color.black.opacity(0.30).contentShape(Rectangle()).onTapGesture {}
        } else if let r = hole(s), !tour.praised {
            Path { p in
                p.addRect(CGRect(origin: .zero, size: size))
                p.addRoundedRect(in: r, cornerSize: CGSize(width: 14, height: 14), style: .continuous)
            }
            .fill(Color(.sRGB, red: 0.10, green: 0.09, blue: 0.16, opacity: 0.30), style: FillStyle(eoFill: true))
            .overlay(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.heat, lineWidth: 2.5)
                    .frame(width: r.width, height: r.height).offset(x: r.minX, y: r.minY)
            }
            .allowsHitTesting(false)
        }
    }

    /// The pointer that shows the movement, again and again.
    private func ghost(_ size: CGSize) -> some View {
        TimelineView(.animation(paused: still)) { time in
            let t = still ? 0.75 : time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.8)
            if let (a, b) = tour.path(size) {
                let click = a == b, fingers = tour.step == .look
                let ease = { (x: Double) in let c = min(max(x, 0), 1); return c * c * (3 - 2 * c) }
                let way = click ? 0 : ease((t - 0.85) / 1.05)
                let start = CGPoint(x: a.x + 46, y: a.y + 40)
                let come = ease(t / 0.6)
                let p = t < 0.6 ? CGPoint(x: start.x + (a.x - start.x) * come, y: start.y + (a.y - start.y) * come)
                    : CGPoint(x: a.x + (b.x - a.x) * way, y: a.y + (b.y - a.y) * way)
                let down = t > 0.65 && t < (click ? 0.95 : 2.05)
                let seen = min(t / 0.3, max(0, (2.6 - t) / 0.3), 1)
                ZStack(alignment: .topLeading) {
                    if !click && way > 0.01 {
                        Path { $0.move(to: a); $0.addLine(to: p) }.stroke(Theme.heat.opacity(0.55), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    }
                    // two fingertips on the trackpad, or the one place that is pressed
                    ForEach(fingers ? [CGPoint(x: -19, y: 5), CGPoint(x: 19, y: -5)] : [.zero], id: \.x) { off in
                        Circle().fill(Theme.heat.opacity(down ? 0.30 : 0)).overlay(Circle().strokeBorder(Theme.heat.opacity(down ? 0.9 : 0), lineWidth: 2))
                            .frame(width: 34, height: 34).scaleEffect(down ? 1 : 0.4).position(x: p.x + off.x, y: p.y + off.y)
                            .animation(.easeOut(duration: 0.16), value: down)
                    }
                    #if os(macOS)
                    // scrolling leaves the pointer where it is
                    if !fingers { Image(nsImage: NSCursor.arrow.image).resizable().aspectRatio(contentMode: .fit).frame(height: 38)
                        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                        .scaleEffect(down ? 0.88 : 1, anchor: .topLeading)
                        .offset(x: p.x - 8, y: p.y - 6) }
                    #else
                    // a hand, its fingertip on the spot
                    if !fingers { Image(systemName: "hand.point.up.left.fill").font(.system(size: 40)).foregroundStyle(.white)
                        .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
                        .scaleEffect(down ? 0.88 : 1, anchor: .topLeading)
                        .offset(x: p.x - 6, y: p.y - 2) }
                    #endif
                }
                .opacity(seen)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func words(_ s: Tour.Step) -> (String, String) {
        switch s {
        case .welcome: return (Str.tourWelcome, Str.tourWelcomeText)
        case .add: return (Str.tourAdd, Str.tourAddText)
        case .move: return (Str.tourMove, Str.tourMoveText)
        case .melt: return (Str.tourMelt, Str.tourMeltText)
        case .look: return (Str.tourLook, Str.tourLookText)
        case .save: return (Str.tourSave, Str.tourSaveText)
        }
    }

    private func card(_ s: Tour.Step, _ width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                ForEach(1..<Tour.Step.allCases.count, id: \.self) { i in
                    Capsule().fill(i <= s.rawValue ? AnyShapeStyle(Theme.melt) : AnyShapeStyle(Theme.track)).frame(width: i == s.rawValue ? 22 : 8, height: 6)
                }
                Spacer()
                IconButton(symbol: "xmark", title: Str.tourEnd) { model.endTour() }
            }
            HStack(spacing: 8) {
                if tour.praised { Image(systemName: "checkmark.circle.fill").font(.system(size: 20)).foregroundStyle(Color(.sRGB, red: 0.20, green: 0.68, blue: 0.38)).transition(.scale) }
                Text(tour.praised ? Str.tourDone : words(s).0).font(Theme.title(18)).foregroundStyle(Theme.ink)
            }
            Text(words(s).1).font(Theme.text(13.5)).foregroundStyle(Theme.soft).lineSpacing(3).fixedSize(horizontal: false, vertical: true).opacity(tour.praised ? 0.4 : 1)
            HStack(spacing: 8) {
                if s == .save {
                    PlainPill(title: model.tourHidesWork ? Str.tourMine : Str.tourKeep, strong: true) { model.endTour() }
                    if !model.tourHidesWork { PlainPill(title: Str.tourLibrary) { model.endTour(); model.showLibrary = true } }
                } else {
                    if s.rawValue > 1 { PlainPill(title: Str.tourBack) { tour.back() } }
                    Spacer()
                    PlainPill(title: Str.tourNext) { tour.next() }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: width)
        .background(TourSpot(tour: tour, spot: .card))
        .card(22)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: tour.praised)
    }
}

struct PlainPill: View {
    let title: String
    var strong = false
    let action: () -> Void
    @State private var over = false
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.text(13)).foregroundStyle(strong ? Theme.onInk : Theme.ink)
                .padding(.horizontal, 15).frame(height: Device.touch ? 44 : 32)
                .background(strong ? Theme.ink.opacity(over ? 0.85 : 1) : over ? Theme.track : Theme.well, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
    }
}

private struct TourWelcome: View {
    let model: AppModel
    // its words change when a language is chosen in it
    @ObservedObject var tour: Tour
    var body: some View {
        VStack(spacing: 16) {
            WelcomePicture().frame(width: 230, height: 150)
            Text(Str.tourWelcome).font(Theme.title(23)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            Text(Str.tourWelcomeText).font(Theme.text(14)).foregroundStyle(Theme.soft).multilineTextAlignment(.center).lineSpacing(4).frame(maxWidth: pt(380))
                .fixedSize(horizontal: false, vertical: true)
            // the first thing somebody may need, so it is here and not in a menu
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
                ForEach(Language.allCases) { l in
                    let on = Str.language == l
                    Button { model.setLanguage(l) } label: {
                        Text(l.name).font(.system(size: Theme.letters(12.5), weight: .medium, design: .rounded)).foregroundStyle(on ? Theme.ink : Theme.soft).frame(maxWidth: .infinity).frame(height: Device.touch ? 42 : 28)
                    }
                    .buttonStyle(SoftButton(radius: 9, on: on))
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .frame(maxWidth: pt(400))
            HStack(spacing: 10) {
                PlainPill(title: Str.tourSkip) { model.endTour() }
                PlainPill(title: Str.tourStart, strong: true) { tour.next() }.keyboardShortcut(.defaultAction)
            }
            .padding(.top, 2)
        }
        .padding(30)
        .card(30)
        .padding(.horizontal, Layout.margin)
    }
}

/// Two balls, melted, as on the icon.
private struct WelcomePicture: View {
    @ObservedObject private var art = ShapeArt.shared
    var body: some View {
        if let i = art.hero() { Image(platform: i).resizable().interpolation(.high).aspectRatio(contentMode: .fit) } else { Color.clear }
    }
}
