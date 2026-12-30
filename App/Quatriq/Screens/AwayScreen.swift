// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

/// Sets up the way in from outside: Tailscale on the phone and on a computer at home, which passes on to the U1.
struct AwayScreen: View {
    @Environment(AppModel.self) private var app
    @State private var kind = Kind.mac
    @State private var address = ""
    @State private var isTrying = false
    @State private var wrong: String?
    @State private var copied = false

    enum Kind: String, CaseIterable, Identifiable {
        case mac = "Mac", pc = "PC", pi = "Raspberry Pi"
        var id: String { rawValue }
        var place: String { switch self { case .mac: "Terminal"; case .pc: "Terminal, opened as administrator"; case .pi: "the Pi's terminal" } }
        func command(_ u1: String) -> String {
            let run = switch self { case .mac: "/Applications/Tailscale.app/Contents/MacOS/Tailscale"; case .pc: "tailscale"; case .pi: "sudo tailscale" }
            return "\(run) serve --bg --tcp 7125 tcp://\(u1.contains(":") ? u1 : u1 + ":7125")"
        }
    }

    var body: some View {
        Form {
            if let a = app.awayHost {
                Section { LabeledContent("Through", value: a); LabeledContent("In use now", value: app.isAway ? "Yes" : "No, you're home") } footer: {
                    Text("Keep Tailscale on, on this phone, and that computer awake. Look at the camera before you start a print from away: nobody's there to check the plate.")
                }
                Section { Button("Remove") { app.forgetAway() } }
            } else {
                Section { Text("Tailscale is a private connection between your own devices. A computer that stays on at home passes Quatriq through to your U1, and nobody outside your Tailscale can use it.") }
                Section("1. Get Tailscale") {
                    Text("Install it on this phone and on the computer, and sign in to the same account on both.")
                    Link("Tailscale's downloads", destination: URL(string: "https://tailscale.com/download")!)
                }
                Section {
                    Picker("Computer", selection: $kind) { ForEach(Kind.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
                    Text(kind.command(app.homeHost ?? "")).font(.callout.monospaced()).textSelection(.enabled)
                    HStack {
                        Button(copied ? "Copied" : "Copy") { UIPasteboard.general.string = kind.command(app.homeHost ?? ""); copied = true }.buttonStyle(.borderless)
                        Spacer()
                        ShareLink("Send to the Computer", item: kind.command(app.homeHost ?? "")).labelStyle(.titleOnly).buttonStyle(.borderless)
                    }
                    .frame(minHeight: 44)
                } header: { Text("2. Run this once on it") } footer: { Text("Paste it into \(kind.place). It stays on after a restart.") }
                Section {
                    TextField("The computer's name in Tailscale", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(check)
                    Button(action: check) { HStack { Text("Check and Save"); Spacer(); if isTrying { ProgressView() } } }.disabled(address.isEmpty || isTrying)
                } header: { Text("3. Say which computer") } footer: {
                    Text(wrong ?? "Its name or its 100-something address, from the Tailscale app. Turn Tailscale on, on this phone, first.")
                }
            }
        }
        .onChange(of: kind) { copied = false }
        .navigationTitle("Away from Home").navigationBarTitleDisplayMode(.inline)
    }
    private func check() {
        guard !address.isEmpty, !isTrying else { return }
        isTrying = true; wrong = nil
        Task {
            do { try await app.setAway(address) }
            catch PrinterError.unreachable { wrong = "No answer. Check that Tailscale is on, on both, that the computer is awake, and that the command ran without an error." }
            catch { wrong = error.localizedDescription }
            isTrying = false
        }
    }
}
