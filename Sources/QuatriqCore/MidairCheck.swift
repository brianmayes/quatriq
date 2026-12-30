// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// Places where a model starts printing with nothing under it.
public enum MidairCheck {
    public struct Spot: Sendable, Equatable {
        public var part: String
        public var height: Float
    }

    /// Looks for corners lower than everything around them that sit above the plate and outside every other part.
    public static func spots(in model: Model, clearance: Float = 0.6) -> [Spot] {
        var out: [Spot] = []
        for p in model.parts {
            var ids: [SIMD3<Int32>: Int32] = [:], pts: [SIMD3<Float>] = []
            var tri: [Int32] = []; tri.reserveCapacity(p.corners.count)
            for c in p.corners {
                let k = SIMD3<Int32>(Int32((c.x * 500).rounded()), Int32((c.y * 500).rounded()), Int32((c.z * 500).rounded()))
                if let i = ids[k] { tri.append(i) } else { let i = Int32(pts.count); ids[k] = i; pts.append(c); tri.append(i) }
            }
            // Flat bottoms are many corners at one height, so level neighbors are joined and judged together.
            var up = Array(0..<pts.count)
            func root(_ i: Int) -> Int { var r = i; while up[r] != r { up[r] = up[up[r]]; r = up[r] }; return r }
            func edges(_ f: (Int, Int) -> Void) {
                for i in stride(from: 0, to: tri.count, by: 3) {
                    let a = Int(tri[i]), b = Int(tri[i + 1]), c = Int(tri[i + 2]); f(a, b); f(b, c); f(c, a)
                }
            }
            edges { a, b in if abs(pts[a].z - pts[b].z) < 0.01 { up[root(a)] = root(b) } }
            var low = [Bool](repeating: true, count: pts.count)
            edges { a, b in
                let d = pts[a].z - pts[b].z
                if d > 0.01 { low[root(a)] = false } else if d < -0.01 { low[root(b)] = false }
            }
            var checked = 0
            for i in pts.indices where root(i) == i && low[i] && pts[i].z > clearance {
                checked += 1
                if checked > 60 { break }
                if !hasPlasticNearby(pts[i], model) { out.append(Spot(part: p.name, height: pts[i].z)) }
            }
        }
        return out.sorted { $0.height < $1.height }
    }

    /// Plastic just below, or within 2 mm to the side: a lip growing off a wall that's already printed holds itself up.
    private static func hasPlasticNearby(_ q: SIMD3<Float>, _ m: Model) -> Bool {
        if insideSomething(q - SIMD3(0, 0, 0.3), m) { return true }
        for r: Float in [1, 2] {
            for k in 0..<8 {
                let a = Float(k) * .pi / 4
                if insideSomething(q + SIMD3(cos(a) * r, sin(a) * r, -0.12), m) { return true }
            }
        }
        return false
    }

    /// Counts surfaces above the point: walking up out of solid plastic crosses one more way out than in.
    private static func insideSomething(_ q: SIMD3<Float>, _ m: Model) -> Bool {
        let x = q.x + 0.00137, y = q.y + 0.00091
        for p in m.parts {
            var wind = 0
            p.corners.withUnsafeBufferPointer { c in
                for i in stride(from: 0, to: c.count, by: 3) {
                    let a = c[i], b = c[i + 1], d = c[i + 2]
                    if max(a.z, b.z, d.z) < q.z || max(a.x, b.x, d.x) < x || min(a.x, b.x, d.x) > x || max(a.y, b.y, d.y) < y || min(a.y, b.y, d.y) > y { continue }
                    let area = (b.x - a.x) * (d.y - a.y) - (d.x - a.x) * (b.y - a.y)
                    if abs(area) < 1e-9 { continue }
                    let u = ((x - a.x) * (d.y - a.y) - (d.x - a.x) * (y - a.y)) / area
                    let v = ((b.x - a.x) * (y - a.y) - (x - a.x) * (b.y - a.y)) / area
                    if u < 0 || v < 0 || u + v > 1 { continue }
                    if a.z + u * (b.z - a.z) + v * (d.z - a.z) > q.z { wind += area > 0 ? 1 : -1 }
                }
            }
            if wind > 0 { return true }
        }
        return false
    }
}
