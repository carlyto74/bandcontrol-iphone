import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Point d'entrée de l'application SwiftUI (iPhone / macOS).
@main
struct BandControlApp: App {
    @StateObject private var store = BandControlStore()

    init() {
        #if os(macOS)
        // Indispensable quand on lance l'exécutable via `swift run` (hors bundle .app)
        // pour que macOS donne le focus clavier aux TextField et affiche la fenêtre au premier plan.
        NSApplication.shared.setActivationPolicy(.regular)
        DispatchQueue.main.async {
            NSApplication.shared.activate(ignoringOtherApps: true)
            NSApplication.shared.windows.first?.makeKeyAndOrderFront(nil)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView(store: store)
                .onAppear {
                    store.autoConnectIfPaired()
                }
                .onOpenURL { url in
                    store.handleIncomingURL(url)
                }
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 680)
                #endif
        }
    }
}
