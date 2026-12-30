// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

/// Who made it, what it's built on, and where the source is. The license asks for all three.
struct AboutSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let site = "https://printroomhq.com/quatriq/"
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    var body: some View {
        NavigationStack {
            Form {
                Section { LabeledContent("Version", value: version) } footer: {
                    Text("Made by Brian Mayes. An independent app, not made by or connected with Snapmaker. Snapmaker is a trademark of its owner.")
                }
                Section {
                    link("Help", "")
                    link("Privacy", "privacy/")
                }
                Section {
                    link("Source Code", "source/")
                    NavigationLink("License") { TextScreen(title: "License", file: "License") }
                    NavigationLink("What It's Built On") { TextScreen(title: "Built On", file: "Notices") }
                } header: { Text("Open source") } footer: {
                    Text("Quatriq slices with OrcaSlicer's engine and Snapmaker Orca's U1 profiles. It's free software under the GNU Affero General Public License, version 3: you can use it, change it and share it under the same license. It comes with no warranty.")
                }
            }
            .navigationTitle("About").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
    private func link(_ name: String, _ page: String) -> some View {
        Link(destination: URL(string: site + page)!) {
            HStack { Text(name); Spacer(); Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true) }
        }
        .foregroundStyle(.primary)
    }
}

/// A long text from the app's own files.
private struct TextScreen: View {
    let title: String, file: String
    @State private var lines: [String] = []
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) { ForEach(lines.indices, id: \.self) { Text(lines[$0]).font(.footnote) } }
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .task {
            guard let u = Bundle.main.url(forResource: file, withExtension: "txt"), let s = try? String(contentsOf: u, encoding: .utf8) else { return }
            lines = s.components(separatedBy: "\n\n").filter { !$0.isEmpty }
        }
    }
}
