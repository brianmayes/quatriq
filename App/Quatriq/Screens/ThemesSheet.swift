// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

/// Picks a theme. The sheet is short, so the plate above it changes as you tap.
struct ThemesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.room) private var room
    @AppStorage("theme") private var theme = Theme.studio
    @AppStorage("appearance") private var appearance = Appearance.automatic
    @AppStorage("themeSpool") private var themeSpool = -1
    @State private var cards: [String: UIImage] = [:]
    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                ScrollViewReader { r in
                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 14) { ForEach(Theme.allCases) { t in card(t).id(t) } }.padding(.horizontal, 20).padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden).onAppear { r.scrollTo(theme, anchor: .center) }
                }
                VStack(spacing: 8) {
                    if theme.isAlwaysDark { Text("Night Shift is always dark.").font(.subheadline).foregroundStyle(.secondary).frame(height: 44) } else {
                        Picker("Light or dark", selection: $appearance) { ForEach(Appearance.allCases) { Text($0.rawValue.capitalized).tag($0) } }.pickerStyle(.segmented).controlSize(.large)
                    }
                    if theme == .spool { spools }
                }
                .padding(.horizontal, 20)
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
            .navigationTitle("Themes").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton { dismiss() } } }
        }
        .task(id: "\(room.dark)\(room.spool)") { await draw() }
        .sensoryFeedback(.selection, trigger: theme)
    }
    private func card(_ t: Theme) -> some View {
        let on = t == theme
        return Button { withAnimation(.easeOut(duration: 0.3)) { theme = t } } label: {
            VStack(spacing: 10) {
                ZStack { if let i = cards[key(t)] { Image(uiImage: i).resizable().scaledToFill() } else { t.palette(dark: room.dark, spool: room.spool).skyTop.color } }
                    .frame(width: 128, height: 168).clipShape(.rect(cornerRadius: 24, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(.primary.opacity(0.16)) }
                    .padding(4).overlay { if on { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(.primary, lineWidth: 2.5) } }
                Text(t.name).font(.subheadline.weight(on ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .frame(width: 136)
        }
        .buttonStyle(.plain).accessibilityLabel(t.name).accessibilityAddTraits(on ? .isSelected : [])
    }
    /// Which spool it wears.
    private var spools: some View {
        HStack(spacing: 14) {
            Text("Wear"); Spacer()
            ForEach(0..<4, id: \.self) { t in
                if let c = app.spoolColor(t) {
                    Button { themeSpool = t } label: { Spool(number: t + 1, color: c, size: 40, isActive: c == room.spool).frame(width: 48, height: 48).contentShape(.rect) }
                        .buttonStyle(.plain).accessibilityLabel("Toolhead \(t + 1), \(c.plainName)").accessibilityAddTraits(c == room.spool ? .isSelected : [])
                }
            }
        }
    }
    private func key(_ t: Theme) -> String { "\(t)\(room.dark || t.isAlwaysDark)\(t == .spool ? "\(room.spool)" : "")" }
    private func draw() async {
        guard let u = Bundle.main.url(forResource: "Toucan", withExtension: "3mf"), let bird = await Task.detached(operation: { try? ModelReader.read(url: u) }).value else { return }
        let colors = Dictionary(uniqueKeysWithValues: bird.filaments.enumerated().map { ($0, $1.color) })
        for t in Theme.allCases where cards[key(t)] == nil {
            guard !Task.isCancelled else { return }
            cards[key(t)] = Stage.card(Room(theme: t, dark: room.dark || t.isAlwaysDark, spool: room.spool), bird: bird, colors: colors, size: CGSize(width: 384, height: 504))
            await Task.yield()
        }
    }
}
