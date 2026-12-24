// Speed-up structure of the CPU field (accel.rs): a group's shapes are cut into blocks of
// neighbours in the list, and every shape, block and group gets a bounding sphere. A point far
// from a sphere never measures what is inside; the skips never change the answer.
import Foundation
import simd

/// A sphere (centre, radius).
public struct Bound: Equatable, Sendable {
    public var c: V3, r: Float
    @inlinable public init(c: V3, r: Float) { self.c = c; self.r = r }
    public static let none = Bound(c: V3(), r: 0)
    /// A lower bound of the distance to whatever the sphere holds.
    @inlinable public func lower(_ p: V3) -> Float { len(p - c) - r }
}

public enum Accel {
    /// Shapes per block.
    public static let blockSize = 8

    public struct Block: Equatable, Sendable {
        public var bound: Bound
        /// The largest blend size (before the melt amount) in the block.
        public var kmax: Float
        /// False with an overlap shape inside: that one changes the result even far away.
        public var skippable: Bool
        public var first: Int, count: Int
    }
    public struct GroupInfo: Equatable, Sendable {
        /// Holds every part of the group that can lower the distance anywhere.
        public var bound: Bound
        public var blocks: [Block]
    }

    /// The middle of the spheres' boxes, then the farthest edge.
    public static func enclose(_ items: [Bound]) -> Bound {
        if items.isEmpty { return .none }
        var lo = V3(repeating: .infinity), hi = V3(repeating: -.infinity)
        for b in items {
            for i in 0..<3 {
                lo[i] = fmin2(lo[i], b.c[i] - b.r)
                hi[i] = fmax2(hi[i], b.c[i] + b.r)
            }
        }
        let c = V3((lo.x + hi.x) * 0.5, (lo.y + hi.y) * 0.5, (lo.z + hi.z) * 0.5)
        // `lower` is distance minus radius, so distance + radius = lower + 2 r
        let r = items.reduce(Float(0)) { fmax2($0, $1.lower(c) + 2 * $1.r) }
        if c.x.isFinite && c.y.isFinite && c.z.isFinite && r.isFinite { return Bound(c: c, r: fmin2(r, 1.0e5)) }
        return Bound(c: V3(), r: 1.0e5)
    }

    /// The sphere of one shape: centred on its position.
    public static func shapeBound(_ s: Shape) -> Bound { Bound(c: s.pos, r: s.boundRadius) }

    /// How far a blend reaches in units of its size (the soft minimum is exact beyond it).
    public static func reachMult(_ mode: BlendMode) -> Float {
        switch mode {
        case .Smooth: return 1.0
        case .Round: return 1.3
        case .Gooey: return 6.0
        }
    }
    /// The most a soft union of size `k` can pull the distance below the smaller of the two.
    public static func pull(_ mode: BlendMode, _ k: Float) -> Float {
        switch mode {
        case .Smooth: return 0.25 * k
        case .Round: return 0.55 * k
        case .Gooey: return k
        }
    }
    /// How far from `a` a value must be for a blend of size `k` to return `a` unchanged.
    public static func farEnough(_ a: Float, _ k: Float, _ mode: BlendMode) -> Float {
        let rm = reachMult(mode)
        let need = rm * k + a + 0.02
        if case .Round = mode { return fmax2(need, rm * k + 0.02) }
        return need
    }
    /// How far a stain must be from the surface to leave it alone.
    public static func paintFar(_ k: Float) -> Float { 0.5 * fmax2(k * 0.35, 0.3) + 0.02 }
    /// Beyond this a whole block is skipped, whatever the sign of the running value `g`.
    public static func blockFar(_ g: Float, _ kmax: Float, _ mode: BlendMode) -> Float {
        fmax2(reachMult(mode) * kmax + abs(g) + 0.02, paintFar(kmax))
    }

    private static func clean(_ v: Float) -> Float { v.isFinite ? clampf(v, 0, 1.0e4) : 0 }

    /// The blocks and the sphere of a group whose visible shapes are `shapes`.
    public static func groupInfo(_ shapes: [Shape], _ melt: Melt) -> GroupInfo {
        groupInfo(shapes, bounds: shapes.map(shapeBound), melt)
    }
    /// The same from measured bounds (a curve's bound resamples its path, so measure once).
    public static func groupInfo(_ shapes: [Shape], bounds: [Bound], _ melt: Melt) -> GroupInfo {
        if bounds.count != shapes.count { return groupInfo(shapes, melt) }
        var blocks: [Block] = []
        for first in stride(from: 0, to: shapes.count, by: blockSize) {
            let end = min(first + blockSize, shapes.count)
            let chunk = shapes[first..<end]
            blocks.append(Block(
                bound: enclose(Array(bounds[first..<end])),
                kmax: chunk.reduce(Float(0)) { fmax2($0, clean($1.blend)) },
                skippable: chunk.allSatisfy { $0.op != .Intersect },
                first: first, count: end - first))
        }
        // what can lower the distance: adds and overlaps (a carve or a stain never does)
        var bound = enclose(shapes.indices.filter { shapes[$0].op == .Add || shapes[$0].op == .Intersect }.map { bounds[$0] })
        var totalPull: Float = 0
        for s in shapes where s.op == .Add { totalPull += pull(melt.mode, clean(s.blend) * fmax2(melt.amount, 0)) }
        bound.r = fmin2(bound.r + totalPull + 0.5, 1.0e5)
        return GroupInfo(bound: bound, blocks: blocks)
    }
}
