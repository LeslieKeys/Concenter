import SwiftUI
import SwiftData

@main struct MyApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var container: ModelContainer?
    @State private var startupError: String?
    @State private var showingResetConfirmation = false
    @State private var syncCoordinator = WebDAVSyncCoordinator()

    init() {
        switch Self.makeContainer() {
        case .success(let store):
            _container = State(initialValue: store)
            _startupError = State(initialValue: nil)
        case .failure(let error):
            _container = State(initialValue: nil)
            _startupError = State(initialValue: error.localizedDescription)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                ContentView()
                    .modelContainer(container)
                    .environment(syncCoordinator)
                    .task(id: ObjectIdentifier(container)) {
                        ReminderNotificationDelegate.shared.attach(container: container)
                        WatchSyncManager.shared.attach(container: container)
                        syncCoordinator.attach(container: container)
                        try? await ReminderService.refresh(context: container.mainContext)
                        await MedicationLiveActivityManager.syncUpcoming(context: container.mainContext)
                        await syncCoordinator.syncIfNeeded(context: container.mainContext)
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        if newPhase == .active {
                            WatchSyncManager.shared.pushTodaySnapshot(context: container.mainContext, forceTransferUserInfo: true)
                        }
                    }
            } else {
                VStack(spacing: 16) {
                    ContentUnavailableView("无法打开本机数据", systemImage: "externaldrive.badge.exclamationmark",
                        description: Text("Concenter 无法载入本机数据库。数据未被自动删除。错误：\(startupError ?? "未知错误")"))
                    Button("重试打开数据库") { openStore() }.buttonStyle(.bordered)
                    Button("清除本机数据并重新开始", role: .destructive) { showingResetConfirmation = true }
                        .confirmationDialog("确定清除本机数据？", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
                            Button("清除并重新开始", role: .destructive) { resetStore() }
                        } message: { Text("此操作会删除本机药品、提醒、打卡和病例记录，且无法撤销。WebDAV 数据不受影响。") }
                }
            }
        }
        #if os(iOS) || os(visionOS)
        .backgroundTask(.appRefresh(WebDAVSyncCoordinator.backgroundTaskIdentifier)) {
            await syncCoordinator.handleBackgroundRefresh(container: container)
        }
        #endif
    }

    private static func makeContainer() -> Result<ModelContainer, Error> {
        let schema = Schema([LocalDrug.self, LocalSchedule.self, LocalIntakeLog.self, LocalPreferences.self, LocalCaseRecord.self, LocalTraceRecord.self])
        let configuration = ModelConfiguration("ConcenterLocal", schema: schema)
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            let store = try ModelContainer(for: schema, configurations: [configuration])
            let context = ModelContext(store)
            let preferences = try context.fetch(FetchDescriptor<LocalPreferences>())
            var didMigrate = false
            for item in preferences {
                if !item.webDAVPassword.isEmpty {
                    item.webDAVPassword = ""
                    didMigrate = true
                }
                if item.notificationsUpdatedAt == nil {
                    item.notificationsUpdatedAt = item.updatedAt
                    didMigrate = true
                }
            }
            // Migrate legacy absolute PDF paths to container-independent filenames so updates never lose PDFs.
            let drugs = try context.fetch(FetchDescriptor<LocalDrug>())
            for drug in drugs {
                guard let stored = drug.instructionPDFURL, stored.contains("/") else { continue }
                if let normalized = InstructionPDFStore.normalizedStoredValue(stored) {
                    drug.instructionPDFURL = normalized
                    didMigrate = true
                }
            }
            if didMigrate { try context.save() }
            return .success(store)
        } catch {
            return .failure(error)
        }
    }

    private func openStore() {
        switch Self.makeContainer() {
        case .success(let store):
            container = store
            startupError = nil
        case .failure(let error):
            startupError = error.localizedDescription
        }
    }

    private func resetStore() {
        let storeURL = container?.configurations.first?.url
            ?? URL.applicationSupportDirectory.appending(path: "ConcenterLocal.store")
        syncCoordinator.detach()
        container = nil
        for suffix in ["", "-wal", "-shm"] {
            let url = URL(fileURLWithPath: storeURL.path + suffix)
            do { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } }
            catch { startupError = "无法清除本机数据库：\(error.localizedDescription)"; return }
        }
        let pdfDirectory = InstructionPDFStore.directory
        if FileManager.default.fileExists(atPath: pdfDirectory.path) {
            try? FileManager.default.removeItem(at: pdfDirectory)
        }
        Task {
            await ReminderService.clearAllScheduledNotifications()
        }
        openStore()
    }
}
