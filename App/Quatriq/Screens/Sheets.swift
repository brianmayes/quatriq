// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

struct ToolheadsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(0..<4, id: \.self) { t in
                        NavigationLink { SpoolScreen(head: t) } label: {
                            let c = app.spoolColor(t)
                            HStack(spacing: 14) {
                                Spool(number: t + 1, color: c, size: 36)
                                Text(c?.plainName ?? app.noSpool)
                                Spacer()
                                if c != nil { Text(app.spoolMaterial(t)).foregroundStyle(.secondary) }
                            }
                        }
                    }
                } header: { Text("Spools") } footer: {
                    Text(app.status == nil ? "Connect your U1 to fill these in from what's loaded, or tap one to set it." : "From your U1. Tap one if it's wrong.")
                }
                if let m = app.model { Section("Colors in this model") { ForEach(m.usedFilaments, id: \.self) { row($0, m) } } }
                if app.status != nil { Section { Button("Match to Loaded Spools") { app.matchToolheads() } } }
            }
            .navigationTitle("Toolheads").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
    private func row(_ f: Int, _ m: Model) -> some View {
        let want = f < m.filaments.count ? m.filaments[f] : FileFilament(color: RGB(r: 185, g: 186, b: 189), material: nil)
        let names = m.partNames(filament: f)
        let t = app.map.toolhead[f] ?? 0, head = app.toolheads[t]
        return Picker(selection: Binding { t } set: { app.map.toolhead[f] = $0 }) {
            ForEach(0..<4, id: \.self) { i in
                let h = app.toolheads[i]
                Text(app.status == nil ? "Toolhead \(i + 1)" : "\(i + 1), \(h.isLoaded ? h.color?.plainName ?? "Loaded" : "Empty")").tag(i)
            }
        } label: {
            HStack(spacing: 14) {
                Circle().fill(want.color.color).overlay { Circle().strokeBorder(.primary.opacity(0.28)) }.frame(width: 28, height: 28).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(want.color.plainName)
                    if names.isEmpty { Text("Painted").font(.footnote).foregroundStyle(.secondary) } else { Text(names.joined(separator: ", ")).font(.footnote).foregroundStyle(.secondary).lineLimit(2) }
                    if let a = want.material, let b = head.material, ToolheadMap.family(a) != ToolheadMap.family(b) {
                        Text("\(a) file, \(b) loaded").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .pickerStyle(.menu)
    }
}

struct QualityPicker: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("Layer height, mm"); Spacer(); Text(app.settings.quality.name).foregroundStyle(.secondary) }
            Picker("Layer height", selection: $app.settings.quality) { ForEach(SliceSettings.Quality.all) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented).controlSize(.large)
        }
    }
}

struct SettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @AppStorage("advancedSettings") private var advanced = false
    var body: some View {
        NavigationStack {
            Group { if advanced { AdvancedSettings() } else { simple } }
            .safeAreaBar(edge: .top, spacing: 0) {
                Picker("Settings", selection: $advanced) { Text("Simple").tag(false); Text("Advanced").tag(true) }
                    .pickerStyle(.segmented).controlSize(.large).padding(.horizontal, 20).padding(.bottom, 10)
            }
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
    private var simple: some View {
        @Bindable var app = app
        return
            Form {
                Section { QualityPicker().padding(.vertical, 6) }
                Section {
                    Stepper(value: $app.settings.walls, in: 1...10) { LabeledContent("Walls", value: app.settings.value("wall_loops") ?? "").monospacedDigit() }
                    Stepper(value: $app.settings.infill, in: 0...100, step: 5) { LabeledContent("Infill", value: app.settings.value("sparse_infill_density") ?? "").monospacedDigit() }
                }
                Section {
                    Toggle(isOn: Binding { app.settings.supports != .off } set: { app.settings.supports = $0 ? .tree : .off }) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Tree supports")
                            if let s = app.midair.first { Text(app.midair.count == 1 ? "This model starts in midair \(Int(s.height.rounded())) mm up" : "This model starts in midair in \(app.midair.count) places").font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    .tint(.switchOn)
                    Picker("Plate on your U1", selection: $app.settings.plate) { ForEach(SliceSettings.Plate.allCases, id: \.self) { Text($0.name).tag($0) } }
                    Toggle("Prime tower", isOn: $app.settings.primeTower).tint(.switchOn)
                }
                Section { Button("Back to Snapmaker's Defaults") { app.settings = SliceSettings() }.disabled(app.settings == SliceSettings()) }
            }
    }
}

struct PrinterSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var trying: String?   // which one is being connected to
    @State private var wrong: String?
    var body: some View {
        NavigationStack {
            Form {
                if let p = app.printer {
                    Section {
                        if let n = app.printerName { LabeledContent("Name", value: n) }
                        if !app.isDemo { LabeledContent("Address", value: app.homeHost ?? p.host) }
                        LabeledContent("Status", value: app.printerProblem == nil ? (app.status.map { Self.word($0.phase) } ?? "Connecting") + (app.isAway ? ", from away" : "") : "Not answering")
                    } footer: { if app.isDemo { Text("This one isn't real. It's for trying Quatriq without a U1: slice something, tap Print, and it pretends to print it in a minute and a half.") } else if let w = app.printerAdvice { Text(w) } }
                    if app.status != nil { Section { ForEach(app.toolheads) { h in
                        LabeledContent { Text(h.isLoaded ? (h.material ?? "Loaded") : "Empty") } label: { HStack(spacing: 12) { Spool(number: h.id + 1, color: h.isLoaded ? h.color : nil, size: 34); Text(h.isLoaded ? h.color?.plainName ?? "Unknown" : "Toolhead \(h.id + 1)") } }
                    } } }
                    if !app.isDemo { Section {
                        NavigationLink { AwayScreen() } label: { LabeledContent("Away from home", value: app.awayHost == nil ? "Not set up" : "Ready") }
                    } footer: { Text(app.awayHost == nil ? "Print and watch from anywhere, through a computer that stays on at home." : "Quatriq switches over by itself when you leave.") } }
                    Section { Button(app.isDemo ? "Leave the Demo" : "Disconnect") { app.forgetPrinter(); app.finder.start() } }
                } else {
                    Section {
                        ForEach(app.finder.found) { f in
                            Button { connect(f) } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: "printer").foregroundStyle(.secondary).accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 1) { Text(f.name); Text(f.address).font(.footnote).monospacedDigit().foregroundStyle(.secondary) }
                                    Spacer()
                                    if trying == f.id { ProgressView() } else { Text("Connect").foregroundStyle(.secondary) }
                                }
                                .padding(.vertical, 4).contentShape(.rect)
                            }
                            .buttonStyle(.plain).disabled(trying != nil)
                        }
                        if app.finder.found.isEmpty {
                            if app.finder.isQuiet || app.finder.isBlocked { Text("No U1 found yet").foregroundStyle(.secondary) }
                            else { HStack(spacing: 14) { ProgressView(); Text("Looking for your U1") } }
                        }
                    } header: { Text("On your Wi-Fi") } footer: {
                        if let w = wrong { Text(w) } else if app.finder.found.isEmpty, app.finder.isQuiet || app.finder.isBlocked {
                            Text("Check that the U1 is on, that this phone is on the same Wi-Fi, and that Quatriq is allowed under Local Network in the phone's privacy settings.")
                        }
                    }
                    Section {
                        TextField("192.168.1.20", text: $address).keyboardType(.numbersAndPunctuation).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(connect)
                            .accessibilityLabel("Your U1's address")
                    } header: { Text("Or type its address") } footer: {
                        Text("It's on the U1's screen, under Settings, then Network.")
                    }
                    Section { Button(action: connect) { HStack { Text("Connect"); Spacer(); if trying == "typed" { ProgressView() } } }.disabled(address.isEmpty || trying != nil) }
                    Section { Button("Try a Demo U1") { app.startDemo() }.disabled(trying != nil) } header: { Text("No U1 yet?") } footer: { Text("A pretend one, so you can see how printing works.") }
                }
            }
            .navigationTitle("Your U1").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
            .onAppear { app.finder.start() }
            .onDisappear { app.finder.stop() }
        }
    }
    private func connect() {
        guard !address.isEmpty, trying == nil else { return }
        trying = "typed"; wrong = nil
        Task { do { try await app.connect(to: address) } catch { wrong = error.localizedDescription }; trying = nil }
    }
    private func connect(_ f: PrinterFinder.Found) {
        trying = f.id; wrong = nil
        Task { do { try await app.connect(to: f) } catch { wrong = error.localizedDescription }; trying = nil }
    }
    static func word(_ p: PrinterStatus.Phase) -> String {
        switch p { case .idle, .finished, .stopped: "Ready"; case .printing: "Printing"; case .paused: "Paused"; case .failed: "Stopped with an error"; case .notReady: "Not ready" }
    }
}
