// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// Turns, flips, sizes and copies what's on the plate. The model itself isn't touched until `applied`: each thing keeps
/// one matrix, so a hundred turns are as exact as one, and undoing is cheap.
public struct Mover: Sendable {
    public typealias P = SIMD3<Float>
    public struct Thing: Sendable {
        public let name: String, parts: [Int]
        /// Turn, size and mirror together, around the middle it had when moving began.
        public fileprivate(set) var turn = matrix_identity_float3x3
        /// Where the middle of each copy stands. The first is the thing itself.
        public fileprivate(set) var spots: [SIMD2<Float>]
        fileprivate let middle: P, points: [P]          // every corner once, from the middle
        fileprivate(set) var low: P, high: P
        public var size: P { high - low }
        /// Its volume against what it was, as a length: 100 is unchanged.
        public var percent: Double { Double(pow(abs(turn.determinant), 1 / 3)) * 100 }

        fileprivate mutating func measure() {
            var lo = P(repeating: .infinity), hi = -lo
            for p in points { let q = turn * p; lo = simd_min(lo, q); hi = simd_max(hi, q) }
            low = lo; high = hi
        }
        /// From the model's own coordinates to the plate, for one of the copies.
        public func place(_ copy: Int) -> simd_float4x4 {
            let s = spots[copy], c = (low + high) / 2, t = P(s.x - c.x, s.y - c.y, -low.z) - turn * middle
            return simd_float4x4(SIMD4(turn.columns.0, 0), SIMD4(turn.columns.1, 0), SIMD4(turn.columns.2, 0), SIMD4(t, 1))
        }
    }
    public private(set) var things: [Thing]
    /// Millimeters between neighbors.
    public private(set) var gap: Float = 5
    /// Two colors or more need a purge tower, and it needs a corner.
    public var keepsTowerRoom: Bool
    static let most = 100

    public init(_ m: Model, towerRoom: Bool) {
        keepsTowerRoom = towerRoom
        things = m.objects.map { parts in
            var seen = Set<P>(), lo = P(repeating: .infinity), hi = -lo
            for i in parts { for c in m.parts[i].source?.corners ?? m.parts[i].corners { if seen.insert(c).inserted { lo = simd_min(lo, c); hi = simd_max(hi, c) } } }
            let mid = (lo + hi) / 2, at = SIMD2(mid.x, mid.y)
            return Thing(name: m.parts[parts[0]].name, parts: parts, spots: [at] + (m.copies[m.parts[parts[0]].object] ?? []).map { at + $0 },
                         middle: mid, points: seen.map { $0 - mid }, low: lo - mid, high: hi - mid)
        }
    }

    /// Goes back to where an earlier session was, if it was about the same things.
    @discardableResult public mutating func restore(turns: [[Float]], spots: [[SIMD2<Float>]], gap g: Float) -> Bool {
        guard turns.count == things.count, spots.count == things.count, turns.allSatisfy({ $0.count == 9 && $0.allSatisfy(\.isFinite) }), spots.allSatisfy({ !$0.isEmpty }) else { return false }
        for i in things.indices {
            let t = turns[i]
            things[i].turn = simd_float3x3(P(t[0], t[1], t[2]), P(t[3], t[4], t[5]), P(t[6], t[7], t[8])); things[i].spots = spots[i]; things[i].measure()
        }
        gap = g; return true
    }

    private func which(_ one: Int?) -> [Int] { one.map { [$0] } ?? Array(things.indices) }

    // MARK: Moving. Each one says whether it could be done, and changes nothing when it couldn't.

    /// Applies a matrix on the plate's own axes to one thing, or to each on its own spot.
    @discardableResult public mutating func apply(_ m: simd_float3x3, to one: Int? = nil) -> Bool {
        let before = things
        for i in which(one) {
            things[i].turn = m * things[i].turn; things[i].measure()
            let s = things[i].size
            guard s.x.isFinite, s.min() > 0.05, s.max() < 2000 else { things = before; return false }
        }
        if settle() { return true }
        things = before; return false
    }
    @discardableResult public mutating func turn(degrees: Double, around axis: Int, _ one: Int? = nil) -> Bool { apply(Self.turning(degrees, axis), to: one) }
    @discardableResult public mutating func mirror(_ axis: Int, _ one: Int? = nil) -> Bool { var d = P(repeating: 1); d[axis] = -1; return apply(simd_float3x3(diagonal: d), to: one) }
    @discardableResult public mutating func scale(to percent: Double, _ one: Int? = nil) -> Bool {
        let before = things
        for i in which(one) { guard apply(simd_float3x3(diagonal: P(repeating: Float(percent / things[i].percent))), to: i) else { things = before; return false } }
        return true
    }
    /// Makes one side a length. The others follow unless `alone`.
    @discardableResult public mutating func size(_ axis: Int, to mm: Double, alone: Bool, _ one: Int) -> Bool {
        let now = things[one].size[axis]
        guard now > 0, mm > 0 else { return false }
        var d = P(repeating: alone ? 1 : Float(mm) / now); d[axis] = Float(mm) / now
        return apply(simd_float3x3(diagonal: d), to: one)
    }
    /// Quarter turns come out exact, so a flat side stays perfectly flat.
    static func turning(_ degrees: Double, _ axis: Int) -> simd_float3x3 {
        let r = degrees * .pi / 180, near = { (v: Double) in abs(v) < 1e-9 ? 0 : v }, c = Float(near(cos(r))), s = Float(near(sin(r)))
        switch axis {
        case 0: return simd_float3x3(P(1, 0, 0), P(0, c, s), P(0, -s, c))
        case 1: return simd_float3x3(P(c, 0, -s), P(0, 1, 0), P(s, 0, c))
        default: return simd_float3x3(P(c, s, 0), P(-s, c, 0), P(0, 0, 1))
        }
    }

    public enum Laid { case done, sticksOut, noRoom }
    /// Turns a thing so the face with these corners, in the model's own coordinates, is what it stands on.
    public mutating func lay(_ a: P, _ b: P, _ c: P, _ one: Int) -> Laid {
        let t = things[one].turn, n0 = simd_cross(t * (b - a), t * (c - a)) * (t.determinant < 0 ? -1 : 1), l = simd_length(n0)
        guard l > 0 else { return .sticksOut }
        let n = n0 / l, before = self
        guard apply(Self.turning(from: n, to: P(0, 0, -1)), to: one) else { return .noRoom }
        // Something else may reach lower than the face that was tapped. Then it can't stand on it.
        let z = ([a, b, c].map { (things[one].turn * ($0 - things[one].middle)).z }.min() ?? 0) - things[one].low.z
        if z > 0.4 { self = before; return .sticksOut }
        return .done
    }
    static func turning(from a: P, to b: P) -> simd_float3x3 {
        let d = simd_dot(a, b)
        if d > 0.9999999 { return matrix_identity_float3x3 }
        if d < -0.9999999 { return turning(180, abs(a.x) > 0.9 ? 1 : 0) }
        return simd_float3x3(simd_quatf(from: a, to: b))
    }

    // MARK: Copies

    /// How many of a thing there are.
    public func count(_ one: Int) -> Int { things[one].spots.count }
    public var total: Int { things.reduce(0) { $0 + $1.spots.count } }
    @discardableResult public mutating func setCount(_ n: Int, _ one: Int) -> Bool {
        let before = things, have = things[one].spots.count
        guard n >= 1, n != have, total - have + n <= Self.most else { return n == have }
        if n > have { things[one].spots += Array(repeating: things[one].spots[0], count: n - have) } else { things[one].spots.removeLast(have - n) }
        if pack() { return true }
        things = before; return false
    }
    /// The most of a thing the plate holds beside everything else.
    public func room(for one: Int) -> Int {
        var lo = things[one].spots.count, hi = Self.most - (total - lo)
        func fits(_ n: Int) -> Bool { var m = self; return m.setCount(n, one) }
        while lo < hi { let k = (lo + hi + 1) / 2; if fits(k) { lo = k } else { hi = k - 1 } }
        return lo
    }
    @discardableResult public mutating func setGap(_ mm: Float) -> Bool {
        let before = self
        gap = mm
        if total == 1 || pack() { return true }
        self = before; return false
    }

    // MARK: Finding room

    private struct Box { var thing: Int, copy: Int, w: Float, d: Float, x: Float = 0, y: Float = 0 }
    private var boxes: [Box] { things.indices.flatMap { i in things[i].spots.indices.map { k in
        let s = things[i].size, c = things[i].spots[k]; return Box(thing: i, copy: k, w: s.x, d: s.y, x: c.x - s.x / 2, y: c.y - s.y / 2)
    } } }
    static let edge: Float = 4, plate = Plate.u1
    /// The back left corner, where the engine puts the purge tower first. It wants 14 mm clear around a 30 mm tower.
    static let tower = (x: Float(60), y: Float(205))
    private func inTower(_ b: Box) -> Bool { keepsTowerRoom && b.x < Self.tower.x && b.y + b.d > Self.tower.y }

    /// Leaves everything where it is unless something now touches or hangs over the edge.
    private mutating func settle() -> Bool {
        if total == 1 { things[0].spots[0] = SIMD2(Self.plate.width / 2, Self.plate.depth / 2); return true }
        let b = boxes, e = Self.edge - 0.01
        var clear = b.allSatisfy { $0.x >= e && $0.y >= e && $0.x + $0.w <= Self.plate.width - e && $0.y + $0.d <= Self.plate.depth - e }
        for i in b.indices where clear { for j in b.indices.dropFirst(i + 1) where b[i].x < b[j].x + b[j].w + 1 && b[j].x < b[i].x + b[i].w + 1 && b[i].y < b[j].y + b[j].d + 1 && b[j].y < b[i].y + b[i].d + 1 { clear = false; break } }
        return clear || pack()
    }

    /// Stands everything in rows, as near a square as it comes, in the middle of the plate.
    private mutating func pack() -> Bool {
        if total == 1 { return settle() }
        let W = Self.plate.width, D = Self.plate.depth, e = Self.edge
        // Deep ones first, so a row isn't as deep as its one big neighbor all the way along.
        let list = boxes.sorted { ($0.d, $0.w, -$0.thing, -$0.copy) > ($1.d, $1.w, -$1.thing, -$1.copy) }
        guard let widest = list.map(\.w).max(), widest <= W - 2 * e else { return false }
        func rows(_ width: Float, startingAt left: (Float, Float) -> Float) -> (b: [Box], w: Float, d: Float)? {
            var out = list, y: Float = 0, i = 0, far: Float = 0
            while i < out.count {
                let deep = out[i].d, from = left(y, deep)
                var x = from
                guard x + out[i].w <= width + 0.001 else { return nil }
                while i < out.count, x == from || x + out[i].w <= width + 0.001 { out[i].x = x; out[i].y = y; far = max(far, x + out[i].w); x += out[i].w + gap; i += 1 }
                y += deep + gap
            }
            return (out, far, y - gap)
        }
        var best: (b: [Box], score: Float)?
        for k in 0...48 {
            guard let r = rows(widest + (W - 2 * e - widest) * Float(k) / 48, startingAt: { _, _ in 0 }), r.d <= D - 2 * e else { continue }
            let mid = SIMD2((W - r.w) / 2, (D - r.d) / 2)
            // The middle, or as little to the right or the front as gets it out of the tower's corner.
            for at in [mid, SIMD2(max(mid.x, Self.tower.x), mid.y), SIMD2(mid.x, min(mid.y, Self.tower.y - r.d))] where at.x + r.w <= W - e + 0.01 && at.y >= e - 0.01 {
                let b = r.b.map { b in var b = b; b.x += at.x; b.y += at.y; return b }
                guard !b.contains(where: inTower) else { continue }
                let score = max(r.w, r.d) + simd_distance(at, mid) * 0.5
                if score < (best?.score ?? .infinity) - 0.01 { best = (b, score) }
                break
            }
        }
        // A full plate goes around the tower's corner instead.
        if best == nil, let r = rows(W - 2 * e, startingAt: { y, d in keepsTowerRoom && y + d + e > Self.tower.y ? Self.tower.x - e : 0 }), r.d <= D - 2 * e {
            best = (r.b.map { b in var b = b; b.x += e; b.y += e; return b }, 0)
        }
        guard let b = best?.b else { return false }
        for q in b { things[q.thing].spots[q.copy] = SIMD2(q.x + q.w / 2, q.y + q.d / 2) }
        // Rows run from the front left, so that's where the first copy goes and the rest follow in order.
        for i in things.indices { things[i].spots.sort { ($0.y, $0.x) < ($1.y, $1.x) } }
        return true
    }

    // MARK: What came of it

    /// How much of a thing touches the plate, in mm².
    public func contact(_ one: Int, in m: Model) -> Float {
        let t = things[one].turn, floor = things[one].low.z + 0.05, mid = things[one].middle
        var sum: Float = 0
        for p in things[one].parts {
            let c = m.parts[p].corners
            for i in stride(from: 0, to: c.count, by: 3) {
                let a = t * (c[i] - mid)
                guard a.z < floor else { continue }
                let b = t * (c[i + 1] - mid), d = t * (c[i + 2] - mid)
                if b.z < floor, d.z < floor { sum += abs((b.x - a.x) * (d.y - a.y) - (d.x - a.x) * (b.y - a.y)) / 2 }
            }
        }
        return sum
    }

    /// The corners of a thing as it stands now, for the engine to look at.
    public func corners(_ one: Int, in m: Model) -> [P] {
        let t = things[one].turn, flip = t.determinant < 0
        return things[one].parts.flatMap { i in
            var c = (m.parts[i].source?.corners ?? m.parts[i].corners).map { t * $0 }
            if flip { for k in stride(from: 0, to: c.count, by: 3) { c.swapAt(k + 1, k + 2) } }
            return c
        }
    }

    /// The model, moved.
    public func applied(to m: Model) -> Model {
        var m = m
        m.copies = [:]
        for t in things {
            let place = t.place(0), flip = t.turn.determinant < 0
            func move(_ c: inout [P]) {
                for j in c.indices { let q = place * SIMD4(c[j], 1); c[j] = P(q.x, q.y, max(0, q.z)) }
                // A mirror turns every triangle inside out. Two of its corners trade places to face out again.
                if flip { for j in stride(from: 0, to: c.count, by: 3) { c.swapAt(j + 1, j + 2) } }
            }
            for i in t.parts {
                move(&m.parts[i].corners)
                if var s = m.parts[i].source {
                    if flip { s.codes = Dictionary(uniqueKeysWithValues: s.codes.map { k, v in (k, Painter.mirrored(v, [s.corners[k * 3], s.corners[k * 3 + 1], s.corners[k * 3 + 2]])) }) }
                    move(&s.corners); m.parts[i].source = s
                }
            }
            if t.spots.count > 1 { m.copies[m.parts[t.parts[0]].object] = t.spots.dropFirst().map { $0 - t.spots[0] } }
        }
        return m
    }
}

extension Painter {
    /// A triangle's paint once its second and third corners have traded places.
    static func mirrored(_ code: String, _ t: [P]) -> String {
        guard let p = Paint(code: code) else { return code }
        return (exact(p, [0, 2, 1]) ?? copied(p, from: t, onto: [t[0], t[2], t[1]], 0)).code
    }

    private struct Way: Hashable { var sides: Int, special: Int, order: [Int] }
    /// For the new corners `order` (new corner i was corner order[i]): which split does the same, and for each of its
    /// children, which old child that is and its corners' order. Splits into two and four always have one.
    private static let ways: [Way: (special: Int, kids: [(old: Int, order: [Int])])] = {
        var all: [Way: (Int, [(Int, [Int])])] = [:]
        let unit = [P(1, 0, 0), P(0, 1, 0), P(0, 0, 1)]
        for order in [[0, 2, 1], [2, 1, 0], [1, 0, 2]] { for sides in 1...3 { for special in 0..<(sides == 3 ? 1 : 3) {
            let old = PaintCode.kids(unit, sides, special)
            for new in 0..<(sides == 3 ? 1 : 3) {
                var found: [(Int, [Int])] = []
                for kid in PaintCode.kids(order.map { unit[$0] }, sides, new) {
                    for (o, was) in old.enumerated() { let q = kid.compactMap { v in was.firstIndex(of: v) }; if q.count == 3 { found.append((o, q)) } }
                }
                if found.count == old.count { all[Way(sides: sides, special: special, order: order)] = (new, found); break }
            }
        } } }
        return all
    }()
    private static func exact(_ p: Paint, _ order: [Int]) -> Paint? {
        guard case .split(let sides, let special, let kids) = p else { return p }
        guard let w = ways[Way(sides: sides, special: special, order: order)] else { return nil }
        var out: [Paint] = []
        for k in w.kids { guard let q = exact(kids[k.old], k.order) else { return nil }; out.append(q) }
        return .split(sides: sides, special: w.special, out)
    }
    /// A split into three leans one way, and no split leans the other. That paint is copied over in small pieces.
    private static func copied(_ p: Paint, from t: [P], onto n: [P], _ depth: Int) -> Paint {
        var states = Set<Int>()
        for i in 0...6 { for j in 0...(6 - i) { let u = Float(i) / 6 * 0.98 + 0.0067, v = Float(j) / 6 * 0.98 + 0.0067; states.insert(state(p, t, n[0] * (1 - u - v) + n[1] * u + n[2] * v)) } }
        if states.count == 1 { return .leaf(states.first!) }
        let long = max(simd_distance(n[0], n[1]), simd_distance(n[1], n[2]), simd_distance(n[2], n[0]))
        if long < 0.2 || depth > 9 { return .leaf(state(p, t, (n[0] + n[1] + n[2]) / 3)) }
        return .split(sides: 3, special: 0, PaintCode.kids(n, 3, 0).map { copied(p, from: t, onto: $0, depth + 1) })
    }
    private static func state(_ p: Paint, _ t: [P], _ at: P) -> Int {
        switch p {
        case .leaf(let s): return s
        case .split(let sides, let special, let kids):
            // The child the point is deepest inside of.
            let parts = PaintCode.kids(t, sides, special)
            func inside(_ k: [P]) -> Float {
                let n = simd_cross(k[1] - k[0], k[2] - k[0]), l = simd_length_squared(n)
                guard l > 0 else { return -.infinity }
                return (0..<3).map { simd_dot(n, simd_cross(k[($0 + 1) % 3] - k[$0], at - k[$0])) / l }.min()!
            }
            let best = parts.indices.max { inside(parts[$0]) < inside(parts[$1]) }!
            return state(kids[best], parts[best], at)
        }
    }
    /// The corners of one of its triangles.
    public func triangle(_ t: Int) -> (P, P, P) { corner(t) }
}
