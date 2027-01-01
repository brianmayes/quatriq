// SPDX-License-Identifier: AGPL-3.0-only
import SceneKit
import SwiftUI
import QuatriqCore

/// The theme in use, settled for light or dark and for the spools that are loaded.
struct Room: Equatable {
    var theme = Theme.studio, dark = false, spool = RGB(r: 240, g: 113, b: 31)
    var colors: Theme.Palette { theme.palette(dark: dark, spool: spool) }
    var button: Color { theme == .studio ? Color(uiColor: .label) : colors.button.color }
    var onButton: Color { theme == .studio ? Color(uiColor: .systemBackground) : colors.onButton.color }
    var paper: Color { theme == .studio ? Color(uiColor: .systemBackground) : colors.paper.color }
    /// A switch that's on. On a dark plain one it's mid-gray, since the knob is white in both.
    var switchOn: Color { dark && [.studio, .glass, .carbon, .blueprint, .night].contains(theme) ? theme == .blueprint ? RGB(r: 92, g: 146, b: 214).color : Color(white: 0.56) : button }
    var sky: LinearGradient { LinearGradient(colors: [colors.skyTop.color, colors.skyBottom.color], startPoint: .top, endPoint: .bottom) }
}

extension EnvironmentValues { @Entry var room = Room() }

/// A form in the theme's colors. `isPage` is for one that fills the screen instead of a sheet.
struct RoomForm<Content: View>: View {
    @Environment(\.room) private var room
    var isPage = false
    @ViewBuilder var content: Content
    var body: some View {
        if room.theme == .studio { Form { content } } else {
            Form { Group { content }.listRowBackground(row) }
                .scrollContentBackground(.hidden)
                .background { if room.theme == .glass { if isPage { room.sky.ignoresSafeArea() } } else { room.colors.sheet.color.ignoresSafeArea() } }
        }
    }
    @ViewBuilder private var row: some View { if room.theme == .glass { Rectangle().fill(room.dark ? Color.white.opacity(0.09) : .white.opacity(0.6)) } else { room.colors.row.color } }
}

private struct RoomSheet: ViewModifier {
    @Environment(\.room) private var room
    func body(content: Content) -> some View {
        switch room.theme {
        case .studio: content.presentationBackground(Color(uiColor: .systemGroupedBackground))
        case .glass: content.presentationBackground(.regularMaterial)
        default: content.presentationBackground(room.colors.sheet.color)
        }
    }
}
/// The check that closes a sheet. The system would draw it in white, even on a pale button.
struct DoneButton: View {
    @Environment(\.room) private var room
    var action: () -> Void
    private var check: UIImage { UIImage(systemName: "checkmark", withConfiguration: UIImage.SymbolConfiguration(textStyle: .body).applying(UIImage.SymbolConfiguration(weight: .medium)))!.withTintColor(UIColor(room.onButton), renderingMode: .alwaysOriginal) }
    var body: some View { Button(action: action) { Label { Text("Done") } icon: { Image(uiImage: check) } } }
}
private struct SwitchTint: ViewModifier { @Environment(\.room) private var room; func body(content: Content) -> some View { content.tint(room.switchOn) } }
extension View {
    func roomSheet() -> some View { modifier(RoomSheet()) }
    func switchTint() -> some View { modifier(SwitchTint()) }
}

// MARK: The plate

extension Stage {
    /// Dresses the plate, the light and the background.
    func dress(_ r: Room, in v: SCNView?) {
        guard r != room else { return }
        let first = room == nil
        room = r
        let c = r.colors, dark = r.dark || r.theme.isAlwaysDark
        SCNTransaction.begin(); SCNTransaction.animationDuration = first ? 0 : 0.45
        v?.backgroundColor = c.skyBottom.ui
        scene.background.contents = c.skyTop == c.skyBottom ? c.skyTop.ui : Surface.sky(c.skyTop, c.skyBottom)

        let top = SCNMaterial(), edge = SCNMaterial()
        for m in [top, edge] { m.lightingModel = .lambert }
        top.diffuse.contents = c.plate.ui; edge.diffuse.contents = c.plate.mixed(dark ? RGB(r: 255, g: 255, b: 255) : RGB(r: 0, g: 0, b: 0), 0.08).ui
        var grid: UIColor? = c.line.ui, mirror: CGFloat = 0, glancing: CGFloat = 0, tiles: Float = 1
        var sunny: CGFloat = 780, around: CGFloat = 430, rim: CGFloat = 220, shade: CGFloat = 0.32
        var sunColor = UIColor.white, rimColor = UIColor.white, from = SCNVector3(200, 420, 180)
        switch r.theme {
        case .studio, .spool: break
        case .glass:
            top.lightingModel = .blinn; top.specular.contents = UIColor(white: 0.5, alpha: 1); top.shininess = 0.6
            edge.diffuse.contents = c.plate.mixed(RGB(r: 255, g: 255, b: 255), dark ? 0.35 : 0.6).ui
            mirror = 0.10; glancing = 0.80; shade = 0.18
        case .gold:
            for m in [top, edge] { m.lightingModel = .physicallyBased; m.metalness.contents = 1.0; m.diffuse.contents = UIColor(red: 0.86, green: 0.66, blue: 0.33, alpha: 1); m.roughness.contents = 0.42 }
            top.diffuse.contents = Surface.gold; top.roughness.contents = Surface.rough; top.normal.contents = Surface.bumps; top.normal.intensity = 0.4; tiles = 3
            grid = nil; sunColor = UIColor(red: 1, green: 0.965, blue: 0.90, alpha: 1); rim = 260
        case .blueprint:
            top.lightingModel = .constant; top.diffuse.contents = Surface.blueprint(paper: c.plate, line: c.line); grid = nil; shade = 0.22
        case .carbon:
            top.lightingModel = .blinn; top.diffuse.contents = Surface.weave; top.specular.contents = Surface.weaveShine; top.shininess = 0.22
            grid = nil; mirror = 0.04; glancing = 0.36; tiles = 32; rim = 340
        case .night:
            // One lamp over the front of the plate, and the glow of the room behind it.
            from = SCNVector3(110, 430, 40); sunColor = UIColor(red: 0.93, green: 0.965, blue: 1, alpha: 1); sunny = 960; around = 170; rim = 300
            rimColor = UIColor(red: 0.62, green: 0.76, blue: 1, alpha: 1); mirror = 0.10; glancing = 0.80; shade = 0.55
        }
        for p in [top.diffuse, top.roughness, top.normal, top.specular] { p.mipFilter = .linear; p.maxAnisotropy = 16; p.wrapS = .repeat; p.wrapT = .repeat; p.contentsTransform = SCNMatrix4MakeScale(tiles, tiles, 1) }
        // Only the gold looks at this. Everything else is lit by the lamps.
        scene.lightingEnvironment.contents = r.theme == .gold ? Surface.softboxes : nil; scene.lightingEnvironment.intensity = dark ? 1.15 : 1.4
        let slab = plate.childNode(withName: "slab", recursively: false)!
        // Looking into a glossy plate, its underside would be in the way.
        let under = SCNMaterial(); under.colorBufferWriteMask = []; under.writesToDepthBuffer = false
        slab.geometry!.materials = [edge, edge, edge, edge, top, mirror > 0 ? under : edge]
        let g = plate.childNode(withName: "grid", recursively: false)!
        g.isHidden = grid == nil; if let grid { g.geometry!.firstMaterial!.diffuse.contents = grid }
        isGlossy = mirror > 0
        gloss.shine(isGlossy ? top : nil, flat: mirror, edge: glancing); gloss.look(from: camera); reflect()
        lamp.light!.intensity = sunny; lamp.light!.color = sunColor; lamp.light!.shadowColor = UIColor(white: 0, alpha: shade)
        lamp.position = from; lamp.look(at: SCNVector3(135, 0, -135))
        glow.light!.intensity = around; side.light!.intensity = rim; side.light!.color = rimColor
        SCNTransaction.commit()
    }

    /// The reflection in a glossy plate: everything on it again, upside down underneath. Made again whenever that changes.
    func reflect() {
        mirrored.childNodes.forEach { $0.removeFromParentNode() }
        guard isGlossy else { return }
        for n in onPlate { let c = n.clone(); c.enumerateHierarchy { q, _ in q.castsShadow = false }; mirrored.addChildNode(c) }
    }
    /// For anything that can stand on the plate. Its reflection is only seen through the plate, and is lit like the real one.
    static let reflected: [SCNShaderModifierEntryPoint: String] = [.surface: """
    #pragma body
    float3 at = (scn_frame.inverseViewTransform * float4(_surface.position, 1.0)).xyz;
    if (at.y < -0.07) {
        float3 eye = scn_frame.inverseViewTransform[3].xyz;
        float2 q = eye.xz + (at.xz - eye.xz) * (eye.y / (eye.y - at.y));
        if (q.x < 0.0 || q.x > 270.0 || q.y > 0.0 || q.y < -270.0) discard_fragment();
        float3 n = (scn_frame.inverseViewTransform * float4(_surface.normal, 0.0)).xyz, v = eye - at;
        n.y = -n.y; v.y = -v.y;
        if (dot(n, v) < 0.0) n = -n;
        _surface.normal = normalize((scn_frame.viewTransform * float4(n, 0.0)).xyz);
    }
    """]

    /// A theme's card: the sample bird on its plate.
    static func card(_ r: Room, bird: Model, colors: [Int: RGB], size: CGSize) -> UIImage? {
        guard let b = bird.bounds, let gpu = MTLCreateSystemDefaultDevice() else { return nil }
        let s = Stage(); s.dress(r, in: nil); s.put(bird, colors: colors); s.reflect()
        let c = (b.min + b.max) / 2
        s.look(at: SCNVector3(c.x, c.z * 0.86, -c.y), size: 124, viewport: size)
        s.gloss.look(from: s.camera)
        let q = SCNRenderer(device: gpu); q.scene = s.scene; q.pointOfView = s.camera
        return q.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}

/// Glossy plates reflect a little when you look straight down at them, and a lot when you look along them.
final class Gloss: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var skin: SCNMaterial?, flat: CGFloat = 0, edge: CGFloat = 0
    func shine(_ m: SCNMaterial?, flat f: CGFloat, edge e: CGFloat) { lock.withLock { skin = m; flat = f; edge = e } }
    func look(from n: SCNNode) {
        lock.withLock {
            guard let skin else { return }
            let down = CGFloat(min(1, abs(n.presentation.worldFront.y)))   // 1 straight down, 0 along the plate
            let k = min(0.9, flat + edge * pow(1 - down, 2.6))
            // The reflection is under the plate, so the plate thins out to show it.
            if abs(skin.transparency - (1 - k)) > 0.002 { SCNTransaction.begin(); SCNTransaction.disableActions = true; skin.transparency = 1 - k; SCNTransaction.commit() }
        }
    }
    func renderer(_ r: any SCNSceneRenderer, updateAtTime t: TimeInterval) { if let n = r.pointOfView { look(from: n) } }
}

/// The pictures on the plates, drawn once.
@MainActor enum Surface {
    private static var skies: [String: UIImage] = [:], prints: [String: UIImage] = [:]
    static func sky(_ a: RGB, _ b: RGB) -> UIImage {
        let k = "\(a)\(b)"; if let i = skies[k] { return i }
        let i = draw(CGSize(width: 8, height: 512)) { c, s in
            let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [a.ui.cgColor, b.ui.cgColor] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: s.height), options: [])
        }
        skies[k] = i; return i
    }
    /// Gold coating, rough like a textured plate: the color barely changes, and the bumps catch the light. One small square, repeated.
    static let gold = grain(seed: 7) { n, _ in let v = 0.95 + 0.05 * n; return (0.83 * v, 0.62 * v, 0.29 * v) }
    static let rough = grain(seed: 11) { n, m in let v = m > 0.985 ? 0.12 : 0.25 + 0.08 * n; return (v, v, v) }
    static let bumps = grain(seed: 5) { n, m in (0.5 + 0.22 * (n - 0.5), 0.5 + 0.22 * (m - 0.5), 1) }
    /// What the gold reflects: a dark room with soft lights all around it.
    static let softboxes = draw(CGSize(width: 1024, height: 512)) { c, s in
            let hi = UIColor(red: 1, green: 0.95, blue: 0.86, alpha: 1)
            func fade(_ r: CGRect, _ a: CGFloat) {
                c.saveGState(); c.setShadow(offset: .zero, blur: 46, color: hi.withAlphaComponent(a).cgColor); c.setFillColor(hi.withAlphaComponent(a).cgColor); c.fill(r); c.restoreGState()
            }
            let g = CGGradient(colorsSpace: nil, colors: [UIColor(white: 0.30, alpha: 1).cgColor, UIColor(white: 0.12, alpha: 1).cgColor, UIColor(white: 0.03, alpha: 1).cgColor] as CFArray, locations: [0, 0.5, 1])!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: s.height), options: [])
            // Low enough to be seen in a plate looked at from the front, with dark between them, so the plate shades from bright to deep.
            for i in 0..<8 { fade(CGRect(x: CGFloat(i) * 128 + 20, y: 150, width: 46, height: 66), 1) }
            fade(CGRect(x: 0, y: 12, width: s.width, height: 22), 0.6)
        }
    private static func grain(seed: UInt64, _ f: (Double, Double) -> (Double, Double, Double)) -> UIImage {
        var s = seed &* 0x9E3779B97F4A7C15
        func next() -> Double { s ^= s << 13; s ^= s >> 7; s ^= s << 17; return Double(s >> 11) / Double(1 << 53) }
        return pixels(512) { _, _ in f(next(), next()) }
    }
    /// Two-by-two twill: each tow goes over two and under two, one step over in every row. The two directions shine differently.
    /// Four tows each way, repeated.
    static let weave = twill { warp, across in (warp ? 0.17 : 0.095) * (0.66 + 0.34 * sin(.pi * across)) }
    static let weaveShine = twill { warp, across in (warp ? 0.50 : 0.16) * (0.4 + 0.6 * sin(.pi * across)) }
    private static func twill(_ f: (Bool, Double) -> Double) -> UIImage {
        let w = 16
        return pixels(4 * w) { x, y in
            let warp = (x / w + y / w) % 4 < 2, v = f(warp, (Double(warp ? x % w : y % w) + 0.5) / Double(w))
            return (v, v, v)
        }
    }
    private static func pixels(_ n: Int, _ f: (Int, Int) -> (Double, Double, Double)) -> UIImage {
        var d = Data(capacity: n * n * 4)
        for y in 0..<n { for x in 0..<n { let c = f(x, y); for v in [c.0, c.1, c.2] { d.append(UInt8(min(1, max(0, v)) * 255)) }; d.append(255) } }
        let i = CGImage(width: n, height: n, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: n * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: CGDataProvider(data: d as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        return UIImage(cgImage: i)
    }
    /// A drawing sheet the size of the plate, with real millimeters along the front and the side.
    static func blueprint(paper: RGB, line: RGB) -> UIImage {
        let k = "\(paper)\(line)"; if let i = prints[k] { return i }
        let i = draw(CGSize(width: 2224, height: 2224)) { c, s in
            let mm = s.width / 278, o = 4 * mm
            c.setFillColor(paper.ui.cgColor); c.fill(CGRect(origin: .zero, size: s))
            // Counted from the front left corner, where the U1 counts from.
            func y(_ v: Int) -> CGFloat { s.height - o - CGFloat(v) * mm }
            c.setStrokeColor(line.ui.withAlphaComponent(0.26).cgColor); c.setLineWidth(0.22 * mm)
            for v in stride(from: 0, through: 270, by: 10) { let q = o + CGFloat(v) * mm; c.move(to: CGPoint(x: q, y: o)); c.addLine(to: CGPoint(x: q, y: s.height - o)); c.move(to: CGPoint(x: o, y: y(v))); c.addLine(to: CGPoint(x: s.width - o, y: y(v))) }
            c.strokePath()
            c.setStrokeColor(line.ui.withAlphaComponent(0.62).cgColor); c.setLineWidth(0.42 * mm)
            for v in stride(from: 0, through: 250, by: 50) { let q = o + CGFloat(v) * mm; c.move(to: CGPoint(x: q, y: o)); c.addLine(to: CGPoint(x: q, y: s.height - o)); c.move(to: CGPoint(x: o, y: y(v))); c.addLine(to: CGPoint(x: s.width - o, y: y(v))) }
            c.strokePath()
            c.setLineWidth(0.9 * mm); c.setStrokeColor(line.ui.cgColor); c.stroke(CGRect(x: o, y: o, width: 270 * mm, height: 270 * mm))
            // The middle of the plate.
            let m = CGPoint(x: o + 135 * mm, y: y(135)); c.setLineWidth(0.6 * mm); c.strokeEllipse(in: CGRect(x: m.x - 5 * mm, y: m.y - 5 * mm, width: 10 * mm, height: 10 * mm))
            c.move(to: CGPoint(x: m.x - 8 * mm, y: m.y)); c.addLine(to: CGPoint(x: m.x + 8 * mm, y: m.y)); c.move(to: CGPoint(x: m.x, y: m.y - 8 * mm)); c.addLine(to: CGPoint(x: m.x, y: m.y + 8 * mm)); c.strokePath()
            let t: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: 6.4 * mm, weight: .medium), .foregroundColor: line.ui]
            for v in stride(from: 50, through: 250, by: 50) {
                ("\(v)" as NSString).draw(at: CGPoint(x: o + (CGFloat(v) + 1.4) * mm, y: y(0) - 8.4 * mm), withAttributes: t)
                ("\(v)" as NSString).draw(at: CGPoint(x: o + 1.6 * mm, y: y(v) - 8 * mm), withAttributes: t)
            }
        }
        prints[k] = i; return i
    }
    private static func draw(_ s: CGSize, _ f: (CGContext, CGSize) -> Void) -> UIImage {
        let q = UIGraphicsImageRendererFormat(); q.scale = 1; q.opaque = true; q.preferredRange = .standard
        return UIGraphicsImageRenderer(size: s, format: q).image { f($0.cgContext, s) }
    }
}
