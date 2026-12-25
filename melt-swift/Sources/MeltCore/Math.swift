// Small vector maths shared by the whole core. Everything is Float (f32), like the Rust original,
// so results can be compared number by number. Millimetres, Z up, angles in degrees.
import Foundation
import simd

public typealias V2 = SIMD2<Float>
public typealias V3 = SIMD3<Float>
public typealias V4 = SIMD4<Float>

@inlinable public func len(_ a: V3) -> Float { (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot() }
@inlinable public func dot3(_ a: V3, _ b: V3) -> Float { a.x * b.x + a.y * b.y + a.z * b.z }
@inlinable public func cross3(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
/// The unit vector of `a`; straight up when it has no length.
@inlinable public func norm(_ a: V3) -> V3 {
    let l = len(a)
    return l > 1e-12 ? a * (1 / l) : V3(0, 0, 1)
}

/// Rust's `f32::min` / `f32::max`: a NaN operand is ignored.
@inlinable public func fmin2(_ a: Float, _ b: Float) -> Float { Float.minimum(a, b) }
@inlinable public func fmax2(_ a: Float, _ b: Float) -> Float { Float.maximum(a, b) }
/// Rust's `f32::clamp`: a NaN value stays NaN.
@inlinable public func clampf(_ v: Float, _ lo: Float, _ hi: Float) -> Float { v < lo ? lo : (v > hi ? hi : v) }
/// `v.max(lo).min(hi)`: a NaN value becomes `lo`.
@inlinable public func maxmin(_ v: Float, _ lo: Float, _ hi: Float) -> Float { fmin2(fmax2(v, lo), hi) }
/// Rust's `f32::signum`: 1 for +0, -1 for -0.
@inlinable public func signum(_ v: Float) -> Float { v.isNaN ? v : (v.sign == .minus ? -1 : 1) }
/// Pi rounded to the nearest Float, as in Rust. (`Float.pi` is rounded down, one step lower.)
public let pi32: Float = 3.14159274
@inlinable public func radians(_ deg: Float) -> Float { deg * (pi32 / 180) }
@inlinable public func degrees(_ rad: Float) -> Float { rad * (180 / pi32) }

/// Three rows of a 3x3 matrix.
public struct Mat3: Equatable, Sendable {
    public var r0: V3, r1: V3, r2: V3
    @inlinable public init(_ r0: V3, _ r1: V3, _ r2: V3) { self.r0 = r0; self.r1 = r1; self.r2 = r2 }
    public static let identity = Mat3(V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1))
    @inlinable public subscript(i: Int) -> V3 {
        get { i == 0 ? r0 : (i == 1 ? r1 : r2) }
        set { if i == 0 { r0 = newValue } else if i == 1 { r1 = newValue } else { r2 = newValue } }
    }
    @inlinable public var transposed: Mat3 {
        Mat3(V3(r0.x, r1.x, r2.x), V3(r0.y, r1.y, r2.y), V3(r0.z, r1.z, r2.z))
    }
    @inlinable public static func * (a: Mat3, v: V3) -> V3 { V3(dot3(a.r0, v), dot3(a.r1, v), dot3(a.r2, v)) }
    public static func * (a: Mat3, b: Mat3) -> Mat3 {
        let t = b.transposed
        func row(_ r: V3) -> V3 { V3(dot3(r, t.r0), dot3(r, t.r1), dot3(r, t.r2)) }
        return Mat3(row(a.r0), row(a.r1), row(a.r2))
    }
}

/// Rotation matrix rows for Euler angles (degrees) applied X, then Y, then Z.
public func rotation(_ rot: V3) -> Mat3 {
    let (sx, cx) = (sinf(radians(rot.x)), cosf(radians(rot.x)))
    let (sy, cy) = (sinf(radians(rot.y)), cosf(radians(rot.y)))
    let (sz, cz) = (sinf(radians(rot.z)), cosf(radians(rot.z)))
    return Mat3(
        V3(cz * cy, cz * sy * sx - sz * cx, cz * sy * cx + sz * sx),
        V3(sz * cy, sz * sy * sx + cz * cx, sz * sy * cx - cz * sx),
        V3(-sy, cy * sx, cy * cx))
}
