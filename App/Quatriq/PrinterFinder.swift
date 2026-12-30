// SPDX-License-Identifier: AGPL-3.0-only
import Foundation
import Network

/// Finds U1s on the same Wi-Fi. The printer announces itself as _snapmaker._tcp, with its name, serial number and
/// address in the note that goes along, so nothing has to be scanned or typed.
@MainActor @Observable final class PrinterFinder {
    struct Found: Identifiable, Equatable { var id: String, name: String, address: String }
    private(set) var found: [Found] = []
    /// Nothing turned up in a while.
    private(set) var isQuiet = false
    /// iOS is keeping the app off the local network.
    private(set) var isBlocked = false
    private var browser: NWBrowser?
    private var quiet: Task<Void, Never>?

    func start() {
        guard browser == nil else { return }
        isQuiet = false; isBlocked = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_snapmaker._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let all = results.compactMap(Self.read).sorted { $0.name < $1.name }
            Task { @MainActor in self?.found = all }
        }
        b.stateUpdateHandler = { [weak self] s in
            let blocked = switch s { case .waiting, .failed: true; default: false }
            Task { @MainActor in self?.isBlocked = blocked }
        }
        b.start(queue: .main)
        browser = b
        quiet = Task { try? await Task.sleep(for: .seconds(8)); if !Task.isCancelled { isQuiet = true } }
    }
    func stop() { browser?.cancel(); browser = nil; quiet?.cancel(); quiet = nil }

    private nonisolated static func read(_ r: NWBrowser.Result) -> Found? {
        guard case .bonjour(let t) = r.metadata, case .service(let service, _, _, _) = r.endpoint else { return nil }
        let d = t.dictionary
        // Snapmaker's other machines use the same announcement.
        guard d["machine_type"]?.contains("U1") == true, let ip = d["ip"], IPv4Address(ip) != nil else { return nil }
        let name = d["device_name"] ?? ""
        return Found(id: d["sn"] ?? service, name: name.isEmpty ? "Snapmaker U1" : name, address: ip)
    }
}
