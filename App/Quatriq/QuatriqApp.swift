// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI
import QuatriqCore

@main struct QuatriqApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @AppStorage("theme") private var theme = Theme.studio
    @AppStorage("appearance") private var appearance = Appearance.automatic
    @AppStorage("themeSpool") private var themeSpool = -1
    private var room: Room { Room(theme: theme, dark: scheme == .dark, spool: app.dress(themeSpool)) }
    var body: some View {
        @Bindable var app = app
        NavigationStack(path: $app.path) {
            PlateScreen()
                .navigationDestination(for: AppModel.Screen.self) { s in
                    switch s {
                    case .layers: LayersScreen()
                    case .beforePrint: BeforePrintScreen()
                    case .printing: PrintingScreen()
                    }
                }
        }
        .alert("That didn't work", isPresented: $app.hasProblem, presenting: app.problem) { _ in Button("OK") {} } message: { Text($0) }
        .environment(\.room, room)
        .tint(theme == .studio ? .primary : room.button)
        .onChange(of: [theme.rawValue, appearance.rawValue], initial: true) { Appearance.apply(theme.isAlwaysDark ? .dark : appearance) }
        .task(id: phase) { if phase == .active { await app.watchPrinter() } }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: String { rawValue }
    /// On the window rather than in SwiftUI, where a sheet that's open wouldn't always follow back to automatic.
    @MainActor static func apply(_ a: Appearance) {
        for s in UIApplication.shared.connectedScenes { for w in (s as? UIWindowScene)?.windows ?? [] { w.overrideUserInterfaceStyle = a == .light ? .light : a == .dark ? .dark : .unspecified } }
    }
}
