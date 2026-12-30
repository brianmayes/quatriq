// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

public enum ModelReader {
    public static func read(url: URL, plate: Int = 0) throws -> Model {
        let data: Data
        do { data = try Data(contentsOf: url, options: .mappedIfSafe) } catch { throw ModelFileError.notReadable }
        let name = url.deletingPathExtension().lastPathComponent
        switch url.pathExtension.lowercased() {
        case "3mf": return try threeMF(data, name: name, plate: plate)
        case "stl": return try stl(data, name: name)
        default: throw ModelFileError.unsupported(url.pathExtension)
        }
    }

    // MARK: STL

    public static func stl(_ data: Data, name: String) throws -> Model {
        let d = Data(data)
        let n = d.count >= 84 ? d.u32(80) : 0
        var corners: [SIMD3<Float>] = []
        if n > 0, 84 + n * 50 <= d.count {
            corners.reserveCapacity(n * 3)
            d.withUnsafeBytes { raw in
                for i in 0..<n {
                    let o = 84 + i * 50 + 12
                    for c in 0..<3 {
                        let q = o + c * 12
                        func f(_ k: Int) -> Float { Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: q + k * 4, as: UInt32.self))) }
                        corners.append(SIMD3(f(0), f(1), f(2)))
                    }
                }
            }
        } else {
            guard d.prefix(256).range(of: Data("solid".utf8)) != nil else { throw ModelFileError.damaged("it isn't a complete STL") }
            for line in String(decoding: d, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let w = line.split(separator: " ", omittingEmptySubsequences: true)
                if w.count >= 4, w[0].lowercased() == "vertex", let x = Float(w[1]), let y = Float(w[2]), let z = Float(w[3]) { corners.append(SIMD3(x, y, z)) }
            }
            corners.removeLast(corners.count % 3)
        }
        guard !corners.isEmpty else { throw ModelFileError.empty }
        guard corners.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }) else { throw ModelFileError.damaged("it has corners in impossible places") }
        var m = Model(name: name, parts: [ModelPart(id: 0, name: name, filament: 0, corners: corners)],
                      filaments: [FileFilament(color: RGB(r: 185, g: 186, b: 189), material: nil)])
        m.center()
        return m
    }

    // MARK: 3MF

    public static func threeMF(_ data: Data, name: String, plate: Int = 0) throws -> Model {
        let zip = try Zip(data)
        guard let main = try zip.file("3D/3dmodel.model") ?? zip.names.first(where: { $0.hasSuffix(".model") }).flatMap({ try zip.file($0) }) else { throw ModelFileError.empty }
        var files: [String: MeshFile] = [:]
        let root = try MeshFile.parse(main)
        files[""] = root
        func file(_ path: String?) throws -> MeshFile? {
            guard let path, !path.isEmpty else { return root }
            if let f = files[path] { return f }
            guard let d = try zip.file(path) else { return nil }
            let f = try MeshFile.parse(d); files[path] = f; return f
        }
        let settings = try zip.file("Metadata/model_settings.config").map(PartSettings.parse) ?? PartSettings()
        var filaments: [FileFilament] = []
        if let d = try zip.file("Metadata/project_settings.config"), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            let types = j["filament_type"] as? [String] ?? []
            for (i, c) in (j["filament_colour"] as? [String] ?? []).enumerated() {
                filaments.append(FileFilament(color: RGB(hex: c) ?? RGB(r: 185, g: 186, b: 189), material: i < types.count ? types[i] : nil))
            }
        }

        var parts: [ModelPart] = [], itemNumber = 0
        // A 3MF object is a mesh, or a list of other objects with their places. `top` is the plate's object, whose
        // settings name each part.
        func add(_ id: Int, _ path: String?, _ t: simd_float4x4, top: Int, depth: Int) throws {
            guard depth < 12, let f = try file(path), let o = f.objects[id] else { return }
            if !o.triangles.isEmpty {
                let s = settings.objects[top]
                let p = s?.parts[id]
                if p?.isHelper == true { return }
                let base = max(0, (p?.extruder ?? s?.extruder ?? 1) - 1)
                var corners: [SIMD3<Float>] = [], paint: [UInt8] = [], whole: [SIMD3<Float>] = []
                corners.reserveCapacity(o.triangles.count * 3)
                let painted = !o.paint.isEmpty
                let v = o.vertices.map { p -> SIMD3<Float> in let q = t * SIMD4(p, 1); return SIMD3(q.x, q.y, q.z) }
                for (i, tri) in o.triangles.enumerated() {
                    guard Int(max(tri.x, tri.y, tri.z)) < v.count else { throw ModelFileError.damaged("a triangle points at a missing corner") }
                    let a = v[Int(tri.x)], b = v[Int(tri.y)], c = v[Int(tri.z)]
                    if painted { whole += [a, b, c] }
                    if painted, let code = o.paint[i] {
                        for leaf in PaintCode.leaves(code, a, b, c) {
                            corners += [leaf.a, leaf.b, leaf.c]
                            paint.append(UInt8(clamping: leaf.state == 0 ? base : leaf.state - 1))
                        }
                    } else {
                        corners += [a, b, c]
                        if painted { paint.append(UInt8(clamping: base)) }
                    }
                }
                parts.append(ModelPart(id: parts.count, name: p?.name ?? s?.name ?? name, filament: base, corners: corners, paint: paint,
                                       source: painted ? .init(corners: whole, codes: o.paint) : nil))
                parts[parts.count - 1].object = itemNumber
            }
            for c in o.components { try add(c.id, c.path ?? path, t * c.transform, top: top, depth: depth + 1) }
        }
        // Bambu Studio and Orca lay plates side by side in one space, and list which copy of which object is on each.
        let plates = settings.plates.filter { p in root.items.contains { i in i.printable && p.items.contains { $0.object == i.id } } }
        let shown = plates.count > 1 ? min(max(0, plate), plates.count - 1) : 0
        var copies: [Int: Int] = [:]
        for (n, item) in root.items.enumerated() {
            itemNumber = n
            let copy = copies[item.id, default: 0]; copies[item.id] = copy + 1
            guard item.printable, plates.count < 2 || plates[shown].items.contains(where: { $0.object == item.id && $0.copy == copy }) else { continue }
            try add(item.id, item.path, item.transform, top: item.id, depth: 0)
        }
        guard !parts.isEmpty else { throw ModelFileError.empty }

        let need = (parts.flatMap { p in p.paint.isEmpty ? [p.filament] : p.paint.map(Int.init) }.max() ?? 0) + 1
        let spare = [RGB(r: 185, g: 186, b: 189), RGB(r: 43, g: 44, b: 48), RGB(r: 240, g: 113, b: 31), RGB(r: 47, g: 127, b: 208)]
        while filaments.count < need { filaments.append(FileFilament(color: spare[filaments.count % 4], material: nil)) }
        var m = Model(name: root.title.isEmpty ? name : root.title, parts: parts, filaments: filaments)
        if plates.count > 1 { m.plates = plates.enumerated().map { $1.name.isEmpty ? "Plate \($0 + 1)" : $1.name }; m.plate = shown }
        m.findObjects()
        m.center()
        return m
    }
}

// MARK: - Reading the XML

private struct MeshObject {
    var vertices: [SIMD3<Float>] = []
    var triangles: [SIMD3<UInt32>] = []
    var paint: [Int: String] = [:]
    var components: [(id: Int, path: String?, transform: simd_float4x4)] = []
}

private final class MeshFile: NSObject, XMLParserDelegate {
    var objects: [Int: MeshObject] = [:]
    var items: [(id: Int, path: String?, transform: simd_float4x4, printable: Bool)] = []
    var title = ""
    private var scale: Float = 1
    private var id = 0
    private var now = MeshObject()
    private var inTitle = false

    static func parse(_ data: Data) throws -> MeshFile {
        let f = MeshFile(), p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = f
        guard p.parse() else { throw ModelFileError.damaged("its model can't be read") }
        f.title = f.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return f
    }

    private func matrix(_ s: String?) -> simd_float4x4 {
        let v = (s ?? "").split(separator: " ").compactMap { Float($0) }
        guard v.count == 12 else { return matrix_identity_float4x4 }
        return simd_float4x4(SIMD4(v[0], v[1], v[2], 0), SIMD4(v[3], v[4], v[5], 0), SIMD4(v[6], v[7], v[8], 0),
                             SIMD4(v[9] * scale, v[10] * scale, v[11] * scale, 1))
    }

    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        switch e.split(separator: ":").last.map(String.init) ?? e {
        case "vertex":
            now.vertices.append(SIMD3(Float(a["x"] ?? "") ?? 0, Float(a["y"] ?? "") ?? 0, Float(a["z"] ?? "") ?? 0) * scale)
        case "triangle":
            guard let i = UInt32(a["v1"] ?? ""), let j = UInt32(a["v2"] ?? ""), let k = UInt32(a["v3"] ?? "") else { return }
            // Bambu and Orca write paint_color; Prusa writes slic3rpe:mmu_segmentation. The code is the same.
            if let c = a["paint_color"] ?? a["slic3rpe:mmu_segmentation"], !c.isEmpty { now.paint[now.triangles.count] = c }
            now.triangles.append(SIMD3(i, j, k))
        case "object": id = Int(a["id"] ?? "") ?? 0; now = MeshObject()
        case "component":
            if let i = Int(a["objectid"] ?? "") { now.components.append((i, a["p:path"] ?? a["path"], matrix(a["transform"]))) }
        case "item":
            if let i = Int(a["objectid"] ?? "") { items.append((i, a["p:path"] ?? a["path"], matrix(a["transform"]), a["printable"] != "0")) }
        case "metadata": inTitle = a["name"] == "Title"
        case "model":
            scale = ["micron": 0.001, "centimeter": 10, "inch": 25.4, "foot": 304.8, "meter": 1000][a["unit"] ?? ""] ?? 1
        default: break
        }
    }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "object" || e.hasSuffix(":object") { objects[id] = now; now = MeshObject() }
        if e == "metadata" { inTitle = false }
    }
    func parser(_ p: XMLParser, foundCharacters s: String) { if inTitle { title += s } }
}

/// Bambu Studio's and Orca's own notes on each object: names, and which filament each part uses (from 1).
private final class PartSettings: NSObject, XMLParserDelegate {
    struct Part {
        var name: String?, extruder: Int?, kind = ""
        /// Modifiers, support blockers and the like: shapes that steer the slicer and never print.
        var isHelper: Bool { !kind.isEmpty && kind != "normal_part" }
    }
    struct Object { var name: String?, extruder: Int?, parts: [Int: Part] = [:] }
    var objects: [Int: Object] = [:]
    struct OnPlate: Equatable { var object = -1, copy = 0 }
    var plates: [(name: String, items: [OnPlate])] = []
    private var object: Int?, part: Int?, inPlate = false

    static func parse(_ data: Data) -> PartSettings {
        let s = PartSettings(), p = XMLParser(data: data)
        p.shouldResolveExternalEntities = false
        p.delegate = s; p.parse()
        return s
    }
    func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        switch e {
        case "object": object = Int(a["id"] ?? ""); if let o = object { objects[o] = Object() }
        case "part": part = Int(a["id"] ?? ""); if let o = object, let q = part { objects[o]?.parts[q] = Part(kind: a["subtype"] ?? "") }
        case "plate": inPlate = true; plates.append(("", []))
        case "model_instance": if inPlate { plates[plates.count - 1].items.append(OnPlate()) }
        case "metadata" where inPlate:
            guard let k = a["key"], let v = a["value"] else { return }
            let n = plates.count - 1, i = plates[n].items.count - 1
            if k == "plater_name" { plates[n].name = v } else if i >= 0, k == "object_id" { plates[n].items[i].object = Int(v) ?? -1 } else if i >= 0, k == "instance_id" { plates[n].items[i].copy = Int(v) ?? 0 }
        case "metadata":
            guard let o = object, let k = a["key"], let v = a["value"] else { return }
            if let q = part {
                if k == "name" { objects[o]?.parts[q]?.name = v } else if k == "extruder", let n = Int(v), n > 0 { objects[o]?.parts[q]?.extruder = n }
            } else {
                if k == "name" { objects[o]?.name = v } else if k == "extruder", let n = Int(v), n > 0 { objects[o]?.extruder = n }
            }
        default: break
        }
    }
    func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
        if e == "part" { part = nil } else if e == "object" { object = nil } else if e == "plate" { inPlate = false }
    }
}

/// The paint on one triangle, as Orca's TriangleSelector writes it: hex digits read from the end, each one either a
/// leaf (its filament) or a split into 2, 3 or 4 smaller triangles, whose own digits follow, last child first.
enum PaintCode {
    typealias P = SIMD3<Float>

    /// The same paint with its filaments renumbered. Splits stay as they are; only the leaves change.
    static func renumbered(_ code: String, _ to: (Int) -> Int) -> String {
        var digits = Array(code.utf8)[...], out: [Int] = []
        func next() -> Int? { digits.popLast().flatMap { Character(UnicodeScalar($0)).hexDigitValue } }
        while let n = next() {
            if n & 3 != 0 { out.append(n); continue }
            var s = n >> 2
            if s == 3 { guard let m = next() else { return code }; if m == 15 { guard let k = next() else { return code }; s = k + 18 } else { s = m + 3 } }
            let t = s == 0 ? 0 : to(s)
            if t < 3 { out.append(t << 2) } else if t < 18 { out += [12, t - 3] } else { out += [12, 15, t - 18] }
        }
        return String(out.reversed().map { Character(String($0, radix: 16, uppercase: true)) })
    }
    /// The smaller triangles a split makes, in Orca's order. `sides` is how many edges are cut, `k` the special corner.
    static func kids(_ t: [P], _ sides: Int, _ k: Int) -> [[P]] {
        var v = [t[k], t[(k + 1) % 3], t[(k + 2) % 3]]
        func mid(_ i: Int, _ j: Int) -> P { (v[i] + v[j]) / 2 }
        switch sides {
        case 1:
            v.insert(mid(2, 1), at: 2)
            return [[v[0], v[1], v[2]], [v[2], v[3], v[0]]]
        case 2:
            v.insert(mid(1, 0), at: 1); v.insert(mid(0, 3), at: 4)
            return [[v[0], v[1], v[4]], [v[1], v[2], v[4]], [v[2], v[3], v[4]]]
        default:
            v.insert(mid(1, 0), at: 1); v.insert(mid(3, 2), at: 3); v.insert(mid(0, 4), at: 5)
            return [[v[0], v[1], v[5]], [v[1], v[2], v[3]], [v[3], v[4], v[5]], [v[1], v[3], v[5]]]
        }
    }
    static func leaves(_ code: String, _ a: P, _ b: P, _ c: P) -> [(a: P, b: P, c: P, state: Int)] {
        var digits = Array(code.utf8)[...]
        var bad = false
        func next() -> Int {
            guard let ch = digits.popLast(), let v = Character(UnicodeScalar(ch)).hexDigitValue else { bad = true; return 0 }
            return v
        }
        var out: [(a: P, b: P, c: P, state: Int)] = []
        func walk(_ t: [P], _ depth: Int) {
            let n = next(), sides = n & 3
            if bad || depth > 24 { bad = true; return }
            if sides == 0 {
                var s = n >> 2
                if s == 3 { let m = next(); s = m == 15 ? next() + 18 : m + 3 }
                out.append((t[0], t[1], t[2], s)); return
            }
            let k = sides == 3 ? 0 : n >> 2
            guard k < 3 else { bad = true; return }
            for kid in kids(t, sides, k).reversed() { walk(kid, depth + 1) }
        }
        walk([a, b, c], 0)
        return bad ? [(a, b, c, 0)] : out   // damaged paint: the triangle keeps its part's filament, as Orca does
    }
}
