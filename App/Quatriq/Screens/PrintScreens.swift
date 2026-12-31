// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

struct LayersScreen: View {
    @Environment(AppModel.self) private var app
    @State private var layer = 0.0
    @State private var panel: CGFloat = 0
    @State private var needsPrinter = false
    var body: some View {
        if let g = app.gcode {
            let i = min(max(0, Int(layer.rounded())), g.layers.count - 1)
            ZStack(alignment: .bottom) {
                PlateView(content: .gcode(g, colors: g.colors, layer: i), bottomInset: panel + 20).ignoresSafeArea()
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Layer \(i + 1) of \(g.layers.count)")
                        Spacer()
                        Text(String(format: "%.2f mm", g.layers[i].z)).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .monospacedDigit().padding(.top, 14)
                    Slider(value: $layer, in: 0...Double(max(1, g.layers.count - 1))) { Text("Layer") }
                        .accessibilityValue("Layer \(i + 1) of \(g.layers.count)")
                        .accessibilityAdjustableAction { d in layer = min(max(0, layer.rounded() + (d == .increment ? 1 : -1)), Double(g.layers.count - 1)) }.frame(minHeight: 48).disabled(g.layers.count < 2)
                    Divider()
                    HStack(alignment: .firstTextBaseline) {
                        Text(g.seconds.map(Say.time) ?? "Time unknown").font(.title2.weight(.semibold))
                        Spacer()
                        if g.totalGrams > 0 { Text(Say.grams(g.totalGrams)).foregroundStyle(.secondary) }
                    }
                    .monospacedDigit().frame(minHeight: 60)
                    if let n = app.sliceNote { Label { Text(n).foregroundStyle(.primary) } icon: { Image(systemName: "exclamationmark.triangle") }.font(.footnote).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 12) }
                    Button("Print") { if app.printer == nil { needsPrinter = true } else { app.path.append(.beforePrint) } }.buttonStyle(BigButton())
                }
                .panel()
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { panel = $0 }
            }
            .navigationTitle(g.name).navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $needsPrinter) { PrinterSheet().roomSheet() }
            .onAppear {
                if layer == 0 { layer = Double(g.layers.count - 1) }
                #if DEBUG
                let at = UserDefaults.standard.double(forKey: "layer"); if at > 0 { layer = at }
                #endif
            }
        }
    }
}

/// A live picture from the U1, refreshed about once a second while it's on screen.
struct CameraPicture: View {
    @Environment(AppModel.self) private var app
    @State private var picture: UIImage?
    @State private var failed = false
    var body: some View { if app.isDemo { demo } else { real } }

    /// The demo has no camera, so this draws the print as far as it's come.
    private var demo: some View {
        let s = app.status, on = s.map { $0.phase != .idle && $0.file != nil } ?? false
        return PlateView(content: app.gcode.flatMap { g in on && (s?.layer ?? 0) > 0 ? .gcode(g, colors: g.colors, layer: min(g.layers.count, s?.layer ?? 1) - 1) : nil } ?? .empty)
            .allowsHitTesting(false).aspectRatio(16 / 9, contentMode: .fit)
            .overlay(alignment: .topLeading) { Text("Demo").font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 6).background(.regularMaterial, in: .capsule).padding(12) }
            .clipShape(.rect(cornerRadius: 26, style: .continuous))
            .accessibilityElement().accessibilityLabel("A drawing of the demo print")
    }
    private var real: some View {
        Color.clear.aspectRatio(16 / 9, contentMode: .fit)
            .overlay { if let p = picture { Image(uiImage: p).resizable().scaledToFill() } else if failed { Text("The camera isn't answering").font(.subheadline).foregroundStyle(.secondary) } else { ProgressView() } }
            .background(.fill.tertiary).clipShape(.rect(cornerRadius: 26, style: .continuous))
            .accessibilityElement().accessibilityLabel(picture == nil ? "No camera picture yet" : "Live picture of your U1's plate")
            .task {
                guard let p = app.printer else { failed = true; return }
                var misses = 0
                while !Task.isCancelled {
                    if let d = try? await p.cameraPicture(), let i = UIImage(data: d) { picture = i; failed = false; misses = 0 } else { misses += 1; if misses > 3 { failed = picture == nil } }
                    try? await Task.sleep(for: .seconds(1))
                }
                Task { await p.cameraSleep() }
            }
    }
}

struct BeforePrintScreen: View {
    @Environment(AppModel.self) private var app
    @State private var raising = false
    private var plateNote: String {
        switch app.plate {
        case .unknown: "Up to the camera, so you can see it. Takes a minute or two."
        case .coming: "Keep hands out of the printer."
        case .clear: "The U1 didn't spot anything. Have a look yourself."
        case .up: "It was up already. Have a look."
        case .found: "The U1 thinks something's on it. Clear it first."
        }
    }
    var body: some View {
        @Bindable var app = app
        if let g = app.gcode {
            RoomForm(isPage: true) {
                Section {
                    CameraPicture().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                    Text("Is the plate clear?").font(.title2.weight(.semibold)).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
                }
                .listRowSeparator(.hidden)
                if !busy { Section {
                    Button { raising = true } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.plate == .coming ? "Plate coming up" : app.plate == .unknown ? "Raise the Plate" : "Plate is up")
                                Text(plateNote).font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if app.plate == .coming { ProgressView() } else if app.plate == .found { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain).disabled(app.plate != .unknown || app.isSending)
                } }
                Section { ForEach(g.usedTools, id: \.self) { need($0, g) } } footer: { if !g.isForU1 { Text("This file wasn't sliced for a U1. Slice it again for the U1 before printing.") } }
                Section {
                    Toggle("Level the bed first", isOn: $app.options.levelBed).switchTint()
                    Toggle(isOn: $app.options.calibrateFlow) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Calibrate flow")
                            if !app.options.calibrateFlow, let n = app.flowNote(g) { Text(n).font(.footnote).foregroundStyle(.secondary) }
                        }
                    }
                    .switchTint()
                    Toggle("Record a time-lapse", isOn: $app.options.timelapse).switchTint()
                }
            }
            .safeAreaBar(edge: .bottom) {
                Button(app.isSending ? "Sending" : busy ? "Your U1 is printing" : "Start Print") { Task { await app.startPrint() } }
                    .buttonStyle(BigButton()).disabled(app.isSending || app.plate == .coming || busy || !g.isForU1 || !ready(g)).padding(.horizontal, 26).padding(.vertical, 8).frame(maxWidth: 620)
            }
            .navigationTitle(g.name).navigationSubtitle(g.seconds.map(Say.time) ?? "").navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Raise the plate now?", isPresented: $raising, titleVisibility: .visible) { Button("Raise It") { Task { await app.raisePlate() } } } message: {
                Text("The toolhead and the plate will move. The plate taps the nozzle once, gently, and backs off. Keep hands out, and don't do this with a tall print still on the plate.")
            }
            .onDisappear { app.forgetPlate() }
        }
    }
    private var busy: Bool { app.status?.phase == .printing || app.status?.phase == .paused }
    private func ready(_ g: GCode) -> Bool { g.usedTools.allSatisfy { $0 < 4 && app.hasFilament($0) } }

    private func need(_ t: Int, _ g: GCode) -> some View {
        let h = t < 4 && app.hasFilament(t) ? app.toolheads[t] : Toolhead(id: t), want = t < g.materials.count ? g.materials[t] : nil
        let note: String? = !h.isLoaded ? "Empty. Load \(want ?? "filament") first." : {
            if let w = want, let m = h.material, ToolheadMap.family(w) != ToolheadMap.family(m) { return "Sliced for \(w), loaded with \(m)" }
            if let c = h.color, t < g.colors.count, c.distance(to: g.colors[t]) > 150 { return "Sliced in \(g.colors[t].plainName.lowercased())" }
            return nil
        }()
        return HStack(spacing: 14) {
            Spool(number: t + 1, color: h.isLoaded ? h.color : nil, size: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(h.isLoaded ? [h.color?.plainName, h.material].compactMap(\.self).joined(separator: " ") : "Toolhead \(t + 1)")
                if let n = note { Label(n, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.secondary) }
            }
            Spacer()
            if t < g.grams.count { Text(Say.grams(g.grams[t])).monospacedDigit().foregroundStyle(.secondary) }
        }
        .frame(minHeight: 48)
        .accessibilityElement(children: .combine)
    }
}

struct PrintingScreen: View {
    @Environment(\.room) private var room
    @Environment(AppModel.self) private var app
    @State private var stopping = false
    var body: some View {
        ScrollView {
            if let s = app.status {
                VStack(spacing: 24) {
                    CameraPicture()
                    VStack(alignment: .leading, spacing: 10) {
                        Text(headline(s)).font(.largeTitle.weight(.semibold)).monospacedDigit().contentTransition(.numericText())
                        ProgressView(value: s.progress).accessibilityLabel("Print progress")
                        HStack {
                            if let a = s.layer, let b = s.layers, b > 0 { Text("Layer \(a) of \(b)") }
                            Spacer(); Text("\(Int(s.progress * 100))%")
                        }
                        .font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }
                    HStack(alignment: .top) {
                        ForEach(s.toolheads) { h in
                            VStack(spacing: 6) {
                                Spool(number: h.id + 1, color: h.isLoaded ? h.color : nil, size: 48, isActive: h.id == s.activeTool && s.phase == .printing).frame(height: 56)
                                Text(h.temperature.map { "\(Int($0.rounded()))°" } ?? "").font(.footnote).monospacedDigit()
                            }
                            .frame(maxWidth: .infinity)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Toolhead \(h.id + 1), \(h.color?.plainName ?? "empty"), \(Int(h.temperature ?? 0)) degrees\(h.id == s.activeTool ? ", printing" : "")")
                        }
                    }
                    if s.phase == .printing || s.phase == .paused {
                        HStack(spacing: 10) {
                            Button(s.phase == .paused ? "Resume" : "Pause") { Task { await app.send(s.phase == .paused ? .resume : .pause) } }.buttonStyle(BigButton())
                            Button("Stop") { stopping = true }.buttonStyle(BigButton(quiet: true))
                        }
                    }
                    if let w = app.printerAdvice { Text(w).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
            } else { ContentUnavailableView("Waiting for your U1", systemImage: "printer", description: Text(app.printerAdvice ?? "It'll show up here in a moment.")) }
        }
        .background { if room.theme == .glass { room.sky.ignoresSafeArea() } else if room.theme != .studio { room.colors.paper.color.ignoresSafeArea() } }
        .navigationTitle(app.status?.file.map { $0.replacingOccurrences(of: ".gcode", with: "") } ?? "Your U1").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Stop this print?", isPresented: $stopping, titleVisibility: .visible) {
            Button("Stop Print", role: .destructive) { Task { await app.send(.cancel) } }
        } message: { Text("It can't be picked up again from here.") }
    }
    private func headline(_ s: PrinterStatus) -> String {
        switch s.phase {
        case .printing: s.timeLeft(estimate: app.estimate).map { Say.time($0) + " left" } ?? "Getting started"
        case .paused: "Paused"
        case .finished: "Finished"
        case .stopped: "Stopped"
        case .failed: "Stopped with an error"
        case .notReady: "Not ready"
        case .idle: "Ready"
        }
    }
}
