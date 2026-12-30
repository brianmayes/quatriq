// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// The choices on the Settings screen. The starting values are Snapmaker's own for "0.20mm Standard @Snapmaker U1 (0.4 nozzle)".
public struct SliceSettings: Sendable, Equatable, Codable {
    public struct Quality: Sendable, Equatable, Codable, Identifiable, Hashable {
        public var height: Double, name: String
        public var id: Double { height }
        public var label: String { String(format: "%.2f", height) }
        /// Snapmaker Orca's preset name on a 0.4 mm nozzle.
        public var preset: String { "\(label)mm Standard @Snapmaker U1 (0.4 nozzle)" }
        public static let all = [Quality(height: 0.08, name: "Extra Fine"), Quality(height: 0.12, name: "Fine"), Quality(height: 0.16, name: "Optimal"),
                                 Quality(height: 0.20, name: "Standard"), Quality(height: 0.24, name: "Draft"), Quality(height: 0.28, name: "Extra Draft")]
    }
    public enum Supports: String, Sendable, Codable, CaseIterable { case off, tree }
    /// The U1's two steel plates. The smooth one has its own bed heat and nozzle height, so it has to be the one that's on.
    public enum Plate: String, Sendable, Codable, CaseIterable {
        case textured = "Textured PEI Plate", smooth = "High Temp Plate"
        public var name: String { self == .textured ? "Textured" : "Smooth" }
    }
    public var plate = Plate.textured
    public var quality = Quality.all[3]
    /// The simple screen's steppers. Setting one by hand there takes over from a finer value on the Advanced screen.
    public var walls = 2 { didSet { if walls != oldValue { changes["wall_loops"] = nil } } }
    public var infill = 15 { didSet { if infill != oldValue { changes["sparse_infill_density"] = nil } } }
    public var supports = Supports.off
    public var primeTower = true
    private var advanced: [String: String]?
    /// Anything else that was changed on the Advanced screens, in Orca's own words.
    public var changes: [String: String] { get { advanced ?? [:] } set { advanced = newValue.isEmpty ? nil : newValue } }
    public init() {}

    public var summary: String {
        "\(walls) \(walls == 1 ? "wall" : "walls"), \(infill)% infill, \(supports == .off ? "no supports" : "tree supports")\(plate == .smooth ? ", smooth plate" : "")\(changes.isEmpty ? "" : ", \(changes.count) more \(changes.count == 1 ? "change" : "changes")")"
    }
}

/// Which toolhead prints each of the file's filaments (file filament → toolhead, both from 0).
public struct ToolheadMap: Sendable, Equatable {
    public var toolhead: [Int: Int]
    public init(_ t: [Int: Int] = [:]) { toolhead = t }

    public struct Loaded: Sendable, Equatable {
        public var color: RGB?, material: String?
        public init(color: RGB?, material: String?) { self.color = color; self.material = material }
    }

    /// Finds the closest loaded color for every filament, using each toolhead once while there are enough. All the
    /// orders are tried (24 at most), so one near miss never pushes another color far off.
    public static func match(_ file: [Int: FileFilament], loaded: [Loaded]) -> ToolheadMap {
        let want = file.keys.sorted()
        func cost(_ f: Int, _ t: Int) -> Double {
            guard t < loaded.count, let c = loaded[t].color else { return 2000 }
            let sameKind = file[f]?.material.flatMap { m in loaded[t].material.map { family($0) == family(m) } } ?? true
            return file[f]!.color.distance(to: c) + (sameKind ? 0 : 60)
        }
        guard want.count <= 4 else {
            return ToolheadMap(Dictionary(uniqueKeysWithValues: want.map { f in (f, (0..<4).min { cost(f, $0) < cost(f, $1) } ?? 0) }))
        }
        var best: [Int] = Array(want.indices), low = Double.infinity
        func go(_ i: Int, _ used: [Int], _ sum: Double) {
            if sum >= low { return }
            if i == want.count { low = sum; best = used; return }
            for t in 0..<4 where !used.contains(t) { go(i + 1, used + [t], sum + cost(want[i], t)) }
        }
        go(0, [], 0)
        return ToolheadMap(Dictionary(uniqueKeysWithValues: zip(want, best)))
    }

    /// "PLA Silk", "PLA PolyTerra" and "PLA" are one family; PLA and PETG aren't.
    public static func family(_ material: String) -> String {
        String(material.uppercased().split(whereSeparator: { $0 == " " || $0 == "_" }).first ?? "")
    }
}
