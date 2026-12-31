// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

/// Where a page of settings reads and writes: the print, or the filament in one toolhead.
struct SettingsTarget {
    var value: @MainActor (OrcaSetting) -> String, set: @MainActor (OrcaSetting, String?) -> Void
    @MainActor func isChanged(_ s: OrcaSetting) -> Bool { !s.same(value(s), s.value) }
    @MainActor static func print(_ app: AppModel) -> SettingsTarget {
        .init(value: { app.settings.value($0.key) ?? $0.value }, set: { app.settings.set($0.key, $1, standard: $0.value) })
    }
    @MainActor static func filament(_ preset: String, _ app: AppModel) -> SettingsTarget {
        .init(value: { app.filamentChanges[preset]?[$0.key] ?? $0.value }, set: { s, v in
            var all = app.filamentChanges[preset] ?? [:]
            all[s.key] = v == nil || s.same(v!, s.value) ? nil : v
            app.filamentChanges[preset] = all.isEmpty ? nil : all
        })
    }
}

/// Everything Orca lets you set for the print, on Orca's own pages, and a way into the same for each filament.
struct AdvancedSettings: View {
    @Environment(AppModel.self) private var app
    @State private var pages: [SettingsPage] = []
    @State private var find = ""
    @State private var naming = false
    @State private var name = ""
    var body: some View {
        let target = SettingsTarget.print(app)
        RoomForm {
            FindField(prompt: "Find a print setting", text: $find)
            if !find.isEmpty { FoundSettings(pages: pages, find: find, target: target) } else {
                Section { QualityPicker().padding(.vertical, 6) }
                PageLinks(title: "Print", pages: pages, target: target)
                Section("Filament") {
                    ForEach(0..<4, id: \.self) { t in
                        if let c = app.spoolColor(t) {
                            NavigationLink { FilamentSettings(head: t) } label: {
                                HStack(spacing: 14) {
                                    Spool(number: t + 1, color: c, size: 34)
                                    Text("\(c.plainName) \(app.spoolMaterial(t))")
                                    Spacer()
                                    ChangeCount(n: app.filamentPreset(t).flatMap { app.filamentChanges[$0]?.count } ?? 0)
                                }
                            }
                        }
                    }
                }
                Section("Saved settings") {
                    ForEach(app.savedSettings.keys.sorted(), id: \.self) { n in
                        Button { app.settings = app.savedSettings[n]! } label: {
                            HStack { Text(n); Spacer(); if app.savedSettings[n] == app.settings { Image(systemName: "checkmark").accessibilityLabel("In use") } }.contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .swipeActions { Button("Delete", role: .destructive) { app.savedSettings[n] = nil } }
                    }
                    Button("Save These Settings") { name = ""; naming = true }
                }
                Section { Button("Back to Snapmaker's Defaults") { app.settings = SliceSettings() }.disabled(app.settings == SliceSettings()) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .task(id: app.settings.quality) { pages = await OrcaEngine.pages(filament: false, preset: app.settings.quality.preset) }
        .alert("Save these settings", isPresented: $naming) {
            TextField("Name", text: $name)
            Button("Save") { let n = name.trimmingCharacters(in: .whitespaces); if !n.isEmpty { app.savedSettings[n] = app.settings } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Saving under a name you've used replaces it.") }
    }
}

struct FilamentSettings: View {
    @Environment(AppModel.self) private var app
    var head: Int
    @State private var pages: [SettingsPage] = []
    @State private var find = ""
    var body: some View {
        if let preset = app.filamentPreset(head) {
            let target = SettingsTarget.filament(preset, app)
            RoomForm {
                FindField(prompt: "Find a filament setting", text: $find)
                if !find.isEmpty { FoundSettings(pages: pages, find: find, target: target) } else {
                    PageLinks(title: nil, pages: pages, target: target)
                    Section { Button("Back to Snapmaker's Defaults") { app.filamentChanges[preset] = nil }.disabled(app.filamentChanges[preset] == nil) } footer: {
                        Text("Changes stay with this filament, in any toolhead: \(preset.components(separatedBy: " @").first ?? preset).")
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .task(id: preset) { pages = await OrcaEngine.pages(filament: true, preset: preset) }
            .navigationTitle("\(app.spoolColor(head)?.plainName ?? "") \(app.spoolMaterial(head))").navigationBarTitleDisplayMode(.inline)
        } else {
            ContentUnavailableView("No profile for \(app.spoolMaterial(head))", systemImage: "questionmark.circle", description: Text("Orca doesn't have U1 settings for this material."))
        }
    }
}

private struct FindField: View {
    var prompt: String
    @Binding var text: String
    var body: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField(prompt, text: $text).autocorrectionDisabled().textInputAutocapitalization(.never).submitLabel(.search).frame(minHeight: 44)
                if !text.isEmpty { Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(.secondary).buttonStyle(.plain).frame(width: 44, height: 44).contentShape(.rect) }
            }
            .listRowInsets(EdgeInsets(top: 2, leading: 18, bottom: 2, trailing: 8))
        }
    }
}

private struct ChangeCount: View {
    var n: Int
    var body: some View { if n > 0 { Text("\(n) changed").font(.subheadline).foregroundStyle(.secondary).monospacedDigit() } }
}

/// What's been changed, then Orca's pages.
private struct PageLinks: View {
    var title: String?, pages: [SettingsPage], target: SettingsTarget
    var body: some View {
        let changed = pages.flatMap(\.all).filter { target.isChanged($0) }
        if !changed.isEmpty {
            Section { NavigationLink { SettingsList(title: "Changed", groups: pages.picked { target.isChanged($0) }, target: target) } label: { HStack { Text("Changed from Snapmaker's"); Spacer(); Text("\(changed.count)").foregroundStyle(.secondary).monospacedDigit() } } }
        }
        Section {
            if pages.isEmpty { HStack(spacing: 14) { ProgressView(); Text("Reading Orca's settings") } }
            ForEach(pages) { p in
                NavigationLink { SettingsList(title: p.name, groups: p.groups, target: target) } label: { HStack { Text(p.name); Spacer(); ChangeCount(n: p.all.filter { target.isChanged($0) }.count) } }
            }
        } header: { if let t = title { Text(t) } }
    }
}

private struct FoundSettings: View {
    var pages: [SettingsPage], find: String, target: SettingsTarget
    var body: some View {
        // Groups with a setting named that way come before ones that only mention it.
        let hits = pages.picked { $0.matches(find) }, named = { (g: SettingsPage.Group) in g.name.localizedStandardContains(find) || g.settings.contains { $0.label.localizedStandardContains(find) } }
        ForEach(hits.filter(named) + hits.filter { !named($0) }) { g in Section(g.name) { ForEach(g.settings) { SettingRow(setting: $0, target: target) } } }
        if hits.isEmpty { ContentUnavailableView.search(text: find) }
    }
}

private extension [SettingsPage] {
    /// The settings that pass, with page and group in the title: Orca has an "Outer wall" for width and one for speed.
    @MainActor func picked(_ pass: @MainActor (OrcaSetting) -> Bool) -> [SettingsPage.Group] {
        flatMap { p in p.groups.compactMap { g in let s = g.settings.filter(pass); return s.isEmpty ? nil : .init(name: g.name.isEmpty || g.name == p.name ? p.name : "\(p.name): \(g.name)", settings: s) } }
    }
}

struct SettingsList: View {
    var title: String, groups: [SettingsPage.Group], target: SettingsTarget
    var body: some View {
        RoomForm { ForEach(groups) { g in Section(g.name) { ForEach(g.settings) { SettingRow(setting: $0, target: target) } } } }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
}

/// One setting. Its name opens Orca's explanation; a changed one says what it was and can be put back.
struct SettingRow: View {
    var setting: OrcaSetting, target: SettingsTarget
    @State private var isOpen = false
    @State private var typed = ""
    @State private var wrong: String?
    @FocusState private var typing: Bool

    var body: some View {
        let now = target.value(setting), changed = target.isChanged(setting)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 12) {
                Button { withAnimation(.easeOut(duration: 0.2)) { isOpen.toggle() } } label: {
                    Text(setting.label).fontWeight(changed ? .semibold : .regular).multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(setting.tip.isEmpty).accessibilityHint("Explains this setting")
                control(now)
            }
            if let w = wrong { Label(w, systemImage: "exclamationmark.triangle").font(.footnote) }
            if changed {
                HStack(spacing: 6) {
                    Text("Orca's: \(setting.name(of: setting.value))").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button { target.set(setting, nil); wrong = nil } label: { Text("Put Back").fontWeight(.semibold).underline().frame(minHeight: 44).contentShape(.rect) }.buttonStyle(.plain).accessibilityLabel("Put \(setting.label) back")
                }
                .font(.footnote)
            }
            if isOpen { Text(setting.tip).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8) }
        }
        .listRowInsets(EdgeInsets(top: 5, leading: 20, bottom: 5, trailing: 20))
        .onChange(of: now, initial: true) { if !typing { typed = shown(now) } }
        .onChange(of: typing) { if !typing { commit() } }
    }
    private func shown(_ v: String) -> String { v == "nil" ? "" : setting.type == .percent ? v.replacingOccurrences(of: "%", with: "") : v }

    @ViewBuilder private func control(_ now: String) -> some View {
        switch setting.type {
        case .switch where !setting.optional:
            Toggle(setting.label, isOn: Binding { now == "1" } set: { target.set(setting, $0 ? "1" : "0") }).labelsHidden().switchTint()
        case .switch, .choice:
            Picker(setting.label, selection: Binding { now } set: { target.set(setting, $0) }) {
                if setting.optional || now == "nil" { Text("Printer's own").tag("nil") }
                if setting.type == .switch { Text("On").tag("1"); Text("Off").tag("0") }
                else {
                    ForEach(Array((setting.choices ?? []).enumerated()), id: \.offset) { i, v in Text(setting.names?[i] ?? v).tag(v) }
                    if now != "nil", setting.choices?.contains(now) != true { Text(now).tag(now) }
                }
            }
            .labelsHidden().pickerStyle(.menu).fixedSize(horizontal: false, vertical: true)
        case .text where setting.lines:
            NavigationLink { TextSetting(setting: setting, target: target) } label: { Text(setting.name(of: now)).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing) }.frame(maxWidth: 140)
        default:
            HStack(spacing: 5) {
                TextField(setting.optional ? "Printer's" : "", text: $typed)
                    .multilineTextAlignment(.trailing).focused($typing).submitLabel(.done).monospacedDigit()
                    .keyboardType(setting.type == .text ? .default : .numbersAndPunctuation).autocorrectionDisabled().textInputAutocapitalization(.never)
                    .frame(minWidth: 56, maxWidth: setting.type == .text ? 160 : 84, minHeight: 44).accessibilityLabel(setting.label)
                let u = setting.type == .percent ? "%" : setting.type == .either && typed.hasSuffix("%") ? "" : setting.shortUnit
                if !u.isEmpty { Text(u).foregroundStyle(.secondary).fixedSize() }
            }
        }
    }
    private func commit() {
        let now = target.value(setting)
        guard typed != shown(now) else { wrong = nil; return }
        if typed.trimmingCharacters(in: .whitespaces).isEmpty, setting.type != .text { target.set(setting, setting.optional ? "nil" : nil); typed = shown(target.value(setting)); wrong = nil; return }
        do { let v = try setting.read(typed); target.set(setting, v); typed = shown(v); wrong = nil }
        catch let e as OrcaSetting.Wrong { wrong = e.why; typed = shown(now) } catch { typed = shown(now) }
    }
}

/// G-code and notes get a whole screen.
private struct TextSetting: View {
    var setting: OrcaSetting, target: SettingsTarget
    @State private var text = ""
    var body: some View {
        TextEditor(text: $text).font(.callout.monospaced()).autocorrectionDisabled().textInputAutocapitalization(.never).padding(.horizontal, 12)
            .navigationTitle(setting.label).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Put Back") { text = setting.value }.disabled(text == setting.value) } }
            .onAppear { text = target.value(setting) }
            .onDisappear { target.set(setting, text) }
    }
}
