// Shape-local modifiers: Twist (deform.rs), Ripple (ripple.rs) and the face melt (sdf.rs).
import Foundation
import simd

extension Twist {
    var axisIndex: Int { min(max(axis, 0), 2) }
    /// The two other axes, in cyclic order so positive angles are right-handed.
    var transverse: (Int, Int) { axisIndex == 0 ? (1, 2) : (axisIndex == 1 ? (2, 0) : (0, 1)) }

    func unitFraction(_ q: V3, _ half: V3) -> Float {
        let h = fmax2(half[axisIndex], 0.01)
        let along = (q[axisIndex] / (2 * h) + 0.5 - begin) / fmax2(end - begin, 0.02)
        return clampf(along, 0, 1)
    }

    /// Radians of twist at this local point.
    public func angleAt(_ q: V3, _ half: V3) -> Float {
        let t = unitFraction(q, half)
        let smooth = t * t * (3 - 2 * t)
        let factor = lower + (upper - lower) * smooth
        return rustRadians(degrees) * (reverse ? -factor : factor)
    }

    func rotated(_ q: V3, _ half: V3, _ inverse: Bool) -> V3 {
        let theta = angleAt(q, half) * (inverse ? -1 : 1)
        let sn = sinf(theta), cs = cosf(theta)
        let (a, b) = transverse
        var out = q
        out[a] = cs * q[a] - sn * q[b]
        out[b] = sn * q[a] + cs * q[b]
        return out
    }
    public func forward(_ q: V3, _ half: V3) -> V3 { rotated(q, half, false) }
    public func inverse(_ q: V3, _ half: V3) -> V3 { rotated(q, half, true) }

    /// The box that holds every rotation of the original one.
    public func expandedHalf(_ half: V3) -> V3 {
        let (a, b) = transverse
        let radius = hypotf(half[a], half[b])
        var out = half
        out[a] = radius
        out[b] = radius
        return out
    }

    /// A smoothstep's steepest slope is 1.5.
    public func maxRadiansPerMm(_ half: V3) -> Float {
        let h = fmax2(half[axisIndex], 0.01)
        let height = fmax2(2 * h * fmax2(end - begin, 0.02), 0.01)
        return 1.5 * abs(rustRadians(degrees)) * abs(upper - lower) / height
    }

    public func distanceSafety(_ q: V3, _ half: V3) -> Float {
        let (a, b) = transverse
        let maxOriginal = hypotf(half[a], half[b])
        let query = hypotf(q[a], q[b])
        return 1 / (1 + maxRadiansPerMm(half) * fmax2(maxOriginal, query))
    }

    /// Ray step factor near the twisted solid (never baked into the distance).
    public func rayStepSafety(_ half: V3) -> Float {
        let (a, b) = transverse
        let radius = 2 * hypotf(half[a], half[b]) + 8
        return 1 / (1 + maxRadiansPerMm(half) * radius)
    }
}

extension Ripple {
    // a pattern match: `==` on a String-backed enum compares the raw strings
    private var isLinear: Bool { if case .Linear = mode { return true }; return false }
    private var isRandom: Bool { if case .Random = mode { return true }; return false }

    private static func smooth01(_ t: Float) -> Float {
        let t = clampf(t, 0, 1)
        return t * t * (3 - 2 * t)
    }

    /// The rippled distance. Only the zero set is exact; it is divided by the slope bound.
    public func adjust(_ base: Float, _ q: V3, _ half: V3, _ minScale: Float) -> Float {
        if height <= 0 { return base }
        let amplitude = height * minScale
        if abs(base) > amplitude * 2 {
            return base > 0 && !preserveOutline ? base - amplitude : base
        }
        let a0 = rustRadians(direction)
        let sn = sinf(a0), cs = cosf(a0)
        let u = q.x * cs + q.y * sn
        let v = q.y * cs - q.x * sn
        let radius = hypotf(q.x, q.y)
        let k = rustTAU / spacing
        let support = Float(count) * spacing * (isLinear ? 0.5 : 1)
        let distance = isLinear ? abs(u) : radius
        let fadeWidth = fmax2(support * edgeFade, 0.001)
        var envelope = 1 - Self.smooth01((distance - (support - fadeWidth)) / fadeWidth)
        if preserveOutline {
            let hx = fmax2(half.x, 0.01)
            let hy = fmax2(half.y, 0.01)
            let edge = fmax2(abs(q.x) / hx, abs(q.y) / hy)
            envelope *= 1 - Self.smooth01((edge - 0.68) / 0.32)
        }
        var wave: Float
        var weight: Float = 1
        switch mode {
        case .Concentric: wave = sinf(radius * k)
        case .Linear: wave = sinf(u * k)
        case .Random: wave = sinf((0.84 * u + 0.34 * v) * k)
        }
        let along = isLinear ? u : radius
        let random = isRandom
        if detail >= 2 {
            let a = random ? (-0.31 * u + 1.23 * v) * k + 0.8 : along * k * 2 + 0.3
            wave += 0.15 * sinf(a)
            weight += 0.15
        }
        if detail >= 3 {
            let a = random ? (1.37 * u - 0.71 * v) * k + 1.1 : along * k * 3 + 1.1
            wave += 0.07 * sinf(a)
            weight += 0.07
        }
        if detail >= 4 {
            let a = random ? (-1.73 * u - 0.48 * v) * k + 2 : along * k * 4 + 2
            wave += 0.035 * sinf(a)
            weight += 0.035
        }
        let w = wave / weight
        let delta = height * envelope * (preserveOutline ? (1 - w) * 0.5 : -w)
        return (base + delta * minScale) / safety(half)
    }

    /// How much the ripple shortens the distance where it bends the surface (for shells).
    public func shellShortening(_ base: Float, _ half: V3, _ minScale: Float) -> Float {
        if height <= 0 || abs(base) > height * minScale * 2 { return 1 }
        let s = safety(half)
        return s.isFinite && s > 1 ? 1 / s : 1
    }

    /// The wave, fade and edge slopes `adjust` divides by.
    private func safety(_ half: V3) -> Float {
        let k = rustTAU / spacing
        let support = Float(count) * spacing * (isLinear ? 0.5 : 1)
        let fadeWidth = fmax2(support * edgeFade, 0.001)
        let edgeSlope: Float = preserveOutline ? 6 / fmax2(fmin2(half.x, half.y), 0.01) : 0
        return 1 + height * (3 * k + 2 / fadeWidth + edgeSlope)
    }
}

/// A melt that touches one face: the surface swells in soft lumps within `reach` of that face.
public func faceMeltDistance(_ d: Float, _ q: V3, _ ax: Int, _ sg: Float, _ amount: Float, _ reach: Float, _ half: Float) -> Float {
    let t = sg * q[ax] - half
    let k = 1 / reach
    var w = clampf(1 - abs(t) * k, 0, 1)
    if w <= 0 { return d }
    w = w * w * (3 - 2 * w)
    let u = q[(ax + 1) % 3], v = q[(ax + 2) % 3]
    // the literal matches the shader; TAU would change the field
    let f = 6.2832 / (reach * 1.6)
    let wave = 0.5 + 0.5 * sinf(u * f + sinf(v * f * 1.3)) * cosf(v * f * 0.8 + cosf(u * f * 0.6))
    let slope = abs(amount) * (1.6 * k + 1.32 * f)
    return (d - amount * w * wave) / (1 + slope * slope).squareRoot()
}
