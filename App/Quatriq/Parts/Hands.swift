// SPDX-License-Identifier: AGPL-3.0-only
import SceneKit
import SwiftUI
import QuatriqCore

enum PaintTool: String, CaseIterable, Identifiable {
    case part, surface, brush
    var id: String { rawValue }
    var name: String { switch self { case .part: "Part"; case .surface: "Surface"; case .brush: "Brush" } }
    var hint: String {
        switch self {
        case .part: "Tap a part to color all of it."
        case .surface: "Tap a surface. The color stops at its edges."
        case .brush: "Draw on the model. Drag beside it to turn it."
        }
    }
}

/// Fingers on the plate while painting. A drag that starts on the model paints; one that starts beside it, or uses two
/// fingers, still turns the view.
@MainActor final class Hands: NSObject, UIGestureRecognizerDelegate {
    private unowned let stage: Stage
    private weak var view: SCNView?
    private var brush: PlateView.Brush?
    private var done: Set<Int> = [], wet: Set<Int> = [], last = CGPoint.zero, drawn = Date.distantPast
    private lazy var drag = UIPanGestureRecognizer(target: self, action: #selector(dragged))
    private lazy var tap = UITapGestureRecognizer(target: self, action: #selector(tapped))

    init(_ s: Stage) { stage = s }

    func attach(to v: SCNView) {
        view = v
        drag.maximumNumberOfTouches = 1
        for g in [drag, tap] as [UIGestureRecognizer] { g.delegate = self; g.isEnabled = false; v.addGestureRecognizer(g) }
    }

    private var touch: (@MainActor (SIMD3<Float>, SIMD3<Float>) -> Void)?
    func use(_ b: PlateView.Brush?, tap t: (@MainActor (SIMD3<Float>, SIMD3<Float>) -> Void)? = nil) {
        touch = t
        let same = b?.painter === brush?.painter, stale = b?.refresh != brush?.refresh
        brush = b
        drag.isEnabled = b?.tool == .brush; tap.isEnabled = b != nil || t != nil
        if !same { done = b?.painter.changed ?? []; wet = []; show(wet: true); show(wet: false) } else if stale { show(wet: false) }
    }

    private func show(wet w: Bool) {
        guard let b = brush else { stage.showPaint([], wet: w) { _ in RGB(r: 0, g: 0, b: 0) }; return }
        stage.showPaint(b.painter.faces(w ? wet : done), wet: w, color: b.color)
    }

    /// The model under a point on the screen, and the way the eye is looking there. The plate's X, Y, Z are X, -Z, Y here.
    private func look(_ at: CGPoint) -> (hit: Painter.Hit, view: SIMD3<Float>)? {
        guard let b = brush, let (near, d) = sight(at) else { return nil }
        return b.painter.hit(from: near, toward: d).map { ($0, d) }
    }
    private func sight(_ at: CGPoint) -> (SIMD3<Float>, SIMD3<Float>)? {
        guard let v = view else { return nil }
        func plate(_ z: Float) -> SIMD3<Float> { let p = v.unprojectPoint(SCNVector3(Float(at.x), Float(at.y), z)); return SIMD3(p.x, -p.z, p.y) }
        let near = plate(0)
        return (near, simd_normalize(plate(1) - near))
    }

    private func dab(_ at: CGPoint, _ b: PlateView.Brush, _ filament: Int) {
        guard let l = look(at) else { return }
        wet.formUnion(b.painter.dab(at: l.hit.point, radius: b.radius, filament, facing: l.view))
    }
    private func finish(_ b: PlateView.Brush) {
        b.painter.finishStroke()
        done.formUnion(wet); wet = []
        show(wet: false); show(wet: true)
        b.painted()
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        if let touch, let (o, d) = sight(g.location(in: view)) { touch(o, d); return }
        guard let b = brush, let l = look(g.location(in: view)) else { return }
        let f = b.filament()
        switch b.tool {
        case .part: wet.formUnion(b.painter.paintPart(at: l.hit.triangle, f))
        case .surface: wet.formUnion(b.painter.paintSurface(at: l.hit.triangle, f))
        case .brush: wet.formUnion(b.painter.dab(at: l.hit.point, radius: b.radius, f, facing: l.view))
        }
        finish(b)
    }

    @objc private func dragged(_ g: UIPanGestureRecognizer) {
        guard let b = brush, let v = view else { return }
        let at = g.location(in: v), f = b.filament()
        if g.state == .began { let t = g.translation(in: v); last = CGPoint(x: at.x - t.x, y: at.y - t.y); dab(last, b, f) }
        // A quick finger skips across the screen, so the gap is filled in.
        let far = hypot(at.x - last.x, at.y - last.y), n = min(60, max(1, Int((far / 4).rounded(.up))))
        for i in 1...n { let k = CGFloat(i) / CGFloat(n); dab(CGPoint(x: last.x + (at.x - last.x) * k, y: last.y + (at.y - last.y) * k), b, f) }
        last = at
        if g.state == .ended || g.state == .cancelled || g.state == .failed { finish(b) }
        else if Date().timeIntervalSince(drawn) > 0.03 { show(wet: true); drawn = Date() }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === drag else { return true }
        let at = drag.location(in: view), t = drag.translation(in: view)
        return look(CGPoint(x: at.x - t.x, y: at.y - t.y)) != nil
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy o: UIGestureRecognizer) -> Bool { g === drag && o !== tap && o.view === view }
}
