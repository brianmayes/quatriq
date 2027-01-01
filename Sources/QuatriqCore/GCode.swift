// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// Sliced G-code, read for the Layers screen: what's laid down on each layer, and the slicer's own totals.
public struct GCode: Sendable {
    public enum Kind: UInt8, Sendable { 
        /// `skin` is a top, a bottom or a bridge, and `solid` is the filled layers hidden behind it.
        case outerWall, innerWall, infill, solid, skin, support, tower, brim, other
    }
    public struct Line: Sendable {
        public var a: SIMD2<Float>, b: SIMD2<Float>, width: Float, tool: UInt8, kind: Kind
        /// Whether its top can be seen once the whole print is there.
        public var shows = false
        /// For an outer wall, from the middle of the line to the outside of the plastic, at each end. Zero when it isn't clear which side is out.
        public var outA = SIMD2<Float>.zero, outB = SIMD2<Float>.zero
    }
    public struct Layer: Sendable {
        public var z: Float, height: Float
        public var lines: Range<Int>
        public var tools: Set<Int>
    }
    public var name: String
    public var lines: [Line] = []
    public var layers: [Layer] = []
    public var seconds: Double?
    public var colors: [RGB] = []
    public var materials: [String] = []
    /// Grams of each filament, by the file's own tool number.
    public var grams: [Double] = []
    public var layerHeight: Double?
    public var printer: String?
    public var isForU1: Bool { printer?.contains("U1") ?? false }
    public var totalGrams: Double { grams.reduce(0, +) }
    public var usedTools: [Int] {
        let g = grams.indices.filter { grams[$0] > 0 }
        return g.isEmpty ? Array(layers.reduce(into: Set<Int>()) { $0.formUnion($1.tools) }).sorted() : Array(g)
    }

    public static func read(url: URL, progress: ((Double) -> Void)? = nil) throws -> GCode {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw ModelFileError.notReadable }
        return try read(d, name: url.deletingPathExtension().lastPathComponent, progress: progress)
    }

    public static func read(_ data: Data, name: String, progress: ((Double) -> Void)? = nil) throws -> GCode {
        var out = GCode(name: name)
        var x: Float = 0, y: Float = 0, z: Float = 0, e = 0.0
        var relE = true, relXYZ = false, tool = 0, kind = Kind.other, width: Float = 0.45, height: Float = 0.2
        var started = false, layerStart = 0, layerZ: Float = 0, tools = Set<Int>()
        func close() {
            if started, out.lines.count > layerStart { out.layers.append(Layer(z: layerZ, height: height, lines: layerStart..<out.lines.count, tools: tools)) }
            layerStart = out.lines.count; tools = []
        }
        func lay(_ p: SIMD2<Float>, _ q: SIMD2<Float>) {
            guard started, p != q else { return }
            // Straight runs come as many tiny moves. Join the ones that keep going the same way.
            if out.lines.count > layerStart, var l = out.lines.last, l.b == p, l.kind == kind, l.tool == UInt8(clamping: tool), abs(l.width - width) < 0.02 {
                let u = l.b - l.a, v = q - p, n = simd_length(u) * simd_length(v)
                if n > 0, simd_dot(u, v) / n > 0.9997, simd_length(v) < 6 { l.b = q; out.lines[out.lines.count - 1] = l; return }
            }
            out.lines.append(Line(a: p, b: q, width: width, tool: UInt8(clamping: tool), kind: kind)); tools.insert(tool)
        }
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let c = raw.bindMemory(to: UInt8.self), n = c.count
            var i = 0, count = 0
            func number(_ s: inout Int, _ end: Int) -> Double {
                var neg = false, v = 0.0
                if s < end, c[s] == 45 || c[s] == 43 { neg = c[s] == 45; s += 1 }
                while s < end, c[s] >= 48, c[s] <= 57 { v = v * 10 + Double(c[s] - 48); s += 1 }
                if s < end, c[s] == 46 { s += 1; var k = 0.1; while s < end, c[s] >= 48, c[s] <= 57 { v += Double(c[s] - 48) * k; k *= 0.1; s += 1 } }
                return neg ? -v : v
            }
            while i < n {
                var end = i
                while end < n, c[end] != 10 { end += 1 }
                let next = end + 1
                if end > i, c[end - 1] == 13 { end -= 1 }
                count += 1
                if count & 0x3FFFF == 0 { try Task.checkCancellation(); progress?(Double(i) / Double(n)) }
                defer { i = next }
                guard end > i else { continue }
                switch c[i] {
                case 59: // ;
                    guard end - i < 400, end - i > 2 else { continue }
                    let s = String(decoding: UnsafeBufferPointer(rebasing: c[i..<end]), as: UTF8.self)
                    if s == ";LAYER_CHANGE" || s == "; CHANGE_LAYER" { close(); started = true }
                    else if s.hasPrefix(";Z:") || s.hasPrefix("; Z_HEIGHT:") { layerZ = Float(s.split(separator: ":").last!.trimmingCharacters(in: .whitespaces)) ?? layerZ }
                    else if s.hasPrefix(";TYPE:") { kind = Self.kind(s.dropFirst(6)) }
                    else if s.hasPrefix("; FEATURE: ") { kind = Self.kind(s.dropFirst(11)) }
                    else if s.hasPrefix(";WIDTH:") { width = Float(s.dropFirst(7)) ?? width }
                    else if s.hasPrefix("; LINE_WIDTH: ") { width = Float(s.dropFirst(14)) ?? width }
                    else if s.hasPrefix(";HEIGHT:") { height = Float(s.dropFirst(8)) ?? height }
                    else if s.hasPrefix("; LAYER_HEIGHT: ") { height = Float(s.dropFirst(16)) ?? height }
                    else { out.note(s) }
                case 84: // T
                    var s = i + 1
                    if s < end, c[s] >= 48, c[s] <= 57 { tool = Int(number(&s, end)) }
                case 71: // G
                    var s = i + 1
                    let g = Int(number(&s, end))
                    guard g <= 3 || (g >= 90 && g <= 92) else { continue }
                    if g == 90 { relXYZ = false; continue }
                    if g == 91 { relXYZ = true; continue }
                    var nx = x, ny = y, nz = z, ne: Double?, ai: Float = 0, aj: Float = 0
                    while s < end, c[s] != 59 {
                        let k = c[s]; s += 1
                        switch k {
                        case 88: let v = Float(number(&s, end)); nx = relXYZ ? x + v : v
                        case 89: let v = Float(number(&s, end)); ny = relXYZ ? y + v : v
                        case 90: let v = Float(number(&s, end)); nz = relXYZ ? z + v : v
                        case 69: ne = number(&s, end)
                        case 73: ai = Float(number(&s, end))
                        case 74: aj = Float(number(&s, end))
                        default: break
                        }
                    }
                    if g == 92 { if let v = ne { e = v }; continue }
                    let push = ne.map { relE ? $0 : $0 - e } ?? 0
                    if let v = ne, !relE { e = v }
                    let p = SIMD2(x, y), q = SIMD2(nx, ny)
                    if push > 0, p != q {
                        if g <= 1 { lay(p, q) } else {
                            // An arc, clockwise for G2: walk it in steps that stay within 0.05 mm of the curve.
                            let o = p + SIMD2(ai, aj), r = simd_distance(p, o)
                            if r < 0.01 { lay(p, q) } else {
                                let a0 = atan2(p.y - o.y, p.x - o.x)
                                var d = atan2(q.y - o.y, q.x - o.x) - a0
                                if g == 2, d >= 0 { d -= 2 * .pi } else if g == 3, d <= 0 { d += 2 * .pi }
                                let step = 2 * acos(max(-1, 1 - 0.05 / max(r, 0.051))), m = min(180, max(1, Int((abs(d) / step).rounded(.up))))
                                var at = p
                                for k in 1...m {
                                    let t = a0 + d * Float(k) / Float(m), w = k == m ? q : o + SIMD2(cos(t), sin(t)) * r
                                    lay(at, w); at = w
                                }
                            }
                        }
                    }
                    x = nx; y = ny; z = nz
                case 77: // M
                    var s = i + 1
                    let m = Int(number(&s, end))
                    if m == 83 { relE = true } else if m == 82 { relE = false }
                default: break
                }
            }
        }
        close()
        guard !out.layers.isEmpty else { throw ModelFileError.damaged("there are no layers in it") }
        out.findTops()
        return out
    }

    /// Marks what the Layers screen has to draw from above: every skin and brim, and each wall, support or tower line
    /// with nothing on top of it somewhere along the way. Works on a 1 mm grid, one layer against the next.
    mutating func findTops() {
        var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
        for l in lines { lo = simd_min(lo, simd_min(l.a, l.b)); hi = simd_max(hi, simd_max(l.a, l.b)) }
        let size = hi - lo
        guard size.x.isFinite, size.x < 2000, size.y < 2000 else { for i in lines.indices { lines[i].shows = true }; return }
        // About as wide as a line. Any coarser, and a ledge narrower than a square would be missed.
        let cell: Float = 0.4, w = Int(size.x / cell) + 2, h = Int(size.y / cell) + 2
        // Which layer last put plastic in each square, counting down from the top.
        var above = [Int32](repeating: -1, count: w * h)
        func walk(_ l: Line, _ visit: (Int) -> Bool) {
            let d = l.b - l.a, n = max(1, Int((simd_length(d) / 0.28).rounded(.up)))
            for k in 0...n {
                let p = (l.a + d * (Float(k) / Float(n)) - lo) / cell
                if !visit(Int(p.y) * w + Int(p.x)) { return }
            }
        }
        findOutsides(lo, w: w, h: h, cell: cell)
        var same = Set<Spot>()
        for li in layers.indices.reversed() {
            let next = Int32(li + 1)
            for i in layers[li].lines {
                let l = lines[i]
                switch l.kind {
                case .skin, .brim: lines[i].shows = true
                case .outerWall where l.outA != .zero:
                    // Straight walls sit right on top of each other. Anything else leaves a ledge, however small.
                    lines[i].shows = !same.contains(Spot(l))
                case .outerWall, .innerWall, .support, .tower:
                    var open = false
                    walk(l) { open = above[$0] != next; return !open }
                    lines[i].shows = open
                default: break
                }
            }
            for i in layers[li].lines { walk(lines[i]) { above[$0] = Int32(li); return true } }
            same.removeAll(keepingCapacity: true)
            for i in layers[li].lines where lines[i].kind == .outerWall { same.insert(Spot(lines[i])) }
        }
    }

    /// Where a line is, to two hundredths of a millimeter, whichever way it was drawn.
    private struct Spot: Hashable {
        var x: Int32, y: Int32, dx: Int32, dy: Int32
        init(_ l: Line) {
            func r(_ v: Float) -> Int32 { Int32((v * 50).rounded()) }
            x = r(l.a.x + l.b.x); y = r(l.a.y + l.b.y); dx = r(abs(l.a.x - l.b.x)); dy = r(abs(l.a.y - l.b.y))
        }
    }
    /// Which side of each outer wall is the outside: the one without the rest of the print. Each loop votes, since
    /// one spot can be fooled by a gap in the infill.
    private mutating func findOutsides(_ lo: SIMD2<Float>, w: Int, h: Int, cell: Float) {
        var full = [Int32](repeating: -1, count: w * h)
        for li in layers.indices {
            let r = layers[li].lines, me = Int32(li)
            for i in r where lines[i].kind != .outerWall && lines[i].kind != .brim && lines[i].kind != .support && lines[i].kind != .tower {
                let l = lines[i], d = l.b - l.a, n = max(1, Int((simd_length(d) / 0.28).rounded(.up)))
                for k in 0...n { let p = (l.a + d * (Float(k) / Float(n)) - lo) / cell; full[Int(p.y) * w + Int(p.x)] = me }
            }
            func plastic(_ p: SIMD2<Float>) -> Bool {
                let q = (p - lo) / cell
                return q.x >= 0 && q.y >= 0 && Int(q.x) < w && Int(q.y) < h && full[Int(q.y) * w + Int(q.x)] == me
            }
            var i = r.lowerBound
            while i < r.upperBound {
                guard lines[i].kind == .outerWall else { i += 1; continue }
                var j = i + 1
                while j < r.upperBound, lines[j].kind == .outerWall, simd_distance(lines[j - 1].b, lines[j].a) < 0.02 { j += 1 }
                var vote = 0
                for k in stride(from: i, to: j, by: max(1, (j - i) / 48)) {
                    let l = lines[k], d = l.b - l.a, len = simd_length(d); guard len > 0.05 else { continue }
                    let left = SIMD2(-d.y, d.x) / len * l.width, m = (l.a + l.b) / 2
                    vote += (plastic(m + left) ? 1 : 0) - (plastic(m - left) ? 1 : 0)
                }
                if vote != 0 {
                    // Square corners stay square: each end leans halfway toward the next line.
                    let closed = simd_distance(lines[i].a, lines[j - 1].b) < 0.6, sign: Float = vote > 0 ? -1 : 1
                    func out(_ k: Int) -> SIMD2<Float>? { let d = lines[k].b - lines[k].a, n = simd_length(d); return n > 0.001 ? SIMD2(-d.y, d.x) / n * sign : nil }
                    var before = closed ? (i..<j).last { out($0) != nil }.flatMap(out) : nil
                    for k in i..<j {
                        guard let me = out(k) else { continue }
                        let after = (k + 1 < j ? (k + 1..<j).first { out($0) != nil } : closed ? i : nil).flatMap(out) ?? me
                        func corner(_ o: SIMD2<Float>) -> SIMD2<Float> { let s = me + o, c = 1 + simd_dot(me, o); return (c < 0.35 ? me : s / c) * lines[k].width / 2 }
                        lines[k].outA = corner(before ?? me); lines[k].outB = corner(after)
                        before = me
                    }
                }
                i = j
            }
        }
    }

    static func kind(_ s: Substring) -> Kind {
        switch s {
        case "Outer wall", "Overhang wall", "External perimeter": .outerWall
        case "Inner wall", "Perimeter": .innerWall
        case "Sparse infill", "Internal infill": .infill
        case "Prime tower", "Wipe tower": .tower
        case let t where t.hasPrefix("Support"): .support
        case "Top surface", "Bottom surface", "Bridge", "Ironing": .skin
        case "Internal solid infill", "Internal Bridge", "Gap infill": .solid
        case "Brim", "Skirt", "Skirt/Brim": .brim
        default: .other
        }
    }

    private mutating func note(_ s: String) {
        guard let eq = s.range(of: " = ") else { return }
        let v = String(s[eq.upperBound...])
        switch s[..<eq.lowerBound].dropFirst(2) {
        case "filament used [g]": grams = v.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) ?? 0 }
        case "filament_colour": colors = v.split(separator: ";").map { RGB(hex: String($0)) ?? RGB(r: 185, g: 186, b: 189) }
        case "filament_type": materials = v.split(separator: ";").map(String.init)
        case "layer_height": layerHeight = Double(v)
        case "printer_model": printer = v
        case "estimated printing time (normal mode)": seconds = Self.seconds(v)
        default: break
        }
    }

    static func seconds(_ s: String) -> Double? {
        var t = 0.0
        for w in s.split(separator: " ") {
            guard let u = w.last, let n = Double(w.dropLast()) else { continue }
            t += n * (["d": 86400, "h": 3600, "m": 60, "s": 1][u] ?? 0)
        }
        return t > 0 ? t : nil
    }
}

public enum Say {
    /// "5 hr 42 min", "42 min", "2 days 11 hr".
    public static func time(_ s: Double) -> String {
        let m = max(1, Int((s / 60).rounded())), h = m / 60, d = h / 24
        if d > 0 { return "\(d) \(d == 1 ? "day" : "days") \(h % 24) hr" }
        return h > 0 ? "\(h) hr \(m % 60) min" : "\(m) min"
    }
    public static func grams(_ g: Double) -> String { g < 10 && g > 0 ? String(format: "%.1f g", g) : "\(Int(g.rounded())) g" }
}
