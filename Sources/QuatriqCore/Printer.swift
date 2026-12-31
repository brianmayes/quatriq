// SPDX-License-Identifier: AGPL-3.0-only
import Foundation

public struct Toolhead: Sendable, Equatable, Identifiable {
    public var id: Int
    public var isLoaded: Bool
    public var color: RGB?
    public var material: String?, maker: String?
    public var temperature: Double?, target: Double?, nozzle: Double?
    public init(id: Int, isLoaded: Bool = false, color: RGB? = nil, material: String? = nil, maker: String? = nil,
                temperature: Double? = nil, target: Double? = nil, nozzle: Double? = nil) {
        self.id = id; self.isLoaded = isLoaded; self.color = color; self.material = material; self.maker = maker
        self.temperature = temperature; self.target = target; self.nozzle = nozzle
    }
}

public struct PrinterStatus: Sendable, Equatable {
    public enum Phase: String, Sendable { case idle, printing, paused, finished, stopped, failed, notReady }
    public var phase = Phase.idle
    public var file: String?
    public var progress = 0.0
    public var layer: Int?, layers: Int?
    /// Seconds spent printing so far.
    public var elapsed = 0.0
    public var activeTool: Int?
    public var bed: Double?
    public var message: String?
    public var toolheads: [Toolhead] = []
    public init() {}

    /// Seconds left: the slicer's own estimate when it's known, else judged from progress once there's enough of it.
    public func timeLeft(estimate: Double?) -> Double? {
        if let e = estimate, e > 0 { return max(0, e * (1 - progress)) }
        guard progress > 0.03, elapsed > 60 else { return nil }
        return elapsed / progress - elapsed
    }

    /// Reads Moonraker's /printer/objects/query answer.
    public init(moonraker data: Data) throws {
        guard let j = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let s = (j["result"] as? [String: Any])?["status"] as? [String: Any] else { throw PrinterError.oddAnswer }
        func obj(_ k: String) -> [String: Any] { s[k] as? [String: Any] ?? [:] }
        func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        let ps = obj("print_stats"), info = ps["info"] as? [String: Any] ?? [:]
        switch ps["state"] as? String {
        case "printing": phase = .printing
        case "paused": phase = .paused
        case "complete": phase = .finished
        case "cancelled": phase = .stopped
        case "error": phase = .failed
        default: phase = .idle
        }
        if let hooks = s["webhooks"] as? [String: Any], let st = hooks["state"] as? String, st != "ready" {
            phase = .notReady; message = hooks["state_message"] as? String
        }
        if let m = ps["message"] as? String, !m.isEmpty { message = m }
        file = (ps["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        progress = min(1, max(0, num(obj("virtual_sdcard")["progress"]) ?? num(obj("display_status")["progress"]) ?? 0))
        elapsed = num(ps["print_duration"]) ?? 0
        layer = num(info["current_layer"]).map { Int($0) }; layers = num(info["total_layer"]).map { Int($0) }
        bed = num(obj("heater_bed")["temperature"])
        let t = obj("print_task_config")
        func at<T>(_ k: String, _ i: Int) -> T? { (t[k] as? [Any]).flatMap { i < $0.count ? $0[i] as? T : nil } }
        for i in 0..<4 {
            let name = i == 0 ? "extruder" : "extruder\(i)", e = obj(name)
            if e.isEmpty && t.isEmpty { continue }
            let type = (at("filament_type", i) as String?).flatMap { $0 == "NONE" || $0.isEmpty ? nil : $0 }
            let sub = (at("filament_sub_type", i) as String?).flatMap { ["NONE", "", "Basic"].contains($0) ? nil : $0 }
            let there = (at("filament_exist", i) as Bool?) ?? (type != nil)
            toolheads.append(Toolhead(id: i, isLoaded: there,
                                      color: there ? (at("filament_color_rgba", i) as String?).flatMap(RGB.init(hex:)) : nil,
                                      material: there ? type.map { sub == nil ? $0 : "\($0) \(sub!)" } : nil,
                                      maker: at("filament_vendor", i), temperature: num(e["temperature"]), target: num(e["target"]),
                                      nozzle: num(e["nozzle_diameter"])))
            if obj("toolhead")["extruder"] as? String == name { activeTool = i }
        }
    }
}

/// What the U1 does before the first layer. The names are the U1 firmware's SET_PRINT_PREFERENCES.
public struct StartOptions: Sendable, Equatable, Codable {
    public var levelBed = true, calibrateFlow = false, timelapse = false
    public init() {}
    var command: String { "SET_PRINT_PREFERENCES BED_LEVEL=\(levelBed ? 1 : 0) FLOW_CALIBRATE=\(calibrateFlow ? 1 : 0) TIME_LAPSE_CAMERA=\(timelapse ? 1 : 0)" }
}

public enum PrinterError: LocalizedError, Equatable {
    case unreachable, oddAnswer, otherPrinter, needsKey, busy, refused(String), badAddress, plateCheckOff, plateStayed
    public var errorDescription: String? {
        switch self {
        case .unreachable: "Your U1 isn't answering. Check that it's on and that this phone is on the same Wi-Fi."
        case .oddAnswer: "Something answered at that address, but it isn't a U1."
        case .otherPrinter: "There's a different U1 at that address."
        case .needsKey: "Your U1 wants a login. Turn off \"Require Login\" in its firmware settings, or allow this phone's address."
        case .busy: "Your U1 is already printing. Wait for it to finish, then start this one."
        case .refused(let why): "Your U1 said no: \(why)"
        case .plateCheckOff: "The U1 does this with its own plate check, and that's turned off. Turn on its AI detection for a dirty plate, on its screen, then try again."
        case .plateStayed: "The plate didn't come up. The U1 skips this check after a print was stopped, until the next one starts. Look at the plate in person this time."
        case .badAddress: "That address doesn't look right. It should be like 192.168.1.20."
        }
    }
}

/// What to say when there's no answer, by where it went wrong.
public enum NoAnswer {
    /// While setting up the way in from outside.
    public static func settingUp(_ code: URLError.Code?, host: String) -> String {
        switch code {
        case .cannotFindHost, .dnsLookupFailed: "This phone can't find \"\(host)\". Check the name in the Tailscale app, and that Tailscale is on, on this phone. Its 100-something address works too."
        case .cannotConnectToHost: "\(host) is there, but it isn't passing anything on to your U1. Run the command in step 2 on it."
        case .networkConnectionLost, .badServerResponse: "\(host) answered, but your U1 didn't. Check that the U1 is on, and that step 2 has the right address for it."
        case .appTransportSecurityRequiresSecureConnection: "iPhones don't let apps use that kind of address. Use the computer's name from the Tailscale app."
        case .notConnectedToInternet, .dataNotAllowed: "This phone isn't online right now."
        default: "\(host) didn't answer in time. Check that it's awake, and that Tailscale is on, there and on this phone."
        }
    }
    /// Once a U1 is set up. `away` is the computer it goes through from outside, when there is one.
    public static func later(onWiFi: Bool, away: String?) -> String {
        if let away, !onWiFi { return "Your U1 isn't answering through \(away). Check that Tailscale is on, on this phone, and that \(away) is awake." }
        if !onWiFi { return "This phone isn't on Wi-Fi, and your U1 is only set up to work at home. Set up Away from home, below, to use it from here." }
        return PrinterError.unreachable.errorDescription!
    }
}

/// Talks to a U1 on the same network, through the Moonraker service its firmware runs on port 7125.
public actor Printer {
    public nonisolated let host: String
    private let base: URL
    private let session: URLSession
    private var cameraAwake = Date.distantPast
    /// Why the last call got no answer.
    public private(set) var missed: URLError.Code?
    private var demo: DemoU1?
    public nonisolated let isDemo: Bool

    /// A pretend one. It never touches the network.
    public init() {
        host = "demo"; base = URL(string: "http://demo.invalid")!; session = URLSession(configuration: .ephemeral); demo = DemoU1(); isDemo = true
    }

    public init(host raw: String, patience: TimeInterval = 6) throws {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["http://", "https://"] where h.lowercased().hasPrefix(p) { h = String(h.dropFirst(p.count)) }
        h = String(h.prefix { $0 != "/" })
        guard !h.isEmpty, h.allSatisfy({ $0.isLetter || $0.isNumber || ".:-_".contains($0) }),
              let u = URL(string: "http://\(h.contains(":") ? h : h + ":7125")") else { throw PrinterError.badAddress }
        host = h; base = u; isDemo = false
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = patience; c.waitsForConnectivity = false; c.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: c)
    }

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        c.path = path
        if !query.isEmpty { c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) } }
        // A plus sign means a space to the printer's web server, and file names have them.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }

    private func call(_ r: URLRequest, upload: URL? = nil) async throws -> Data {
        let data: Data, resp: URLResponse
        do { (data, resp) = try await upload == nil ? session.data(for: r) : session.upload(for: r, fromFile: upload!) } catch is CancellationError { throw CancellationError() } catch {
            if (error as? URLError)?.code == .cancelled { throw CancellationError() }
            missed = (error as? URLError)?.code
            throw PrinterError.unreachable
        }
        missed = nil
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 || code == 403 { throw PrinterError.needsKey }
        guard (200..<300).contains(code) else {
            let m = ((try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? [String: Any])?["message"] as? String
            throw PrinterError.refused(m.map { String($0.prefix(200)) } ?? "error \(code)")
        }
        return data
    }

    public func status() async throws -> PrinterStatus {
        if let d = demo { return d.status() }
        let tools = (0..<4).map { ($0 == 0 ? "extruder" : "extruder\($0)") + "=temperature,target,nozzle_diameter" }
        let q = (["webhooks", "print_task_config", "print_stats", "virtual_sdcard=progress", "display_status=progress", "toolhead=extruder", "heater_bed=temperature,target"] + tools).joined(separator: "&")
        return try PrinterStatus(moonraker: try await call(URLRequest(url: URL(string: base.absoluteString + "/printer/objects/query?" + q)!)))
    }

    /// The slicer's own time estimate for a file on the printer, in seconds.
    public func estimate(file: String) async -> Double? {
        if let d = demo { return d.print?.seconds }
        guard let d = try? await call(URLRequest(url: url("/server/files/metadata", ["filename": file]))),
              let r = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["result"] as? [String: Any] else { return nil }
        return (r["estimated_time"] as? NSNumber)?.doubleValue
    }

    /// Whether a U1 is at this address.
    public func isU1() async throws -> Bool {
        let s = try await status()
        return s.toolheads.count == 4 && s.toolheads.contains { $0.nozzle != nil }
    }

    /// The printer's own serial number and name, to tell one U1 from another.
    public func identity() async throws -> (serial: String?, name: String?) {
        if isDemo { return (nil, "Demo U1") }
        let d = try await call(URLRequest(url: url("/machine/system_info")))
        let j = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["result"] as? [String: Any])?["system_info"] as? [String: Any]
        let p = j?["product_info"] as? [String: Any]
        func text(_ k: String) -> String? { (p?[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        return (text("serial_number"), text("device_name"))
    }

    /// Copies a G-code file to the printer without starting it, and gives back its name there.
    public func upload(_ file: URL, as name: String) async throws -> String {
        let mark = "quatriq-\(UUID().uuidString)"
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("\(mark).upload")
        defer { try? FileManager.default.removeItem(at: body) }
        let clean = Self.safeName(name)
        if isDemo {
            let g = try GCode.read(url: file)
            demo?.waiting = .init(file: clean, seconds: g.seconds ?? 3600, layers: g.layers.map { $0.tools.sorted() })
            return clean
        }
        FileManager.default.createFile(atPath: body.path, contents: nil)
        do {
            let out = try FileHandle(forWritingTo: body), src = try FileHandle(forReadingFrom: file)
            defer { try? out.close(); try? src.close() }
            try out.write(contentsOf: Data("--\(mark)\r\nContent-Disposition: form-data; name=\"root\"\r\n\r\ngcodes\r\n--\(mark)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(clean)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8))
            while let c = try src.read(upToCount: 1 << 20), !c.isEmpty { try out.write(contentsOf: c) }
            try out.write(contentsOf: Data("\r\n--\(mark)--\r\n".utf8))
        } catch { throw ModelFileError.notReadable }
        var r = URLRequest(url: url("/server/files/upload"), timeoutInterval: 600)
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(mark)", forHTTPHeaderField: "Content-Type")
        let d = try await call(r, upload: body)
        let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        let item = (j?["item"] ?? (j?["result"] as? [String: Any])?["item"]) as? [String: Any]
        return item?["path"] as? String ?? clean
    }

    static func safeName(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|\r\n").union(.controlCharacters)
        let c = s.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        let stem = c.lowercased().hasSuffix(".gcode") ? String(c.dropLast(6)) : c
        return (stem.isEmpty ? "Quatriq" : String(stem.prefix(120))) + ".gcode"
    }

    private func gcode(_ script: String, wait: Double = 20) async throws {
        var r = URLRequest(url: url("/printer/gcode/script", ["script": script]), timeoutInterval: wait); r.httpMethod = "POST"
        _ = try await call(r)
    }

    /// Starts a file that's already on the printer. Looks first, so it never lands on top of a running print.
    public func start(file: String, options: StartOptions, map: [Int: Int] = [:]) async throws {
        if isDemo { try demo?.start(); return }
        let s = try await status()
        guard s.phase != .printing, s.phase != .paused else { throw PrinterError.busy }
        guard s.phase != .notReady else { throw PrinterError.refused(s.message ?? "it isn't ready") }
        for (tool, head) in map.sorted(by: { $0.key < $1.key }) where (0..<32).contains(tool) && (0..<4).contains(head) {
            try await gcode("SET_PRINT_EXTRUDER_MAP CONFIG_EXTRUDER=\(tool) MAP_EXTRUDER=\(head)")
        }
        try await gcode(options.command)
        var r = URLRequest(url: url("/printer/print/start", ["filename": file]), timeoutInterval: 30); r.httpMethod = "POST"
        _ = try await call(r)
    }

    /// `up`: it was there already, so nothing moved and nothing was checked.
    public enum PlateLook: Sendable, Equatable { case clear, found, up }
    /// The part of every U1 print start that looks for leftovers, on its own. The U1 homes the toolhead into the front corner,
    /// then brings the plate up slowly until it touches the nozzle, with its camera checking every 50 mm, and backs off 10 mm.
    /// No height is sent from here. Something tall on the plate could still reach the toolhead between checks.
    static let raise = "SET_LED LED=cavity_led WHITE=1\nG28 X Y\nT0\nG90\nDEFECT_DETECTION_DETECT_BED"
    public func raisePlate() async throws -> PlateLook {
        if isDemo { try await Task.sleep(for: .seconds(3)); return .clear }
        let s = try await status()
        guard ![.printing, .paused].contains(s.phase) else { throw PrinterError.busy }
        guard s.phase != .notReady else { throw PrinterError.refused(s.message ?? "it isn't ready") }
        let d = try await call(URLRequest(url: URL(string: base.absoluteString + "/printer/objects/query?defect_detection")!))
        let j = (((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["result"] as? [String: Any])?["status"] as? [String: Any])?["defect_detection"] as? [String: Any]
        guard j?["main_enable"] as? Bool == true, (j?["clean_bed"] as? [String: Any])?["enable"] as? Bool == true else { throw PrinterError.plateCheckOff }
        let was = try await spot()
        if was.isUp { return .up }
        do { try await gcode(Self.raise, wait: 240) } catch PrinterError.refused(let why) where why.localizedCaseInsensitiveContains("dirty bed") { return .found }
        // The U1 skips the check without a word after a print was stopped, until the next one starts. Then the plate never came up.
        guard try await spot().cameUp(from: was) else { throw PrinterError.plateStayed }
        return .clear
    }

    /// What the U1 knows about its plate. The check touches the plate to the nozzle once, backs it off 10 mm and forgets how
    /// high it is, so the height it reports afterward only means something next to where it touched.
    struct PlateSpot: Equatable {
        var z: Double, touched: Double, knowsHeight: Bool
        var isUp: Bool { !knowsHeight && (3...15).contains(z - touched) }
        func cameUp(from was: PlateSpot) -> Bool { !knowsHeight && (was.knowsHeight || abs(z - was.z) > 0.01 || touched != was.touched) }
        init(z: Double, touched: Double, knowsHeight: Bool) { self.z = z; self.touched = touched; self.knowsHeight = knowsHeight }
        init?(_ d: Data) {
            guard let s = ((try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["result"] as? [String: Any])?["status"] as? [String: Any],
                  let t = s["toolhead"] as? [String: Any], let p = t["position"] as? [NSNumber], p.count > 2, let h = t["homed_axes"] as? String else { return nil }
            self.init(z: p[2].doubleValue, touched: ((s["probe"] as? [String: Any])?["last_z_result"] as? NSNumber)?.doubleValue ?? 0, knowsHeight: h.contains("z"))
        }
    }
    private func spot() async throws -> PlateSpot {
        let d = try await call(URLRequest(url: URL(string: base.absoluteString + "/printer/objects/query?toolhead=position,homed_axes&probe=last_z_result")!))
        guard let s = PlateSpot(d) else { throw PrinterError.oddAnswer }
        return s
    }

    public enum Action: String, Sendable { case pause, resume, cancel }
    public func send(_ a: Action) async throws {
        if isDemo { demo?.send(a); return }
        var r = URLRequest(url: url("/printer/print/\(a.rawValue)"), timeoutInterval: 30); r.httpMethod = "POST"
        _ = try await call(r)
    }

    /// The newest picture from the U1's own camera. The camera sleeps, and only a websocket call wakes it.
    public func cameraPicture() async throws -> Data {
        guard !isDemo else { throw PrinterError.oddAnswer }
        if Date().timeIntervalSince(cameraAwake) > 50 {
            try await rpc("camera.start_monitor", ["domain": "lan", "interval": 0])
            cameraAwake = Date()
            try await Task.sleep(for: .milliseconds(700))
        }
        let d = try await call(URLRequest(url: url("/server/files/camera/monitor.jpg", ["t": String(Int(Date().timeIntervalSince1970 * 1000))])))
        guard d.starts(with: [0xFF, 0xD8]) else { throw PrinterError.oddAnswer }
        return d
    }
    public func cameraSleep() async {
        guard cameraAwake != .distantPast else { return }
        cameraAwake = .distantPast
        try? await rpc("camera.stop_monitor", ["domain": "lan"])
    }

    private func rpc(_ method: String, _ params: [String: any Sendable]) async throws {
        var c = URLComponents(url: base, resolvingAgainstBaseURL: false)!; c.scheme = "ws"; c.path = "/websocket"
        let ws = session.webSocketTask(with: c.url!), id = Int.random(in: 1...999_999_999)
        ws.maximumMessageSize = 4 << 20
        ws.resume()
        defer { ws.cancel(with: .normalClosure, reason: nil) }
        var p: [String: Any] = params; p["req_id"] = id
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method, "params": p, "id": id])
        let timeout = Task { try await Task.sleep(for: .seconds(10)); ws.cancel(with: .goingAway, reason: nil) }
        defer { timeout.cancel() }
        do {
            try await ws.send(.string(String(decoding: body, as: UTF8.self)))
            while true {
                let m = try await ws.receive()
                let text: Data = switch m { case .string(let s): Data(s.utf8); case .data(let d): d; @unknown default: Data() }
                guard let j = try? JSONSerialization.jsonObject(with: text) as? [String: Any], (j["id"] as? NSNumber)?.intValue == id else { continue }
                if let e = j["error"] as? [String: Any] { throw PrinterError.refused(e["message"] as? String ?? "the camera didn't start") }
                return
            }
        } catch let e as PrinterError { throw e } catch { throw PrinterError.unreachable }
    }
}
