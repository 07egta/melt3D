// The look of the app: ink on soft white, and heat (amber to red) for everything that melts.
import SwiftUI

enum Theme {
    private static func pair(_ light: (Double, Double, Double, Double), _ dark: (Double, Double, Double, Double)) -> Color {
        Color(light: light, dark: dark)
    }
    static let ink = pair((0.12, 0.11, 0.16, 1), (0.95, 0.94, 0.97, 1))
    static let soft = pair((0.40, 0.39, 0.47, 1), (0.68, 0.67, 0.74, 1))
    static let panel = pair((1, 1, 1, 0.80), (0.13, 0.12, 0.16, 0.80))
    static let sheet = pair((0.965, 0.968, 0.98, 1), (0.11, 0.105, 0.14, 1))
    static let well = pair((0.12, 0.11, 0.16, 0.06), (1, 1, 1, 0.08))
    static let hover = pair((0.12, 0.11, 0.16, 0.07), (1, 1, 1, 0.11))
    static let edge = pair((1, 1, 1, 0.9), (1, 1, 1, 0.12))
    static let track = pair((0.12, 0.11, 0.16, 0.13), (1, 1, 1, 0.18))
    /// What is on (a chosen style, "Add" or "Cut"): ink with the paper colour on it.
    static let onInk = pair((1, 1, 1, 1), (0.10, 0.09, 0.13, 1))
    static let heat = Color(.sRGB, red: 0.97, green: 0.34, blue: 0.18)
    static let picked = heat.opacity(0.14)
    static let melt = LinearGradient(colors: [Color(.sRGB, red: 1.0, green: 0.76, blue: 0.22), Color(.sRGB, red: 1.0, green: 0.50, blue: 0.20), Color(.sRGB, red: 0.95, green: 0.24, blue: 0.24)],
                                     startPoint: .leading, endPoint: .trailing)

    static func symbol(_ size: CGFloat, _ weight: Font.Weight) -> Font { .system(size: letters(size), weight: weight) }
    /// An iPad is held further away than a Mac's window is looked at.
    static func letters(_ size: CGFloat) -> CGFloat { Device.touch ? size * 1.2 : size }

    static func text(_ size: CGFloat = 12.5) -> Font {
        Str.japanese ? .custom("HiraMaruProN-W4", fixedSize: letters(size)) : .system(size: letters(size), weight: .medium, design: .rounded)
    }
    static func title(_ size: CGFloat = 14) -> Font {
        Str.japanese ? .custom("HiraMaruProN-W4", fixedSize: letters(size)) : .system(size: letters(size), weight: .semibold, design: .rounded)
    }
    static func digits(_ size: CGFloat = 12.5) -> Font { .system(size: letters(size), weight: .medium, design: .rounded).monospacedDigit() }
}

/// Content that is as tall as it needs to be, and scrolls when there is less room. It fades out where it goes on.
struct FitScroll<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 10
    @State private var room: CGFloat = 0
    @State private var goesOn = false
    var body: some View {
        ScrollView {
            content().background(GeometryReader { g in
                Color.clear.onAppear { height = g.size.height }
                    .onChange(of: g.size.height) { _, h in height = h }
                    // only this answer is kept, or scrolling would redraw the panel at every step
                    .onChange(of: room > 0 && g.frame(in: .named("fit")).maxY > room + 3, initial: true) { _, more in goesOn = more }
            })
        }
        .coordinateSpace(.named("fit"))
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: height)
        .background(GeometryReader { g in
            Color.clear.onAppear { room = g.size.height }.onChange(of: g.size.height) { _, h in room = h }
        })
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: goesOn ? 30 : 0)
            }
        }
    }
}

extension View {
    /// A floating card over the 3D view.
    func card(_ radius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Theme.panel, in: shape)
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(Theme.edge, lineWidth: 1))
            .clipShape(shape)
            .shadow(color: Color(.sRGB, red: 0.13, green: 0.11, blue: 0.25, opacity: 0.16), radius: 22, y: 9)
            .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
    }
}

/// A plain area that lights up under the pointer and gives when pressed.
struct SoftButton: ButtonStyle {
    var radius: CGFloat = 12
    var on = false
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let radius: CGFloat
        let on: Bool
        @State private var over = false
        var body: some View {
            configuration.label
                .background(on ? Theme.picked : over ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .contentShape(Rectangle())
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
                .onHover { over = $0 }
        }
    }
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, radius: radius, on: on) }
}

struct IconButton: View {
    let symbol: String
    let title: String
    var on = false
    let action: () -> Void
    /// The size of a fingertip, or of what a pointer needs.
    static let size = Device.touch ? CGSize(width: 44, height: 42) : CGSize(width: 28, height: 26)
    static func face(_ symbol: String, _ color: Color = Theme.soft) -> some View {
        Image(systemName: symbol).font(.system(size: Device.touch ? 17 : 12.5, weight: .medium)).foregroundStyle(color).frame(width: size.width, height: size.height)
    }
    var body: some View {
        Button(action: action) { IconButton.face(symbol, on ? Theme.ink : Theme.soft) }
        .buttonStyle(SoftButton(radius: Device.touch ? 12 : 8, on: on))
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(title)
        .accessibilityLabel(title)
    }
}

// MARK: sliders

/// Pointer handling shared by both sliders: one press to release is one undo step.
private struct SliderTrack<Content: View>: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let knob: CGFloat
    let title: String
    let editing: (Bool) -> Void
    @ViewBuilder let content: (_ x: CGFloat, _ width: CGFloat, _ active: Bool) -> Content
    @State private var active = false
    /// Where in the knob it was grabbed, so it does not jump.
    @State private var offset: CGFloat = 0
    /// Goes back by itself, also when a list that scrolls takes the finger away.
    @GestureState private var held = false

    private func finish() { if active { active = false; editing(false) } }

    var body: some View {
        GeometryReader { geo in
            let w = max(geo.size.width - knob, 1)
            let f = (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
            let x = knob / 2 + w * f
            content(x, geo.size.width, active)
                .frame(width: geo.size.width, height: geo.size.height)
                .contentShape(Rectangle())
                // a finger that only wants to scroll past must not change anything
                .gesture(DragGesture(minimumDistance: Device.touch ? 6 : 0)
                    .updating($held) { _, on, _ in on = true }
                    .onChanged { g in
                        if !active {
                            if Device.touch && abs(g.translation.height) > abs(g.translation.width) { return }
                            active = true
                            offset = abs(g.startLocation.x - x) <= knob / 2 ? g.startLocation.x - x : 0
                            editing(true)
                            // a press on the knob alone changes nothing
                            if offset != 0 && g.translation == .zero { return }
                        }
                        let t = Double((g.location.x - offset - knob / 2) / w)
                        value = range.lowerBound + min(max(t, 0), 1) * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in finish() })
                .onChange(of: held) { _, on in if !on { finish() } }
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(value.formatted(.number.precision(.fractionLength(0...1))))
        .accessibilityAdjustableAction { way in
            let step = (range.upperBound - range.lowerBound) / 20
            editing(true)
            value = min(max(value + (way == .increment ? step : -step), range.lowerBound), range.upperBound)
            editing(false)
        }
    }
}

struct SlimSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let title: String
    let editing: (Bool) -> Void
    private let knob: CGFloat = Device.touch ? 24 : 16
    var body: some View {
        SliderTrack(value: $value, range: range, knob: knob, title: title, editing: editing) { x, w, active in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track).frame(height: 4)
                Capsule().fill(Theme.ink.opacity(0.78)).frame(width: max(x, 4), height: 4)
                Circle().fill(.white).frame(width: knob, height: knob)
                    .overlay(Circle().strokeBorder(.black.opacity(0.10), lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.22), radius: 2.5, y: 1)
                    .scaleEffect(active ? 1.15 : 1)
                    .offset(x: x - knob / 2)
                    .animation(.easeOut(duration: 0.12), value: active)
            }
        }
        .frame(height: Device.touch ? 36 : 20)
    }
}

/// Liquid filling a tube: the knob and the filling are one body that stretches while it is pulled.
private struct Goo: View, Animatable {
    let x: CGFloat
    var trail: CGFloat
    let knob: CGFloat
    nonisolated var animatableData: CGFloat { get { trail } set { trail = newValue } }
    var body: some View {
        Canvas { ctx, size in
            let y = size.height / 2
            ctx.addFilter(.alphaThreshold(min: 0.5, color: .black))
            ctx.addFilter(.blur(radius: 5))
            ctx.drawLayer { l in
                let tail = min(max(trail, knob / 2), size.width - knob / 2)
                let filled = max(min(x, tail), 10)
                l.fill(Path(roundedRect: CGRect(x: 4, y: y - 6.5, width: filled - 4, height: 13), cornerRadius: 6.5), with: .color(.black))
                // the neck between where the knob is and where the filling still is
                let gap = abs(x - tail), neck = max(13 - gap * 0.10, 5)
                l.fill(Path(roundedRect: CGRect(x: min(x, tail), y: y - neck / 2, width: gap, height: neck), cornerRadius: neck / 2), with: .color(.black))
                let small = max(knob / 2 - gap * 0.06, 6)
                l.fill(Path(ellipseIn: CGRect(x: tail - small, y: y - small, width: small * 2, height: small * 2)), with: .color(.black))
                l.fill(Path(ellipseIn: CGRect(x: x - knob / 2, y: y - knob / 2, width: knob, height: knob)), with: .color(.black))
            }
        }
    }
}

struct MeltSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let title: String
    let editing: (Bool) -> Void
    @State private var trail: CGFloat?
    @SwiftUI.Environment(\.accessibilityReduceMotion) private var still
    private let knob: CGFloat = pt(30)

    var body: some View {
        SliderTrack(value: $value, range: range, knob: knob, title: title, editing: editing) { x, w, active in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track).frame(height: 13).padding(.horizontal, 4)
                Theme.melt.mask { Goo(x: x, trail: still ? x : trail ?? x, knob: knob) }
                Circle().fill(.white).frame(width: 15, height: 15)
                    .shadow(color: .black.opacity(0.15), radius: 1.5, y: 0.5)
                    .scaleEffect(active ? 0.8 : 1)
                    .offset(x: x - 7.5)
                    .animation(.easeOut(duration: 0.15), value: active)
            }
            .onAppear { trail = x }
            .onChange(of: x) { _, new in withAnimation(.spring(response: 0.42, dampingFraction: 0.52)) { trail = new } }
        }
        .frame(height: pt(40))
    }
}

/// A number that can be typed. It only looks like a field while it is one.
struct NumberField: View {
    let value: Binding<Double>
    var width: CGFloat = 46
    @FocusState private var focused: Bool
    @State private var over = false
    var body: some View {
        TextField("", value: value, format: .number.precision(.fractionLength(0...2)).grouping(.never))
            .textFieldStyle(.plain)
            .focused($focused)
            .multilineTextAlignment(.trailing)
            .font(Theme.digits())
            .foregroundStyle(Theme.ink)
            .numberKeys()
            .padding(.horizontal, 6).padding(.vertical, pt(3))
            .frame(width: pt(width))
            .background(focused || over ? Theme.well : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.heat, lineWidth: focused ? 1.5 : 0))
            .onHover { over = $0 }
            .onSubmit { focused = false }
    }
}
