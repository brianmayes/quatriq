// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public struct SliceRequest: Sendable {
    /// One solid for the slicer, on the toolhead that prints it.
    /// `object` counts the things on the plate from 0. Parts of one thing print as one.
    public struct Part: Sendable { public var name: String, toolhead: Int, corners: [SIMD3<Float>], codes: [Int: String], object: Int }
    public struct Copy: Sendable, Equatable { public var object: Int, offset: SIMD2<Float> }
    public var name: String
    public var parts: [Part]
    public var copies: [Copy]
    /// Orca's filament profile and the color, for each of the four toolheads.
    public var filaments: [String], colors: [RGB]
    public var process: String
    public var settings: [String: String]
    /// What was changed for the filament in each toolhead.
    public var filamentSettings: [[String: String]] = [[:], [:], [:], [:]]

    public init(model: Model, map: ToolheadMap, settings s: SliceSettings, toolheads: [Toolhead], filamentChanges: [String: [String: String]] = [:]) throws {
        name = model.name; process = s.quality.preset
        let things = model.objects
        var number: [Int: Int] = [:]
        for (n, o) in things.enumerated() { for i in o { number[i] = n } }
        copies = things.enumerated().flatMap { n, o in (model.copies[model.parts[o[0]].object] ?? []).map { Copy(object: n, offset: $0) } }
        parts = model.parts.enumerated().map { i, p in
            let src = p.source
            return Part(name: p.name, toolhead: map.toolhead[p.filament] ?? min(3, p.filament), corners: src?.corners ?? p.corners,
                        codes: (src?.codes ?? [:]).mapValues { PaintCode.renumbered($0) { (map.toolhead[$0 - 1] ?? min(3, $0 - 1)) + 1 } }, object: number[i]!)
        }
        settings = ["wall_loops": "\(s.walls)", "sparse_infill_density": "\(s.infill)%", "enable_support": s.supports == .off ? "0" : "1",
                    "support_type": "tree(auto)", "enable_prime_tower": s.primeTower ? "1" : "0", "curr_bed_type": s.plate.rawValue].merging(s.changes) { $1 }
        var f: [String] = [], c: [RGB] = []
        for t in 0..<4 {
            let from = map.toolhead.filter { $0.value == t }.keys.min().flatMap { $0 < model.filaments.count ? model.filaments[$0] : nil }
            let h = t < toolheads.count ? toolheads[t] : Toolhead(id: t)
            let material = (h.isLoaded ? h.material : nil) ?? from?.material ?? "PLA"
            // A spool nobody has a profile for only matters if the model prints with it.
            guard let p = OrcaProfiles.filament(material, maker: h.isLoaded ? h.maker : nil) ?? (from == nil ? OrcaProfiles.filament("PLA", maker: nil) : nil) else { throw SliceError.noProfile(material, t + 1) }
            f.append(p); c.append((h.isLoaded ? h.color : nil) ?? from?.color ?? RGB(r: 185, g: 186, b: 189))
        }
        filaments = f; colors = c; filamentSettings = f.map { filamentChanges[$0] ?? [:] }
    }
}

public enum SliceError: LocalizedError, Equatable {
    case noProfile(String, Int), engine(String)
    public var errorDescription: String? {
        switch self {
        case .noProfile(let m, let t): "Snapmaker has no U1 profile for \(m), which is in toolhead \(t). Load something else there, or slice this one on a computer."
        case .engine(let why): why.isEmpty ? "Orca's engine stopped without saying why." : why
        }
    }
}

/// Snapmaker Orca's filament profiles for a U1 with 0.4 mm nozzles, picked by what the printer says is loaded.
public enum OrcaProfiles {
    public static func filament(_ material: String, maker: String?) -> String? { name(material, maker: maker).map { "\($0) @U1 0.4 nozzle" } }

    private static func name(_ material: String, maker: String?) -> String? {
        let m = material.uppercased(), kind = ToolheadMap.family(material), by = (maker ?? "").lowercased()
        let snapmaker = by == "snapmaker", polymaker = by == "polymaker"
        func has(_ s: String) -> Bool { m.contains(s) }
        switch kind {
        case "PLA", "PLA+":
            if has("SUPPORT") { return snapmaker ? "Snapmaker Support For PLA" : "Generic Support For PLA" }
            if has("CF") { return snapmaker ? "Snapmaker PLA-CF" : "Generic PLA-CF" }
            if has("SILK") { return snapmaker ? "Snapmaker PLA Silk" : polymaker ? "Polymaker Silk PLA Family" : "Generic PLA Silk" }
            if snapmaker {
                for (word, name) in [("SNAPSPEED", "SnapSpeed"), ("MATTE", "Matte"), ("WOOD", "Wood"), ("MARBLE", "Marble"), ("GLOW", "Glow"), ("GRADIENT", "Gradient"), ("RAINBOW", "Rainbow"),
                                     ("STARLIGHT", "Starlight"), ("TRANSLUCENT", "Translucent"), ("FULL SPECTRUM", "Full Spectrum")] where has(word) { return "Snapmaker PLA \(name)" }
                return "Snapmaker PLA Basic"
            }
            // Snapmaker Orca's own pick for a PolyTerra spool.
            if has("POLYTERRA") { return "Generic PLA" }
            return polymaker ? (has("TOUGH") ? "Polymaker Tough PLA Family" : "Polymaker General PLA Family") : has("HIGH SPEED") ? "Generic PLA High Speed" : "Generic PLA"
        case "PLA-CF": return snapmaker ? "Snapmaker PLA-CF" : "Generic PLA-CF"
        case "PLA-S": return snapmaker ? "Snapmaker Support For PLA" : "Generic Support For PLA"
        case "PETG":
            if has("CF") { return snapmaker ? "Snapmaker PETG-CF" : "Generic PETG-CF" }
            if has("GF") { return "Generic PETG-GF" }
            if has("HF") { return snapmaker ? "Snapmaker PETG HF" : "Generic PETG HF" }
            return snapmaker ? (has("TRANSLUCENT") ? "Snapmaker PETG Translucent" : "Snapmaker PETG") : "Generic PETG"
        case "PETG-CF": return snapmaker ? "Snapmaker PETG-CF" : "Generic PETG-CF"
        case "PETG-GF": return "Generic PETG-GF"
        case "PCTG": return "Generic PCTG"
        case "TPU":
            if has("95A HF") { return snapmaker ? "Snapmaker TPU 95A HF" : "Generic TPU 95A HF" }
            return snapmaker ? (has("90A") ? "Snapmaker TPU 90A" : "Snapmaker TPU") : "Generic TPU"
        case "PEBA": return "Snapmaker PEBA 90A"
        case "ABS": return snapmaker ? "Snapmaker ABS" : "Generic ABS"
        case "ASA": return snapmaker ? "Snapmaker ASA" : "Generic ASA"
        case "PC": return "Generic PC"
        case "PA": return snapmaker ? "Snapmaker Nylon" : "Generic PA"
        case "PA-CF", "PAHT-CF": return "Generic PA-CF"
        case "PVA": return snapmaker ? "Snapmaker PVA" : "Generic PVA"
        case "BVOH": return "Generic BVOH"
        default: return nil
        }
    }
}

/// What turns a model into G-code. The app talks to this and never to libslic3r itself, so the engine can be updated
/// on its own.
public protocol SliceEngine: Sendable {
    var name: String { get }
    /// Writes the G-code, and gives back anything the slicer wants the person to know.
    func slice(_ request: SliceRequest, to file: URL, progress: @escaping @Sendable (Double, String) -> Void) async throws -> String?
}
