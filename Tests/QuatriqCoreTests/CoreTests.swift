// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
import simd
@testable import QuatriqCore

private func fixture(_ n: String) throws -> URL { try #require(Bundle.module.url(forResource: "Fixtures/\(n)", withExtension: nil)) }

@Suite struct Models {
    @Test func toucanHasFourPartsOnFourFilaments() throws {
        let m = try ModelReader.read(url: fixture("Toucan.3mf"))
        #expect(m.name == "Toucan")
        #expect(m.parts.map(\.name) == ["Body", "Chest", "Beak", "Feet and eye rings"])
        #expect(m.parts.map(\.filament) == [0, 1, 2, 3])
        #expect(m.usedFilaments == [0, 1, 2, 3])
        #expect(m.filaments.map { $0.material } == ["PETG", "PETG", "PETG", "PETG"])
        #expect(m.filaments.map(\.color.plainName) == ["Black", "White", "Orange", "Blue"])
        let b = try #require(m.bounds)
        #expect(abs(b.min.z) < 0.001 && abs((b.min.x + b.max.x) / 2 - 135) < 0.01)
        #expect(Plate.u1.fits(m.size))
    }

    @Test func beakStartsInMidairAndNothingElseDoes() throws {
        let s = MidairCheck.spots(in: try ModelReader.read(url: fixture("Toucan.3mf")))
        #expect(s.map(\.part) == ["Beak"], "\(s)")
        #expect(abs((s.first?.height ?? 0) - 69) < 1.5)
    }

    @Test func boxOnThePlateIsFine() { #expect(MidairCheck.spots(in: Model(name: "b", parts: [box(0, 0, 0, 10)], filaments: [])).isEmpty) }
    @Test func boxAboveThePlateIsCaught() {
        let m = Model(name: "b", parts: [box(0, 0, 0, 10), box(30, 0, 5, 10)], filaments: [])
        #expect(MidairCheck.spots(in: m).map(\.height) == [5])
    }
    @Test func partRestingInsideAnotherIsFine() {
        let m = Model(name: "b", parts: [box(0, 0, 0, 20), box(5, 5, 8, 5)], filaments: [])
        #expect(MidairCheck.spots(in: m).isEmpty)
    }

    @Test func binarySTL() throws {
        var d = Data(count: 80); d.append(contentsOf: withUnsafeBytes(of: UInt32(1).littleEndian, Array.init))
        for v: Float in [0, 0, 1, 0, 0, 5, 10, 0, 5, 0, 10, 9] { d.append(contentsOf: withUnsafeBytes(of: v, Array.init)) }
        d.append(contentsOf: [0, 0])
        let m = try ModelReader.stl(d, name: "t")
        #expect(m.parts[0].triangleCount == 1 && m.size == SIMD3(10, 10, 4))
    }
    @Test func platesOpenOneAtATime() throws {
        let one = "<object id=\"1\"><mesh><vertices><vertex x=\"0\" y=\"0\" z=\"0\"/><vertex x=\"10\" y=\"0\" z=\"0\"/><vertex x=\"0\" y=\"10\" z=\"5\"/></vertices><triangles><triangle v1=\"0\" v2=\"1\" v3=\"2\"/></triangles></mesh></object>"
        let items = [0, 300, 600].map { "<item objectid=\"1\" transform=\"1 0 0 0 1 0 0 0 1 \($0) 0 0\"/>" }.joined()
        func on(_ name: String, _ copies: [Int]) -> String {
            let list = copies.map { "<model_instance><metadata key=\"object_id\" value=\"1\"/><metadata key=\"instance_id\" value=\"\($0)\"/></model_instance>" }
            return "<plate><metadata key=\"plater_name\" value=\"\(name)\"/>\(list.joined())</plate>"
        }
        let plates: String = on("Lid", [0, 1]) + on("", [2]) + on("Nothing", [])
        let zip = stored(["3D/3dmodel.model": "<model unit=\"millimeter\"><resources>\(one)</resources><build>\(items)</build></model>",
                          "Metadata/model_settings.config": "<config><object id=\"1\"><metadata key=\"name\" value=\"Tri\"/></object>\(plates)</config>"])
        let a = try ModelReader.threeMF(zip, name: "p"), b = try ModelReader.threeMF(zip, name: "p", plate: 1)
        #expect(a.plates == ["Lid", "Plate 2"] && a.plate == 0 && a.parts.count == 2 && a.size.x == 310)
        #expect(b.plate == 1 && b.parts.count == 1 && b.size.x == 10 && b.parts[0].name == "Tri")
    }
    /// A zip with nothing compressed.
    private func stored(_ files: [String: String]) -> Data {
        var out = Data(), dir = Data()
        func u16(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8(v >> 8 & 255)]) }
        func u32(_ v: Int) -> Data { u16(v & 65535) + u16(v >> 16) }
        for (n, s) in files {
            let d = Data(s.utf8), name = Data(n.utf8), at = out.count
            var sizes = u32(0); sizes += u32(d.count); sizes += u32(d.count); sizes += u16(name.count); sizes += u16(0)
            for piece in [u32(0x04034b50), u16(20), u16(0), u16(0), u32(0), sizes, name, d] { out += piece }
            for piece in [u32(0x02014b50), u16(20), u16(20), u16(0), u16(0), u32(0), sizes, u16(0), u16(0), u16(0), u32(0), u32(at), name] { dir += piece }
        }
        let start = out.count
        for piece in [dir, u32(0x06054b50), u16(0), u16(0), u16(files.count), u16(files.count), u32(dir.count), u32(start), u16(0)] { out += piece }
        return out
    }
    @Test func brokenFilesSaySo() {
        #expect(throws: ModelFileError.self) { try ModelReader.threeMF(Data([1, 2, 3]), name: "x") }
        #expect(throws: ModelFileError.self) { try ModelReader.stl(Data(repeating: 7, count: 300), name: "x") }
        var z = Data(repeating: 0xFF, count: 400); z.replaceSubrange(378..<382, with: [0x50, 0x4b, 5, 6])
        #expect(throws: ModelFileError.self) { try ModelReader.threeMF(z, name: "x") }
    }

    @Test func paintLeafAndSplits() {
        let a = SIMD3<Float>(0, 0, 0), b = SIMD3<Float>(4, 0, 0), c = SIMD3<Float>(0, 4, 0)
        func area(_ t: (a: SIMD3<Float>, b: SIMD3<Float>, c: SIMD3<Float>, state: Int)) -> Float { simd_length(simd_cross(t.b - t.a, t.c - t.a)) / 2 }
        #expect(PaintCode.leaves("4", a, b, c).map(\.state) == [1])      // Orca's CONST_FILAMENTS: 4, 8, 0C, 1C
        #expect(PaintCode.leaves("8", a, b, c).map(\.state) == [2])
        #expect(PaintCode.leaves("0C", a, b, c).map(\.state) == [3])
        #expect(PaintCode.leaves("1C", a, b, c).map(\.state) == [4])
        let four = PaintCode.leaves("48483", a, b, c)                    // a full split, children 3, 2, 1, 0
        #expect(four.map(\.state) == [2, 1, 2, 1])
        #expect(abs(four.map(area).reduce(0, +) - 8) < 0.0001)
        for code in ["481", "485", "489", "4842", "4846", "484A"] {
            #expect(abs(PaintCode.leaves(code, a, b, c).map(area).reduce(0, +) - 8) < 0.0001, "\(code)")
        }
        #expect(PaintCode.leaves("3", a, b, c).map(\.state) == [0])      // cut short: left as it was
    }

    private func box(_ x: Float, _ y: Float, _ z: Float, _ s: Float) -> ModelPart {
        let p = [SIMD3(x, y, z), SIMD3(x + s, y, z), SIMD3(x + s, y + s, z), SIMD3(x, y + s, z), SIMD3(x, y, z + s), SIMD3(x + s, y, z + s), SIMD3(x + s, y + s, z + s), SIMD3(x, y + s, z + s)]
        let f = [0, 2, 1, 0, 3, 2, 4, 5, 6, 4, 6, 7, 0, 1, 5, 0, 5, 4, 1, 2, 6, 1, 6, 5, 2, 3, 7, 2, 7, 6, 3, 0, 4, 3, 4, 7]
        return ModelPart(id: 0, name: "box", filament: 0, corners: f.map { p[$0] })
    }
}

@Suite struct Colors {
    @Test func matchesEveryColorOnce() {
        let file = [0: FileFilament(color: RGB(hex: "2B2C30")!, material: "PLA"), 1: FileFilament(color: RGB(hex: "2F7FD0")!, material: "PLA"),
                    2: FileFilament(color: RGB(hex: "F0711F")!, material: "PLA"), 3: FileFilament(color: RGB(hex: "F3F2EE")!, material: "PLA")]
        // What was in a U1 on Dec 29: black, navy, red, gray.
        let u1 = ["000000", "003776", "E72F1D", "8C9099"].map { ToolheadMap.Loaded(color: RGB(hex: $0), material: "PLA Silk") }
        #expect(ToolheadMap.match(file, loaded: u1).toolhead == [0: 0, 1: 1, 2: 2, 3: 3])
        #expect(ToolheadMap.match(file, loaded: u1.reversed()).toolhead == [0: 3, 1: 2, 2: 1, 3: 0])
    }
    @Test func sixColorsShareToolheads() {
        let f = Dictionary(uniqueKeysWithValues: (0..<6).map { ($0, FileFilament(color: RGB(r: UInt8($0 * 40), g: 0, b: 0), material: nil)) })
        let m = ToolheadMap.match(f, loaded: (0..<4).map { ToolheadMap.Loaded(color: RGB(r: UInt8($0 * 60), g: 0, b: 0), material: nil) })
        #expect(m.toolhead.count == 6 && m.toolhead.values.allSatisfy { (0..<4).contains($0) })
    }
}

@Suite struct Slicing {
    private let u1 = [("PLA PolyTerra", "Polymaker", "000000"), ("PLA Silk", "Generic", "003776"), ("PLA PolyTerra", "Polymaker", "E72F1D"), ("PLA Silk", "Snapmaker", "8C9099")]
        .enumerated().map { Toolhead(id: $0.offset, isLoaded: true, color: RGB(hex: $0.element.2), material: $0.element.0, maker: $0.element.1) }

    @Test func requestFollowsTheSpools() throws {
        let m = try ModelReader.read(url: fixture("Toucan.3mf"))
        let r = try SliceRequest(model: m, map: ToolheadMap([0: 0, 1: 3, 2: 2, 3: 1]), settings: SliceSettings(), toolheads: u1)
        #expect(r.parts.map(\.toolhead) == [0, 3, 2, 1])
        #expect(r.filaments == ["Generic PLA @U1 0.4 nozzle", "Generic PLA Silk @U1 0.4 nozzle", "Generic PLA @U1 0.4 nozzle", "Snapmaker PLA Silk @U1 0.4 nozzle"])
        #expect(r.process == "0.20mm Standard @Snapmaker U1 (0.4 nozzle)" && r.settings["enable_support"] == "0")
    }
    @Test func unknownFilamentStopsOnlyWhenUsed() throws {
        let m = try ModelReader.read(url: fixture("Toucan.3mf"))
        var t = u1; t[1].material = "PEEK"
        #expect(throws: SliceError.noProfile("PEEK", 2)) { try SliceRequest(model: m, map: ToolheadMap([0: 0, 1: 1, 2: 2, 3: 3]), settings: SliceSettings(), toolheads: t) }
        #expect(throws: Never.self) { try SliceRequest(model: m, map: ToolheadMap([0: 0, 1: 0, 2: 2, 3: 3]), settings: SliceSettings(), toolheads: t) }
    }
    /// Every profile the app can ask for has to be in the app, or slicing stops with "Orca has no profile".
    @Test func everyProfileIsThere() {
        let orca = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../App/Quatriq/Resources/Orca/profiles/Snapmaker").standardizedFileURL
        func there(_ kind: String, _ name: String) -> Bool { FileManager.default.fileExists(atPath: orca.appendingPathComponent("\(kind)/\(name).json").path) }
        for q in SliceSettings.Quality.all { #expect(there("process", q.preset), "\(q.preset)") }
        let kinds = ["PLA", "PLA+", "PLA PolyTerra", "PLA PolyLite", "PLA Silk", "PLA Matte", "PLA SnapSpeed", "PLA Wood", "PLA Marble", "PLA Glow", "PLA Gradient", "PLA Rainbow", "PLA Starlight", "PLA Translucent",
                     "PLA Full Spectrum", "PLA High Speed", "PLA Tough", "PLA Support", "PLA CF", "PLA-CF", "PLA-S", "PETG", "PETG HF", "PETG CF", "PETG GF", "PETG Translucent", "PETG-CF", "PETG-GF", "PCTG", "TPU",
                     "TPU 90A", "TPU 95A HF", "PEBA", "ABS", "ASA", "PC", "PA", "PA-CF", "PAHT-CF", "PVA", "BVOH"]
        for k in kinds { for by in [nil, "Generic", "Snapmaker", "Polymaker"] as [String?] {
            let n = OrcaProfiles.filament(k, maker: by); #expect(n.map { there("filament", $0) } == true, "\(k) by \(by ?? "nobody"): \(n ?? "none")")
        } }
    }
    @Test func paintIsRenumbered() {
        #expect(PaintCode.renumbered("48483") { $0 == 1 ? 2 : 1 } == "84843")
        #expect(PaintCode.renumbered("1C") { _ in 1 } == "4" && PaintCode.renumbered("4") { _ in 4 } == "1C" && PaintCode.renumbered("0C81") { $0 } == "0C81")
    }
}

@Suite struct U1 {
    @Test func readsRealStatus() throws {
        let s = try PrinterStatus(moonraker: Data(contentsOf: fixture("u1-status.json")))
        #expect(s.phase == .finished && s.toolheads.count == 4 && s.activeTool == 0)
        #expect(s.toolheads.map(\.material) == ["PLA PolyTerra", "PLA Silk", "PLA PolyTerra", "PLA Silk"])
        #expect(s.toolheads.map { $0.color?.plainName } == ["Black", "Blue", "Red", "Gray"])
        #expect(s.layer == 159 && s.layers == 159)
    }
    @Test func timeLeft() {
        var s = PrinterStatus(); s.progress = 0.25; s.elapsed = 600
        #expect(s.timeLeft(estimate: 1000) == 750 && s.timeLeft(estimate: nil) == 1800)
        s.progress = 0; #expect(s.timeLeft(estimate: nil) == nil)
    }
    @Test func addresses() throws {
        #expect(try Printer(host: " http://192.168.1.20/ ").host == "192.168.1.20")
        #expect(throws: PrinterError.badAddress) { try Printer(host: "my printer!") }
        #expect(throws: PrinterError.badAddress) { try Printer(host: "") }
    }
    @Test func fileNamesAreSafe() {
        #expect(Printer.safeName("../a\"b\r\nc.gcode") == "a b  c.gcode")
        #expect(Printer.safeName("") == "Quatriq.gcode")
    }
    @Test func startOptions() {
        var o = StartOptions(); o.timelapse = true
        #expect(o.command == "SET_PRINT_PREFERENCES BED_LEVEL=1 FLOW_CALIBRATE=0 TIME_LAPSE_CAMERA=1")
    }
}

@Suite struct Layers {
    @Test func readsLayersArcsAndTotals() throws {
        let g = """
        G1 X0 Y0 E5
        M83
        T1
        ;LAYER_CHANGE
        ;Z:0.2
        ;HEIGHT:0.2
        ;TYPE:Outer wall
        ;WIDTH:0.42
        G1 X10 Y0 E.5
        G1 X11 Y0 E.05
        G1 X10 Y10
        G3 X-10 Y10 I-10 J0 E2
        G1 E-.8
        ;LAYER_CHANGE
        ;Z:0.4
        T2
        ;TYPE:Sparse infill
        G1 X-10 Y0 E1
        ; filament used [g] = 0.00, 5.99, 25.14
        ; estimated printing time (normal mode) = 1d 5h 48m 10s
        ; filament_colour = #000000;#003776;#E72F1D
        ; printer_model = Snapmaker U1
        """
        let c = try GCode.read(Data(g.utf8), name: "t")
        #expect(c.layers.count == 2 && c.layers.map(\.z) == [0.2, 0.4])
        #expect(c.lines[0].b == SIMD2(11, 0))                                  // two straight moves joined
        let arc = c.lines[1..<c.layers[0].lines.upperBound]
        #expect(arc.count > 8 && arc.allSatisfy { abs(simd_length($0.b - SIMD2(0, 10)) - 10) < 0.01 && $0.b.y > 9.9 })
        #expect(c.layers.map(\.tools) == [[1], [2]] && c.lines.last?.kind == .infill)
        #expect(c.usedTools == [1, 2] && c.isForU1 && c.seconds == 107290 && abs(c.totalGrams - 31.13) < 0.001)
    }
    @Test func emptyFileSaysSo() { #expect(throws: ModelFileError.self) { try GCode.read(Data("G28\n".utf8), name: "x") } }

    /// A real print from a U1, when it's on this Mac (tools/check.sh sets QUATRIQ_GCODE).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["QUATRIQ_GCODE"] != nil)) func realFile() throws {
        let t = Date()
        let c = try GCode.read(url: URL(fileURLWithPath: ProcessInfo.processInfo.environment["QUATRIQ_GCODE"]!))
        print("REAL \(c.name): \(c.layers.count) layers, \(c.lines.count) lines, \(Say.time(c.seconds ?? 0)), \(Say.grams(c.totalGrams)), tools \(c.usedTools), read in \(String(format: "%.2f", -t.timeIntervalSinceNow)) s")
        #expect(c.isForU1 && c.layers.count > 1 && c.lines.count > 1000)
    }
}

@Suite struct Words {
    @Test func times() { #expect(Say.time(20520) == "5 hr 42 min" && Say.time(30) == "1 min" && Say.time(212400) == "2 days 11 hr") }
    @Test func summary() { #expect(SliceSettings().summary == "2 walls, 15% infill, no supports"); #expect(SliceSettings().quality.preset == "0.20mm Standard @Snapmaker U1 (0.4 nozzle)") }
}

@Suite struct PainterTests {
    /// A 40 mm cube, two triangles a side.
    private func cube() -> Model {
        let v = (0..<8).map { SIMD3<Float>($0 & 1 == 0 ? 0 : 40, $0 & 2 == 0 ? 0 : 40, $0 & 4 == 0 ? 0 : 40) }
        let f = [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5]
        return Model(name: "cube", parts: [ModelPart(id: 0, name: "Cube", filament: 0, corners: f.map { v[$0] })],
                     filaments: [FileFilament(color: RGB(r: 0, g: 0, b: 0), material: nil), FileFilament(color: RGB(r: 255, g: 0, b: 0), material: nil)])
    }
    private func area(_ m: Model, _ filament: Int) -> Float {
        let p = m.parts[0]
        return (0..<p.triangleCount).reduce(0) { s, t in
            (p.paint.isEmpty ? p.filament : Int(p.paint[t])) == filament ? s + simd_length(simd_cross(p.corners[t * 3 + 1] - p.corners[t * 3], p.corners[t * 3 + 2] - p.corners[t * 3])) / 2 : s
        }
    }
    @Test func findsWhatsUnderTheFinger() throws {
        let p = Painter(cube()), h = try #require(p.hit(from: SIMD3(12, 9, 100), toward: SIMD3(0, 0, -1)))
        #expect(simd_distance(h.point, SIMD3(12, 9, 40)) < 1e-3)
        #expect(p.hit(from: SIMD3(60, 9, 100), toward: SIMD3(0, 0, -1)) == nil)
    }
    @Test func brushPaintsACircleOnTheSideYouSee() {
        let p = Painter(cube()), down = SIMD3<Float>(0, 0, -1)
        p.dab(at: SIMD3(20, 20, 40), radius: 8, 1, facing: down); p.finishStroke()
        let m = p.applied(to: cube())
        #expect(abs(area(m, 1) - .pi * 64) < 8)                              // round, and nothing on the other sides
        #expect(abs(area(m, 0) + area(m, 1) - 9600) < 0.5)                   // no gaps, no overlaps
        #expect(m.usedFilaments == [0, 1] && m.parts[0].source?.corners.count == 36)
        // The code the slicer gets says the same thing as the picture.
        let again = Painter(m).applied(to: m)
        #expect(again.parts[0].source?.codes == m.parts[0].source?.codes && abs(area(again, 1) - area(m, 1)) < 0.01)
    }
    @Test func surfaceStopsAtTheEdges() throws {
        let p = Painter(cube()), h = try #require(p.hit(from: SIMD3(12, 9, 100), toward: SIMD3(0, 0, -1)))
        #expect(p.paintSurface(at: h.triangle, 1).count == 2); p.finishStroke()
        #expect(abs(area(p.applied(to: cube()), 1) - 1600) < 0.1)
    }
    @Test func undoGoesBackOneStroke() {
        let p = Painter(cube()), down = SIMD3<Float>(0, 0, -1)
        p.dab(at: SIMD3(10, 10, 40), radius: 5, 1, facing: down); p.finishStroke()
        let one = p.applied(to: cube())
        p.paintPart(at: 0, 1); p.finishStroke()
        #expect(p.applied(to: cube()).usedFilaments == [1])
        #expect(p.undoStroke().count == 12 && p.applied(to: cube()).parts[0].source?.codes == one.parts[0].source?.codes)
        _ = p.undoStroke()
        #expect(!p.canUndo && p.applied(to: cube()).parts[0].source == nil && p.applied(to: cube()).usedFilaments == [0])
    }
    @Test func codesComeBackTheSame() {
        for c in ["4", "8", "0C", "1C", "0C8443", "1C1C883", "FFC", "841", "8442"] { #expect(Painter.Paint(code: c)?.code == c) }
        #expect(Painter.Paint(code: "3") == nil)
    }
}

@Suite struct TopsTests {
    @Test func floorsAndLedgesShowAndHiddenLinesDont() throws {
        func row(_ type: String, _ x: ClosedRange<Int>) -> String { ";TYPE:\(type)\n" + x.map { "G1 X\($0) Y0 F9000\nG1 X\($0) Y20 E1" }.joined(separator: "\n") }
        let g = """
        M83
        ;LAYER_CHANGE
        ;Z:0.2
        \(row("Bottom surface", 0...5))
        \(row("Internal solid infill", 6...10))
        \(row("Inner wall", 11...30))
        ;LAYER_CHANGE
        ;Z:0.4
        \(row("Sparse infill", 0...20))
        """
        let c = try GCode.read(Data(g.utf8), name: "t"), l = c.lines[c.layers[0].lines]
        #expect(l.filter { $0.kind == .skin }.allSatisfy(\.shows) && l.filter { $0.kind == .solid }.allSatisfy { !$0.shows })
        #expect(l.filter { $0.kind == .innerWall }.map(\.shows) == Array(repeating: false, count: 10) + Array(repeating: true, count: 10))
    }
}

@Suite struct WallTests {
    /// A square tower that leans: each layer is `lean` further along. Straight walls hide their tops, leaning ones show a ledge however small.
    private func tower(lean: Double, reversed: Bool = false) throws -> GCode {
        var g = "M83\n"
        for i in 0..<20 {
            let x = Double(i) * lean, z = Double(i + 1) * 0.2
            func loop(_ d: Double) -> String { var p = [(x + d, d), (x + 20 - d, d), (x + 20 - d, 20 - d), (x + d, 20 - d)]; if reversed { p.reverse() }
                return "G1 X\(p[0].0) Y\(p[0].1) F9000\n" + (p[1...] + [p[0]]).map { "G1 X\($0.0) Y\($0.1) E1" }.joined(separator: "\n") + "\n" }
            g += ";LAYER_CHANGE\n;Z:\(z)\n;HEIGHT:0.2\n;WIDTH:0.42\n;TYPE:Inner wall\n\(loop(0.42));TYPE:Outer wall\n\(loop(0))"
        }
        return try GCode.read(Data(g.utf8), name: "t")
    }
    @Test func smallLedgesShow() throws {
        let up = try tower(lean: 0), leaning = try tower(lean: 0.058)
        func hidden(_ g: GCode) -> Int { g.layers.dropLast().reduce(0) { $0 + $1.lines.filter { g.lines[$0].kind == .outerWall && !g.lines[$0].shows }.count } }
        #expect(hidden(up) == 19 * 4 && hidden(leaning) == 0)
    }
    @Test(arguments: [false, true]) func outsideIsOutWhicheverWayItsDrawn(_ r: Bool) throws {
        let g = try tower(lean: 0, reversed: r), walls = g.lines[g.layers[3].lines].filter { $0.kind == .outerWall }
        #expect(walls.count == 4)
        for l in walls { for (p, o) in [(l.a, l.outA), (l.b, l.outB)] {
            let q = p + o   // square corners: out by half a line both ways
            #expect(abs(abs(q.x - 10) - 10.21) < 0.02 && abs(abs(q.y - 10) - 10.21) < 0.02, "\(q)")
        } }
    }
}

@Suite struct AdvancedTests {
    private func setting(_ t: OrcaSetting.Kind, _ value: String, min: Double? = nil, max: Double? = nil) -> OrcaSetting {
        .init(key: "k", type: t, value: value, label: "Line width", tip: "", unit: "mm", lines: false, optional: false, min: min, max: max, choices: nil, names: nil)
    }
    @Test func bothScreensSayTheSame() {
        var s = SliceSettings()
        s.set("wall_loops", "4", standard: "2"); #expect(s.walls == 4 && s.changes.isEmpty)
        s.set("wall_loops", "14", standard: "2"); #expect(s.value("wall_loops") == "14" && s.changes.count == 1)
        s.walls = 3; #expect(s.value("wall_loops") == "3" && s.changes.isEmpty)
        s.set("sparse_infill_density", "12%", standard: "15%"); #expect(s.value("sparse_infill_density") == "12%")
        s.set("sparse_infill_density", nil, standard: "15%"); #expect(s.infill == 15 && s.changes.isEmpty)
        s.set("enable_support", "1", standard: "0"); #expect(s.supports == .tree)
        s.set("seam_position", "back", standard: "aligned"); #expect(s.summary.hasSuffix("1 more change"))
        s.set("seam_position", nil, standard: "aligned"); #expect(s.changes.isEmpty)
    }
    @Test func typedNumbersAreChecked() throws {
        #expect(try setting(.number, "0.42").read(" 0,45 ") == "0.45")
        #expect(try setting(.percent, "15%").read("20") == "20%" && setting(.either, "50%").read("80 %") == "80%")
        #expect(throws: OrcaSetting.Wrong.self) { try setting(.whole, "2").read("2.5") }
        #expect(throws: OrcaSetting.Wrong(why: "The highest it goes is 300.")) { try setting(.whole, "220", min: 0, max: 300).read("900") }
        #expect(throws: OrcaSetting.Wrong.self) { try setting(.number, "1").read("fast") }
        #expect(setting(.percent, "15%").same("15", "15%") && !setting(.number, "1").same("1", "1.5"))
    }
    @Test func changesReachTheSlicer() throws {
        let m = Model(name: "m", parts: [ModelPart(id: 0, name: "p", filament: 0, corners: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)])], filaments: [FileFilament(color: RGB(r: 0, g: 0, b: 0), material: "PLA")])
        var s = SliceSettings(); s.set("seam_position", "back", standard: "aligned"); s.set("wall_loops", "14", standard: "2")
        let r = try SliceRequest(model: m, map: ToolheadMap([0: 0]), settings: s, toolheads: (0..<4).map { Toolhead(id: $0) }, filamentChanges: ["Generic PLA @U1 0.4 nozzle": ["nozzle_temperature": "215"]])
        #expect(r.settings["seam_position"] == "back" && r.settings["wall_loops"] == "14" && r.filamentSettings[0] == ["nozzle_temperature": "215"])
        #expect(try JSONDecoder().decode(SliceSettings.self, from: JSONEncoder().encode(s)) == s)
    }
}
