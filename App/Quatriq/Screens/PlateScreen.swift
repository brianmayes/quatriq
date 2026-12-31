// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore
import UniformTypeIdentifiers

struct PlateScreen: View {
    @Environment(\.room) private var room
    @Environment(AppModel.self) private var app
    @State private var picking = false
    @State private var sheet: Sheet?
    @State private var dropping = false
    @State private var panel: CGFloat = 0
    @State private var controls: CGFloat = 0
    enum Sheet: String, Identifiable { case toolheads, settings, printer, about, themes; var id: String { rawValue } }

    var body: some View {
        GeometryReader { geo in
            // The open Duo and iPads have room for the plate and the controls side by side, or one above the other.
            let roomy = geo.size.width >= 600 && geo.size.height >= 560, wide = roomy && geo.size.width > geo.size.height
            if roomy && app.model != nil {
                let layout = wide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    plate(inset: 0).frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea(edges: wide ? [.leading, .vertical] : [.horizontal, .top])
                    ScrollView { Group { if app.painter != nil { PaintControls() } else if app.mover != nil { MoveControls() } else { BigControls(sheet: $sheet) } }.padding(24).onGeometryChange(for: CGFloat.self, of: \.size.height) { controls = $0 } }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxWidth: wide ? 380 : .infinity, maxHeight: wide ? .infinity : min(max(controls, 200), geo.size.height * 0.5))
                        .background(room.theme == .glass ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(room.paper))
                }
            } else {
                ZStack(alignment: .bottom) {
                    plate(inset: app.model == nil ? 0 : panel + 20).ignoresSafeArea()
                    if app.model == nil { empty } else if app.painter != nil {
                        PaintControls().padding(.top, 14).panel().onGeometryChange(for: CGFloat.self, of: \.size.height) { panel = $0 }
                    } else if app.mover != nil {
                        MoveControls().padding(.top, 14).panel().onGeometryChange(for: CGFloat.self, of: \.size.height) { panel = $0 }
                    } else {
                        ControlPanel(sheet: $sheet).onGeometryChange(for: CGFloat.self, of: \.size.height) { panel = $0 }
                    }
                }
            }
        }
        .navigationTitle(app.painter != nil ? "Paint" : app.mover != nil ? "Move" : app.model?.name ?? "")
        .navigationSubtitle(app.painter != nil || app.mover != nil || isPrinting ? "" : app.model.map(size) ?? "")   // no room beside a fourth button
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if app.painter != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { if app.canUndoPaint { dropping = true } else { app.cancelPainting() } } }
                ToolbarItem(placement: .topBarTrailing) { Button("Undo", systemImage: "arrow.uturn.backward") { app.undoPaint() }.disabled(!app.canUndoPaint) }
            } else if app.mover != nil {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { if app.canUndoMove { dropping = true } else { app.cancelMoving() } } }
                ToolbarItem(placement: .topBarTrailing) { Button("Undo", systemImage: "arrow.uturn.backward") { app.undoMove() }.disabled(!app.canUndoMove || app.isThinking) }
            } else {
            ToolbarItem(placement: .topBarLeading) {
                Button("Open a model", systemImage: "folder") { picking = true }
            }
            if app.model != nil {
                ToolbarItem(placement: .topBarTrailing) { Button("Move", systemImage: "move.3d") { app.startMoving() }.disabled(app.slicing != nil) }
                ToolbarItem(placement: .topBarTrailing) { Button("Paint", systemImage: "paintbrush") { app.startPainting() }.disabled(app.slicing != nil) }
            }
            if isPrinting {
                ToolbarItem(placement: .topBarTrailing) { Button("Your U1 is printing", systemImage: "printer") { app.path.append(.printing) } }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Your U1", systemImage: "wifi") { sheet = .printer }
                    Button("Open the Sample", systemImage: "cube") { app.openSample() }
                    Button("Themes", systemImage: "paintpalette") { sheet = .themes }
                    Button("About Quatriq", systemImage: "info.circle") { sheet = .about }
                }
            }
            }
        }
        .confirmationDialog(app.mover != nil ? "Put everything back?" : "Throw this paint away?", isPresented: $dropping, titleVisibility: .visible) {
            if app.mover != nil { Button("Put It Back", role: .destructive) { app.cancelMoving() } } else { Button("Throw Away", role: .destructive) { app.cancelPainting() } }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.types) { r in
            switch r { case .success(let u): app.open(u); case .failure(let e): app.problem = e.localizedDescription }
        }
        .sheet(item: $sheet) { s in
            switch s {
            case .toolheads: ToolheadsSheet().presentationDetents([.fraction(0.62), .large]).presentationBackground(room.theme == .glass ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(room.theme == .studio ? Color(uiColor: .systemGroupedBackground) : room.colors.sheet.color))
            case .settings: SettingsSheet().roomSheet()
            case .printer: PrinterSheet().roomSheet()
            case .about: AboutSheet().roomSheet()
            case .themes: ThemesSheet().presentationDetents([.height(404)]).presentationBackgroundInteraction(.enabled).presentationDragIndicator(.visible).roomSheet()
            }
        }
        .overlay { if app.isOpening || app.isSettingPaint || app.isSettingMove { ProgressView(app.isOpening ? "Opening" : "One moment").padding(24).background(.regularMaterial, in: .rect(cornerRadius: 26)) } }
        #if DEBUG
        .task { if let s = UserDefaults.standard.string(forKey: "sheet") { try? await Task.sleep(for: .seconds(1.5)); sheet = Sheet(rawValue: s) } }
        #endif
    }

    private var isPrinting: Bool { app.status?.phase == .printing || app.status?.phase == .paused }
    static let types = ["3mf", "stl", "gcode"].compactMap { UTType(filenameExtension: $0) }
    /// One thing's size, or how many there are.
    private func size(_ m: Model) -> String {
        let s = m.size, n = m.pieces
        if n > 1 { return m.objects.count == 1 ? "\(n) copies" : "\(n) things" }
        return "\(Int(s.x.rounded())) × \(Int(s.y.rounded())) × \(Int(s.z.rounded())) mm"
    }
    private func plate(inset: CGFloat) -> some View {
        PlateView(content: app.model.map { m in
            .model(m, colors: Dictionary(uniqueKeysWithValues: m.usedFilaments.map { ($0, app.shownColor($0)) }), revision: app.modelRevision)
        } ?? .empty, bottomInset: inset, brush: app.painter.map { p in
            .init(painter: p, tool: app.paintTool, radius: Float(app.brushSize / 2), refresh: app.paintRefresh, filament: { app.paintFilament() }, color: { app.shownColor($0) }, painted: { app.painted() })
        }, moving: app.mover.map { .init(mover: $0, picked: app.picked, tap: { app.touch(from: $0, toward: $1) }) })
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Button("Open a Model") { picking = true }.buttonStyle(BigButton())
            Button("Try the Sample") { app.openSample() }.buttonStyle(BigButton(quiet: true))
            Text("3MF, STL or U1 G-code").font(.footnote).foregroundStyle(.secondary).padding(.top, 2)
        }
        .padding(.top, 12)
        .panel()
    }
}

/// The one thing about the model that would ruin the print, with the button that fixes it.
struct Warning: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if !app.fits {
            row("Too big for the plate", button: "Shrink to Fit") {
                let s = app.model!.size, k = min(265 / s.x, 265 / s.y, 265 / s.z)
                app.resize(to: Double(k) * 100)
            }
        } else if let spot = app.midair.first, app.settings.supports == .off {
            row(app.midair.count == 1 ? "\(name(spot.part)) starts in midair" : "\(app.midair.count) places start in midair", button: "Add Supports") { app.settings.supports = .tree }
        }
    }
    private func name(_ p: String) -> String { app.model?.parts.count == 1 || p.count > 18 ? "Part of this" : p }
    private func row(_ text: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { label(text).fixedSize(); Spacer(minLength: 8); fix(button, action).fixedSize() }
                VStack(alignment: .leading, spacing: 0) { label(text).padding(.top, 8); fix(button, action).padding(.leading, 30) }
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading).padding(.vertical, 2)
            Divider()
        }
    }
    private func label(_ t: String) -> some View {
        Label { Text(t).foregroundStyle(.primary) } icon: { Image(systemName: "exclamationmark.triangle") }.font(.subheadline)
    }
    private func fix(_ t: String, _ a: @escaping () -> Void) -> some View {
        Button(action: a) { Text(t).font(.subheadline.weight(.semibold)).underline().frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain)
    }
}

/// Which of the file's plates to print, when it has more than one.
struct PlateRow: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let m = app.model, m.plates.count > 1 {
            Menu {
                Picker("Plate", selection: Binding { m.plate } set: { app.show(plate: $0) }) { ForEach(Array(m.plates.enumerated()), id: \.offset) { i, n in Text(n).tag(i) } }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(m.plates[m.plate]).lineLimit(1)
                        Text("Plate \(m.plate + 1) of \(m.plates.count)").font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                }
                .frame(minHeight: 60).padding(.vertical, 2).contentShape(.rect)
            }
            .buttonStyle(.plain).disabled(app.slicing != nil)
            Divider()
        }
    }
}

struct ToolheadRow: View {
    @Environment(AppModel.self) private var app
    var size: CGFloat = 48
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(0..<4, id: \.self) { t in
                let c = app.spoolColor(t), used = app.map.toolhead.values.contains(t)
                VStack(spacing: 6) {
                    Spool(number: t + 1, color: c, size: size)
                    Text(c?.plainName ?? app.noSpool).font(.footnote).lineLimit(1).minimumScaleFactor(0.8)
                }
                .opacity(used || c == nil ? 1 : 0.45)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Toolhead \(t + 1), \(c?.plainName ?? app.noSpool.lowercased())\(used ? "" : ", not used")")
            }
        }
    }
}

struct SliceButton: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        if let p = app.slicing {
            HStack(spacing: 14) {
                ProgressView(value: p) { Text("Slicing") } currentValueLabel: { Text("\(Int(p * 100))%").monospacedDigit() }.animation(.easeOut(duration: 0.25), value: p)
                Button("Stop") { app.stopSlicing() }.buttonStyle(BigButton(quiet: true)).frame(width: 104)
            }
            .frame(minHeight: 52)
        } else {
            Button("Slice") { app.slice() }.buttonStyle(BigButton()).disabled(!app.fits)
        }
    }
}

struct ControlPanel: View {
    @Environment(AppModel.self) private var app
    @Binding var sheet: PlateScreen.Sheet?
    var body: some View {
        VStack(spacing: 0) {
            PlateRow()
            Warning()
            Button { sheet = .toolheads } label: { ToolheadRow().padding(.vertical, 12).contentShape(.rect) }
                .buttonStyle(.plain).accessibilityHint("Changes which toolhead prints each color")
            Divider()
            Button { sheet = .settings } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("\(app.settings.quality.label) mm \(app.settings.quality.name)")
                        Text(app.settings.summary).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer(); Chevron()
                }
                .frame(minHeight: 60).padding(.vertical, 2).contentShape(.rect)
            }
            .buttonStyle(.plain)
            SliceButton()
        }
        .panel()
    }
}

/// The controls with room to breathe: the lower half of an open Duo, or beside the plate on an iPad.
struct BigControls: View {
    @Environment(AppModel.self) private var app
    @Binding var sheet: PlateScreen.Sheet?
    var body: some View {
        @Bindable var app = app
        VStack(spacing: 22) {
            VStack(spacing: 0) { PlateRow(); Warning() }
            Button { sheet = .toolheads } label: { ToolheadRow(size: 68).contentShape(.rect) }.buttonStyle(.plain)
            QualityPicker()
            HStack {
                Stepper("Infill \(app.settings.infill)%", value: $app.settings.infill, in: 0...100, step: 5)
            }
            Toggle("Supports", isOn: Binding { app.settings.supports != .off } set: { app.settings.supports = $0 ? .tree : .off }).switchTint()
            Button { sheet = .settings } label: { HStack { Text("More settings"); Spacer(); Chevron() }.frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain)
            SliceButton()
        }
    }
}
