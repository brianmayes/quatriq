// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Synchronization
import QuatriqCore
import QuatriqEngine
import simd

/// OrcaSlicer's libslic3r, through the bridge in Engine/.
struct OrcaEngine: SliceEngine {
    var name: String { "OrcaSlicer \(String(cString: quatriq_engine_version()))" }

    private final class Watch: Sendable {
        let stop = Atomic<Bool>(false)
        let progress: @Sendable (Double, String) -> Void
        init(_ p: @escaping @Sendable (Double, String) -> Void) { progress = p }
    }

    func slice(_ request: SliceRequest, to file: URL, progress: @escaping @Sendable (Double, String) -> Void) async throws -> String? {
        guard let orca = Bundle.main.url(forResource: "Orca", withExtension: nil) else { throw SliceError.engine("The app is missing Orca's profiles. Install it again.") }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("slicer", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let watch = Watch(progress)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<String?, Error>) in
                // The slicer wants a deep stack, more than a queue's threads have.
                let t = Thread { done.resume(with: Result { try Self.run(request, orca: orca.path, work: work.path, file: file.path, watch: watch) }) }
                t.stackSize = 16 << 20; t.qualityOfService = .userInitiated; t.name = "Slicer"
                t.start()
            }
        } onCancel: { watch.stop.store(true, ordering: .relaxed) }
    }

    private static func run(_ r: SliceRequest, orca: String, work: String, file: String, watch: Watch) throws -> String? {
        // Everything C sees is copied here and freed when this returns.
        var strings: [UnsafeMutablePointer<CChar>] = [], corners: [UnsafeMutablePointer<Float>] = [], paints: [UnsafeMutablePointer<UnsafePointer<CChar>?>] = []
        defer { strings.forEach { free($0) }; corners.forEach { $0.deallocate() }; paints.forEach { $0.deallocate() } }
        func c(_ s: String) -> UnsafePointer<CChar> { let p = strdup(s)!; strings.append(p); return UnsafePointer(p) }

        let parts: [quatriq_part] = r.parts.map { p in
            let n = p.corners.count, f = UnsafeMutablePointer<Float>.allocate(capacity: max(1, n * 3)); corners.append(f)
            for (i, v) in p.corners.enumerated() { f[i * 3] = v.x; f[i * 3 + 1] = v.y; f[i * 3 + 2] = v.z }
            var paint: UnsafeMutablePointer<UnsafePointer<CChar>?>?
            if !p.codes.isEmpty {
                let a = UnsafeMutablePointer<UnsafePointer<CChar>?>.allocate(capacity: n / 3); a.initialize(repeating: nil, count: n / 3); paints.append(a)
                for (t, code) in p.codes where t < n / 3 { a[t] = c(code) }
                paint = a
            }
            return quatriq_part(name: c(p.name), corners: f, triangles: Int64(n / 3), toolhead: Int32(p.toolhead), paint: paint, object: Int32(p.object))
        }
        let copies = r.copies.map { quatriq_copy(object: Int32($0.object), x: $0.offset.x, y: $0.offset.y) }
        let keys = r.settings.keys.sorted()
        let k: [UnsafePointer<CChar>?] = keys.map { c($0) }, v: [UnsafePointer<CChar>?] = keys.map { c(r.settings[$0]!) }
        var job = quatriq_job()
        job.process = c(r.process); job.name = c(r.name); job.output = c(file)
        job.filament = (c(r.filaments[0]), c(r.filaments[1]), c(r.filaments[2]), c(r.filaments[3]))
        let col = r.colors.map { String(format: "#%02X%02X%02X", $0.r, $0.g, $0.b) }
        job.color = (c(col[0]), c(col[1]), c(col[2]), c(col[3]))
        job.threads = Int32(ProcessInfo.processInfo.activeProcessorCount)
        // One long list for all four filaments: which toolhead, which setting, what value.
        let extra = r.filamentSettings.enumerated().flatMap { h, s in s.keys.sorted().map { (Int32(h), $0, s[$0]!) } }
        let fh = extra.map(\.0), fk: [UnsafePointer<CChar>?] = extra.map { c($0.1) }, fv: [UnsafePointer<CChar>?] = extra.map { c($0.2) }
        var out = quatriq_result()
        let status = copies.withUnsafeBufferPointer { cb in parts.withUnsafeBufferPointer { p in k.withUnsafeBufferPointer { kb in v.withUnsafeBufferPointer { vb in
            job.parts = p.baseAddress; job.part_count = Int32(p.count)
            job.copies = cb.baseAddress; job.copy_count = Int32(cb.count)
            job.keys = kb.baseAddress; job.values = vb.baseAddress; job.setting_count = Int32(kb.count)
            return fh.withUnsafeBufferPointer { h in fk.withUnsafeBufferPointer { a in fv.withUnsafeBufferPointer { b in
            job.filament_heads = h.baseAddress; job.filament_keys = a.baseAddress; job.filament_values = b.baseAddress; job.filament_setting_count = Int32(h.count)
            return quatriq_slice(orca, work, &job, { ctx, percent, what in
                let w = Unmanaged<Watch>.fromOpaque(ctx!).takeUnretainedValue()
                w.progress(Double(percent) / 100, what.map { String(cString: $0) } ?? "")
                return !w.stop.load(ordering: .relaxed)
            }, Unmanaged.passUnretained(watch).toOpaque(), &out) } } }
        } } } }
        let said = withUnsafeBytes(of: &out.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        switch status {
        case QUATRIQ_OK: return said.isEmpty ? nil : said
        case QUATRIQ_STOPPED: throw CancellationError()
        default: throw SliceError.engine(said)
        }
    }

    /// The turn that puts a thing the way up Orca would print it.
    static func bestWayUp(_ corners: [SIMD3<Float>]) async -> simd_float3x3? {
        await Task.detached(priority: .userInitiated) {
            var flat = [Float](); flat.reserveCapacity(corners.count * 3)
            for c in corners { flat.append(c.x); flat.append(c.y); flat.append(c.z) }
            var m = [Float](repeating: 0, count: 9)
            guard quatriq_orient(flat, Int64(corners.count / 3), &m) else { return nil }
            return simd_float3x3(rows: [SIMD3(m[0], m[1], m[2]), SIMD3(m[3], m[4], m[5]), SIMD3(m[6], m[7], m[8])])
        }.value
    }

    /// Orca's pages of settings for a print preset or a filament preset, with that preset's values.
    static func pages(filament: Bool, preset: String) async -> [SettingsPage] {
        await Task.detached(priority: .userInitiated) {
            guard let orca = Bundle.main.url(forResource: "Orca", withExtension: nil), let d = try? Data(contentsOf: orca.appendingPathComponent("settings.json")),
                  let layout = try? JSONDecoder().decode(SettingsPage.Layout.self, from: d) else { return [] }
            let pages = filament ? layout.filament : layout.print, keys = pages.flatMap { $0.groups.flatMap(\.keys) }.joined(separator: "\n")
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("slicer", isDirectory: true)
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            guard let c = quatriq_settings(orca.path, work.path, filament ? 1 : 0, preset, keys) else { return [] }
            defer { quatriq_free(c) }
            // Orca shows these two side by side after a title, so on their own they'd only say "Min" and "Max".
            let names = ["nozzle_temperature_range_low": "Lowest recommended nozzle heat", "nozzle_temperature_range_high": "Highest recommended nozzle heat"]
            let known = ((try? JSONDecoder().decode([OrcaSetting].self, from: Data(String(cString: c).utf8))) ?? []).map { s in var s = s; if let n = names[s.key] { s.label = n }; return s }
            return SettingsPage.fill(pages, with: known)
        }.value
    }
}
