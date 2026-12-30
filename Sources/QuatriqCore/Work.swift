// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import simd

/// What's on the plate, kept on the phone so closing the app loses nothing: the model, and painting or moving that isn't
/// done yet. Writes take turns, and each file replaces the last one whole.
public actor Work {
    /// Painting so far. The filaments and the map are here too, since picking a new color adds one.
    public struct Paint: Codable, Sendable { public var stamp: String, codes: [Int: String], base: [Int], filaments: [FileFilament], map: [Int: Int]
        public init(stamp: String, codes: [Int: String], base: [Int], filaments: [FileFilament], map: [Int: Int]) { self.stamp = stamp; self.codes = codes; self.base = base; self.filaments = filaments; self.map = map }
    }
    /// Moving so far: each thing's nine numbers and where its copies stand.
    public struct Move: Codable, Sendable { public var stamp: String, turns: [[Float]], spots: [[SIMD2<Float>]], gap: Float
        public init(stamp: String, turns: [[Float]], spots: [[SIMD2<Float>]], gap: Float) { self.stamp = stamp; self.turns = turns; self.spots = spots; self.gap = gap }
    }
    public struct Found: Sendable { public var model: Model, others: [Int: Model], map: [Int: Int], file: URL?, stamp: String, paint: Paint?, move: Move? }
    private struct Note: Codable { var version = 1, stamp: String, map: [Int: Int], file: String?, others: [Int] }

    public nonisolated let folder: URL
    public init(folder: URL) { self.folder = folder }
    private func at(_ n: String) -> URL { folder.appendingPathComponent(n) }
    private func put(_ d: Data, _ n: String) throws { try d.write(to: at(n), options: .atomic) }

    /// Keeps the model, and drops the unfinished work that belonged to the one before.
    public func keep(_ m: Model, others: [Int: Model], map: [Int: Int], file: URL?, stamp: String) {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var f = folder, v = URLResourceValues(); v.isExcludedFromBackup = true; try? f.setResourceValues(v)
            for (n, o) in others { try put(Self.pack(o), "plate\(n)") }
            try put(Self.pack(m), "model")
            // Last, so a phone that dies halfway still has a note that fits its files.
            try put(JSONEncoder().encode(Note(stamp: stamp, map: map, file: file?.lastPathComponent, others: others.keys.sorted())), "note")
            for n in ["paint", "move"] { try? FileManager.default.removeItem(at: at(n)) }
        } catch {}
    }
    public func keep(_ p: Paint) { if let d = try? JSONEncoder().encode(p) { try? put(d, "paint") } }
    public func keep(_ m: Move) { if let d = try? JSONEncoder().encode(m) { try? put(d, "move") } }
    public func drop() { for n in ["paint", "move"] { try? FileManager.default.removeItem(at: at(n)) } }

    public func find() -> Found? {
        func read<T: Decodable>(_ n: String, _ t: T.Type) -> T? { (try? Data(contentsOf: at(n))).flatMap { try? JSONDecoder().decode(t, from: $0) } }
        guard let n = read("note", Note.self), n.version == 1, let d = try? Data(contentsOf: at("model")), let m = Self.unpack(d) else { return nil }
        var others: [Int: Model] = [:]
        for i in n.others { if let d = try? Data(contentsOf: at("plate\(i)")), let o = Self.unpack(d) { others[i] = o } }
        let file = n.file.map { folder.appendingPathComponent("source").appendingPathComponent($0) }
        let p = read("paint", Paint.self), v = read("move", Move.self)
        return Found(model: m, others: others, map: n.map, file: file.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }, stamp: n.stamp,
                     paint: p?.stamp == n.stamp ? p : nil, move: v?.stamp == n.stamp ? v : nil)
    }
    /// Moves the lot aside, for when opening it brought the app down.
    public func setAside() {
        let to = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + "-aside")
        try? FileManager.default.removeItem(at: to); try? FileManager.default.moveItem(at: folder, to: to)
    }

    // MARK: Packing

    private struct Box: Codable {
        struct Part: Codable { var id: Int, name: String, filament: Int, object: Int, corners: Data, paint: Data, whole: Data?, codes: [Int: String]? }
        var name: String, parts: [Part], filaments: [FileFilament], plates: [String], plate: Int, copies: [Int: [SIMD2<Float>]]
    }
    static func pack(_ m: Model) throws -> Data {
        func flat(_ c: [SIMD3<Float>]) -> Data {
            var f = [Float](); f.reserveCapacity(c.count * 3)
            for p in c { f.append(p.x); f.append(p.y); f.append(p.z) }
            return f.withUnsafeBytes { Data($0) }
        }
        let e = PropertyListEncoder(); e.outputFormat = .binary
        let d = try e.encode(Box(name: m.name, parts: m.parts.map { .init(id: $0.id, name: $0.name, filament: $0.filament, object: $0.object, corners: flat($0.corners), paint: Data($0.paint), whole: $0.source.map { flat($0.corners) }, codes: $0.source?.codes) },
                                 filaments: m.filaments, plates: m.plates, plate: m.plate, copies: m.copies))
        return try (d as NSData).compressed(using: .lz4) as Data
    }
    static func unpack(_ d: Data) -> Model? {
        guard let raw = try? (d as NSData).decompressed(using: .lz4) as Data, let b = try? PropertyListDecoder().decode(Box.self, from: raw) else { return nil }
        func points(_ d: Data) -> [SIMD3<Float>]? {
            guard d.count % 36 == 0 else { return nil }
            return d.withUnsafeBytes { r in (0..<d.count / 12).map { i in
                func f(_ k: Int) -> Float { r.loadUnaligned(fromByteOffset: i * 12 + k * 4, as: Float.self) }
                return SIMD3(f(0), f(1), f(2))
            } }
        }
        var parts: [ModelPart] = []
        for p in b.parts {
            guard let c = points(p.corners), p.paint.isEmpty || p.paint.count * 3 == c.count else { return nil }
            var q = ModelPart(id: p.id, name: p.name, filament: p.filament, corners: c, paint: Array(p.paint))
            if let w = p.whole { guard let whole = points(w) else { return nil }; q.source = .init(corners: whole, codes: p.codes ?? [:]) }
            q.object = p.object; parts.append(q)
        }
        guard !parts.isEmpty else { return nil }
        var m = Model(name: b.name, parts: parts, filaments: b.filaments)
        m.plates = b.plates; m.plate = b.plate; m.copies = b.copies
        return m
    }
}

extension Painter {
    /// The paint as it stands. Quick to take, and written out later off the main thread.
    public struct Progress: Sendable {
        let paint: [Int: Paint]; public let base: [Int]
        public var codes: [Int: String] { paint.mapValues(\.code) }
    }
}

extension Mover {
    public var turns: [[Float]] { things.map { t in (0..<3).flatMap { c in (0..<3).map { t.turn[c][$0] } } } }
}

/// The picture the U1 shows beside a file on its screen, as Snapmaker's own slicer writes it: PNGs as text at the top.
public enum GCodePicture {
    public static let sizes = [48, 300]
    public static func add(_ pictures: [(size: Int, png: Data)], to file: URL) throws {
        let d = try Data(contentsOf: file, options: .mappedIfSafe), mark = Data("; HEADER_BLOCK_END\n".utf8)
        guard !pictures.isEmpty, let head = d.range(of: mark, in: 0..<min(d.count, 1 << 16)) else { return }
        var text = ""
        for p in pictures {
            let b = Array(p.png.base64EncodedString().utf8)
            text += "\n; THUMBNAIL_BLOCK_START\n\n;\n; thumbnail begin \(p.size)x\(p.size) \(b.count)\n"
            for i in stride(from: 0, to: b.count, by: 78) { text += "; " + String(decoding: b[i..<min(i + 78, b.count)], as: UTF8.self) + "\n" }
            text += "; thumbnail end\n; THUMBNAIL_BLOCK_END\n"
        }
        let new = file.appendingPathExtension("new")
        FileManager.default.createFile(atPath: new.path, contents: nil)
        let h = try FileHandle(forWritingTo: new)
        do { try h.write(contentsOf: d[..<head.upperBound]); try h.write(contentsOf: Data(text.utf8)); try h.write(contentsOf: d[head.upperBound...]); try h.close() }
        catch { try? h.close(); try? FileManager.default.removeItem(at: new); throw error }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: new)
    }
}

/// A pretend U1, for trying the app without one, loaded to match the sample model. A print takes about a minute and a half, whatever its real time.
struct DemoU1 {
    static let spools: [(String, String)] = [("2B2C30", "PETG"), ("F3F2EE", "PETG"), ("F0711F", "PETG"), ("2F7FD0", "PETG")]
    static let warmUp = 6.0, long = 90.0
    struct Print { var file: String, seconds: Double, layers: [[Int]], ran = 0.0, since: Date? = nil, stopped = false }
    var waiting: Print?, print: Print?

    private func ran(_ p: Print, _ now: Date) -> Double { p.ran + (p.since.map { now.timeIntervalSince($0) } ?? 0) }
    func status(_ now: Date = Date()) -> PrinterStatus {
        var s = PrinterStatus(), hot: Int?, used = Set<Int>()
        if let p = print {
            let t = ran(p, now), k = min(1, max(0, (t - Self.warmUp) / Self.long)), n = p.layers.count
            s.file = p.file; s.progress = k; s.elapsed = k * p.seconds; s.layers = n
            s.layer = t < Self.warmUp ? 0 : min(n, Int(k * Double(n)) + 1)
            s.phase = p.stopped ? .stopped : k >= 1 ? .finished : p.since == nil ? .paused : .printing
            used = Set(p.layers.flatMap { $0 })
            if s.phase == .printing || s.phase == .paused, n > 0 {
                let here = p.layers[max(0, min(n, s.layer ?? 1) - 1)]
                hot = here.isEmpty ? used.min() : here[Int(t / 2) % here.count]
            }
        }
        let on = s.phase == .printing || s.phase == .paused
        s.bed = on ? 80 : 24; s.activeTool = hot
        s.toolheads = Self.spools.enumerated().map { i, c in
            let heat = !on || !used.contains(i) ? 25.0 : i == hot ? 255 : 180
            return Toolhead(id: i, isLoaded: true, color: RGB(hex: c.0), material: c.1, maker: "Generic", temperature: heat, target: on && used.contains(i) ? heat : 0, nozzle: 0.4)
        }
        return s
    }
    mutating func start(_ now: Date = Date()) throws {
        guard ![.printing, .paused].contains(status(now).phase) else { throw PrinterError.busy }
        guard var p = waiting else { throw PrinterError.refused("there's no file") }
        p.since = now; print = p
    }
    mutating func send(_ a: Printer.Action, _ now: Date = Date()) {
        guard var p = print, [.printing, .paused].contains(status(now).phase) else { return }
        switch a {
        case .pause, .cancel: p.ran = ran(p, now); p.since = nil; p.stopped = a == .cancel
        case .resume: if p.since == nil { p.since = now }
        }
        print = p
    }
}
