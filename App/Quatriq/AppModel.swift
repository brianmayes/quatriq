// SPDX-License-Identifier: AGPL-3.0-only
import Network
import SwiftUI
import QuatriqCore
import simd

@MainActor @Observable final class AppModel {
    enum Screen: Hashable { case layers, beforePrint, printing }

    var path: [Screen] = []
    // The model on the plate
    private(set) var model: Model?
    private var modelFile: URL?
    /// The file's other plates as they were left, with their paint, size and turn.
    private var otherPlates: [Int: Model] = [:]
    private(set) var midair: [MidairCheck.Spot] = []
    private(set) var isOpening = false
    private(set) var modelRevision = 0
    var map = ToolheadMap()
    var settings = SliceSettings() { didSet { save(settings, "settings") } }
    /// What was changed for each filament, by Orca's name for it, so it stays with the filament and not the toolhead.
    var filamentChanges: [String: [String: String]] = [:] { didSet { save(filamentChanges, "filamentChanges") } }
    /// Settings kept under a name.
    var savedSettings: [String: SliceSettings] = [:] { didSet { save(savedSettings, "savedSettings") } }
    /// Orca's profile for what's in a toolhead.
    func filamentPreset(_ t: Int) -> String? { OrcaProfiles.filament(spoolMaterial(t), maker: toolheads[t].isLoaded ? toolheads[t].maker : nil) }
    // Sliced G-code
    private(set) var gcode: GCode?
    private(set) var gcodeFile: URL?
    // The printer
    private(set) var printer: Printer?
    private(set) var status: PrinterStatus?
    private(set) var printerProblem: String?
    private(set) var estimate: Double?
    private var estimateFile: String?
    var options = StartOptions() { didSet { save(options, "options") } }
    // What went wrong last
    var problem: String?
    var hasProblem: Bool { get { problem != nil } set { if !newValue { problem = nil } } }

    let engine: any SliceEngine = OrcaEngine()
    /// How far slicing has come, 0 to 1, or nil when nothing is being sliced.
    private(set) var slicing: Double?
    /// Something the slicer noticed that's worth knowing before printing.
    private(set) var sliceNote: String?
    private var slicer: Task<Void, Never>?
    private var opening: Task<Void, Never>?

    init() {
        let d = UserDefaults.standard
        if let v = d.data(forKey: "settings"), let s = try? JSONDecoder().decode(SliceSettings.self, from: v) { settings = s }
        if let v = d.data(forKey: "filamentChanges"), let f = try? JSONDecoder().decode([String: [String: String]].self, from: v) { filamentChanges = f }
        if let v = d.data(forKey: "savedSettings"), let f = try? JSONDecoder().decode([String: SliceSettings].self, from: v) { savedSettings = f }
        if let v = d.data(forKey: "options"), let o = try? JSONDecoder().decode(StartOptions.self, from: v) { options = o }
        if let v = d.data(forKey: "spools"), let o = try? JSONDecoder().decode([Int: OwnSpool].self, from: v) { ownSpools = o }
        if let v = d.data(forKey: "measured"), let o = try? JSONDecoder().decode([Int: String].self, from: v) { measured = o }
        if let h = d.string(forKey: "printer") { printer = try? Printer(host: h) }
        #if DEBUG
        if ["open", "sample", "batch", "sweep", "pretendPrinting"].allSatisfy({ d.object(forKey: $0) == nil }) { pickUp() }
        #else
        pickUp()
        #endif
        Demo.apply(to: self)
    }
    private func save(_ v: some Encodable, _ k: String) { UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: k) }

    // MARK: Keeping it

    private let work = Work(folder: URL.applicationSupportDirectory.appendingPathComponent("Work", isDirectory: true))
    /// Changes with the model, so half-done paint is never put on another one.
    private var stamp = ""
    private var keeping: Task<Void, Never>?

    private func keepModel() {
        guard let m = model else { return }
        stamp = UUID().uuidString; keeping?.cancel()
        let (w, o, t, f, s) = (work, otherPlates, map.toolhead, modelFile, stamp)
        // A few more seconds if the app is closed right now.
        let grace = UIApplication.shared.beginBackgroundTask(withName: "Saving")
        Task { await w.keep(m, others: o, map: t, file: f, stamp: s); UIApplication.shared.endBackgroundTask(grace) }
    }
    private func keepPaint() {
        guard let p = painter?.progress, let m = model else { return }
        let (w, t, s) = (work, map.toolhead, stamp)
        keeping?.cancel()
        keeping = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await w.keep(Work.Paint(stamp: s, codes: p.codes, base: p.base, filaments: m.filaments, map: t)) }
        }
    }
    private func keepMove() {
        guard let v = mover else { return }
        let (w, s) = (work, stamp)
        keeping?.cancel()
        keeping = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { await w.keep(Work.Move(stamp: s, turns: v.turns, spots: v.things.map(\.spots), gap: v.gap)) }
        }
    }
    private func dropUnfinished() { keeping?.cancel(); Task { [work] in await work.drop() } }

    /// Carries on where the app was closed.
    private func pickUp() {
        let d = UserDefaults.standard, w = work
        // Still set from last time: opening it is what brought the app down. Start clean instead of doing that forever.
        if d.bool(forKey: "pickingUp") { d.set(false, forKey: "pickingUp"); Task { await w.setAside() }; return }
        isOpening = true
        opening = Task {
            defer { if !Task.isCancelled { isOpening = false } }
            guard let f = await w.find(), !Task.isCancelled else { return }
            d.set(true, forKey: "pickingUp")
            defer { Task { try? await Task.sleep(for: .seconds(4)); d.set(false, forKey: "pickingUp") } }
            let tower = settings.primeTower
            let (spots, p, v, touch) = await Task.detached(priority: .userInitiated) { () -> ([MidairCheck.Spot], Painter?, (Mover, Mover)?, [Painter]) in
                let m = f.model, spots = MidairCheck.spots(in: m)
                if let q = f.paint { let p = Painter(m).prepare(); p.restore(codes: q.codes, base: q.base); return (spots, p, nil, []) }
                if let q = f.move {
                    let was = Mover(m, towerRoom: m.usedFilaments.count > 1 && tower); var now = was
                    if now.restore(turns: q.turns, spots: q.spots, gap: q.gap) { return (spots, nil, (was, now), Self.feelers(m)) }
                }
                return (spots, nil, nil, [])
            }.value
            guard !Task.isCancelled, model == nil else { return }
            var m = f.model; if let q = f.paint { m.filaments = q.filaments }
            model = m; midair = spots; modelRevision += 1; modelFile = f.file; otherPlates = f.others; stamp = f.stamp
            map = ToolheadMap(f.paint?.map ?? f.map)
            if let p { painter = p; canUndoPaint = p.canUndo }
            if let (was, now) = v { mover = now; moverPast = [(was, nil)]; feelers = touch }
            else if status != nil, p == nil { matchToolheads() }
        }
    }
    nonisolated private static func feelers(_ m: Model) -> [Painter] { m.objects.map { o in var one = m; one.parts = o.map { m.parts[$0] }; return Painter(one).prepare() } }

    // MARK: Opening files

    func openSample() { if let u = Bundle.main.url(forResource: "Toucan", withExtension: "3mf") { open(u) } }

    func open(_ url: URL) {
        opening?.cancel()
        painter = nil; closeMover()
        isOpening = true
        opening = Task {
            defer { if !Task.isCancelled { isOpening = false } }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                if ["gcode", "gco", "g"].contains(url.pathExtension.lowercased()) {
                    // The file is copied first: Files takes its permission back once this ends, and it's sent later.
                    let copy = try Self.keep(url, in: FileManager.default.temporaryDirectory.appendingPathComponent("open", isDirectory: true))
                    let g = try await Task.detached(priority: .userInitiated) { try GCode.read(url: copy) }.value
                    try Task.checkCancellation()
                    gcode = g; gcodeFile = copy; path = [.layers]
                } else {
                    let (m, s) = try await Task.detached(priority: .userInitiated) {
                        let m = try ModelReader.read(url: url); return (m, MidairCheck.spots(in: m))
                    }.value
                    // Files takes its permission back once this ends, so a file with more plates is copied to go back to.
                    modelFile = m.plates.isEmpty ? nil : try Self.keep(url, in: work.folder.appendingPathComponent("source", isDirectory: true)); otherPlates = [:]
                    try Task.checkCancellation()
                    model = m; midair = s; modelRevision += 1; gcode = nil; gcodeFile = nil; path = []
                    settings.supports = .off
                    matchToolheads(); keepModel()
                }
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
    /// Shows another plate of the open file.
    func show(plate: Int) {
        guard let file = modelFile, let old = model, plate != old.plate, slicing == nil, painter == nil, mover == nil else { return }
        otherPlates[old.plate] = old
        let kept = otherPlates[plate]
        opening?.cancel()
        isOpening = true
        opening = Task {
            defer { if !Task.isCancelled { isOpening = false } }
            do {
                let (m, s) = try await Task.detached(priority: .userInitiated) { let m = try kept ?? ModelReader.read(url: file, plate: plate); return (m, MidairCheck.spots(in: m)) }.value
                try Task.checkCancellation()
                model = m; midair = s; modelRevision += 1; gcode = nil; gcodeFile = nil; settings.supports = .off
                matchToolheads(); keepModel()
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
    private static func keep(_ url: URL, in dir: URL) throws -> URL {
        try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = dir.appendingPathComponent(url.lastPathComponent)
        do { try FileManager.default.copyItem(at: url, to: to) } catch { throw ModelFileError.notReadable }
        return to
    }

    // MARK: The model

    func resize(to percent: Double) { model?.scale(by: Float(percent / 100)); modelRevision += 1; keepModel() }
    var fits: Bool { model.map { Plate.u1.fits($0.size) } ?? true }

    // MARK: Slicing

    func slice() {
        guard let m = model, slicing == nil else { return }
        let request: SliceRequest
        do { request = try SliceRequest(model: m, map: map, settings: settings, toolheads: toolheads, filamentChanges: filamentChanges) } catch { problem = error.localizedDescription; return }
        slicing = 0; sliceNote = nil
        UIApplication.shared.isIdleTimerDisabled = true
        // A little longer to finish if the phone is locked or another app comes up.
        let grace = UIApplication.shared.beginBackgroundTask(withName: "Slicing")
        slicer = Task {
            defer { slicing = nil; UIApplication.shared.isIdleTimerDisabled = false; UIApplication.shared.endBackgroundTask(grace) }
            do {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sliced", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent("\(m.name.replacingOccurrences(of: "/", with: " ")).gcode")
                let note = try await engine.slice(request, to: file) { p, _ in Task { @MainActor in if self.slicing != nil { self.slicing = max(self.slicing ?? 0, p * 0.95) } } }
                try Task.checkCancellation()
                let shown = Dictionary(uniqueKeysWithValues: m.usedFilaments.map { ($0, shownColor($0)) })
                let pictures = GCodePicture.sizes.compactMap { s in Stage.picture(of: m, colors: shown, size: s).map { (size: s, png: $0) } }
                let g = try await Task.detached(priority: .userInitiated) { try? GCodePicture.add(pictures, to: file); return try GCode.read(url: file) }.value
                try Task.checkCancellation()
                gcode = g; gcodeFile = file; sliceNote = note.map(plain); path = [.layers]
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }
    func stopSlicing() { slicer?.cancel() }

    /// Orca's most common warning in plain words. The rest come through as Orca wrote them.
    private func plain(_ note: String) -> String {
        guard note.localizedCaseInsensitiveContains("floating") else { return note.trimmingCharacters(in: .whitespacesAndNewlines) }
        return settings.supports == .off ? "Part of this starts in midair and supports are off." : "Part of this still starts in midair, even with supports."
    }

    // MARK: Toolheads

    /// What's in each toolhead: what the U1 says, unless it was set by hand here.
    var toolheads: [Toolhead] {
        (status?.toolheads.count == 4 ? status!.toolheads : (0..<4).map { Toolhead(id: $0) }).map { h in
            guard let o = ownSpools[h.id], o.instead == Self.says(h) else { return h }
            var h = h; h.maker = h.material == o.material ? h.maker : nil; h.isLoaded = true; h.color = o.color; h.material = o.material
            return h
        }
    }
    /// Whether the U1 itself says there's filament in a toolhead. A spool set by hand doesn't count.
    func hasFilament(_ t: Int) -> Bool { status?.toolheads.first { $0.id == t }?.isLoaded ?? false }
    /// A spool set by hand, and what the U1 said when it was. Once the U1 says something else, the spool was changed
    /// and this one no longer counts.
    struct OwnSpool: Codable, Equatable { var color: RGB, material: String, instead: String }
    var ownSpools: [Int: OwnSpool] = [:] { didSet { save(ownSpools, "spools") } }
    private static func says(_ h: Toolhead) -> String { h.isLoaded ? "\(h.color.map { "\($0.r),\($0.g),\($0.b)" } ?? "?") \(h.material ?? "?")" : "empty" }
    func setSpool(_ head: Int, color: RGB, material: String) {
        let real = status?.toolheads.first { $0.id == head } ?? Toolhead(id: head)
        ownSpools[head] = OwnSpool(color: color, material: material, instead: Self.says(real))
    }
    /// The color a toolhead prints: its spool's, or the file's when nothing is known about the spool.
    func spoolColor(_ t: Int) -> RGB? {
        if toolheads[t].isLoaded { return toolheads[t].color }
        guard status == nil, let f = map.toolhead.filter({ $0.value == t }).keys.min() else { return nil }
        return shownColor(f)
    }
    /// The spool My Spools dresses up in: the one picked, or the most colorful.
    func dress(_ picked: Int) -> RGB {
        let c = (0..<4).map { spoolColor($0) }
        return (c.indices.contains(picked) ? c[picked] : nil) ?? Theme.brightest(c.compactMap { $0 }) ?? RGB(r: 240, g: 113, b: 31)
    }
    /// What to call a toolhead with no spool to show. Only the U1 can say that it's empty.
    var noSpool: String { status == nil ? "Not set" : "Empty" }
    func spoolMaterial(_ t: Int) -> String {
        if toolheads[t].isLoaded, let m = toolheads[t].material { return m }
        guard let m = model, let f = map.toolhead.filter({ $0.value == t }).keys.min(), f < m.filaments.count else { return "PLA" }
        return m.filaments[f].material ?? "PLA"
    }

    // MARK: Moving

    private(set) var mover: Mover?
    private var moverPast: [(Mover, Int?)] = []
    /// One for each thing, to find what's under a finger. They know the things as they were before moving.
    private var feelers: [Painter] = []
    /// Which thing on the plate is being moved, or nil for all of them.
    fileprivate(set) var picked: Int?
    /// Waiting for a tap on the side to stand it on.
    var isLaying = false
    /// The answer to the last move, when there's something to say.
    private(set) var moveNote: String?
    private(set) var isThinking = false
    private(set) var isSettingMove = false
    var canUndoMove: Bool { !moverPast.isEmpty }
    /// The thing the numbers on the panel are about.
    var thing: Int? { picked ?? (mover?.things.count == 1 ? 0 : nil) }

    func startMoving() {
        guard let m = model, mover == nil, painter == nil, slicing == nil, !isSettingMove else { return }
        isSettingMove = true
        let tower = m.usedFilaments.count > 1 && settings.primeTower
        Task {
            let (v, f) = await Task.detached(priority: .userInitiated) {
                (Mover(m, towerRoom: tower), Self.feelers(m))
            }.value
            mover = v; feelers = f; moverPast = []; picked = nil; isLaying = false; moveNote = nil; isSettingMove = false
        }
    }
    private func closeMover() { mover = nil; feelers = []; moverPast = []; picked = nil; isLaying = false; moveNote = nil }
    /// Does one thing that Undo can take back. The change says whether there was room for it.
    @discardableResult func move(or no: String? = nil, _ change: (inout Mover) -> Bool) -> Bool {
        guard let old = mover, !isThinking else { return false }
        var new = old
        moveNote = nil
        guard change(&new) else { moveNote = no ?? (old.total > 1 ? "There isn't room for all of them that way." : "That size won't work."); return false }
        moverPast.append((old, picked)); if moverPast.count > 200 { moverPast.removeFirst() }
        mover = new; keepMove()
        return true
    }
    func undoMove() { guard let (m, p) = moverPast.popLast() else { return }; mover = m; picked = p; moveNote = nil; isLaying = false; keepMove() }

    /// Turns each thing the way up Orca would print it.
    func bestWayUp() {
        guard let v = mover, let m = model, !isThinking else { return }
        isThinking = true; isLaying = false; moveNote = nil
        let which = picked.map { [$0] } ?? Array(v.things.indices)
        Task {
            var turns: [(Int, simd_float3x3)] = []
            for i in which {
                let c = await Task.detached(priority: .userInitiated) { v.corners(i, in: m) }.value
                if let t = await OrcaEngine.bestWayUp(c), t.columns.2.z < 0.9999 { turns.append((i, t)) }
            }
            isThinking = false
            guard mover != nil else { return }
            if turns.isEmpty { moveNote = which.count == 1 ? "It's already the best way up." : "They're already the best way up."; return }
            move { n in turns.allSatisfy { n.apply($0.1, to: $0.0) } }
        }
    }

    /// A tap on the plate while moving: picks a thing, or says which side it should stand on.
    func touch(from o: SIMD3<Float>, toward d: SIMD3<Float>) {
        guard let v = mover, !isThinking else { return }
        var best: (thing: Int, triangle: Int, far: Float)?
        for (i, t) in v.things.enumerated() { for k in t.spots.indices {
            let place = t.place(k), back = place.inverse, a = back * SIMD4(o, 1), b = back * SIMD4(d, 0)
            guard let h = feelers[i].hit(from: SIMD3(a.x, a.y, a.z), toward: SIMD3(b.x, b.y, b.z)) else { continue }
            let p = place * SIMD4(h.point, 1), far = simd_distance(SIMD3(p.x, p.y, p.z), o)
            if far < best?.far ?? .infinity { best = (i, h.triangle, far) }
        } }
        moveNote = nil
        guard isLaying else { if v.things.count > 1 { picked = best?.thing }; return }
        guard let b = best else { return }
        let (p, q, r) = feelers[b.thing].triangle(b.triangle)
        var said: String?
        if move(or: "", { n in
            switch n.lay(p, q, r, b.thing) {
            case .done: return true
            case .sticksOut: said = "Something sticks out past that side, so it can't stand on it. Try another."; return false
            case .noRoom: said = "There isn't room for all of them that way."; return false
            }
        }) { isLaying = false } else { moveNote = said }
    }

    func finishMoving() {
        guard let v = mover, let m = model, !isSettingMove, !isThinking else { return }
        guard canUndoMove else { closeMover(); return }
        isSettingMove = true
        Task {
            let (n, s) = await Task.detached(priority: .userInitiated) { let n = v.applied(to: m); return (n, MidairCheck.spots(in: n)) }.value
            model = n; midair = s; modelRevision += 1; gcode = nil; gcodeFile = nil
            closeMover(); isSettingMove = false; keepModel()
        }
    }
    func cancelMoving() { closeMover(); dropUnfinished() }

    // MARK: Flow

    /// The spool each toolhead had the last time its flow was calibrated from here.
    private var measured: [Int: String] = [:] { didSet { save(measured, "measured") } }
    private func spool(_ t: Int) -> String { let h = toolheads[t]; return Self.says(h) + " " + (h.maker ?? "") }
    /// Why calibrating would be worth it for this print, or nil.
    func flowNote(_ g: GCode) -> String? {
        guard printer?.isDemo != true else { return nil }
        let used = g.usedTools.filter { $0 < 4 && hasFilament($0) }, new = used.filter { measured[$0] != spool($0) }
        guard !new.isEmpty else { return nil }
        let who = new.map { "\($0 + 1)" }.formatted(.list(type: .and)), heads = new.count == 1 ? "toolhead" : "toolheads"
        return new.allSatisfy { measured[$0] != nil } ? "New spool in \(heads) \(who)" : "Not done from here yet for \(heads) \(who)"
    }

    // MARK: Painting

    private(set) var painter: Painter?
    private(set) var canUndoPaint = false
    private(set) var paintRefresh = 0
    private(set) var isSettingPaint = false
    var paintTool = PaintTool.part
    var paintHead = 0
    var brushSize = 6.0

    func startPainting() {
        guard let m = model, painter == nil, mover == nil, slicing == nil, !isSettingPaint else { return }
        isSettingPaint = true
        Task {
            let p = await Task.detached(priority: .userInitiated) { Painter(m).prepare() }.value
            painter = p; canUndoPaint = false; isSettingPaint = false
        }
    }
    /// The file's filament that the chosen toolhead prints, made now if there isn't one yet.
    func paintFilament() -> Int {
        guard var m = model else { return 0 }
        if let f = map.toolhead.filter({ $0.value == paintHead && $0.key < m.filaments.count }).keys.min() { return f }
        // One the file lists and nothing prints with will do.
        let f = m.filaments.indices.first { map.toolhead[$0] == nil } ?? m.filaments.count
        let new = FileFilament(color: spoolColor(paintHead) ?? Self.spare[paintHead], material: toolheads[paintHead].material)
        if f == m.filaments.count { m.filaments.append(new) } else { m.filaments[f] = new }
        model = m; map.toolhead[f] = paintHead
        return f
    }
    private static let spare = [RGB(r: 43, g: 44, b: 48), RGB(r: 243, g: 242, b: 238), RGB(r: 240, g: 113, b: 31), RGB(r: 47, g: 127, b: 208)]
    func painted() { canUndoPaint = painter?.canUndo ?? false; keepPaint() }
    func undoPaint() { _ = painter?.undoStroke(); paintRefresh += 1; painted() }
    func finishPainting() {
        guard let p = painter, let m = model, !isSettingPaint else { return }
        isSettingPaint = true
        Task {
            let (new, used) = await Task.detached(priority: .userInitiated) { let n = p.applied(to: m); return (n, Set(n.usedFilaments)) }.value
            if p.canUndo { model = new; modelRevision += 1; gcode = nil; gcodeFile = nil }
            map.toolhead = map.toolhead.filter { used.contains($0.key) }
            painter = nil; isSettingPaint = false
            if matchLater { matchToolheads() }
            keepModel()
        }
    }
    func cancelPainting() {
        guard let m = model else { return }
        let used = Set(m.usedFilaments)
        map.toolhead = map.toolhead.filter { used.contains($0.key) }
        painter = nil; dropUnfinished()
        if matchLater { matchToolheads() }
    }

    private var matchLater = false
    func matchToolheads() {
        guard let m = model else { return }
        // Not under someone's brush. It waits until the painting is done.
        guard painter == nil else { matchLater = true; return }
        matchLater = false
        let want = Dictionary(uniqueKeysWithValues: m.usedFilaments.filter { $0 < m.filaments.count }.map { ($0, m.filaments[$0]) })
        guard status != nil else { map = ToolheadMap(Dictionary(uniqueKeysWithValues: want.keys.map { ($0, $0 % 4) })); return }
        map = .match(want, loaded: toolheads.map { .init(color: $0.isLoaded ? $0.color : nil, material: $0.material) })
    }

    /// The color each file filament will really come out in.
    func shownColor(_ filament: Int) -> RGB {
        if let t = map.toolhead[filament], t < toolheads.count, toolheads[t].isLoaded, let c = toolheads[t].color { return c }
        if let m = model, filament < m.filaments.count { return m.filaments[filament].color }
        return RGB(r: 185, g: 186, b: 189)
    }

    // MARK: The printer

    let finder = PrinterFinder()
    /// The connected U1's own name and serial number, when it was found rather than typed.
    private(set) var printerName = UserDefaults.standard.string(forKey: "printerName")
    private var printerSerial = UserDefaults.standard.string(forKey: "printerSerial")

    func connect(to f: PrinterFinder.Found) async throws { try await connect(to: f.address) }
    func connect(to host: String) async throws {
        let p = try Printer(host: host)
        guard try await p.isU1() else { throw PrinterError.oddAnswer }
        let who = try? await p.identity()
        if let sn = who?.serial, sn != printerSerial { keepAway(); awayHost = ways[sn] }   // each U1 has its own way in from outside
        homeHost = p.host; printerName = who?.name; printerSerial = who?.serial
        for (k, v) in [("printer", homeHost), ("printerName", printerName), ("printerSerial", printerSerial)] { UserDefaults.standard.set(v, forKey: k) }
        try await use(p, away: false)
    }

    /// A pretend U1, for anyone without one. It isn't remembered.
    func startDemo() {
        finder.stop(); printer = Printer(); printerName = "Demo U1"; printerSerial = nil; printerProblem = nil; status = nil; isAway = false; estimate = nil; estimateFile = nil
        Task { await refresh() }
    }
    var isDemo: Bool { printer?.isDemo ?? false }

    // MARK: At home and away

    /// Where the U1 is on the home network, and the address of a computer there that passes on to it over Tailscale.
    private(set) var homeHost = UserDefaults.standard.string(forKey: "printer")
    private(set) var awayHost = UserDefaults.standard.string(forKey: "away") { didSet { UserDefaults.standard.set(awayHost, forKey: "away") } }
    /// The way in for each U1 by its serial number, so it's still there after Disconnect.
    private var ways = UserDefaults.standard.dictionary(forKey: "ways") as? [String: String] ?? [:] { didSet { UserDefaults.standard.set(ways, forKey: "ways") } }
    private func keepAway() { if let sn = printerSerial, let a = awayHost { ways[sn] = a } }
    private let network = NWPathMonitor()
    private(set) var onWiFi = true
    private func watchNetwork() {
        guard network.pathUpdateHandler == nil else { return }
        network.pathUpdateHandler = { [weak self] p in let w = p.usesInterfaceType(.wifi) || p.usesInterfaceType(.wiredEthernet); Task { @MainActor in self?.onWiFi = w } }
        network.start(queue: .main)
    }
    /// Why the U1 isn't answering, when it isn't.
    var printerAdvice: String? { printerProblem.map { $0 == PrinterError.unreachable.errorDescription ? NoAnswer.later(onWiFi: onWiFi, away: awayHost) : $0 } }
    /// Talking to the U1 from outside right now.
    private(set) var isAway = false
    private var triedHome = Date.distantPast

    private func use(_ p: Printer, away: Bool) async throws {
        let s = try await p.status(), first = status == nil
        printer = p; status = s; printerProblem = nil; isAway = away
        if first || !away && homeHost != p.host { matchToolheads() }
    }
    /// The U1 at an address, if it answers and is ours: on another network, the same address could be anyone's.
    private func reach(_ host: String?) async -> Printer? {
        guard let host, let p = try? Printer(host: host), (try? await p.isU1()) == true else { return nil }
        if let sn = printerSerial, let there = try? await p.identity().serial, there != sn { return nil }
        return p
    }
    /// Tries both ways in at once and takes home when it answers.
    private func findWay() async {
        guard let home = homeHost else { return }
        let h = Task { await reach(home) }, a = Task { await reach(awayHost) }
        let quick = await withTaskGroup(of: Printer?.self) { g in
            g.addTask { await h.value }
            g.addTask { try? await Task.sleep(for: .seconds(2)); return nil }
            let first = await g.next() ?? nil; g.cancelAll(); return first
        }
        triedHome = Date()
        guard homeHost == home else { return }
        if let p = quick { try? await use(p, away: false) }
        else if let p = await a.value { try? await use(p, away: true) }
        else if let p = await h.value { try? await use(p, away: false) }
        else if printer != nil { printerProblem = PrinterError.unreachable.errorDescription }
    }
    /// Throws a sentence that says what to do about it.
    func setAway(_ host: String) async throws {
        let p = try Printer(host: host, patience: 15)   // the first try through Tailscale can be slow on cellular
        do { guard try await p.isU1() else { throw PrinterError.oddAnswer } } catch PrinterError.unreachable { throw AwayProblem(errorDescription: NoAnswer.settingUp(await p.missed, host: p.host)) }
        if let sn = printerSerial, let there = try await p.identity().serial, there != sn { throw PrinterError.otherPrinter }
        awayHost = p.host
        if status == nil || printerProblem != nil { await findWay() }
    }
    func forgetAway() { awayHost = nil; if let sn = printerSerial { ways[sn] = nil }; if isAway { Task { await findWay() } } }

    func forgetPrinter() {
        keepAway()
        printer = nil; status = nil; printerProblem = nil; printerName = nil; printerSerial = nil; homeHost = nil; awayHost = nil; isAway = false
        for k in ["printer", "printerName", "printerSerial"] { UserDefaults.standard.removeObject(forKey: k) }
        matchToolheads()
    }
    /// Routers hand out new addresses now and then. When the U1 stops answering at the old one, look for it by its
    /// serial number.
    private func follow() async {
        guard let sn = printerSerial, let p = printer else { return }
        finder.start()
        try? await Task.sleep(for: .seconds(2))
        guard p === printer, let f = finder.found.first(where: { $0.id == sn }), f.address != homeHost else { return }
        try? await connect(to: f)
    }

    func watchPrinter() async {
        watchNetwork()
        while !Task.isCancelled {
            if awayHost != nil, status == nil { await findWay() } else { await refresh() }
            if isDemo { try? await Task.sleep(for: .seconds(1)); continue }
            if printerProblem != nil { await follow() }
            if printerProblem != nil, awayHost != nil { await findWay() }
            // Back home, the direct way is quicker.
            if isAway, Date().timeIntervalSince(triedHome) > 30 { triedHome = Date(); if let p = await reach(homeHost), isAway { try? await use(p, away: false) } }
            try? await Task.sleep(for: .seconds(status?.phase == .printing ? 2 : 5))
        }
    }
    func refresh() async {
        guard let p = printer else { return }
        do {
            let s = try await p.status()
            guard p === printer else { return }
            let first = status == nil
            if first, let sn = printerSerial, let there = try? await p.identity().serial, there != sn { throw PrinterError.otherPrinter }
            if s != status { status = s }
            if printerProblem != nil { printerProblem = nil }
            if first { matchToolheads() }
            if let f = s.file, f != estimateFile { estimateFile = f; estimate = await p.estimate(file: f) }
        } catch is CancellationError {} catch { if p === printer { printerProblem = error.localizedDescription } }
    }

    /// Bringing the plate up to the camera, and what the U1 made of it.
    enum PlateState { case unknown, coming, clear, found, up }
    private(set) var plate = PlateState.unknown
    func raisePlate() async {
        guard let p = printer, plate != .coming, !isSending else { return }
        plate = .coming
        UIApplication.shared.isIdleTimerDisabled = true; defer { UIApplication.shared.isIdleTimerDisabled = false }
        do { plate = switch try await p.raisePlate() { case .clear: .clear; case .found: .found; case .up: .up } } catch { plate = .unknown; problem = error.localizedDescription }
    }
    func forgetPlate() { if plate != .coming { plate = .unknown } }

    private(set) var isSending = false
    func startPrint() async {
        guard let p = printer, let file = gcodeFile, let g = gcode, !isSending, plate != .coming else { return }
        isSending = true; defer { isSending = false }
        do {
            let name = try await p.upload(file, as: g.name)
            // The file's T0 to T3 already are toolheads 1 to 4. Say so, in case an earlier print left them swapped.
            try await p.start(file: name, options: options, map: Dictionary(uniqueKeysWithValues: g.usedTools.map { ($0, $0) }))
            if options.calibrateFlow, !p.isDemo { for t in g.usedTools where t < 4 { measured[t] = spool(t) } }
            await refresh()
            path = [.printing]
        } catch is CancellationError {} catch { problem = error.localizedDescription }
    }
    func send(_ a: Printer.Action) async {
        do { try await printer?.send(a); await refresh() } catch is CancellationError {} catch { problem = error.localizedDescription }
    }

    #if DEBUG
    func loseHome() { homeHost = "192.0.2.1"; printer = try? Printer(host: "192.0.2.1") }
    func demo(status s: PrinterStatus, estimate e: Double?) { status = s; estimate = e; matchToolheads() }
    #endif
}

struct AwayProblem: LocalizedError { var errorDescription: String? }

/// Launch arguments for screenshots, in Debug builds only.
enum Demo {
    @MainActor static func apply(to app: AppModel) {
        #if DEBUG
        let d = UserDefaults.standard
        if let list = d.string(forKey: "batch") { Task.detached { await Batch.run(list) }; return }
        if let out = d.string(forKey: "sweep") { Task.detached { await Batch.sweep(out, from: d.string(forKey: "after")) }; return }
        // -homeGone YES: pretends the home address stopped answering, as it does once you leave.
        if d.bool(forKey: "homeGone") { app.loseHome() }
        if let f = d.string(forKey: "open") { app.open(URL(fileURLWithPath: f)) } else if d.bool(forKey: "sample") { app.openSample() }
        if let host = d.string(forKey: "connect") { Task { try? await app.connect(to: host) } }
        if d.bool(forKey: "demoU1") { app.startDemo() }
        if d.bool(forKey: "slice") { Task { while app.model == nil || (app.printer != nil && app.status == nil) || (d.string(forKey: "connect") != nil && app.status == nil) { try? await Task.sleep(for: .milliseconds(200)) }; if d.bool(forKey: "supports") { app.settings.supports = .tree }; app.slice()
            // -stopAfter 3: presses Stop three seconds in, then slices again, to check that both work.
            let stop = d.double(forKey: "stopAfter")
            if stop > 0 { try? await Task.sleep(for: .seconds(stop)); let t = Date(); app.stopSlicing(); while app.slicing != nil { try? await Task.sleep(for: .milliseconds(20)) }; print("stopped in", Date().timeIntervalSince(t), app.problem ?? "no error"); app.slice() }
        } }
        if d.bool(forKey: "paint") { Task { while app.model == nil { try? await Task.sleep(for: .milliseconds(200)) }; if let t = d.string(forKey: "tool").flatMap(PaintTool.init) { app.paintTool = t }; app.paintHead = d.integer(forKey: "head"); app.startPainting() } }
        if d.bool(forKey: "move") { Task { while app.model == nil { try? await Task.sleep(for: .milliseconds(200)) }; app.startMoving(); while app.mover == nil { try? await Task.sleep(for: .milliseconds(50)) }
            let n = d.integer(forKey: "copies"); if n > 1 { app.move { $0.setCount(n, 0) } }; if d.bool(forKey: "best") { app.bestWayUp() }; if d.object(forKey: "pick") != nil { app.picked = d.integer(forKey: "pick") }; if d.bool(forKey: "moved") { try? await Task.sleep(for: .seconds(1)); app.finishMoving() } } }
        if d.bool(forKey: "beforePrint") { Task { while app.gcode == nil || app.status == nil { try? await Task.sleep(for: .milliseconds(200)) }; app.path = [.beforePrint] } }
        // -demoPrint YES: slices and prints on the demo U1.
        if d.bool(forKey: "demoPrint") { Task { while app.gcode == nil || app.status == nil { try? await Task.sleep(for: .milliseconds(200)) }; if app.isDemo { await app.startPrint() } } }
        // -tryPrint YES: sends the slice, pauses, resumes and stops. Only ever to tools/fake-u1.py on this Mac.
        if d.bool(forKey: "tryPrint"), d.string(forKey: "connect")?.hasPrefix("127.0.0.1") == true { Task {
            while app.gcode == nil || app.status == nil { try? await Task.sleep(for: .milliseconds(200)) }
            guard app.printer?.host.hasPrefix("127.0.0.1") == true else { return }
            @MainActor func say(_ what: String) { print("TRY", what, app.status.map { "\($0.phase)" } ?? "-", app.status?.file ?? "-", app.problem ?? "no error"); fflush(stdout) }
            await app.raisePlate(); say("plate \(app.plate)"); app.problem = nil
            await app.startPrint(); say("start")
            guard app.problem == nil else { return }
            try? await Task.sleep(for: .seconds(4))
            for a in [Printer.Action.pause, .resume, .cancel] { await app.send(a); say(a.rawValue) }
            await app.raisePlate(); say("plate \(app.plate)")
        } }
        if d.bool(forKey: "pretendPrinting") {
            var s = PrinterStatus(); s.phase = .printing; s.file = "Bills_PLA_4h33m.gcode"; s.progress = 0.62; s.layer = 40; s.layers = 65; s.elapsed = 9800; s.activeTool = 3
            s.toolheads = zip(["000000", "003776", "E72F1D", "8C9099"], 0...).map { Toolhead(id: $1, isLoaded: true, color: RGB(hex: $0), material: "PLA", temperature: $1 == 3 ? 220 : 70, target: $1 == 3 ? 220 : 70, nozzle: 0.4) }
            app.demo(status: s, estimate: 16390); app.path = [.printing]
        }
        #endif
    }
}
