// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

/// The controls while painting: which spool, how it goes on, and done.
struct PaintControls: View {
    @Environment(AppModel.self) private var app
    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(0..<4, id: \.self) { t in
                    let c = app.spoolColor(t), on = app.paintHead == t
                    Button { app.paintHead = t } label: {
                        VStack(spacing: 6) {
                            Spool(number: t + 1, color: c, size: 44, isActive: on).frame(height: 52)
                            Text(c?.plainName ?? app.noSpool).font(.footnote.weight(on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Toolhead \(t + 1), \(c?.plainName ?? "empty")").accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Picker("How to paint", selection: $app.paintTool) { ForEach(PaintTool.allCases) { Text($0.name).tag($0) } }
                .pickerStyle(.segmented).controlSize(.large)
            if app.paintTool == .brush {
                HStack(spacing: 14) {
                    Text("Size")
                    Slider(value: $app.brushSize, in: 1...30) { Text("Brush size") }
                    Text("\(Int(app.brushSize.rounded())) mm").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 52, alignment: .trailing)
                }
                .frame(minHeight: 44)
            }
            Text(app.paintTool.hint + (app.model?.copies.isEmpty == false ? " Every copy gets it." : "")).font(.footnote).foregroundStyle(.secondary)
            Button("Done") { app.finishPainting() }.buttonStyle(BigButton())
        }
    }
}

/// Sets what's in a toolhead by hand: when the U1 isn't connected, or when it doesn't know the spool.
struct SpoolScreen: View {
    @Environment(AppModel.self) private var app
    var head: Int
    static let materials = ["PLA", "PLA Silk", "PLA-CF", "PETG", "PETG HF", "PETG-CF", "TPU", "ABS", "ASA", "PC", "PA-CF", "PVA"]
    static let colors = ["000000", "FFFFFF", "8C9099", "E72F1D", "F0711F", "F5C518", "2E9E4F", "2F7FD0", "003776", "7A3FA0", "E889B0", "7B4B2A"].compactMap { RGB(hex: $0) }
    var body: some View {
        let color = app.spoolColor(head) ?? RGB(r: 185, g: 186, b: 189), material = app.spoolMaterial(head)
        RoomForm {
            Section("Color") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44)), count: 6), spacing: 8) {
                    ForEach(Self.colors, id: \.self) { c in
                        Button { app.setSpool(head, color: c, material: material) } label: {
                            Circle().fill(c.color).overlay { Circle().strokeBorder(.primary.opacity(0.28)) }.frame(width: 34, height: 34).padding(4)
                                .overlay { if c == color { Circle().strokeBorder(.primary, lineWidth: 2) } }.frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain).accessibilityLabel(c.plainName).accessibilityAddTraits(c == color ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
                ColorPicker("Another color", selection: Binding { color.color } set: { app.setSpool(head, color: RGB($0), material: material) }, supportsOpacity: false)
            }
            Section {
                Picker("Material", selection: Binding { material } set: { app.setSpool(head, color: color, material: $0) }) {
                    ForEach(Self.materials.contains(material) ? Self.materials : [material] + Self.materials, id: \.self) { Text($0).tag($0) }
                }
            } footer: { Text("This sets the heat it prints at, so it has to match what's really on the spool.") }
            if app.ownSpools[head] != nil {
                Section { Button(app.status == nil ? "Back to the File's Color" : "Use What Your U1 Says") { app.ownSpools[head] = nil } }
            }
        }
        .navigationTitle("Toolhead \(head + 1)").navigationBarTitleDisplayMode(.inline)
    }
}

extension RGB {
    init(_ c: Color) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: nil)
        func byte(_ v: CGFloat) -> UInt8 { UInt8((min(1, max(0, v)) * 255).rounded()) }
        self.init(r: byte(r), g: byte(g), b: byte(b))
    }
}
