// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

/// One of Orca's settings, as the engine describes it.
public struct OrcaSetting: Sendable, Codable, Identifiable, Equatable {
    public enum Kind: String, Sendable, Codable { case `switch`, choice, whole, number, percent, either, text }
    public var key: String, type: Kind, value: String, label: String, tip: String, unit: String
    /// Text that runs over several lines, like G-code.
    public var lines: Bool
    /// Can be left to the printer's own value, which Orca writes as "nil".
    public var optional: Bool
    public var min: Double?, max: Double?
    public var choices: [String]?, names: [String]?
    public var id: String { key }

    public func name(of v: String) -> String {
        if v == "nil" { return "Printer's own" }
        switch type {
        case .switch: return v == "1" ? "On" : "Off"
        case .choice: return choices?.firstIndex(of: v).flatMap { names?[$0] } ?? v
        case .text: return v.isEmpty ? "Empty" : v.contains("\n") ? "\(v.split(separator: "\n").count) lines" : v
        default: return unit.isEmpty || v.hasSuffix("%") ? v : "\(v) \(shortUnit)"
        }
    }
    /// "mm or %" beside a number that already says which one it is.
    public var shortUnit: String { unit.replacingOccurrences(of: " or %", with: "").replacingOccurrences(of: "\u{2103}", with: "°C") }

    public struct Wrong: Error, Equatable { public var why: String }
    /// What someone typed, tidied up the way Orca writes it.
    public func read(_ typed: String) throws -> String {
        if type == .text { return typed }
        var t = typed.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let percent = t.hasSuffix("%")
        if percent { t = String(t.dropLast()).trimmingCharacters(in: .whitespaces) }
        guard let v = Double(t), v.isFinite else { throw Wrong(why: type == .either ? "Type a number, or a percent like 50%." : "Type a number.") }
        if percent, type == .whole || type == .number { throw Wrong(why: "This one can't be a percent.") }
        if type == .whole, v != v.rounded() { throw Wrong(why: "Type a whole number.") }
        if let m = min, v < m, !(percent && type == .either) { throw Wrong(why: "The lowest it goes is \(Self.plain(m)).") }
        if let m = max, v > m, !(percent && type == .either) { throw Wrong(why: "The highest it goes is \(Self.plain(m)).") }
        return Self.plain(v) + (percent || type == .percent ? "%" : "")
    }
    static func plain(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e9 { return String(Int(v)) }
        var s = String(format: "%.5f", v)
        while s.hasSuffix("0") { s.removeLast() }
        return s
    }
    /// Whether two values are the same thing written differently, like "15" and "15%" for a percent.
    public func same(_ a: String, _ b: String) -> Bool { a == b || (type != .text && (try? read(a)) != nil && (try? read(a)) == (try? read(b))) }
    public func matches(_ words: String) -> Bool {
        let all = "\(label) \(key.replacingOccurrences(of: "_", with: " ")) \(tip)"
        return words.split(separator: " ").allSatisfy { all.localizedStandardContains($0) }
    }
}

/// Orca's pages of settings, filled in for one preset.
public struct SettingsPage: Sendable, Identifiable, Equatable {
    public struct Group: Sendable, Identifiable, Equatable { public var name: String, settings: [OrcaSetting]; public var id: String { name }
        public init(name: String, settings: [OrcaSetting]) { self.name = name; self.settings = settings }
    }
    public var name: String, groups: [Group]
    public var id: String { name }
    public var all: [OrcaSetting] { groups.flatMap(\.settings) }

    public struct Layout: Codable, Sendable {
        public struct Page: Codable, Sendable { public struct Group: Codable, Sendable { public var name: String, keys: [String] }; public var name: String, groups: [Group] }
        public var print: [Page], filament: [Page]
    }
    public static func fill(_ layout: [Layout.Page], with known: [OrcaSetting]) -> [SettingsPage] {
        let by = Dictionary(known.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        return layout.compactMap { p in
            let g = p.groups.compactMap { g in let s = g.keys.compactMap { by[$0] }; return s.isEmpty ? nil : Group(name: g.name, settings: s) }
            return g.isEmpty ? nil : SettingsPage(name: p.name, groups: g)
        }
    }
}

extension SliceSettings {
    /// The value a setting has now, or nil when it's still the preset's. A few of Orca's are on the simple screen too,
    /// and live there, so both screens always say the same thing.
    public func value(_ key: String) -> String? {
        switch key {
        case "wall_loops": changes[key] ?? "\(walls)"
        case "sparse_infill_density": changes[key] ?? "\(infill)%"
        case "enable_support": supports == .off ? "0" : "1"
        case "support_type": changes[key] ?? "tree(auto)"
        case "enable_prime_tower": primeTower ? "1" : "0"
        default: changes[key]
        }
    }
    public mutating func set(_ key: String, _ value: String?, standard: String) {
        let v = value ?? standard
        switch key {
        case "wall_loops": changes[key] = nil; if let n = Int(v), (1...10).contains(n) { walls = n } else { changes[key] = v }
        case "sparse_infill_density":
            changes[key] = nil
            if let n = Int(v.replacingOccurrences(of: "%", with: "")), n % 5 == 0, (0...100).contains(n) { infill = n } else { changes[key] = v }
        case "enable_support": supports = v == "1" ? .tree : .off
        case "support_type": changes[key] = v == "tree(auto)" ? nil : v
        case "enable_prime_tower": primeTower = v == "1"
        default: changes[key] = v == standard ? nil : v
        }
    }
}
