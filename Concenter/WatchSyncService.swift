import Foundation
import SwiftData
#if os(iOS)
import WatchConnectivity
#endif

// MARK: - Shared Watch Connectivity Wire Models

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

// MARK: - iPhone WatchConnectivity Manager

@MainActor
final class WatchSyncManager: NSObject {
    static let shared = WatchSyncManager()

    private var container: ModelContainer?
    private static let processedActionsKey = "concenter.watch.processedActionIDs.v1"
    private var processedActionIDs: [String] = []

    private override init() {
        super.init()
        processedActionIDs = UserDefaults.standard.stringArray(forKey: Self.processedActionsKey) ?? []
    }

    private func markActionProcessed(_ id: UUID) -> Bool {
        let key = id.uuidString
        guard !processedActionIDs.contains(key) else { return false }
        processedActionIDs.append(key)
        if processedActionIDs.count > 200 {
            processedActionIDs.removeFirst(processedActionIDs.count - 200)
        }
        UserDefaults.standard.set(processedActionIDs, forKey: Self.processedActionsKey)
        return true
    }

    func attach(container: ModelContainer) {
        self.container = container
        #if os(iOS)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        if session.delegate !== self {
            session.delegate = self
        }
        if session.activationState != .activated {
            session.activate()
        } else {
            pushTodaySnapshot(context: container.mainContext, forceTransferUserInfo: true)
        }
        #endif
    }

    func pushTodaySnapshot(context: ModelContext, forceTransferUserInfo: Bool = false) {
        #if os(iOS)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard session.isPaired, session.isWatchAppInstalled else { return }
        guard let data = encodedSnapshot(context: context) else { return }

        // Always update ApplicationContext (works even if isWatchAppInstalled reports false under sideloading)
        try? session.updateApplicationContext([
            "snapshot": data,
            "updatedAt": Date.now.timeIntervalSince1970
        ])

        // Real-time push when watch is currently reachable
        if session.isReachable {
            session.sendMessage(
                ["type": "snapshot", "payload": data],
                replyHandler: nil,
                errorHandler: { _ in
                    session.transferUserInfo(["type": "snapshot", "payload": data])
                }
            )
        } else if forceTransferUserInfo {
            // Guaranteed queued delivery when watch wakes up
            session.transferUserInfo(["type": "snapshot", "payload": data])
        }
        #endif
    }

    func encodedSnapshot(context: ModelContext, for date: Date = .now) -> Data? {
        let snapshot = buildSnapshot(context: context, for: date)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        return try? encoder.encode(snapshot)
    }

    func buildSnapshot(context: ModelContext, for date: Date = .now) -> WatchTodaySnapshot {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: dayStart)
        let normalizedWeekday = weekday == 1 ? 7 : weekday - 1
        let dateKey = ISO8601DateFormatter.concenterDate.string(from: dayStart)

        let schedules = ((try? context.fetch(FetchDescriptor<LocalSchedule>())) ?? [])
            .filter {
                $0.deletedAt == nil &&
                !$0.isArchived &&
                ($0.weekdaySet.isEmpty || $0.weekdaySet.contains(normalizedWeekday)) &&
                ($0.startDate == nil || $0.startDate! <= dateKey) &&
                ($0.endDate == nil || $0.endDate! >= dateKey)
            }
            .sorted { $0.reminderTime < $1.reminderTime }

        let logs = ((try? context.fetch(FetchDescriptor<LocalIntakeLog>())) ?? [])
            .filter { $0.isTaken && calendar.isDate($0.date, inSameDayAs: dayStart) }

        let items = schedules.map { schedule -> WatchMedicationItem in
            let latest = logs
                .filter { $0.scheduleID == schedule.id }
                .sorted { $0.date > $1.date }
                .first
            return WatchMedicationItem(
                scheduleID: schedule.id,
                drugName: schedule.drugName,
                dosage: schedule.dosage,
                specification: schedule.specification,
                reminderTime: schedule.reminderTime,
                icon: schedule.icon,
                isTaken: latest != nil,
                takenAt: latest?.date,
                latestLogID: latest?.id
            )
        }

        return WatchTodaySnapshot(dateKey: dateKey, generatedAt: .now, items: items)
    }

    func applyWatchAction(_ action: WatchCheckInAction) -> Data? {
        guard let container else { return nil }
        let context = container.mainContext

        guard markActionProcessed(action.actionID) else {
            return encodedSnapshot(context: context)
        }

        let calendar = Calendar.current
        let targetDate = LocalSchedule.localDate(action.dateKey) ?? calendar.startOfDay(for: action.timestamp)
        let schedules = (try? context.fetch(FetchDescriptor<LocalSchedule>())) ?? []
        guard let schedule = schedules.first(where: { $0.id == action.scheduleID && $0.deletedAt == nil }) else {
            return encodedSnapshot(context: context)
        }

        let allLogs = (try? context.fetch(FetchDescriptor<LocalIntakeLog>())) ?? []
        // Also enforce database-level idempotency by LocalIntakeLog.id
        if allLogs.contains(where: { $0.id == action.actionID }) {
            return encodedSnapshot(context: context)
        }
        let dayLogs = allLogs.filter {
            $0.isTaken &&
            $0.scheduleID == schedule.id &&
            calendar.isDate($0.date, inSameDayAs: targetDate)
        }

        switch action.kind {
        case .take:
            if dayLogs.isEmpty {
                let effectiveTime = min(action.timestamp, .now)
                let log = LocalIntakeLog(
                    id: action.actionID,
                    scheduleID: schedule.id,
                    actualTime: ISO8601DateFormatter().string(from: effectiveTime),
                    status: LocalIntakeLog.statusTaken,
                    updatedAt: .now
                )
                log.capture(schedule)
                log.stockDeducted = StockTracker.deductStock(forDrugID: schedule.drugID, dosage: schedule.dosage, context: context)
                context.insert(log)
                try? context.save()
            }
        case .cancel:
            if let latest = dayLogs.sorted(by: { $0.date > $1.date }).first {
                latest.status = LocalIntakeLog.statusCancelled
                latest.updatedAt = .now
                StockTracker.restoreStock(
                    forDrugID: latest.drugID ?? schedule.drugID,
                    recordedDeduction: latest.stockDeducted,
                    fallbackDosage: latest.dosage ?? schedule.dosage,
                    context: context
                )
                latest.stockDeducted = 0
                try? context.save()
            }
        }

        Task {
            await MedicationLiveActivityManager.syncUpcoming(context: context)
        }

        let updatedData = encodedSnapshot(context: context)
        #if os(iOS)
        if let updatedData,
           WCSession.isSupported(),
           WCSession.default.activationState == .activated,
           WCSession.default.isPaired,
           WCSession.default.isWatchAppInstalled {
            try? WCSession.default.updateApplicationContext([
                "snapshot": updatedData,
                "updatedAt": Date.now.timeIntervalSince1970
            ])
        }
        #endif
        return updatedData
    }
}

#if os(iOS)
extension WatchSyncManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            if let context = self.container?.mainContext {
                self.pushTodaySnapshot(context: context, forceTransferUserInfo: true)
            }
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        Task { @MainActor in
            if let context = self.container?.mainContext {
                self.pushTodaySnapshot(context: context, forceTransferUserInfo: true)
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in
            if let context = self.container?.mainContext {
                self.pushTodaySnapshot(context: context)
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        let type = message["type"] as? String
        let actionData = message["payload"] as? Data
        Task { @MainActor in
            guard let context = self.container?.mainContext else { return }
            if type == "requestSync" {
                self.pushTodaySnapshot(context: context, forceTransferUserInfo: true)
            } else if type == "checkInAction", let actionData {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                if let action = try? decoder.decode(WatchCheckInAction.self, from: actionData) {
                    _ = self.applyWatchAction(action)
                }
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let type = message["type"] as? String
        let actionData = message["payload"] as? Data
        Task { @MainActor in
            guard let context = self.container?.mainContext else {
                replyHandler(["error": "store_unavailable"])
                return
            }
            if type == "requestSync" {
                if let data = self.encodedSnapshot(context: context) {
                    try? session.updateApplicationContext([
                        "snapshot": data,
                        "updatedAt": Date.now.timeIntervalSince1970
                    ])
                    replyHandler(["payload": data])
                } else {
                    replyHandler(["error": "encode_failed"])
                }
                return
            }
            if type == "checkInAction", let actionData {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                if let action = try? decoder.decode(WatchCheckInAction.self, from: actionData),
                   let updated = self.applyWatchAction(action) {
                    replyHandler(["payload": updated])
                    return
                }
            }
            replyHandler(["error": "invalid_message"])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let type = userInfo["type"] as? String
        let actionData = userInfo["payload"] as? Data
        Task { @MainActor in
            guard let context = self.container?.mainContext else { return }
            if type == "requestSync" {
                self.pushTodaySnapshot(context: context, forceTransferUserInfo: true)
            } else if type == "checkInAction", let actionData {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                if let action = try? decoder.decode(WatchCheckInAction.self, from: actionData) {
                    _ = self.applyWatchAction(action)
                }
            }
        }
    }
}
#endif
