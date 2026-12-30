// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// One solid piece of a model, already in plate coordinates (mm, Z up).
public struct ModelPart: Sendable, Identifiable {
    public let id: Int
    public var name: String
    /// Which of the file's filaments it prints with, counted from 0.
    public var filament: Int
    /// Three corners per triangle.
    public var corners: [SIMD3<Float>]
    /// The filament of each triangle where the file is painted; empty when it isn't.
    public var paint: [UInt8]
    /// A painted part as the file has it, for the slicer: whole triangles and their paint codes. `corners` holds the
    /// same surface cut along the paint, which is right for looking at but would leave the slicer open edges.
    public var source: Source?
    public struct Source: Sendable { public var corners: [SIMD3<Float>], codes: [Int: String] }
    /// Parts with the same number belong together and move as one thing.
    public var object = 0

    public init(id: Int, name: String, filament: Int, corners: [SIMD3<Float>], paint: [UInt8] = [], source: Source? = nil) {
        self.id = id; self.name = name; self.filament = filament; self.corners = corners; self.paint = paint; self.source = source
    }
    public var triangleCount: Int { corners.count / 3 }
}

public struct FileFilament: Sendable, Equatable, Codable {
    public var color: RGB
    public var material: String?
    public init(color: RGB, material: String?) { self.color = color; self.material = material }
}

public struct Model: Sendable {
    public var name: String
    public var parts: [ModelPart]
    public var filaments: [FileFilament]
    /// The names of the file's plates when it has more than one, and which of them this is.
    public var plates: [String] = [], plate = 0
    /// More of the same thing: how far from it each copy stands, by the thing's number.
    public var copies: [Int: [SIMD2<Float>]] = [:]
    /// The things on the plate, each as a list of its parts.
    public var objects: [[Int]] {
        var order: [Int] = [], by: [Int: [Int]] = [:]
        for (i, p) in parts.enumerated() { if by[p.object] == nil { order.append(p.object) }; by[p.object, default: []].append(i) }
        return order.map { by[$0]! }
    }
    /// How many things are on the plate, copies and all.
    public var pieces: Int { objects.count + copies.values.reduce(0) { $0 + $1.count } }

    public init(name: String, parts: [ModelPart], filaments: [FileFilament]) {
        self.name = name; self.parts = parts; self.filaments = filaments
    }

    public var bounds: (min: SIMD3<Float>, max: SIMD3<Float>)? {
        var lo = SIMD3<Float>(repeating: .infinity), hi = SIMD3<Float>(repeating: -.infinity)
        for p in parts {
            var a = SIMD3<Float>(repeating: .infinity), b = -a
            for c in p.corners { a = simd_min(a, c); b = simd_max(b, c) }
            lo = simd_min(lo, a); hi = simd_max(hi, b)
            for o in copies[p.object] ?? [] { lo = simd_min(lo, a + SIMD3(o, 0)); hi = simd_max(hi, b + SIMD3(o, 0)) }
        }
        return lo.x.isFinite ? (lo, hi) : nil
    }
    public var size: SIMD3<Float> { bounds.map { $0.max - $0.min } ?? .zero }

    /// The filaments the model really uses, in order.
    public var usedFilaments: [Int] {
        var used = Set<Int>()
        for p in parts { if p.paint.isEmpty { used.insert(p.filament) } else { for f in p.paint { used.insert(Int(f)) } } }
        return used.sorted()
    }

    /// The names of the parts that print with a filament, for the Toolheads list.
    public func partNames(filament: Int) -> [String] {
        parts.filter { $0.filament == filament && $0.paint.isEmpty }.map(\.name)
    }

    /// Centers the model on the plate with its lowest point on the surface.
    public mutating func center(on plate: Plate = .u1) {
        guard let b = bounds else { return }
        let move = SIMD3<Float>(plate.width / 2 - (b.min.x + b.max.x) / 2, plate.depth / 2 - (b.min.y + b.max.y) / 2, -b.min.z)
        transform { $0 + move }
    }
    public mutating func scale(by k: Float) { transform { $0 * k }; copies = copies.mapValues { $0.map { $0 * k } }; center() }

    /// A file often holds several things side by side, and some hold one thing in pieces. What stands on the plate with
    /// nothing above or below it can move by itself. If anything floats, the pieces were placed on purpose and stay together.
    mutating func findObjects() {
        let all = objects
        guard all.count > 1 else { return }
        let boxes = all.map { o in
            var lo = SIMD3<Float>(repeating: .infinity), hi = -lo
            for i in o { for c in parts[i].corners { lo = simd_min(lo, c); hi = simd_max(hi, c) } }
            return (lo, hi)
        }
        let floor = boxes.map(\.0.z).min()!
        var up = Array(all.indices)
        func root(_ i: Int) -> Int { var r = i; while up[r] != r { r = up[r] }; return r }
        for i in all.indices { for j in all.indices where j > i {
            let (a, b) = (boxes[i], boxes[j])
            if a.0.x < b.1.x, b.0.x < a.1.x, a.0.y < b.1.y, b.0.y < a.1.y { up[root(j)] = root(i) }
        } }
        let lowest = Dictionary(grouping: all.indices, by: root).mapValues { $0.map { boxes[$0].0.z }.min()! }
        let apart = lowest.values.allSatisfy { $0 < floor + 0.05 }
        for (i, o) in all.enumerated() { for p in o { parts[p].object = apart ? root(i) : 0 } }
    }

    private mutating func transform(_ f: (SIMD3<Float>) -> SIMD3<Float>) {
        for i in parts.indices {
            for j in parts[i].corners.indices { parts[i].corners[j] = f(parts[i].corners[j]) }
            if parts[i].source != nil { for j in parts[i].source!.corners.indices { parts[i].source!.corners[j] = f(parts[i].source!.corners[j]) } }
        }
    }
}

/// The U1's printable space, from Orca's U1 profile (270 x 270 x 270 mm).
public struct Plate: Sendable {
    public var width: Float, depth: Float, height: Float
    public static let u1 = Plate(width: 270, depth: 270, height: 270)
    public func fits(_ size: SIMD3<Float>) -> Bool { size.x <= width && size.y <= depth && size.z <= height }
}

public struct RGB: Sendable, Equatable, Hashable, Codable {
    public var r: UInt8, g: UInt8, b: UInt8
    public init(r: UInt8, g: UInt8, b: UInt8) { self.r = r; self.g = g; self.b = b }
    /// Reads "#RRGGBB", "RRGGBB" and "RRGGBBAA".
    public init?(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else { return nil }
        self.init(r: UInt8(v >> 16 & 255), g: UInt8(v >> 8 & 255), b: UInt8(v & 255))
    }
    public var luminance: Double {
        func l(_ c: UInt8) -> Double { let v = Double(c) / 255; return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * l(r) + 0.7152 * l(g) + 0.0722 * l(b)
    }
    /// How different two colors look, 0 for the same (a weighted RGB distance, plenty for matching spools).
    public func distance(to o: RGB) -> Double {
        let m = (Double(r) + Double(o.r)) / 2, dr = Double(r) - Double(o.r), dg = Double(g) - Double(o.g), db = Double(b) - Double(o.b)
        return ((2 + m / 256) * dr * dr + 4 * dg * dg + (2 + (255 - m) / 256) * db * db).squareRoot()
    }
    /// A plain name, for VoiceOver and for telling spools apart without relying on color.
    public var plainName: String {
        let R = Double(r) / 255, G = Double(g) / 255, B = Double(b) / 255
        let hi = max(R, G, B), lo = min(R, G, B), d = hi - lo
        if d < 0.1 || (hi < 0.24) { return hi < 0.24 ? "Black" : hi < 0.45 ? "Dark gray" : hi < 0.88 ? "Gray" : "White" }
        var h = hi == R ? (G - B) / d : hi == G ? 2 + (B - R) / d : 4 + (R - G) / d
        h = h < 0 ? h * 60 + 360 : h * 60
        let s = d / hi
        if s < 0.35, h < 70 { return hi > 0.7 ? "Beige" : "Brown" }
        switch h {
        case ..<14, 345...: return s < 0.55 && hi > 0.8 ? "Pink" : "Red"
        case ..<42: return hi < 0.62 ? "Brown" : "Orange"
        case ..<68: return "Yellow"
        case ..<165: return "Green"
        case ..<195: return "Teal"
        case ..<255: return "Blue"
        case ..<290: return "Purple"
        default: return "Pink"
        }
    }
}

public enum ModelFileError: LocalizedError, Equatable {
    case notReadable, empty, unsupported(String), damaged(String)
    public var errorDescription: String? {
        switch self {
        case .notReadable: "This file couldn't be opened. Try saving it to Files first, then open it again."
        case .empty: "There's no model in this file."
        case .unsupported(let ext): "\(ext.isEmpty ? "This kind of file" : "A .\(ext) file") can't be opened here. Use a 3MF, an STL or U1 G-code."
        case .damaged(let what): "This file is damaged: \(what). Download it again."
        }
    }
}
