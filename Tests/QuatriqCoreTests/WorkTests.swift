// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Testing
import simd
@testable import QuatriqCore

private func toucan() throws -> Model { try ModelReader.read(url: #require(Bundle.module.url(forResource: "Fixtures/Toucan.3mf", withExtension: nil))) }
private func folder() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("work-\(UUID().uuidString)") }
private func same(_ a: Model, _ b: Model) -> Bool {
    a.name == b.name && a.filaments == b.filaments && a.copies == b.copies && a.plates == b.plates && a.plate == b.plate && a.parts.count == b.parts.count
        && zip(a.parts, b.parts).allSatisfy { $0.corners == $1.corners && $0.paint == $1.paint && $0.source?.corners == $1.source?.corners && $0.source?.codes == $1.source?.codes && $0.object == $1.object && $0.filament == $1.filament && $0.name == $1.name }
}

@Suite struct Keeping {
    @Test func theModelComesBack() async throws {
        var m = try toucan(); m.copies = [0: [SIMD2(40, 0)]]
        let p = Painter(m); p.dab(at: m.parts[0].corners[0], radius: 6, 2, facing: SIMD3(0, 0, 1)); p.paintPart(at: 0, 3); p.dab(at: m.parts[0].corners[0], radius: 6, 2, facing: SIMD3(0, 0, 1)); p.dab(at: m.parts[0].corners[0], radius: 6, 2, facing: SIMD3(0, 0, -1)); p.finishStroke()
        m = p.applied(to: m)
        #expect(m.parts[0].source != nil)
        let w = Work(folder: folder()); #expect(await w.find() == nil)
        await w.keep(m, others: [1: try toucan()], map: [0: 3], file: nil, stamp: "a")
        let f = try #require(await w.find())
        #expect(same(f.model, m)); #expect(try same(f.others[1]!, toucan())); #expect(f.map == [0: 3] && f.stamp == "a" && f.paint == nil && f.move == nil)
    }
    @Test func halfDonePaintComesBack() async throws {
        let m = try toucan(), p = Painter(m)
        p.paintPart(at: 0, 1); p.finishStroke(); p.dab(at: m.parts[1].corners[0], radius: 5, 2, facing: SIMD3(0, 0, -1)); p.dab(at: m.parts[1].corners[0], radius: 5, 2, facing: SIMD3(0, 0, 1)); p.finishStroke()
        let w = Work(folder: folder()), now = p.progress
        await w.keep(m, others: [:], map: [:], file: nil, stamp: "a")
        await w.keep(.init(stamp: "a", codes: now.codes, base: now.base, filaments: m.filaments, map: [2: 1]))
        let q = try #require(await w.find()?.paint)
        let back = Painter(m); back.restore(codes: q.codes, base: q.base)
        #expect(same(back.applied(to: m), p.applied(to: m)) && q.map == [2: 1] && !now.codes.isEmpty)
        #expect(back.changed == p.changed && back.changed.count > 1000)   // or it wouldn't be drawn
        // One Undo takes it all off.
        #expect(back.canUndo); _ = back.undoStroke(); #expect(!back.canUndo && same(back.applied(to: m), Painter(m).applied(to: m)))
        // Paint for another model isn't used, and a new model clears it.
        await w.keep(.init(stamp: "b", codes: q.codes, base: q.base, filaments: [], map: [:])); #expect(await w.find()?.paint == nil)
        await w.keep(m, others: [:], map: [:], file: nil, stamp: "b"); #expect(await w.find()?.paint == nil)
    }
    @Test func halfDoneMovesComeBack() async throws {
        let m = try toucan(); var v = Mover(m, towerRoom: true)
        v.turn(degrees: 30, around: 0); v.mirror(1); v.scale(to: 50); v.setCount(4, 0)
        let w = Work(folder: folder())
        await w.keep(m, others: [:], map: [:], file: nil, stamp: "a")
        await w.keep(.init(stamp: "a", turns: v.turns, spots: v.things.map(\.spots), gap: v.gap))
        let q = try #require(await w.find()?.move); var b = Mover(m, towerRoom: true)
        let ok = b.restore(turns: q.turns, spots: q.spots, gap: q.gap)
        #expect(ok && same(b.applied(to: m), v.applied(to: m)))
        let bad = b.restore(turns: [], spots: [], gap: 5); #expect(!bad)
    }
    @Test func brokenFilesAreIgnored() async throws {
        let d = folder(), w = Work(folder: d)
        await w.keep(try toucan(), others: [:], map: [:], file: nil, stamp: "a")
        try Data("junk".utf8).write(to: d.appendingPathComponent("model")); #expect(await w.find() == nil)
        await w.setAside(); #expect(!FileManager.default.fileExists(atPath: d.path))
    }
}

@Suite struct Pictures {
    @Test func pictureGoesUnderTheHeader() throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gcode"), png = Data((0..<200).map { UInt8($0) })
        try Data("; HEADER_BLOCK_START\n; HEADER_BLOCK_END\n\n; EXECUTABLE_BLOCK_START\nG1 X1\n".utf8).write(to: f)
        try GCodePicture.add([(48, png), (300, png)], to: f)
        let t = try String(contentsOf: f, encoding: .utf8)
        #expect(t.hasPrefix("; HEADER_BLOCK_START\n; HEADER_BLOCK_END\n\n; THUMBNAIL_BLOCK_START\n\n;\n; thumbnail begin 48x48 268\n") && t.hasSuffix("; THUMBNAIL_BLOCK_END\n\n; EXECUTABLE_BLOCK_START\nG1 X1\n"))
        let body = t.components(separatedBy: "300x300 268\n")[1].components(separatedBy: "; thumbnail end")[0]
        #expect(Data(base64Encoded: body.replacingOccurrences(of: "; ", with: "").replacingOccurrences(of: "\n", with: "")) == png)
        #expect(t.split(separator: "\n").allSatisfy { $0.count <= 80 })
        // A file without a header is left as it was.
        try Data("G1 X1\n".utf8).write(to: f); try GCodePicture.add([(48, png)], to: f); #expect(try String(contentsOf: f, encoding: .utf8) == "G1 X1\n")
    }
}

@Suite struct Demo {
    @Test func aPrintRunsPausesAndEnds() throws {
        var d = DemoU1(); let t = Date()
        #expect(d.status(t).phase == .idle && d.status(t).toolheads.count == 4)
        #expect(throws: PrinterError.self) { try d.start(t) }
        d.waiting = .init(file: "a.gcode", seconds: 1000, layers: [[0], [0, 2], [2]])
        try d.start(t)
        #expect(d.status(t + 3).layer == 0 && d.status(t + 3).phase == .printing)
        let mid = d.status(t + 51); #expect(abs(mid.progress - 0.5) < 0.01 && mid.layer == 2 && mid.elapsed > 490 && [0, 2].contains(mid.activeTool))
        #expect(throws: PrinterError.busy) { try d.start(t + 51) }
        d.send(.pause, t + 51); #expect(d.status(t + 500).phase == .paused && d.status(t + 500).progress == mid.progress)
        d.send(.resume, t + 500); #expect(d.status(t + 544).phase == .printing && d.status(t + 546).phase == .finished && d.status(t + 546).layer == 3)
        try d.start(t + 600); d.send(.cancel, t + 610); #expect(d.status(t + 900).phase == .stopped)
    }
    @Test func theDemoStaysOffTheNetwork() async throws {
        let p = Printer(); #expect(p.isDemo); #expect(try await p.isU1()); #expect(try await p.identity().serial == nil)
    }
}

@Suite struct PlateHeight {
    typealias Spot = Printer.PlateSpot
    private let printed = Spot(z: 200, touched: 0.1, knowsHeight: true)
    /// What a real U1 said after its first Raise the Plate, Dec 30 2026.
    @Test func realU1() throws {
        let s = try #require(Spot(Data(#"{"result":{"status":{"probe":{"last_z_result":69.345},"toolhead":{"homed_axes":"xy","position":[5.11,5.03,79.3425,84667.2]}}}}"#.utf8)))
        #expect(s.isUp && s.cameUp(from: printed) && s.z > 79)
    }
    @Test func startingHalfwayUpStillCounts() { #expect(Spot(z: 184.5, touched: 174.5, knowsHeight: false).cameUp(from: printed)) }
    @Test func skippedDoesNot() {
        #expect(!printed.cameUp(from: printed) && !printed.isUp)
        let low = Spot(z: 100, touched: 0.1, knowsHeight: false); #expect(!low.cameUp(from: low) && !low.isUp)
        #expect(!Spot(z: 100, touched: 0.1, knowsHeight: true).isUp)   // jogged there by hand: not up at the camera
    }
    @Test func noAnswerIsNotUp() { #expect(Spot(Data("{}".utf8)) == nil) }
}

@Suite struct NoAnswers {
    @Test func eachReasonSaysWhatToDo() {
        func say(_ c: URLError.Code?) -> String { NoAnswer.settingUp(c, host: "pi") }
        #expect(say(.cannotFindHost).contains("can't find") && say(.cannotConnectToHost).contains("step 2") && say(.networkConnectionLost).contains("U1 is on"))
        #expect(say(.timedOut).contains("awake") && say(.appTransportSecurityRequiresSecureConnection).contains("name"))
        #expect(Set([say(.cannotFindHost), say(.cannotConnectToHost), say(.networkConnectionLost), say(.timedOut), say(.notConnectedToInternet)]).count == 5)
    }
    @Test func offWiFiPointsToAway() {
        #expect(NoAnswer.later(onWiFi: false, away: nil).contains("Away from home"))
        #expect(NoAnswer.later(onWiFi: false, away: "pi").contains("through pi"))
        #expect(NoAnswer.later(onWiFi: true, away: nil) == PrinterError.unreachable.errorDescription)
    }
    @Test func theReasonIsKept() async throws {
        let p = try Printer(host: "127.0.0.1:9", patience: 3)
        await #expect(throws: PrinterError.unreachable) { try await p.isU1() }
        #expect(await p.missed == .cannotConnectToHost)
    }
}

@Suite struct Themes {
    /// Words and buttons have to be readable in every theme, light and dark, whatever spool My Spools is wearing.
    @Test func everythingCanBeRead() {
        let white = RGB(r: 255, g: 255, b: 255), black = RGB(r: 0, g: 0, b: 0)
        let spools = ["000000", "FFFFFF", "003776", "F5C518", "E72F1D", "8C9099", "2E9E4F", "E889B0", "7B4B2A", "00FF00"].compactMap { RGB(hex: $0) }
        for t in Theme.allCases { for dark in [false, true] { for s in t == .spool ? spools : [spools[0]] {
            let p = t.palette(dark: dark, spool: s), ink = dark || t.isAlwaysDark ? white : black
            for (n, c) in [("paper", p.paper), ("sheet", p.sheet), ("row", p.row)] {
                #expect(ink.contrast(c) >= 7, "\(t) \(dark) \(n)")
                #expect(c.mixed(ink, 0.6).contrast(c) >= 4, "\(t) \(dark) quiet words on \(n)")
            }
            #expect(p.button.contrast(p.paper) >= 3 && p.onButton.contrast(p.button) >= (t == .spool ? 3.9 : 4.5), "\(t) \(dark) \(s) button")
            #expect(p.button.contrast(p.sheet) >= 2.5, "\(t) \(dark) \(s) button on a sheet")
        } } }
    }
    @Test func thePrettiestSpoolIsWorn() {
        #expect(Theme.brightest([RGB(r: 0, g: 0, b: 0), RGB(r: 0, g: 55, b: 118), RGB(r: 255, g: 255, b: 255), RGB(r: 245, g: 197, b: 24)]) == RGB(r: 245, g: 197, b: 24))
        #expect(Theme.brightest([]) == nil)
    }
}
