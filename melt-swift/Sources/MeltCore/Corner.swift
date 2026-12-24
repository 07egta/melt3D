// Chamfers, the other way `Shape.round` treats an edge: the corner is cut off with a flat plane.
// Port of corner.rs. Every function is a max / min of 1-Lipschitz distances, so marching can trust it.
// (`Corner` is already the model's enum, hence the name.)
import Foundation
import simd

public enum CornerCut {
    /// sqrt(1/2): a bevel plane of a right-angled corner leaning at 45 degrees.
    public static let S: Float = 0.70710677

    /// Chamfered intersection of two distances whose gradients are at right angles.
    @inlinable public static func pair(_ a: Float, _ b: Float, _ c: Float) -> Float {
        fmax2(fmax2(a, b), (a + b + c) * S)
    }

    /// A box (half sizes `b`) with every edge cut off `c` along each side.
    public static func cutBox(_ q: V3, _ b: V3, _ c: Float) -> Float {
        let d0 = abs(q.x) - b.x, d1 = abs(q.y) - b.y, d2 = abs(q.z) - b.z
        let bev = fmax2(fmax2(d0 + d1 + c, d0 + d2 + c), d1 + d2 + c) * S
        return fmax2(fmax2(fmax2(d0, d1), d2), bev)
    }

    /// The bevel plane through the edge of two planes whose unit normals have the dot product `nn`.
    public static func bevel(_ da: Float, _ db: Float, _ nn: Float, _ c: Float) -> Float {
        (da + db) / fmax2(2 + 2 * nn, 0.05).squareRoot() + c * S
    }

    @inline(__always) static func unit(_ v: V2) -> V2 {
        let l = hypotf(v.x, v.y)
        return l < 1e-9 ? V2(0, 0) : V2(v.x / l, v.y / l)
    }

    /// Cuts the convex corner `cur` off a flat shape with distance `d` at `p`: `c` along each side,
    /// at most half of either side. `orient` is +1 for counter-clockwise, -1 for clockwise.
    public static func cutVertex(_ d: Float, _ p: V2, _ prev: V2, _ cur: V2, _ next: V2, _ orient: Float, _ c: Float) -> Float {
        let t1 = unit(V2(cur.x - prev.x, cur.y - prev.y))
        let t2 = unit(V2(next.x - cur.x, next.y - cur.y))
        if (t1.x * t2.y - t1.y * t2.x) * orient <= 1e-4 { return d }
        let l1 = hypotf(cur.x - prev.x, cur.y - prev.y)
        let l2 = hypotf(next.x - cur.x, next.y - cur.y)
        let leg = fmin2(fmin2(c, l1 * 0.5), l2 * 0.5)
        if leg <= 1e-6 { return d }
        let p1 = V2(cur.x - t1.x * leg, cur.y - t1.y * leg)
        let p2 = V2(cur.x + t2.x * leg, cur.y + t2.y * leg)
        let e = unit(V2(p2.x - p1.x, p2.y - p1.y))
        // the side of the cut that is thrown away
        let n = V2(e.y * orient, -e.x * orient)
        let g = (p.x - p1.x) * n.x + (p.y - p1.y) * n.y
        // the cut piece is beyond the line and within `leg` of the corner
        return fmax2(d, fmin2(g, leg - hypotf(p.x - cur.x, p.y - cur.y)))
    }

    /// Cuts every convex corner of the outline. With `axis` (a revolve profile) a side on x = 0 is no
    /// surface: the corner there is cut as if the other side were mirrored.
    public static func cutPolygon(_ d: Float, _ p: V2, _ v: [V2], _ orient: Float, _ c: Float, _ axis: Bool) -> Float {
        v.withUnsafeBufferPointer { cutPolygon(d, p, $0, orient, c, axis) }
    }

    static func cutPolygon(_ d: Float, _ p: V2, _ v: UnsafeBufferPointer<V2>, _ orient: Float, _ c: Float, _ axis: Bool) -> Float {
        var d = d
        let n = v.count
        if n < 3 || c <= 0 { return d }
        for i in 0..<n {
            let a = v[(i + n - 1) % n], b = v[i], e = v[(i + 1) % n]
            var prev = a, next = e
            if axis {
                let onA = a.x <= 1e-4, onB = b.x <= 1e-4, onE = e.x <= 1e-4
                if onB && onA && onE { continue }
                if onB && onA {
                    prev = V2(-e.x, e.y)
                } else if onB && onE {
                    next = V2(-a.x, a.y)
                }
            }
            d = cutVertex(d, p, prev, b, next, orient, c)
        }
        return d
    }
}
