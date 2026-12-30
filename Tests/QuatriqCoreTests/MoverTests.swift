// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
import simd
@testable import QuatriqCore

private typealias P = SIMD3<Float>
private func brick(_ at: P, _ s: P, object: Int = 0, id: Int = 0, filament: Int = 0) -> ModelPart {
    let v = (0..<8).map { at + P($0 & 1 == 0 ? 0 : s.x, $0 & 2 == 0 ? 0 : s.y, $0 & 4 == 0 ? 0 : s.z) }
    var p = ModelPart(id: id, name: "Brick \(id)", filament: filament, corners: [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5].map { v[$0] })
    p.object = object; return p
}
private func model(_ parts: ModelPart...) -> Model { var m = Model(name: "m", parts: parts, filaments: [FileFilament(color: RGB(r: 0, g: 0, b: 0), material: nil)]); m.center(); return m }
private func volume(_ c: [P]) -> Float { stride(from: 0, to: c.count, by: 3).reduce(0) { $0 + simd_dot(c[$1], simd_cross(c[$1 + 1], c[$1 + 2])) / 6 } }
private func near(_ a: P, _ b: P, _ e: Float = 0.01) -> Bool { simd_distance(a, b) < e }

/// #expect takes its condition apart, and can't with calls that change something.
private func yes(_ ok: Bool, _ why: @autoclosure () -> String = "", at: SourceLocation = #_sourceLocation) { #expect(ok, "\(why())", sourceLocation: at) }

@Suite struct Moving {
    @Test func quarterTurnsAreExact() {
        let m = model(brick(.zero, P(10, 20, 30)))
        var v = Mover(m, towerRoom: false)
        for (axis, want) in [(0, P(10, 30, 20)), (1, P(20, 30, 10)), (2, P(30, 20, 10))] { yes(v.turn(degrees: 90, around: axis)); yes(v.things[0].size == want, "\(v.things[0].size)") }
        for _ in 0..<400 { v.turn(degrees: 90, around: 0) }
        yes(v.things[0].size == P(30, 20, 10))
        let b = v.applied(to: m).bounds!
        yes(near(b.min, P(120, 125, 0)) && near(b.max, P(150, 145, 10)))
    }
    @Test func flippingAndMirroringKeepItSolid() {
        let m = model(brick(.zero, P(10, 20, 30)), brick(P(3, 3, 30), P(2, 2, 5)))
        let was = volume(m.parts[0].corners)
        yes(was > 0)
        for axis in 0..<3 {
            var v = Mover(m, towerRoom: false); yes(v.mirror(axis))
            let n = v.applied(to: m)
            yes(abs(volume(n.parts[0].corners) - was) < 1, "mirrored inside out")
            yes(n.bounds!.min.z == 0 && near(n.size, m.size))
        }
        // Mirrored top to bottom, the peg is underneath.
        var v = Mover(m, towerRoom: false); v.mirror(2)
        yes(v.applied(to: m).parts[1].corners.map(\.z).max()! < 5.01)
        var w = Mover(m, towerRoom: false); w.turn(degrees: 180, around: 0)
        yes(w.applied(to: m).parts[1].corners.map(\.z).max()! < 5.01)
    }
    @Test func sizes() {
        let m = model(brick(.zero, P(10, 20, 30)))
        var v = Mover(m, towerRoom: false)
        yes(v.size(0, to: 25, alone: false, 0) && near(v.things[0].size, P(25, 50, 75)) && abs(v.things[0].percent - 250) < 0.01)
        yes(v.scale(to: 100) && near(v.things[0].size, P(10, 20, 30)))
        yes(v.size(2, to: 5, alone: true, 0) && near(v.things[0].size, P(10, 20, 5)))
        yes(!v.size(2, to: 0, alone: true, 0) && !v.size(0, to: 90000, alone: false, 0) && near(v.things[0].size, P(10, 20, 5)))
        // After a turn, a length is the one you see, not the one it had in the file.
        yes(v.turn(degrees: 90, around: 2) && v.size(0, to: 40, alone: true, 0) && near(v.things[0].size, P(40, 10, 5)))
    }
    @Test func layingFlat() {
        // A wedge: the slope goes to the plate.
        let a = P(0, 0, 0), b = P(20, 0, 0), c = P(20, 0, 10), d = P(0, 15, 0), e = P(20, 15, 0), f = P(20, 15, 10)
        let m = model(ModelPart(id: 0, name: "w", filament: 0, corners: [a, b, c, d, f, e, a, d, b, b, d, e, b, e, c, c, e, f, a, c, d, d, c, f]))
        let slope = Array(m.parts[0].corners[18..<21])
        var v = Mover(m, towerRoom: false)
        yes(v.lay(slope[0], slope[1], slope[2], 0) == .done)
        yes(abs(v.contact(0, in: m) - 15 * Float(500).squareRoot()) < 1, "\(v.contact(0, in: m))")
        // The top of a brick with a peg on it: the peg would be underneath.
        let peg = model(brick(.zero, P(10, 20, 30)), brick(P(3, 3, 30), P(2, 2, 5)))
        var w = Mover(peg, towerRoom: false); let top = Array(peg.parts[0].corners[6..<9])
        yes(w.lay(top[0], top[1], top[2], 0) == .sticksOut && w.things[0].turn == matrix_identity_float3x3)
        // It still works on a mirrored one.
        var x = Mover(m, towerRoom: false); x.mirror(0)
        yes(x.lay(slope[0], slope[1], slope[2], 0) == .done && x.contact(0, in: m) > 330)
    }
    private func check(_ m: Model, _ v: Mover, _ what: String) {
        var boxes: [(P, P)] = []
        for t in v.things { for s in t.spots { boxes.append((P(s.x - t.size.x / 2, s.y - t.size.y / 2, 0), P(s.x + t.size.x / 2, s.y + t.size.y / 2, 0))) } }
        for (i, b) in boxes.enumerated() {
            yes(b.0.x > 3.9 && b.0.y > 3.9 && b.1.x < 266.1 && b.1.y < 266.1, "\(what): off the plate")
            if v.keepsTowerRoom { yes(b.0.x >= 59.9 || b.1.y <= 205.1, "\(what): in the tower's corner") }
            for c in boxes.dropFirst(i + 1) { yes(b.0.x >= c.1.x + v.gap - 0.01 || c.0.x >= b.1.x + v.gap - 0.01 || b.0.y >= c.1.y + v.gap - 0.01 || c.0.y >= b.1.y + v.gap - 0.01, "\(what): touching") }
        }
    }
    @Test func copiesStandApart() {
        for (w, d) in [(34, 41), (12, 12), (100, 20), (20, 100), (130, 60), (61, 88)] as [(Float, Float)] { for tower in [false, true] {
            let m = model(brick(.zero, P(w, d, 5)))
            var v = Mover(m, towerRoom: tower)
            for n in [2, 3, 5] where v.room(for: 0) >= n { yes(v.setCount(n, 0)); check(m, v, "\(w)x\(d) x\(n)") }
            let most = v.room(for: 0)
            yes(v.setCount(most, 0) && v.count(0) == most); check(m, v, "\(w)x\(d) full, \(most)")
            yes(most == Mover.most || !v.setCount(most + 1, 0)); yes(v.count(0) == most)
            let n = v.applied(to: m)
            yes(n.pieces == most && n.bounds!.min.x > 3.9 && n.bounds!.max.x < 266.1)
            yes(v.setCount(1, 0) && v.applied(to: m).copies.isEmpty && near((v.applied(to: m).bounds!.min + v.applied(to: m).bounds!.max) / 2, P(135, 135, 2.5)))
        } }
        var v = Mover(model(brick(.zero, P(34, 41, 2))), towerRoom: false); yes(v.room(for: 0) >= 30, "\(v.room(for: 0))")
        v = Mover(model(brick(.zero, P(10, 10, 2))), towerRoom: false); yes(v.room(for: 0) == 100)
        yes(v.setCount(4, 0)); let s = v.things[0].spots
        yes(s[0].x < s[1].x && s[0].y == s[1].y && s[2].y > s[0].y, "two rows of two: \(s)")
    }
    @Test func turningACrowdFindsRoomOrSaysNo() {
        let m = model(brick(.zero, P(120, 20, 5)))
        var v = Mover(m, towerRoom: false); yes(v.setCount(10, 0))
        yes(v.turn(degrees: 90, around: 2)); check(m, v, "turned")
        // A plate full of thin ones standing up. Lying down, they'd need four times the room.
        v = Mover(model(brick(.zero, P(120, 5, 20))), towerRoom: false)
        yes(v.setCount(v.room(for: 0), 0))
        let was = v.things[0].size
        yes(!v.turn(degrees: 90, around: 0) && v.things[0].size == was)
    }
    @Test func thingsMoveOneAtATime() {
        var a = model(brick(P(0, 0, 0), P(20, 20, 10), object: 0, id: 0), brick(P(60, 0, 0), P(20, 40, 10), object: 1, id: 1))
        a.findObjects(); a.center()
        yes(a.objects == [[0], [1]])
        var v = Mover(a, towerRoom: false); let other = v.things[0]
        yes(v.turn(degrees: 90, around: 0, 1) && v.things[0].size == other.size && v.things[0].spots == other.spots && near(v.things[1].size, P(20, 10, 40)))
        yes(v.setCount(3, 1)); check(a, v, "two things")
        let n = v.applied(to: a); yes(n.pieces == 4 && n.copies == [1: n.copies[1]!])
        // Moving again starts from what's there.
        let w = Mover(n, towerRoom: false); yes(w.count(1) == 3 && w.count(0) == 1); check(n, w, "again")
    }
    @Test func piecesPlacedOnPurposeStayTogether() {
        var a = model(brick(.zero, P(20, 20, 10), object: 0, id: 0), brick(P(5, 5, 10), P(5, 5, 5), object: 1, id: 1), brick(P(60, 0, 0), P(20, 40, 10), object: 2, id: 2))
        a.findObjects(); yes(a.objects == [[0, 1], [2]])
        a = model(brick(.zero, P(20, 20, 10), object: 0, id: 0), brick(P(60, 5, 10), P(5, 5, 5), object: 1, id: 1))
        a.findObjects(); yes(a.objects == [[0, 1]])
    }
    /// The color at a point of a painted triangle, by whichever leaf holds it.
    @Test func paintSurvivesAMirror() throws {
        var rng = SystemRandomNumberGenerator()
        let t = [P(0, 0, 0), P(10, 1, 0), P(2, 9, 0)]
        func make(_ depth: Int, _ sides: ClosedRange<Int>) -> Painter.Paint {
            if depth == 0 || Int.random(in: 0..<4, using: &rng) == 0 { return .leaf(Int.random(in: 0...4, using: &rng)) }
            let s = Int.random(in: sides, using: &rng) == 2 ? 2 : Bool.random(using: &rng) ? 1 : 3
            return .split(sides: s, special: s == 3 ? 0 : Int.random(in: 0..<3, using: &rng), (0...s).map { _ in make(depth - 1, sides) })
        }
        func color(_ code: String, _ t: [P], _ at: P) -> Int? {
            for l in PaintCode.leaves(code, t[0], t[1], t[2]) {
                func side(_ a: P, _ b: P) -> Float { (b.x - a.x) * (at.y - a.y) - (b.y - a.y) * (at.x - a.x) }
                let s = [side(l.a, l.b), side(l.b, l.c), side(l.c, l.a)]
                if s.allSatisfy({ $0 > 0.02 }) || s.allSatisfy({ $0 < -0.02 }) { return l.state }
            }
            return nil
        }
        for (sides, limit) in [(1...1, 0.0), (1...3, 0.06)] { var seen = 0, wrong = 0
            for _ in 0..<60 {
                let code = make(3, sides).code, back = Painter.mirrored(code, t)
                for _ in 0..<60 {
                    let u = Float.random(in: 0.01...0.99, using: &rng), v = Float.random(in: 0.01...0.99, using: &rng) * (1 - u), at = t[0] * (1 - u - v) + t[1] * u + t[2] * v
                    if let a = color(code, t, at), let b = color(back, [t[0], t[2], t[1]], at) { seen += 1; if a != b { wrong += 1 } }
                }
            }
            yes(seen > 1000 && Double(wrong) <= limit * Double(seen), "\(sides): \(wrong) of \(seen) wrong")
        }
    }
    @Test func paintedModelMirrors() {
        let m = model(brick(.zero, P(20, 20, 20)))
        let p = Painter(m); p.dab(at: P(130, 125, 15), radius: 4, 1, facing: P(0, 1, 0)); p.finishStroke()
        var q = p.applied(to: m); q.filaments.append(q.filaments[0])
        func area(_ m: Model) -> (Float, P) {
            var a: Float = 0, c = P.zero
            for (i, f) in m.parts[0].paint.enumerated() where f == 1 { let k = m.parts[0].corners[(i * 3)..<(i * 3 + 3)].map { $0 }; let s = simd_length(simd_cross(k[1] - k[0], k[2] - k[0])) / 2; a += s; c += (k[0] + k[1] + k[2]) / 3 * s }
            return (a, c / a)
        }
        var v = Mover(q, towerRoom: false); v.mirror(0)
        let n = v.applied(to: q), was = area(q), now = area(n)
        yes(was.0 > 40 && abs(now.0 - was.0) < 0.1 && near(now.1, P(270 - was.1.x, was.1.y, was.1.z), 0.05))
        // What the slicer gets says the same as what's on screen.
        let again = Painter(n).applied(to: n)
        yes(abs(area(again).0 - was.0) < 1 && near(area(again).1, now.1, 0.1), "\(area(again)) \(now)")
    }
    @Test func requestCarriesCopies() throws {
        let m = model(brick(.zero, P(20, 20, 10))); var v = Mover(m, towerRoom: false); v.setCount(3, 0)
        let r = try SliceRequest(model: v.applied(to: m), map: ToolheadMap([0: 0]), settings: SliceSettings(), toolheads: (0..<4).map { Toolhead(id: $0) })
        yes(r.parts.count == 1 && r.parts[0].object == 0 && r.copies.count == 2 && r.copies.allSatisfy { $0.object == 0 && simd_length($0.offset) > 20 })
    }
}
