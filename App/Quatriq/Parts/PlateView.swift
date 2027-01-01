// SPDX-License-Identifier: AGPL-3.0-only
import SceneKit
import simd
import SwiftUI
import QuatriqCore

/// Says when its size changes, so the camera can be aimed again.
final class PlateCanvas: SCNView {
    var resized: (() -> Void)?
    private var was = CGSize.zero
    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != was { was = bounds.size; resized?() }
    }
}

/// The U1's plate in 3D, with either the model on it or sliced G-code cut at a layer. Drag to turn, pinch to zoom.
struct PlateView: UIViewRepresentable {
    enum Content { case model(Model, colors: [Int: RGB], revision: Int), gcode(GCode, colors: [RGB], layer: Int), empty }
    var content: Content
    /// How much of the bottom is covered by a panel, so the model sits in the part you can see.
    var bottomInset: CGFloat = 0
    /// Set while the model is being painted.
    var brush: Brush?
    /// Set while things are being moved: where each one and its copies stand, which one is picked, and what a tap does.
    var moving: Moving?
    @Environment(\.room) private var room

    struct Brush {
        var painter: Painter, tool: PaintTool, radius: Float
        /// Goes up when something other than a finger on the plate changed the paint, like Undo.
        var refresh: Int
        var filament: @MainActor () -> Int, color: @MainActor (Int) -> RGB, painted: @MainActor () -> Void
    }

    struct Moving { var mover: Mover, picked: Int?, tap: @MainActor (SIMD3<Float>, SIMD3<Float>) -> Void }

    func makeCoordinator() -> Stage { Stage() }
    func makeUIView(context: Context) -> SCNView {
        let v = PlateCanvas()
        v.resized = { [weak stage = context.coordinator] in stage?.aim?() }
        v.scene = context.coordinator.scene
        v.pointOfView = context.coordinator.camera
        v.allowsCameraControl = true
        v.defaultCameraController.interactionMode = .orbitTurntable
        v.defaultCameraController.maximumVerticalAngle = 88
        v.defaultCameraController.minimumVerticalAngle = 2
        v.antialiasingMode = .multisampling4X
        v.rendersContinuously = false
        v.isAccessibilityElement = true
        v.delegate = context.coordinator.gloss
        context.coordinator.hands.attach(to: v)
        return v
    }
    func updateUIView(_ v: SCNView, context: Context) {
        let s = context.coordinator
        s.dress(room, in: v)
        switch content {
        case .empty: s.hands.use(nil); s.show(nil); v.accessibilityLabel = "Empty plate"
        case .model(let m, let c, let r):
            s.show(m, colors: c, revision: r, moving: moving, alone: brush != nil, in: v, inset: bottomInset)
            v.accessibilityLabel = "\(m.name) on the plate"
            s.hands.use(brush, tap: moving?.tap)
        case .gcode(let g, let c, let l):
            s.hands.use(nil)
            s.show(g, colors: c, layer: l, in: v, inset: bottomInset)
            v.accessibilityLabel = "\(g.name), cut at layer \(l + 1) of \(g.layers.count)"
        }
    }
}

/// Everything SceneKit draws. SceneKit is Y up, so the plate's X, Y and Z become X, -Z and Y.
@MainActor final class Stage {
    let scene = SCNScene()
    let camera = SCNNode()
    private(set) lazy var hands = Hands(self)
    let gloss = Gloss(), mirrored = SCNNode()
    var isGlossy = false
    var onPlate: [SCNNode] { [modelNode, wallsNode, topNode, paintNode, wetNode] }
    private let paintNode = SCNNode(), wetNode = SCNNode()
    let plate = SCNNode(), lamp = SCNNode(), glow = SCNNode(), side = SCNNode()
    private let modelNode = SCNNode(), wallsNode = SCNNode(), topNode = SCNNode()
    private var modelKey = "", gcodeKey = "", shownLayer = -1, framed = ""
    var room: Room?
    /// Aims the camera at what was shown last, once the view has its real size.
    private(set) var aim: (() -> Void)?
    private var chunks: [(node: SCNNode, upTo: Int)] = []

    init() {
        let cam = SCNCamera(); cam.fieldOfView = 34; cam.zNear = 5; cam.zFar = 4000
        camera.camera = cam
        scene.rootNode.addChildNode(camera)
        for n in [plate, modelNode, wallsNode, topNode, paintNode, wetNode, mirrored] { scene.rootNode.addChildNode(n) }
        mirrored.scale = SCNVector3(1, -1, 1)

        let sun = lamp; sun.light = SCNLight(); sun.light!.type = .directional; sun.light!.intensity = 780
        sun.light!.castsShadow = true; sun.light!.shadowRadius = 6; sun.light!.shadowSampleCount = 16
        sun.light!.shadowMapSize = CGSize(width: 2048, height: 2048); sun.light!.shadowColor = UIColor(white: 0, alpha: 0.32)
        sun.light!.orthographicScale = 260; sun.light!.maximumShadowDistance = 1200; sun.light!.shadowMode = .deferred
        sun.position = SCNVector3(200, 420, 180); sun.look(at: SCNVector3(135, 0, -135))
        let fill = glow; fill.light = SCNLight(); fill.light!.type = .ambient; fill.light!.intensity = 430
        side.light = SCNLight(); side.light!.type = .directional; side.light!.intensity = 220
        side.position = SCNVector3(-300, 120, 200); side.look(at: SCNVector3(135, 40, -135))
        for n in [sun, fill, side] { scene.rootNode.addChildNode(n) }
        // A soft light that comes along with the camera, so every side has some shape and the shine moves as you turn it.
        let along = SCNNode(); along.light = SCNLight(); along.light!.type = .directional; along.light!.intensity = 170; along.eulerAngles = SCNVector3(-0.35, 0.3, 0); camera.addChildNode(along)

        let slab = SCNBox(width: 278, height: 3, length: 278, chamferRadius: 1.4)
        slab.firstMaterial!.lightingModel = .lambert
        let s = SCNNode(geometry: slab); s.position = SCNVector3(135, -1.56, -135); s.name = "slab"
        var pts: [SCNVector3] = []
        for i in 0...10 {
            let v = Float(i) * 27
            pts += [SCNVector3(v, 0.04, 0), SCNVector3(v, 0.04, -270), SCNVector3(0, 0.04, -v), SCNVector3(270, 0.04, -v)]
        }
        let grid = SCNGeometry(sources: [SCNGeometrySource(vertices: pts)], elements: [SCNGeometryElement(indices: Array(0..<Int32(pts.count)), primitiveType: .line)])
        grid.firstMaterial!.lightingModel = .constant
        let g = SCNNode(geometry: grid); g.name = "grid"; g.castsShadow = false
        plate.addChildNode(s); plate.addChildNode(g)
        frame(center: SCNVector3(135, 40, -135), size: 200, viewport: CGSize(width: 400, height: 800), inset: 0)
    }

    func look(at c: SCNVector3, size: Float, viewport: CGSize) { frame(center: c, size: size, viewport: viewport, inset: 0) }
    /// A model that won't change, for a picture.
    func put(_ m: Model, colors: [Int: RGB]) {
        let p = Painter(m)
        for (f, g) in Self.solids(p.faces(0..<p.count), lift: 0) { g.firstMaterial?.diffuse.contents = (colors[f] ?? RGB(r: 185, g: 186, b: 189)).lit; modelNode.addChildNode(SCNNode(geometry: g)) }
    }

    /// Points the camera so the thing fills the visible part of the screen above any panel.
    private func frame(center c: SCNVector3, size: Float, tilt: Float = 24, viewport: CGSize, inset: CGFloat) {
        let w = Float(max(viewport.width, 1)), h = Float(max(viewport.height, 1)), open = max(0.3, 1 - Float(inset) / h)
        let tall = tan(Float(34) * .pi / 360)              // half the field of view, along the longer side of the view
        let across = w > h ? tall : tall * w / h, down = (w > h ? tall * h / w : tall) * open
        let far = max(size * 0.62 / across, size * 0.62 / down) + size * 0.35
        camera.camera!.projectionDirection = w > h ? .horizontal : .vertical
        var az = Float(-62) * .pi / 180, el = tilt * .pi / 180
        #if DEBUG
        // -turn 30 -tip 60: another angle, for pictures.
        let d = UserDefaults.standard; az += d.float(forKey: "turn") * .pi / 180; if d.float(forKey: "tip") > 0 { el = d.float(forKey: "tip") * .pi / 180 }
        #endif
        let dir = SCNVector3(cos(az) * cos(el), sin(el), -sin(az) * cos(el))
        // Look a little below the model, which lifts it above the panel.
        let drop = far * (w > h ? tall * h / w : tall) * (1 - open)
        let at = SCNVector3(c.x, c.y - drop, c.z)
        camera.position = SCNVector3(at.x + dir.x * far, at.y + dir.y * far, at.z + dir.z * far)
        camera.look(at: at)
    }
    private func reframe(_ key: String, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>, in v: SCNView, inset: CGFloat) {
        aim = { [weak self, weak v] in if let v { self?.reframe(key, lo, hi, in: v, inset: inset) } }
        let k = "\(key)|\(Int(v.bounds.width))x\(Int(v.bounds.height))|\(Int(inset / 20))"
        guard k != framed, v.bounds.width > 10 else { return }
        framed = k
        let c = (lo + hi) / 2, d = hi - lo
        let at = SCNVector3(c.x, c.z, -c.y)
        frame(center: at, size: max(40, max(d.z, (d.x * d.x + d.y * d.y).squareRoot() * 0.92)), tilt: d.z < 0.25 * max(d.x, d.y) ? 48 : 24, viewport: v.bounds.size, inset: inset)
        v.pointOfView = camera
        v.defaultCameraController.target = at
    }

    func show(_ none: Never?) { for n in [modelNode, wallsNode, topNode] { n.childNodes.forEach { $0.removeFromParentNode() }; n.geometry = nil }; modelKey = ""; gcodeKey = ""; chunks = []; reflect() }

    // MARK: Model

    /// `alone` leaves the copies out, since painting one paints them all.
    func show(_ m: Model, colors: [Int: RGB], revision: Int, moving: PlateView.Moving?, alone: Bool, in v: SCNView, inset: CGFloat) {
        if !gcodeKey.isEmpty { show(nil) }
        let key = "m\(revision)"
        if key != modelKey {
            modelKey = key
            modelNode.childNodes.forEach { $0.removeFromParentNode() }
            shapes = m.objects.map { o in
                var one = m; one.parts = o.map { m.parts[$0] }
                let all = Painter(one)
                return Self.solids(all.faces(0..<all.count), lift: 0)
            }
            things = m.objects.map { m.copies[m.parts[$0[0]].object] ?? [] }
            box = m.bounds
        }
        for (i, s) in shapes.enumerated() { for (f, g) in s {
            let c = (colors[f] ?? RGB(r: 185, g: 186, b: 189)).lit
            // Everything but the picked thing fades into the plate.
            g.firstMaterial?.diffuse.contents = moving?.picked.map { $0 == i } ?? true ? c : c.faded(toward: room.map { CGFloat($0.colors.plate.g) / 255 } ?? 0.80)
        } }
        let places: [[SCNMatrix4]] = if let v = moving?.mover { v.things.map { t in t.spots.indices.map { Self.stage(t.place($0)) } } }
            else { things.map { c in [SCNMatrix4Identity] + (alone ? [] : c).map { SCNMatrix4MakeTranslation($0.x, 0, -$0.y) } } }
        // Copies share the shape's mesh, so there can be many of them.
        while modelNode.childNodes.count < places.count { modelNode.addChildNode(SCNNode()) }
        let isMoving = moving != nil && wasMoving
        wasMoving = moving != nil
        SCNTransaction.begin(); SCNTransaction.animationDuration = isMoving ? 0.22 : 0
        for (i, p) in places.enumerated() {
            let group = modelNode.childNodes[i]
            for n in group.childNodes.dropFirst(p.count) { n.removeFromParentNode() }
            for k in group.childNodes.count..<max(p.count, group.childNodes.count) {
                let n = SCNNode(); for g in shapes[i].values { n.addChildNode(SCNNode(geometry: g)) }
                // A new copy slides out from the first.
                SCNTransaction.begin(); SCNTransaction.disableActions = true; n.transform = isMoving && k > 0 ? group.childNodes[0].transform : p[k]; SCNTransaction.commit()
                group.addChildNode(n)
            }
            for (n, t) in zip(group.childNodes, p) { n.transform = t }
        }
        SCNTransaction.commit()
        reflect()
        if let m = moving?.mover {
            // The view steps back when things spread out, and otherwise stays where it was turned to.
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for t in m.things { for s in t.spots { lo = simd_min(lo, SIMD3(s.x - t.size.x / 2, s.y - t.size.y / 2, 0)); hi = simd_max(hi, SIMD3(s.x + t.size.x / 2, s.y + t.size.y / 2, t.size.z)) } }
            reframe("move\(Int((log(simd_length(hi - lo)) * 4).rounded()))", lo, hi, in: v, inset: inset)
        } else if let b = box { reframe(key, b.min, b.max, in: v, inset: inset) }
    }
    /// The model on its own, seen from the front corner, for the U1's screen. Clear around it, like Snapmaker's.
    static func picture(of m: Model, colors: [Int: RGB], size: Int) -> Data? {
        guard let b = m.bounds, let gpu = MTLCreateSystemDefaultDevice() else { return nil }
        let s = Stage()
        s.plate.isHidden = true; s.scene.background.contents = UIColor.clear
        for o in m.objects {
            var one = m; one.parts = o.map { m.parts[$0] }
            let p = Painter(one), g = solids(p.faces(0..<p.count), lift: 0)
            for (f, g) in g {
                // Black would vanish on a dark screen, so it comes up a step.
                let c = colors[f] ?? RGB(r: 185, g: 186, b: 189)
                g.firstMaterial?.diffuse.contents = c.luminance < 0.04 ? c.lit.faded(toward: 0.42, by: 0.45) : c.lit
            }
            for at in [.zero] + (m.copies[m.parts[o[0]].object] ?? []) {
                let n = SCNNode(); for q in g.values { n.addChildNode(SCNNode(geometry: q)) }
                n.position = SCNVector3(at.x, 0, -at.y); s.modelNode.addChildNode(n)
            }
        }
        let c = (b.min + b.max) / 2, d = b.max - b.min
        s.frame(center: SCNVector3(c.x, c.z, -c.y), size: max(d.z, simd_length(SIMD2(d.x, d.y))) * 0.74, tilt: d.z < 0.25 * max(d.x, d.y) ? 48 : 24, viewport: CGSize(width: size, height: size), inset: 0)
        let r = SCNRenderer(device: gpu); r.scene = s.scene; r.pointOfView = s.camera
        return r.snapshot(atTime: 0, with: CGSize(width: size, height: size), antialiasingMode: .multisampling4X).pngData()
    }

    private var shapes: [[Int: SCNGeometry]] = [], things: [[SIMD2<Float>]] = [], box: (min: SIMD3<Float>, max: SIMD3<Float>)?, wasMoving = false
    /// A plate matrix (Z up) for SceneKit (Y up).
    private static func stage(_ m: simd_float4x4) -> SCNMatrix4 {
        let s = simd_float4x4(rows: [SIMD4(1, 0, 0, 0), SIMD4(0, 0, 1, 0), SIMD4(0, -1, 0, 0), SIMD4(0, 0, 0, 1)])
        return SCNMatrix4(s * m * s.transpose)
    }
    /// One mesh for each filament. `lift` raises it off the surface, so fresh paint covers what's under it.
    private static func solids(_ faces: [Painter.Face], lift: Float) -> [Int: SCNGeometry] {
        var by: [Int: (p: [SCNVector3], n: [SCNVector3])] = [:]
        func put(_ p: SIMD3<Float>, _ n: SIMD3<Float>, _ o: inout (p: [SCNVector3], n: [SCNVector3])) {
            let q = p + n * lift
            o.p.append(SCNVector3(q.x, q.z, -q.y)); o.n.append(SCNVector3(n.x, n.z, -n.y))
        }
        for f in faces { put(f.a, f.na, &by[f.filament, default: ([], [])]); put(f.b, f.nb, &by[f.filament, default: ([], [])]); put(f.c, f.nc, &by[f.filament, default: ([], [])]) }
        return by.mapValues { o in
            let g = SCNGeometry(sources: [SCNGeometrySource(vertices: o.p), SCNGeometrySource(normals: o.n)], elements: [SCNGeometryElement(indices: Array(0..<Int32(o.p.count)), primitiveType: .triangles)])
            g.firstMaterial = plastic(); return g
        }
    }
    private static func plastic() -> SCNMaterial {
        let m = SCNMaterial(); m.lightingModel = .blinn; m.specular.contents = UIColor(white: 0.22, alpha: 1); m.shininess = 0.25; m.isDoubleSided = true; m.shaderModifiers = reflected
        return m
    }
    /// Paint that isn't on the model yet: the finished strokes, or the one under the finger, a hair above them.
    func showPaint(_ faces: [Painter.Face], wet: Bool, color: (Int) -> RGB) {
        let n = wet ? wetNode : paintNode
        n.childNodes.forEach { $0.removeFromParentNode() }
        for (f, g) in Self.solids(faces, lift: wet ? 0.04 : 0.02) {
            g.firstMaterial!.diffuse.contents = color(f).lit
            let c = SCNNode(geometry: g); c.castsShadow = false; n.addChildNode(c)
        }
        reflect()
    }

    // MARK: Sliced layers

    func show(_ g: GCode, colors: [RGB], layer: Int, in v: SCNView, inset: CGFloat) {
        let key = "g\(g.name)\(g.lines.count)"
        if key != gcodeKey { show(nil); gcodeKey = key; shownLayer = -1; buildWalls(g, colors) }
        if layer != shownLayer {
            shownLayer = layer
            for c in chunks { c.node.isHidden = c.upTo > layer }
            buildTop(g, colors, layer)
            reflect()
        }
        var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
        for l in g.lines where l.kind != .other && l.kind != .tower && l.kind != .brim { lo = simd_min(lo, SIMD3(simd_min(l.a, l.b), 0)); hi = simd_max(hi, SIMD3(simd_max(l.a, l.b), 0)) }
        guard lo.x.isFinite else { return }
        hi.z = g.layers.last?.z ?? 10
        reframe(key, lo, hi, in: v, inset: inset)
    }

    private func add(_ pts: [SCNVector3], _ nor: [SCNVector3], _ idx: [Int32], _ color: RGB, to parent: SCNNode) -> SCNNode {
        let g = SCNGeometry(sources: [SCNGeometrySource(vertices: pts), SCNGeometrySource(normals: nor)], elements: [SCNGeometryElement(indices: idx, primitiveType: .triangles)])
        let m = SCNMaterial(); m.lightingModel = .blinn; m.isDoubleSided = true; m.diffuse.contents = color.layered
        m.specular.contents = UIColor(white: 0.20, alpha: 1); m.shininess = 0.18   // the soft sheen of printed lines, which moves as it turns
        m.shaderModifiers = Self.reflected
        m.multiply.contents = UIColor(white: 0.74, alpha: 1)   // floors face the light square on, and would wash out
        g.firstMaterial = m
        let n = SCNNode(geometry: g); parent.addChildNode(n); return n
    }

    /// What can be seen of every layer: a standing strip for each line on the outside, and a flat one for each that
    /// shows from above, like floors, tops, ledges and the brim. Layers are joined into groups so tall prints stay quick; the group being cut is redrawn by `buildTop`.
    private var group = 1
    private func buildWalls(_ g: GCode, _ colors: [RGB]) {
        group = max(1, g.layers.count / 60)
        var i = 0
        while i < g.layers.count {
            let last = min(i + group, g.layers.count) - 1
            for (t, s) in strips(g, i...last) {
                chunks.append((add(s.p, s.n, s.i, t < colors.count ? colors[t] : RGB(r: 185, g: 186, b: 189), to: wallsNode), last))
            }
            i += group
        }
    }
    private typealias Strips = (p: [SCNVector3], n: [SCNVector3], i: [Int32])
    private func strips(_ g: GCode, _ r: ClosedRange<Int>) -> [Int: Strips] {
        var out: [Int: Strips] = [:]
        for li in r {
            let l = g.layers[li], top = l.z, low = li == 0 ? 0 : g.layers[li - 1].z
            for k in l.lines {
                let s = g.lines[k]
                let stands = s.kind == .outerWall || s.kind == .support || s.kind == .tower
                guard stands || s.shows else { continue }
                let d = s.b - s.a, len = simd_length(d)
                guard len > 0.05 else { continue }
                if s.outA != .zero {
                    // The outside of the bead, and its top in from there.
                    let a = s.a + s.outA, b = s.b + s.outB, o = simd_normalize(s.outA + s.outB)
                    Self.stand([SCNVector3(a.x, low, -a.y), SCNVector3(b.x, low, -b.y), SCNVector3(b.x, top, -b.y), SCNVector3(a.x, top, -a.y)], SCNVector3(o.x, 0, -o.y), into: &out[Int(s.tool), default: ([], [], [])])
                    if s.shows { Self.lay([a, b, s.b - s.outB, s.a - s.outA], at: top, into: &out[Int(s.tool), default: ([], [], [])]) }
                    continue
                }
                if s.shows { Self.lay(s, at: top, into: &out[Int(s.tool), default: ([], [], [])]) }
                guard stands else { continue }
                let n = SCNVector3(d.y / len, 0, d.x / len)
                Self.stand([SCNVector3(s.a.x, low, -s.a.y), SCNVector3(s.b.x, low, -s.b.y), SCNVector3(s.b.x, top, -s.b.y), SCNVector3(s.a.x, top, -s.a.y)], n, into: &out[Int(s.tool), default: ([], [], [])])
            }
        }
        return out
    }

    private static func stand(_ q: [SCNVector3], _ n: SCNVector3, into o: inout Strips) {
        let b = Int32(o.p.count)
        o.p += q; o.n += [n, n, n, n]; o.i += [b, b + 1, b + 2, b, b + 2, b + 3]
    }
    /// One line lying flat, at its real width.
    private static func lay(_ s: GCode.Line, at z: Float, into o: inout Strips) {
        let d = s.b - s.a, w = SIMD2(-d.y, d.x) / simd_length(d) * s.width * 0.5
        lay([s.a + w, s.b + w, s.b - w, s.a - w], at: z, into: &o)
    }
    private static func lay(_ q: [SIMD2<Float>], at z: Float, into o: inout Strips) {
        let b = Int32(o.p.count)
        // Tipped a little away from the light. Straight up, a floor and the wall in front of it would be the same shade.
        let up = SCNVector3(0, 0.96, -0.28)
        for q in q { o.p.append(SCNVector3(q.x, z, -q.y)) }
        // Wound to face up. Seen from their back, the lights would treat them as facing down.
        o.n += [up, up, up, up]; o.i += [b, b + 2, b + 1, b, b + 3, b + 2]
    }

    /// The layer being looked at, every line at its real width, plus the walls of its unfinished group.
    private func buildTop(_ g: GCode, _ colors: [RGB], _ layer: Int) {
        topNode.childNodes.forEach { $0.removeFromParentNode() }
        guard g.layers.indices.contains(layer) else { return }
        let from = layer / group * group
        if min(from + group, g.layers.count) - 1 != layer {
            for (t, s) in strips(g, from...layer) { _ = add(s.p, s.n, s.i, t < colors.count ? colors[t] : RGB(r: 185, g: 186, b: 189), to: topNode) }
        }
        var flat: [Int: Strips] = [:]
        let l = g.layers[layer]
        for k in l.lines {
            let s = g.lines[k]
            guard simd_distance(s.a, s.b) > 0.02 else { continue }
            Self.lay(s, at: l.z + 0.03, into: &flat[Int(s.tool), default: ([], [], [])])
        }
        for (t, s) in flat { _ = add(s.p, s.n, s.i, t < colors.count ? colors[t] : RGB(r: 185, g: 186, b: 189), to: topNode) }
    }
}
