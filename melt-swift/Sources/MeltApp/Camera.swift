// Orbit camera with Z up. Screen points are measured from the top left of the view.
import Foundation
import CoreGraphics
import MeltCore
import simd

struct Ray { var origin: V3, dir: V3 }

struct Camera: Equatable {
    var target = V3(0, 0, 15)
    var yaw: Float = 0.6
    var pitch: Float = 0.45
    var distance: Float = 190
    static let fov: Float = 0.61
    /// Short of straight up or down, so the view can never flip over a pole.
    static let maxPitch: Float = 1.53

    /// The views to jump to. `start` also shows everything again.
    enum Side: Int, CaseIterable {
        case start, front, back, right, left, top
        /// Yaw and pitch. From the top the picture keeps the way it was turned.
        func angles(_ yaw: Float) -> (Float, Float) {
            switch self {
            case .start: return (Camera().yaw, Camera().pitch)
            case .front: return (0, 0)
            case .back: return (.pi, 0)
            case .right: return (.pi / 2, 0)
            case .left: return (-.pi / 2, 0)
            case .top: return ((yaw / (.pi / 2)).rounded() * .pi / 2, Camera.maxPitch)
            }
        }
    }

    var back: V3 { V3(cos(pitch) * sin(yaw), -cos(pitch) * cos(yaw), sin(pitch)) }
    var eye: V3 { target + back * distance }
    var forward: V3 { -back }
    var right: V3 { V3(cos(yaw), sin(yaw), 0) }
    var up: V3 { cross3(right, forward) }

    mutating func orbit(dx: Float, dy: Float) {
        yaw -= dx * 0.008
        pitch = min(max(pitch + dy * 0.008, -Camera.maxPitch), Camera.maxPitch)
    }
    /// World millimetres covered by one screen point at the depth of `p`.
    func unitsPerPoint(at p: V3, size: CGSize) -> Float {
        max(dot3(p - eye, forward), 1) * 2 * tan(Camera.fov / 2) / Float(max(size.height, 1))
    }
    mutating func pan(dx: Float, dy: Float, size: CGSize) {
        let k = unitsPerPoint(at: target, size: size)
        target += right * (-dx * k) + up * (dy * k)
    }
    /// Zoom by `factor` (< 1 is closer) keeping the spot under `point` still.
    mutating func zoom(_ factor: Float, toward point: CGPoint?, size: CGSize) {
        let new = min(max(distance * factor, 8), 4000)
        let f = new / distance
        if let point {
            let r = ray(point, size: size)
            let t = dot3(target - r.origin, forward) / max(dot3(r.dir, forward), 1e-3)
            let p = r.origin + r.dir * t
            target = p + (target - p) * f
        }
        distance = new
    }
    func ray(_ point: CGPoint, size: CGSize) -> Ray {
        let th = tan(Camera.fov / 2), aspect = Float(size.width / max(size.height, 1))
        let nx = (Float(point.x / max(size.width, 1)) * 2 - 1) * th * aspect
        let ny = (1 - Float(point.y / max(size.height, 1)) * 2) * th
        return Ray(origin: eye, dir: norm(forward + right * nx + up * ny))
    }
    func project(_ p: V3, size: CGSize) -> CGPoint? {
        let v = p - eye
        let z = dot3(v, forward)
        if z < 0.5 { return nil }
        let th = tan(Camera.fov / 2), aspect = Float(size.width / max(size.height, 1))
        let x = dot3(v, right) / (z * th * aspect), y = dot3(v, up) / (z * th)
        return CGPoint(x: CGFloat(x + 1) * 0.5 * size.width, y: CGFloat(1 - y) * 0.5 * size.height)
    }
    /// The camera moved so that these points just fill the picture, `margin` of it left free on each side.
    func fitted(to points: [V3], size: CGSize, margin: CGFloat) -> Camera {
        var c = self
        for _ in 0..<4 {
            var r = CGRect.null
            for p in points { if let q = c.project(p, size: size) { r = r.union(CGRect(x: q.x, y: q.y, width: 0.01, height: 0.01)) } }
            if r.isNull { return c }
            c.pan(dx: Float(size.width / 2 - r.midX), dy: Float(size.height / 2 - r.midY), size: size)
            c.distance *= Float(max(r.width / size.width, r.height / size.height) / (1 - 2 * margin))
        }
        return c
    }

    /// The camera moved (not turned) so that the box fills the view comfortably.
    /// `free` is the part of the view that no panel covers.
    func framing(_ box: Box3, size: CGSize, free: CGRect) -> Camera {
        var c = framing(box, size: CGSize(width: free.width, height: free.height))
        c.distance *= Float(size.height / max(free.height, 1))
        c.pan(dx: Float(free.midX - size.width / 2), dy: Float(free.midY - size.height / 2), size: size)
        return c
    }
    func framing(_ box: Box3, size: CGSize) -> Camera {
        var c = self
        if box.isEmpty { c.target = V3(0, 0, 15); c.distance = 190; return c }
        c.target = box.center
        let radius = max(len(box.size) * 0.5, 8)
        let aspect = Float(size.width / max(size.height, 1))
        c.distance = radius / sin(Camera.fov / 2 * min(aspect, 1)) * 1.15
        return c
    }
}

func intersect(_ r: Ray, planeThrough p: V3, normal n: V3) -> V3? {
    let d = dot3(r.dir, n)
    if abs(d) < 0.05 { return nil }
    let t = dot3(p - r.origin, n) / d
    return t > 0 ? r.origin + r.dir * t : nil
}
