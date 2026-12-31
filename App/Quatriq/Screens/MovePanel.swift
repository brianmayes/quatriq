// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

/// The controls while moving things: which way up, how big, how many.
struct MoveControls: View {
    @Environment(AppModel.self) private var app
    enum Page: String, CaseIterable, Identifiable { case turn = "Turn", size = "Size", copies = "Copies"; var id: String { rawValue } }
    @State private var page = Page(rawValue: UserDefaults.standard.string(forKey: "page") ?? "") ?? .turn
    @State private var typing = false
    var body: some View {
        if let m = app.mover {
            VStack(alignment: .leading, spacing: 14) {
                if m.things.count > 1 { ThingRow(mover: m) }
                Picker("What to change", selection: $page) { ForEach(Page.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).controlSize(.large)
                // Three to a row, so the words can only grow so far before they'd be cut off.
                Group {
                    switch page {
                    case .turn: TurnPage()
                    case .size: SizePage(mover: m)
                    case .copies: CopiesPage(mover: m)
                    }
                }
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
                Text(hint(m)).font(.footnote).foregroundStyle(app.moveNote == nil ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                if typing {
                    Button("Set") { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }.buttonStyle(BigButton())
                } else {
                    Button("Done") { app.finishMoving() }.buttonStyle(BigButton()).disabled(app.isThinking)
                }
            }
            .onChange(of: page) { app.isLaying = false }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in typing = true }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in typing = false }
            .onChange(of: app.moveNote) { _, n in if let n { AccessibilityNotification.Announcement(n).post() } }
        }
    }
    private func hint(_ m: Mover) -> String {
        if app.isThinking { return "Looking for the best way up" }
        if let n = app.moveNote { return n }
        if app.isLaying { return "Tap the side it should stand on." }
        switch page {
        case .turn:
            guard let i = app.thing, let model = app.model else { return "Turns each one where it stands." }
            let s = m.things[i].size, c = m.contact(i, in: model) / 100
            return "\(length(s.x)) × \(length(s.y)) × \(length(s.z)) mm, with \(c < 0.05 ? "almost nothing" : c < 10 ? String(format: "%.1f cm²", c) : "\(Int(c.rounded())) cm²") on the plate"
        case .size: return app.thing == nil ? "Sizes them all by the same amount." : "Tap a number to type a new one."
        case .copies: return app.thing == nil ? "Tap one on the plate to copy it." : "They all print together, layer by layer."
        }
    }
}
private func length(_ v: Float) -> String { let r = (v * 10).rounded() / 10; return r == r.rounded() ? "\(Int(r))" : String(format: "%.1f", r) }

/// Which thing on the plate the panel is about, when there's more than one.
private struct ThingRow: View {
    @Environment(AppModel.self) private var app
    var mover: Mover
    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(app.picked.map { mover.things[$0].name } ?? "All \(mover.things.count) things").lineLimit(1)
                Text(app.picked == nil ? "Tap one to move only that" : "Tap beside it for all of them").font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SmallButton: ButtonStyle {
    @Environment(\.room) private var room
    var on = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75).padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(on ? room.onButton : Color(uiColor: .label))
            .background(on ? room.button : Color(uiColor: .secondarySystemFill), in: .capsule)
            .opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4).contentShape(.capsule)
    }
}

private struct TurnPage: View {
    @Environment(AppModel.self) private var app
    @State private var axis = 2
    @State private var step = 45.0
    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button("Auto-Rotate") { app.bestWayUp() }.buttonStyle(SmallButton()).accessibilityHint("Finds the way up that needs the least support")
                Button("Lay Flat") { app.isLaying.toggle() }.buttonStyle(SmallButton(on: app.isLaying)).accessibilityAddTraits(app.isLaying ? .isSelected : [])
                Button("Flip") { app.move { $0.turn(degrees: 180, around: 0, app.picked) } }.buttonStyle(SmallButton()).accessibilityHint("Turns it upside down")
            }
            HStack(spacing: 8) {
                Picker("Axis", selection: $axis) { ForEach(0..<3) { Text(["X", "Y", "Z"][$0]).tag($0).accessibilityLabel(["X, left to right", "Y, front to back", "Z, straight up"][$0]) } }
                    .pickerStyle(.segmented).controlSize(.large)
                Menu {
                    Button("Left to Right") { mirror(0) }
                    Button("Front to Back") { mirror(1) }
                    Button("Top to Bottom") { mirror(2) }
                } label: { Text("Mirror") }.buttonStyle(SmallButton()).frame(width: 92)
            }
            HStack(spacing: 8) {
                Button { turn(1) } label: { Image(systemName: "rotate.left") }.buttonStyle(SmallButton()).accessibilityLabel("Turn left")
                NumberBox(label: "Angle", value: step, unit: "°", range: 0.1...360) { step = $0 }
                Button { turn(-1) } label: { Image(systemName: "rotate.right") }.buttonStyle(SmallButton()).accessibilityLabel("Turn right")
            }
        }
        .disabled(app.isThinking)
    }
    private func mirror(_ a: Int) { app.isLaying = false; app.move { $0.mirror(a, app.picked) } }
    private func turn(_ way: Double) { app.isLaying = false; app.move { $0.turn(degrees: step * way, around: axis, app.picked) } }
}

private struct SizePage: View {
    @Environment(AppModel.self) private var app
    @AppStorage("keepShape") private var keepShape = true
    var mover: Mover
    var body: some View {
        VStack(spacing: 10) {
            if let i = app.thing {
                let s = mover.things[i].size
                HStack(spacing: 8) {
                    ForEach(0..<3, id: \.self) { a in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(["Width, mm", "Depth, mm", "Height, mm"][a]).font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
                            NumberBox(label: ["Width", "Depth", "Height"][a], value: Double(s[a]), unit: "", range: 0.1...2000) { v in app.move { $0.size(a, to: v, alone: !keepShape, i) } }
                        }
                    }
                }
                Toggle("Keep its shape", isOn: $keepShape).switchTint().frame(minHeight: 44)
            }
            HStack(spacing: 8) {
                Button { step(-10) } label: { Image(systemName: "minus") }.buttonStyle(SmallButton()).accessibilityLabel("Smaller")
                NumberBox(label: "Percent", value: percent, unit: "%", range: 1...10000) { v in app.move { $0.scale(to: v, app.picked) } }
                Button { step(10) } label: { Image(systemName: "plus") }.buttonStyle(SmallButton()).accessibilityLabel("Bigger")
            }
        }
    }
    private var percent: Double { mover.things[app.thing ?? 0].percent }
    /// To the next ten percent, whatever it's at now.
    private func step(_ by: Double) {
        let p = percent, next = by > 0 ? (p / 10 + 0.001).rounded(.down) * 10 + 10 : (p / 10 - 0.001).rounded(.up) * 10 - 10
        app.move { $0.scale(to: max(5, next), app.picked) }
    }
}

private struct CopiesPage: View {
    @Environment(AppModel.self) private var app
    var mover: Mover
    @State private var room: Int?
    var body: some View {
        VStack(spacing: 10) {
            if let i = app.thing {
                let n = mover.count(i)
                HStack(spacing: 8) {
                    Button { app.move { $0.setCount(n - 1, i) } } label: { Image(systemName: "minus") }.buttonStyle(SmallButton()).disabled(n <= 1).accessibilityLabel("One fewer")
                    NumberBox(label: "How many", value: Double(n), unit: "", range: 1...100, whole: true) { v in set(Int(v), i) }
                    Button { app.move { $0.setCount(n + 1, i) } } label: { Image(systemName: "plus") }.buttonStyle(SmallButton()).disabled(n >= room ?? 100).accessibilityLabel("One more")
                }
                Button(room.map { "Fill the Plate (\($0))" } ?? "Fill the Plate") { if let r = room { app.move { $0.setCount(r, i) } } }
                    .buttonStyle(SmallButton()).disabled(room == nil || room! <= n)
            }
            if mover.total > 1 || app.thing != nil {
                HStack {
                    Text("Space between")
                    Spacer()
                    NumberBox(label: "Space between", value: Double(mover.gap), unit: "mm", range: 1...50) { v in app.move(or: "They don't all fit that far apart.") { $0.setGap(Float(v)) } }.frame(width: 112)
                }
                .frame(minHeight: 44)
            }
        }
        .task(id: key) {
            guard let i = app.thing else { return }
            let m = mover
            let r = await Task.detached(priority: .userInitiated) { m.room(for: i) }.value
            if !Task.isCancelled { room = r }
        }
    }
    private var key: String { "\(app.thing ?? -1) \(mover.gap) " + mover.things.map { "\($0.size) \($0.spots.count)" }.joined() }
    private func set(_ n: Int, _ i: Int) { app.move(or: "The plate holds \(mover.room(for: i)).") { $0.setCount(n, i) } }
}

/// A number you can tap and type over. It counts once the keyboard goes away.
struct NumberBox: View {
    var label: String, value: Double, unit: String, range: ClosedRange<Double>, whole = false
    var set: (Double) -> Void
    @State private var text = ""
    @FocusState private var typing: Bool
    private var shown: String { let r = (value * 10).rounded() / 10; return r == r.rounded() ? "\(Int(r))" : r.formatted(.number.precision(.fractionLength(1)).grouping(.never)) }
    var body: some View {
        HStack(spacing: 2) {
            TextField(label, text: $text).keyboardType(whole ? .numberPad : .decimalPad).multilineTextAlignment(unit.isEmpty ? .center : .trailing).focused($typing)
                .accessibilityLabel(label)
            if !unit.isEmpty { Text(unit).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).accessibilityHidden(true) }
        }
        .font(.body).monospacedDigit().lineLimit(1).padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 44)
        .overlay { Capsule().strokeBorder(.primary.opacity(typing ? 1 : 0.28), lineWidth: typing ? 2 : 1) }
        .contentShape(.capsule).onTapGesture { typing = true }
        .onAppear { text = shown }
        .onChange(of: shown) { _, new in if !typing { text = new } }
        .onChange(of: typing) { _, now in
            if now { DispatchQueue.main.async { UIApplication.shared.sendAction(#selector(UIResponder.selectAll(_:)), to: nil, from: nil, for: nil) }; return }
            // Back to the old number first. If the new one is taken, it comes in through `value`.
            let typed = text, old = shown
            text = old
            if let v = Self.read(typed), typed != old { set(min(range.upperBound, max(range.lowerBound, whole ? v.rounded() : v))) }
        }
    }
    private static func read(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".")).flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
}
