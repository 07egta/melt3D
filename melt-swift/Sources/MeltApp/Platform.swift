// The few things that the Mac and the iPad name differently. Everything else is written once.
import SwiftUI
import MeltCore
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
typealias PlatformView = NSView
typealias PlatformWindow = NSWindow
typealias PlatformViewRepresentable = NSViewRepresentable
#else
import UIKit
typealias PlatformImage = UIImage
typealias PlatformView = UIView
typealias PlatformWindow = UIWindow
typealias PlatformViewRepresentable = UIViewRepresentable
#endif

enum Device {
    /// Worked with fingers, so everything that is pressed has to be bigger, and nothing can be shown "under the pointer".
    #if os(macOS)
    static let touch = false
    #else
    static let touch = true
    #endif
}
/// A measure drawn up for a pointer, in the size that suits the device.
func pt(_ x: CGFloat) -> CGFloat { Device.touch ? (x * 1.2).rounded() : x }

extension Image {
    init(platform i: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: i)
        #else
        self.init(uiImage: i)
        #endif
    }
}
func platformImage(_ cg: CGImage, points: CGSize) -> PlatformImage {
    #if os(macOS)
    return NSImage(cgImage: cg, size: points)
    #else
    return UIImage(cgImage: cg, scale: CGFloat(cg.width) / max(points.width, 1), orientation: .up)
    #endif
}

extension Color {
    /// One colour for day and one for night.
    init(light: (Double, Double, Double, Double), dark: (Double, Double, Double, Double)) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { look in
            let c = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #else
        self.init(uiColor: UIColor { look in
            let c = look.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
        #endif
    }
    var rgb: V3? {
        #if os(macOS)
        guard let n = NSColor(self).usingColorSpace(.sRGB) else { return nil }
        return V3(Float(n.redComponent), Float(n.greenComponent), Float(n.blueComponent))
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        guard UIColor(self).getRed(&r, green: &g, blue: &b, alpha: nil) else { return nil }
        // a colour from outside sRGB would leave the range that a file accepts
        return V3(Float(min(max(r, 0), 1)), Float(min(max(g, 0), 1)), Float(min(max(b, 0), 1)))
        #endif
    }
}

extension View {
    /// Esc, where there is a key for it.
    @ViewBuilder func onEscape(_ go: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: go)
        #else
        onKeyPress(.escape) { go(); return .handled }
        #endif
    }
    /// Numbers with a sign and a point.
    @ViewBuilder func numberKeys() -> some View {
        #if os(macOS)
        self
        #else
        keyboardType(.numbersAndPunctuation).autocorrectionDisabled()
        #endif
    }
}
