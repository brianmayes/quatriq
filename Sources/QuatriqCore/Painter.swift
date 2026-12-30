// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// Colors a model by hand. Every triangle of the file keeps its place, and holds a small tree of splits with a filament
/// on each leaf, the same thing Orca's paint codes store, so what's painted is exactly what gets sliced.
///
/// It's built off the main thread and then used from one place at a time.
public final class Painter: @unchecked Sendable {
    public typealias P = SIMD3<Float>
    public struct Face: Sendable { public var a: P, b: P, c: P, na: P, nb: P, nc: P, filament: Int }
    public struct Hit: Sendable { public var triangle: Int, point: P, distance: Float }

    /// State 0 is the part's own filament; n is the file's filament n - 1.
    indirect enum Paint: Equatable {
        case leaf(Int), split(sides: Int, special: Int, [Paint])

        init?(code: String) {
            var digits = Array(code.utf8)[...]
            func next() -> Int? { digits.popLast().flatMap { Character(UnicodeScalar($0)).hexDigitValue } }
            func read(_ depth: Int) -> Paint? {
                guard depth < 25, let n = next() else { return nil }
                let sides = n & 3
                if sides == 0 {
                    if n >> 2 < 3 { return .leaf(n >> 2) }
                    guard let m = next() else { return nil }
                    if m < 15 { return .leaf(m + 3) }
                    return next().map { .leaf($0 + 18) }
                }
                guard sides == 3 || n >> 2 < 3 else { return nil }
                var kids: [Paint] = []
                for _ in 0...sides { guard let k = read(depth + 1) else { return nil }; kids.append(k) }
                return .split(sides: sides, special: sides == 3 ? 0 : n >> 2, kids.reversed())
            }
            guard let p = read(0) else { return nil }
            self = p
        }
        var code: String {
            var out: [Int] = []
            func write(_ p: Paint) {
                switch p {
                case .leaf(let s): if s < 3 { out.append(s << 2) } else if s < 18 { out += [12, s - 3] } else { out += [12, 15, s - 18] }
                case .split(let sides, let special, let kids): out.append(special << 2 | sides); for k in kids.reversed() { write(k) }
                }
            }
            write(self)
            return String(out.reversed().map { Character(String($0, radix: 16, uppercase: true)) })
        }
    }

    public let count: Int
    private let corners: [P]                       // three per triangle, every part in one row
    private let normals: [P]
    private let starts: [Int]                      // each part's first triangle, and the end
    private var base: [Int]                        // each part's own filament
    private var paint: [Int: Paint] = [:]
    private struct Before { var paint: [Int: Paint?] = [:], base: [Int]? }
    private var undo: [Before] = []
    private var now = Before()
    private lazy var tree = Tree(corners)
    private let smooth: [P]                        // the shading at each corner
    private var next: [[Int32]]?                   // neighbors across each edge, made the first time they're needed

    public init(_ m: Model) {
        var c: [P] = [], s = [0], p: [Int: Paint] = [:]
        for part in m.parts {
            let first = c.count / 3
            c += part.source?.corners ?? part.corners
            for (t, code) in part.source?.codes ?? [:] { p[first + t] = Paint(code: code) }
            s.append(c.count / 3)
        }
        corners = c; starts = s; paint = p; base = m.parts.map(\.filament); count = c.count / 3
        normals = stride(from: 0, to: c.count, by: 3).map { let n = simd_cross(c[$0 + 1] - c[$0], c[$0 + 2] - c[$0]), l = simd_length(n); return l > 0 ? n / l : P(0, 0, 1) }
        smooth = Self.smoothNormals(c)
    }
    /// Gets the slow part done before the first touch.
    public func prepare() -> Painter { _ = tree; return self }

    func corner(_ t: Int) -> (P, P, P) { (corners[t * 3], corners[t * 3 + 1], corners[t * 3 + 2]) }
    private func part(of t: Int) -> Int {
        var lo = 0, hi = starts.count - 1
        while hi - lo > 1 { let m = (lo + hi) / 2; if starts[m] <= t { lo = m } else { hi = m } }
        return lo
    }

    // MARK: Looking

    /// The first triangle a line of sight meets.
    public func hit(from o: P, toward d: P) -> Hit? {
        let dir = simd_normalize(d)
        var best: Hit?
        tree.ray(o, dir) { t, limit in
            let (a, b, c) = self.corner(t), e1 = b - a, e2 = c - a, h = simd_cross(dir, e2), det = simd_dot(e1, h)
            guard abs(det) > 1e-9 else { return limit }
            let f = 1 / det, s = o - a, u = f * simd_dot(s, h)
            guard u >= 0, u <= 1 else { return limit }
            let q = simd_cross(s, e1), v = f * simd_dot(dir, q)
            guard v >= 0, u + v <= 1 else { return limit }
            let k = f * simd_dot(e2, q)
            guard k > 1e-3, k < limit else { return limit }
            best = Hit(triangle: t, point: o + dir * k, distance: k)
            return k
        }
        return best
    }

    /// Everything touched so far, or only the triangles given, cut along the paint.
    public func faces(_ which: some Sequence<Int>) -> [Face] {
        var out: [Face] = []
        for t in which {
            let (a, b, c) = corner(t), own = base[part(of: t)]
            let na = smooth[t * 3], nb = smooth[t * 3 + 1], nc = smooth[t * 3 + 2]
            guard let tree = paint[t] else { out.append(Face(a: a, b: b, c: c, na: na, nb: nb, nc: nc, filament: own)); continue }
            // A small piece takes its shading from where it sits in the whole triangle, or curves would look chipped.
            let e = b - a, f = c - a, ee = simd_dot(e, e), ef = simd_dot(e, f), ff = simd_dot(f, f), det = ee * ff - ef * ef
            func shade(_ p: P) -> P {
                guard det > 1e-12 else { return na }
                let d = p - a, u = (simd_dot(d, e) * ff - simd_dot(d, f) * ef) / det, v = (simd_dot(d, f) * ee - simd_dot(d, e) * ef) / det
                let n = na * (1 - u - v) + nb * u + nc * v, l = simd_length(n)
                return l > 1e-6 ? n / l : na
            }
            Self.leaves(tree, [a, b, c]) { out.append(Face(a: $0[0], b: $0[1], c: $0[2], na: shade($0[0]), nb: shade($0[1]), nc: shade($0[2]), filament: $1 == 0 ? own : $1 - 1)) }
        }
        return out
    }
    private static func leaves(_ p: Paint, _ t: [P], _ use: ([P], Int) -> Void) {
        switch p {
        case .leaf(let s): use(t, s)
        case .split(let sides, let special, let kids): for (k, c) in zip(kids, PaintCode.kids(t, sides, special)) { leaves(k, c, use) }
        }
    }

    // MARK: Painting. Each call gives back the triangles it changed; `finishStroke` makes them one step to undo.

    private func set(_ t: Int, _ p: Paint?) {
        if now.paint[t] == nil { now.paint[t] = .some(paint[t]) }
        paint[t] = p == .leaf(0) ? nil : p
    }
    private func state(_ filament: Int, _ t: Int) -> Int { base[part(of: t)] == filament ? 0 : filament + 1 }

    /// The whole part under a triangle.
    @discardableResult public func paintPart(at t: Int, _ filament: Int) -> Range<Int> {
        let p = part(of: t), all = starts[p]..<starts[p + 1]
        if now.base == nil { now.base = base }
        for q in all where paint[q] != nil { set(q, nil) }
        base[p] = filament
        return all
    }

    /// From one triangle out to the edges: it goes on while the surface bends less than `angle` degrees at a time.
    @discardableResult public func paintSurface(at t: Int, _ filament: Int, angle: Float = 30) -> [Int] {
        if next == nil { next = neighbors() }
        let limit = cos(angle * .pi / 180), p = part(of: t)
        var seen: Set<Int> = [t], todo = [t]
        while let q = todo.popLast() {
            for n in next![q] where !seen.contains(Int(n)) && part(of: Int(n)) == p && simd_dot(normals[q], normals[Int(n)]) >= limit {
                seen.insert(Int(n)); todo.append(Int(n))
            }
        }
        for q in seen { set(q, .leaf(state(filament, q))) }
        return Array(seen)
    }

    /// A round dab. Only what faces `view` is painted, so a thin wall's far side stays clean.
    @discardableResult public func dab(at center: P, radius r: Float, _ filament: Int, facing view: P) -> [Int] {
        var changed: [Int] = []
        let small = max(0.25, r / 12)
        tree.ball(center, r) { t in
            guard simd_dot(self.normals[t], view) < 0.05 else { return }
            let (a, b, c) = self.corner(t)
            guard Self.distance(center, a, b, c) < r else { return }
            let old = self.paint[t] ?? .leaf(0), new = Self.dab(old, [a, b, c], center, r, small, self.state(filament, t), 0)
            if new != old { self.set(t, new); changed.append(t) }
        }
        return changed
    }
    private static func dab(_ p: Paint, _ t: [P], _ o: P, _ r: Float, _ small: Float, _ s: Int, _ depth: Int) -> Paint {
        if case .leaf(s) = p { return p }
        let inside = t.allSatisfy { simd_distance_squared($0, o) <= r * r }
        if inside { return .leaf(s) }
        if distance(o, t[0], t[1], t[2]) >= r { return p }
        let long = max(simd_distance(t[0], t[1]), simd_distance(t[1], t[2]), simd_distance(t[2], t[0]))
        let sides: Int, special: Int, kids: [Paint]
        switch p {
        case .split(let a, let b, let k): (sides, special, kids) = (a, b, k)
        case .leaf:
            if long < small || depth > 14 { return simd_distance((t[0] + t[1] + t[2]) / 3, o) <= r ? .leaf(s) : p }
            (sides, special, kids) = (3, 0, [p, p, p, p])
        }
        let new = zip(kids, PaintCode.kids(t, sides, special)).map { dab($0, $1, o, r, small, s, depth + 1) }
        if case .leaf(let one) = new[0], new.allSatisfy({ $0 == .leaf(one) }) { return .leaf(one) }
        return .split(sides: sides, special: special, new)
    }

    public var canUndo: Bool { !undo.isEmpty }
    /// Every triangle that isn't as it was when painting began, for drawing paint picked up from last time.
    public var changed: Set<Int> {
        var out = Set<Int>()
        for u in undo {
            out.formUnion(u.paint.keys)
            if let b = u.base { for p in b.indices where b[p] != base[p] { out.formUnion(starts[p]..<starts[p + 1]) } }
        }
        return out
    }
    public func finishStroke() {
        if !now.paint.isEmpty || now.base != nil { undo.append(now); if undo.count > 100 { undo.removeFirst() } }
        now = Before()
    }
    /// Takes back the last stroke, and gives back the triangles that changed.
    public func undoStroke() -> [Int] {
        guard let u = undo.popLast() else { return [] }
        for (t, p) in u.paint { paint[t] = p }
        guard let b = u.base else { return Array(u.paint.keys) }
        let changed = b.indices.filter { b[$0] != base[$0] }.flatMap { starts[$0]..<starts[$0 + 1] }
        base = b
        return Array(Set(changed).union(u.paint.keys))
    }

    public var progress: Progress { Progress(paint: paint, base: base) }
    /// Puts paint from an earlier time back on, as one stroke, so Undo takes all of it off again.
    public func restore(codes: [Int: String], base old: [Int]) {
        guard old.count == base.count else { return }
        if old != base { now.base = base; base = old }
        for t in Set(paint.keys).union(codes.keys) where t >= 0 && t < count {
            let p = codes[t].flatMap { Paint(code: $0) }
            if p != paint[t] { set(t, p) }
        }
        finishStroke()
    }

    /// The model with this paint on it.
    public func applied(to m: Model) -> Model {
        var m = m
        for i in m.parts.indices {
            let r = starts[i]..<starts[i + 1], whole = Array(corners[r.lowerBound * 3..<r.upperBound * 3])
            var codes: [Int: String] = [:]
            for t in r { if let p = paint[t] { codes[t - r.lowerBound] = p.code } }
            m.parts[i].filament = base[i]
            if codes.isEmpty { m.parts[i].corners = whole; m.parts[i].paint = []; m.parts[i].source = nil; continue }
            let f = faces(r)
            m.parts[i].corners = f.flatMap { [$0.a, $0.b, $0.c] }
            m.parts[i].paint = f.map { UInt8(clamping: $0.filament) }
            m.parts[i].source = .init(corners: whole, codes: codes)
        }
        return m
    }

    // MARK: Geometry

    /// Smooth across gentle bends, sharp across real edges (over 35 degrees).
    static func smoothNormals(_ c: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var at: [SIMD3<Int32>: [Int]] = [:]; at.reserveCapacity(c.count / 5)
        var face = [SIMD3<Float>](); face.reserveCapacity(c.count / 3)
        func key(_ p: SIMD3<Float>) -> SIMD3<Int32> { SIMD3(Int32((p.x * 200).rounded()), Int32((p.y * 200).rounded()), Int32((p.z * 200).rounded())) }
        for i in stride(from: 0, to: c.count, by: 3) {
            face.append(simd_cross(c[i + 1] - c[i], c[i + 2] - c[i]))
            for k in 0..<3 { at[key(c[i + k]), default: []].append(i / 3) }
        }
        var out = [SIMD3<Float>](repeating: SIMD3(0, 0, 1), count: c.count)
        for i in c.indices {
            let f = face[i / 3], fl = simd_length(f)
            guard fl > 0 else { continue }
            var n = SIMD3<Float>.zero
            for o in at[key(c[i])] ?? [] { let g = face[o], l = simd_length(g); if l > 0, simd_dot(f, g) > 0.82 * fl * l { n += g } }
            let l = simd_length(n); out[i] = l > 0 ? n / l : f / fl
        }
        return out
    }

    private func neighbors() -> [[Int32]] {
        struct Edge: Hashable { var a: SIMD3<Int32>, b: SIMD3<Int32> }
        func key(_ p: P) -> SIMD3<Int32> { SIMD3(Int32((p.x * 500).rounded()), Int32((p.y * 500).rounded()), Int32((p.z * 500).rounded())) }
        func less(_ a: SIMD3<Int32>, _ b: SIMD3<Int32>) -> Bool { a.x != b.x ? a.x < b.x : a.y != b.y ? a.y < b.y : a.z < b.z }
        var at: [Edge: Int32] = [:]; at.reserveCapacity(count * 3 / 2)
        var out = [[Int32]](repeating: [], count: count)
        for t in 0..<count {
            let k = (0..<3).map { key(corners[t * 3 + $0]) }
            for i in 0..<3 {
                let a = k[i], b = k[(i + 1) % 3]
                guard a != b else { continue }
                let e = less(a, b) ? Edge(a: a, b: b) : Edge(a: b, b: a)
                if let o = at[e] { out[t].append(o); out[Int(o)].append(Int32(t)) } else { at[e] = Int32(t) }
            }
        }
        return out
    }

    /// How far a point is from a triangle.
    static func distance(_ p: P, _ a: P, _ b: P, _ c: P) -> Float {
        let ab = b - a, ac = c - a, ap = p - a, d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return simd_length(ap) }
        let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return simd_length(bp) }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { return simd_length(ap - ab * (d1 / max(d1 - d3, 1e-12))) }
        let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return simd_length(cp) }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { return simd_length(ap - ac * (d2 / max(d2 - d6, 1e-12))) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return simd_length(bp - (c - b) * ((d4 - d3) / max((d4 - d3) + (d5 - d6), 1e-12))) }
        let k = va + vb + vc
        return k > 0 ? simd_length(ap - ab * (vb / k) - ac * (vc / k)) : simd_length(ap)
    }

    /// Boxes in boxes around the triangles, so finding what's under a finger doesn't look at all of them.
    private struct Tree {
        struct Box { var lo: P, hi: P, first: Int32, count: Int32 }   // count 0: the children are at first and first + 1
        var boxes: [Box] = [], order: [Int32]

        init(_ c: [P]) {
            let n = c.count / 3
            order = Array(0..<Int32(n))
            guard n > 0 else { return }
            let lows = (0..<n).map { simd_min(c[$0 * 3], simd_min(c[$0 * 3 + 1], c[$0 * 3 + 2])) }
            let highs = (0..<n).map { simd_max(c[$0 * 3], simd_max(c[$0 * 3 + 1], c[$0 * 3 + 2])) }
            func box(_ r: Range<Int>) -> Box {
                var lo = P(repeating: .infinity), hi = -lo
                for i in r { lo = simd_min(lo, lows[Int(order[i])]); hi = simd_max(hi, highs[Int(order[i])]) }
                return Box(lo: lo, hi: hi, first: Int32(r.lowerBound), count: Int32(r.count))
            }
            boxes.append(box(0..<n))
            var todo = [0]
            while let at = todo.popLast() {
                let b = boxes[at], r = Int(b.first)..<Int(b.first + b.count)
                guard r.count > 6 else { continue }
                let d = b.hi - b.lo, axis = d.x >= d.y && d.x >= d.z ? 0 : d.y >= d.z ? 1 : 2, half = b.lo[axis] + b.hi[axis]
                var m = r.lowerBound
                for i in r where lows[Int(order[i])][axis] + highs[Int(order[i])][axis] < half { order.swapAt(i, m); m += 1 }
                // All on one side: cut the list in two instead.
                if m == r.lowerBound || m == r.upperBound { m = r.lowerBound + r.count / 2 }
                let left = box(r.lowerBound..<m), right = box(m..<r.upperBound)
                boxes[at].first = Int32(boxes.count); boxes[at].count = 0
                todo += [boxes.count, boxes.count + 1]
                boxes += [left, right]
            }
        }
        func ray(_ o: P, _ d: P, _ test: (Int, Float) -> Float) {
            guard !boxes.isEmpty else { return }
            let inv = 1 / d
            var limit = Float.infinity, todo = [0]
            while let at = todo.popLast() {
                let b = boxes[at], a = (b.lo - o) * inv, c = (b.hi - o) * inv, near = simd_min(a, c), far = simd_max(a, c)
                guard max(near.max(), 0) <= min(far.min(), limit) else { continue }
                if b.count == 0 { todo += [Int(b.first), Int(b.first) + 1]; continue }
                for i in Int(b.first)..<Int(b.first + b.count) { limit = test(Int(order[i]), limit) }
            }
        }
        func ball(_ o: P, _ r: Float, _ use: (Int) -> Void) {
            guard !boxes.isEmpty else { return }
            var todo = [0]
            while let at = todo.popLast() {
                let b = boxes[at]
                guard simd_distance_squared(simd_clamp(o, b.lo, b.hi), o) < r * r else { continue }
                if b.count == 0 { todo += [Int(b.first), Int(b.first) + 1]; continue }
                for i in Int(b.first)..<Int(b.first + b.count) { use(Int(order[i])) }
            }
        }
    }
}
