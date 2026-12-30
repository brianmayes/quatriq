// SPDX-License-Identifier: AGPL-3.0-only
#if DEBUG
import Foundation
import QuatriqCore

/// `-batch jobs.json` slices a list of files with nobody tapping, for tools/stress.sh. Each job is
/// {"file", "out", "materials": [4], "quality": 0.2, "walls", "infill", "supports", "tower", "scale", "stop"}.
enum Batch {
    struct Job: Decodable { var file: String, out: String, materials: [String]?, quality: Double?, walls: Int?, infill: Int?, supports: Bool?, tower: Bool?, scale: Float?, stop: Double?, plate: Int?, smooth: Bool?, set: [String: String]?, copies: Int?, turn: [Double]?, mirror: Int?, best: Bool? }

    static func run(_ list: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: list)), let jobs = try? JSONDecoder().decode([Job].self, from: d) else { print("BATCH can't read \(list)"); return }
        for j in jobs {
            let tag = URL(fileURLWithPath: j.out).lastPathComponent, start = Date()
            try? FileManager.default.removeItem(atPath: j.out)
            do {
                var m = try ModelReader.read(url: URL(fileURLWithPath: j.file), plate: j.plate ?? 0)
                if let s = j.scale { m.scale(by: s) }
                if j.copies != nil || j.turn != nil || j.mirror != nil || j.best == true {
                    var v = Mover(m, towerRoom: m.usedFilaments.count > 1)
                    for (a, d) in (j.turn ?? []).enumerated() { v.turn(degrees: d, around: a) }
                    if let a = j.mirror { v.mirror(a) }
                    if j.best == true { for i in v.things.indices { let was = v.contact(i, in: m), h = v.things[i].size.z; if let t = await OrcaEngine.bestWayUp(v.corners(i, in: m)) { v.apply(t, to: i) }; print("BATCH best \(tag) | \(f(Double(h))) mm tall on \(f(Double(was))) mm2 -> \(f(Double(v.things[i].size.z))) mm tall on \(f(Double(v.contact(i, in: m)))) mm2") } }
                    if let n = j.copies { for i in v.things.indices where !v.setCount(n == 0 ? v.room(for: i) : n, i) { print("BATCH no room for \(n)") }; print("BATCH copies \(v.total)") }
                    m = v.applied(to: m)
                }
                let read = Date().timeIntervalSince(start)
                var s = SliceSettings()
                if let q = j.quality, let found = SliceSettings.Quality.all.first(where: { abs($0.height - q) < 0.001 }) { s.quality = found }
                s.walls = j.walls ?? s.walls; s.infill = j.infill ?? s.infill; s.supports = j.supports == true ? .tree : .off; s.primeTower = j.tower ?? true; s.plate = j.smooth == true ? .smooth : .textured
                for (k, v) in j.set ?? [:] { s.set(k, v, standard: "") }
                let heads = (0..<4).map { i in Toolhead(id: i, isLoaded: j.materials != nil, material: j.materials?[i]) }
                let map = ToolheadMap(Dictionary(uniqueKeysWithValues: m.usedFilaments.map { ($0, $0 % 4) }))
                let request = try SliceRequest(model: m, map: map, settings: s, toolheads: heads)
                let task = Task { try await OrcaEngine().slice(request, to: URL(fileURLWithPath: j.out)) { _, _ in } }
                if let after = j.stop { Task { try? await Task.sleep(for: .seconds(after)); task.cancel() } }
                let note = try await task.value
                let sliced = Date().timeIntervalSince(start) - read
                let g = try GCode.read(url: URL(fileURLWithPath: j.out))
                print("BATCH ok   \(tag) | fits \(Plate.u1.fits(m.size)) parts \(m.parts.count) used \(m.usedFilaments.sorted()) | read \(f(read)) slice \(f(sliced)) s | \(g.layers.count) layers \(g.seconds.map { Int($0) } ?? -1) s \(f(g.totalGrams)) g | peak \(peak()) MB | \(note ?? "-")")
            } catch { print("BATCH FAIL \(tag) | \(f(Date().timeIntervalSince(start))) s | \(error is CancellationError ? "stopped" : error.localizedDescription) | left a file: \(FileManager.default.fileExists(atPath: j.out))") }
        }
        print("BATCH END"); exit(0)
    }
    /// `-sweep folder`: changes every setting there is, one at a time and through every choice, and slices a small two-color
    /// model with each. Names each one before trying it, so a crash says where. `-after key` picks up past that one.
    static func sweep(_ dir: String, from after: String?) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        func box(_ s: SIMD3<Float>, _ o: SIMD3<Float>) -> [SIMD3<Float>] {
            let v = (0..<8).map { o + SIMD3<Float>($0 & 1 == 0 ? 0 : s.x, $0 & 2 == 0 ? 0 : s.y, $0 & 4 == 0 ? 0 : s.z) }
            return [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5].map { v[$0] }
        }
        // A post with a roof, so there's something for supports, bridges and both colors to do.
        let pla = FileFilament(color: RGB(r: 0, g: 0, b: 0), material: "PLA")
        let m = Model(name: "Sweep", parts: [ModelPart(id: 0, name: "Post", filament: 0, corners: box(SIMD3(12, 12, 6), SIMD3(120, 120, 0))), ModelPart(id: 1, name: "Roof", filament: 1, corners: box(SIMD3(24, 12, 3), SIMD3(120, 120, 6)))], filaments: [pla, pla])
        let heads = (0..<4).map { Toolhead(id: $0) }, preset = "Generic PLA @U1 0.4 nozzle"
        var going = after == nil, tried = 0, failed = 0
        for filament in [false, true] {
            let pages = await OrcaEngine.pages(filament: filament, preset: filament ? preset : SliceSettings().quality.preset)
            print("SWEEP \(filament ? "filament" : "print") \(pages.flatMap(\.all).count) settings")
            for s in pages.flatMap(\.all) {
                if !going { going = s.key == after; continue }
                let now = Double(s.value.replacingOccurrences(of: "%", with: "")) ?? 0, pc = s.value.hasSuffix("%") ? "%" : ""
                func near(_ k: Double) -> String { let v = Swift.min(s.max ?? 1e6, Swift.max(s.min ?? 0, now == 0 ? k : now * (1 + k / 4))); return (try? s.read((s.type == .whole ? "\(Int(v.rounded(.up)))" : "\(v)") + pc)) ?? s.value }
                let values: [String] = switch s.type { case .switch: ["0", "1"]; case .choice: s.choices ?? []; case .text: []; default: [near(1)] }
                for v in values where v != s.value {
                    print("TRY \(s.key)=\(v)")
                    var set = SliceSettings(); set.supports = .tree
                    if !filament { set.set(s.key, v, standard: s.value) }
                    do {
                        let r = try SliceRequest(model: m, map: ToolheadMap([0: 0, 1: 1]), settings: set, toolheads: heads, filamentChanges: filament ? [preset: [s.key: v]] : [:])
                        let to = URL(fileURLWithPath: dir).appendingPathComponent("sweep.gcode"); try? FileManager.default.removeItem(at: to)
                        let start = Date(); _ = try await OrcaEngine().slice(r, to: to) { _, _ in }; tried += 1
                        // The file lists every setting it was made with, so it shows whether the change got there.
                        let text = String(decoding: try Data(contentsOf: to), as: UTF8.self), line = text.range(of: "\n; \(s.key) = ").map { text[$0.upperBound...].prefix { $0 != "\n" } }
                        if let l = line, !l.split(whereSeparator: { ",;".contains($0) }).contains(where: { s.same(String($0), v) || $0.contains(v) }) { print("ODD  \(s.key)=\(v) came out as \(l.prefix(60))") }
                        if Date().timeIntervalSince(start) > 3 { print("SLOW \(s.key)=\(v)") }
                    } catch { failed += 1; print("SAID \(s.key)=\(v): \(error.localizedDescription)") }
                }
            }
        }
        print("SWEEP END sliced \(tried), refused \(failed)"); exit(0)
    }
    private static func f(_ v: Double) -> String { String(format: "%.2f", v) }
    private static func peak() -> Int {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return ok == KERN_SUCCESS ? Int(info.ledger_phys_footprint_peak) >> 20 : -1
    }
}
#endif
