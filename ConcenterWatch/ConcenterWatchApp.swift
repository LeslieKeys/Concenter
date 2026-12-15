import SwiftUI

@main
struct ConcenterWatchApp: App {
    @State private var store = WatchConnectivityStore.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environment(store)
                .onAppear {
                    store.activate()
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        store.requestSyncFromPhone()
                    }
                }
        }
    }
}
