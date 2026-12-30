// SPDX-License-Identifier: AGPL-3.0-only
import SwiftUI

@main struct QuatriqApp: App {
    @State private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(.primary)
                .onOpenURL { model.open($0) }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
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
        .task(id: phase) { if phase == .active { await app.watchPrinter() } }
    }
}
