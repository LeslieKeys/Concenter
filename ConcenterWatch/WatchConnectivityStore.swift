import Foundation
import Observation
import WatchConnectivity
import WatchKit

// MARK: - Wire Models (matching iPhone WatchSyncService)

struct WatchMedicationItem: Codable, Identifiable, Equatable, Sendable {
    var id: Int { scheduleID }
    let scheduleID: Int
    let drugName: String
    let dosage: String
    let specification: String
    let reminderTime: String
    let icon: String
    let isTaken: Bool
    let takenAt: Date?
    let latestLogID: UUID?
}

struct WatchTodaySnapshot: Codable, Equatable, Sendable {
    let dateKey: String
    let generatedAt: Date
    let items: [WatchMedicationItem]
}

struct WatchCheckInAction: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case take
        case cancel
    }

    let actionID: UUID
    let scheduleID: Int
    let kind: Kind
    let timestamp: Date
    let dateKey: String
}

// MARK: - WatchConnectivity Store

@MainActor
@Observable
final class WatchConnectivityStore: NSObject {
    static let shared = WatchConnectivityStore()

    private static let cacheKey = "concenter.watch.todaySnapshot.v1"

    var snapshot: WatchTodaySnapshot?
    var isSyncing = false
    var isPhoneReachable = false
    var sessionStateText = "未启动"
    var lastSyncedAt: Date?
    var statusNotice: String?
    var lastErrorText: String?

    var appVersionShort: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.2.0"
    }

    var appBuildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
    }

    var appVersionDisplay: String {
        "v\(appVersionShort) (Build \(appBuildNumber))"
    }

    var todayDateKey: String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    var todayItems: [WatchMedicationItem] {
        guard let snapshot, snapshot.dateKey == todayDateKey else { return [] }
        return snapshot.items
    }

    var isSnapshotStaleDate: Bool {
        guard let snapshot else { return false }
        return snapshot.dateKey != todayDateKey
    }

    private override init() {
        super.init()
        loadCachedSnapshot()
    }

    func activate() {
        guard WCSession.isSupported() else {
            sessionStateText = "不支持"
            return
        }
        let session = WCSession.default
        if session.delegate !== self {
            session.delegate = self
        }
        updateSessionDiagnostics(session)
        if session.activationState != .activated {
            session.activate()
        } else {
            if let data = session.receivedApplicationContext["snapshot"] as? Data {
                applySnapshotData(data)
            }
            requestSyncFromPhone()
        }
    }

    func requestSyncFromPhone() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        updateSessionDiagnostics(session)
        guard session.activationState == .activated else {
            session.activate()
            return
        }

        if let contextData = session.receivedApplicationContext["snapshot"] as? Data {
            applySnapshotData(contextData)
        }

        guard session.isReachable else {
            // Queue a background sync request so iPhone pushes back as soon as it wakes
            session.transferUserInfo([
                "type": "requestSync",
                "requestedAt": Date.now.timeIntervalSince1970
            ])
            statusNotice = "已发送同步请求，等待 iPhone 响应"
            return
        }

        isSyncing = true
        statusNotice = nil
        lastErrorText = nil
        session.sendMessage(["type": "requestSync"]) { [weak self] reply in
            Task { @MainActor in
                guard let self else { return }
                self.isSyncing = false
                if let data = reply["payload"] as? Data {
                    self.applySnapshotData(data)
                } else if let err = reply["error"] as? String {
                    self.lastErrorText = err
                }
            }
        } errorHandler: { [weak self] error in
            session.transferUserInfo([
                "type": "requestSync",
                "requestedAt": Date.now.timeIntervalSince1970
            ])
            Task { @MainActor in
                self?.isSyncing = false
                self?.lastErrorText = error.localizedDescription
                self?.statusNotice = "正在后台等待 iPhone 同步"
            }
        }
    }

    func toggleCheckIn(for item: WatchMedicationItem) {
        let kind: WatchCheckInAction.Kind = item.isTaken ? .cancel : .take
        let now = Date.now
        let action = WatchCheckInAction(
            actionID: UUID(),
            scheduleID: item.scheduleID,
            kind: kind,
            timestamp: now,
            dateKey: todayDateKey
        )

        // Optimistically update local watch UI immediately
        if let current = snapshot {
            let updatedItems = current.items.map { existing -> WatchMedicationItem in
                guard existing.scheduleID == item.scheduleID else { return existing }
                return WatchMedicationItem(
                    scheduleID: existing.scheduleID,
                    drugName: existing.drugName,
                    dosage: existing.dosage,
                    specification: existing.specification,
                    reminderTime: existing.reminderTime,
                    icon: existing.icon,
                    isTaken: kind == .take,
                    takenAt: kind == .take ? now : nil,
                    latestLogID: kind == .take ? action.actionID : nil
                )
            }
            let optimistic = WatchTodaySnapshot(
                dateKey: current.dateKey,
                generatedAt: now,
                items: updatedItems
            )
            snapshot = optimistic
            saveCachedSnapshot(optimistic)
        }

        WKInterfaceDevice.current().play(kind == .take ? .success : .click)

        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(action) else { return }
        let message: [String: Any] = ["type": "checkInAction", "payload": data]

        if session.isReachable {
            session.sendMessage(message) { [weak self] reply in
                Task { @MainActor in
                    if let updatedData = reply["payload"] as? Data {
                        self?.applySnapshotData(updatedData)
                    }
                }
            } errorHandler: { [weak self] _ in
                session.transferUserInfo(message)
                Task { @MainActor in
                    self?.statusNotice = "已离线记录，连接 iPhone 后自动同步"
                }
            }
        } else {
            session.transferUserInfo(message)
            statusNotice = "已离线记录，连接 iPhone 后自动同步"
        }
    }

    private func updateSessionDiagnostics(_ session: WCSession) {
        isPhoneReachable = session.isReachable
        switch session.activationState {
        case .activated: sessionStateText = "已激活"
        case .inactive: sessionStateText = "未激活"
        case .notActivated: sessionStateText = "等待激活"
        @unknown default: sessionStateText = "未知"
        }
    }

    private func applySnapshotData(_ data: Data) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let decoded = try? decoder.decode(WatchTodaySnapshot.self, from: data) else { return }
        snapshot = decoded
        lastSyncedAt = decoded.generatedAt
        statusNotice = nil
        lastErrorText = nil
        saveCachedSnapshot(decoded)
    }

    private func loadCachedSnapshot() {
        guard let data = UserDefaults.standard.data(forKey: Self.cacheKey) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let decoded = try? decoder.decode(WatchTodaySnapshot.self, from: data) {
            snapshot = decoded
            lastSyncedAt = decoded.generatedAt
        }
    }

    private func saveCachedSnapshot(_ value: WatchTodaySnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(value) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }
}

extension WatchConnectivityStore: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let contextData = session.receivedApplicationContext["snapshot"] as? Data
        let errText = error?.localizedDescription
        Task { @MainActor in
            self.updateSessionDiagnostics(session)
            if let errText { self.lastErrorText = errText }
            guard activationState == .activated else { return }
            if let contextData {
                self.applySnapshotData(contextData)
            }
            self.requestSyncFromPhone()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.updateSessionDiagnostics(session)
            if reachable {
                self.requestSyncFromPhone()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let data = applicationContext["snapshot"] as? Data else { return }
        Task { @MainActor in
            self.applySnapshotData(data)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard (message["type"] as? String) == "snapshot",
              let data = message["payload"] as? Data else { return }
        Task { @MainActor in
            self.applySnapshotData(data)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard (userInfo["type"] as? String) == "snapshot",
              let data = userInfo["payload"] as? Data else { return }
        Task { @MainActor in
            self.applySnapshotData(data)
        }
    }
}
