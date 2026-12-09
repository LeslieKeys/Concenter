import Foundation
import UserNotifications
import SwiftData

enum ReminderService {
    static let categoryIdentifier = "MEDICATION_REMINDER"
    static let actionMarkTaken = "MARK_TAKEN"
    static let actionSnooze15 = "SNOOZE_15"

    @MainActor private static var refreshGeneration = 0
    static func calendarWeekday(_ weekday: Int) -> Int { weekday % 7 + 1 }

    static func registerCategories() {
        let markTaken = UNNotificationAction(
            identifier: actionMarkTaken,
            title: "标记已服",
            options: []
        )
        let snooze = UNNotificationAction(
            identifier: actionSnooze15,
            title: "15 分钟后提醒",
            options: []
        )
        let category = UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [markTaken, snooze],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    static func requestPermission() async -> Bool {
        registerCategories()
        return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func scheduleSnooze(scheduleID: Int, drugName: String, dosage: String, minutes: Int = 15) async {
        let content = UNMutableNotificationContent()
        content.title = "用药提醒（稍后提醒）"
        content.body = "\(drugName) · \(dosage)"
        content.sound = .default
        content.categoryIdentifier = categoryIdentifier
        content.userInfo = ["scheduleID": scheduleID, "drugName": drugName, "dosage": dosage]
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: TimeInterval(max(60, minutes * 60)), repeats: false)
        let request = UNNotificationRequest(
            identifier: "snooze-\(scheduleID)-\(Int(Date.now.timeIntervalSince1970))",
            content: content,
            trigger: trigger
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    @MainActor static func schedule(_ schedule: LocalSchedule, context: ModelContext) async {
        do { try await refresh(context: context) }
        catch { print("Reminder refresh failed: \(error.localizedDescription)") }
    }

    /// Cancels all pending medication & snooze notifications and ends any active Live Activities.
    @MainActor static func clearAllScheduledNotifications() async {
        refreshGeneration += 1
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter { $0.hasPrefix("schedule-") || $0.hasPrefix("snooze-") }
        if !ids.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: ids)
        }
        await MedicationLiveActivityManager.endAll()
    }

    @MainActor static func refresh(context: ModelContext) async throws {
        registerCategories()
        refreshGeneration += 1
        let generation = refreshGeneration
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        guard generation == refreshGeneration else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("schedule-") })
        guard try context.fetch(FetchDescriptor<LocalPreferences>()).first?.notificationsEnabled != false else { return }
        let now = Date.now
        let calendar = Calendar.current
        var requests: [(date: Date, request: UNNotificationRequest)] = []
        for schedule in try context.fetch(FetchDescriptor<LocalSchedule>()) where schedule.deletedAt == nil && !schedule.isArchived && schedule.notificationEnabled {
            guard let time = parseTime(schedule.reminderTime) else { continue }
            let content = UNMutableNotificationContent()
            content.title = "用药提醒"
            content.body = "\(schedule.drugName) · \(schedule.dosage)"
            content.sound = .default
            content.categoryIdentifier = categoryIdentifier
            content.userInfo = [
                "scheduleID": schedule.id,
                "drugName": schedule.drugName,
                "dosage": schedule.dosage
            ]
            let start = schedule.startDate.flatMap { LocalSchedule.localDate($0) }
            if schedule.endDate == nil && (start == nil || start! <= now) {
                let weekdays = schedule.weekdaySet.isEmpty ? Set(1...7) : schedule.weekdaySet
                for weekday in weekdays {
                    let components = DateComponents(hour: time.hour, minute: time.minute, weekday: calendarWeekday(weekday))
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
                    if let date = trigger.nextTriggerDate() {
                    requests.append((date, UNNotificationRequest(identifier: "schedule-\(schedule.id)-\(weekday)-g\(generation)", content: content, trigger: trigger)))
                    }
                }
            } else {
                var cursor = now
                for _ in 0..<64 {
                    guard let date = schedule.nextOccurrence(after: cursor, calendar: calendar) else { break }
                    let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
                    let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                    requests.append((date, UNNotificationRequest(identifier: "schedule-\(schedule.id)-at-\(Int(date.timeIntervalSince1970))-g\(generation)", content: content, trigger: trigger)))
                    cursor = date
                }
            }
        }
        let otherCount = pending.filter { !$0.identifier.hasPrefix("schedule-") }.count
        let availableSlots = max(0, 64 - otherCount)
        let sortedRequests = requests.sorted(by: { $0.date < $1.date })
        let didTruncate = sortedRequests.count > availableSlots && availableSlots >= 1
        let scheduleLimit = didTruncate ? max(0, availableSlots - 1) : availableSlots
        var scheduledItems = Array(sortedRequests.prefix(scheduleLimit))
        if didTruncate {
            let refillDate = scheduledItems.last?.date.addingTimeInterval(60)
                ?? sortedRequests.first?.date
                ?? now.addingTimeInterval(60)
            let refillContent = UNMutableNotificationContent()
            refillContent.title = "用药提醒需要续期"
            refillContent.body = "系统通知队列即将用完，请打开 Concenter 以自动安排后续用药提醒。"
            refillContent.sound = .default
            let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: refillDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let refillRequest = UNNotificationRequest(
                identifier: "schedule-refill-g\(generation)",
                content: refillContent,
                trigger: trigger
            )
            scheduledItems.append((refillDate, refillRequest))
        }
        for item in scheduledItems {
            guard generation == refreshGeneration else { return }
            try await center.add(item.request)
            if generation != refreshGeneration {
                // A newer refresh can have removed requests while this add was suspended.
                center.removePendingNotificationRequests(withIdentifiers: [item.request.identifier])
                return
            }
        }
    }

    private static func parseTime(_ value: String) -> (hour: Int, minute: Int)? {
        let parts = value.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return (parts[0], parts[1])
    }
}

final class ReminderNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = ReminderNotificationDelegate()
    @MainActor private var container: ModelContainer?

    @MainActor func attach(container: ModelContainer?) {
        self.container = container
        ReminderService.registerCategories()
        UNUserNotificationCenter.current().delegate = self
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard let scheduleID = userInfo["scheduleID"] as? Int else { return }
        let drugName = (userInfo["drugName"] as? String) ?? "药品"
        let dosage = (userInfo["dosage"] as? String) ?? ""

        if response.actionIdentifier == ReminderService.actionSnooze15 {
            await ReminderService.scheduleSnooze(scheduleID: scheduleID, drugName: drugName, dosage: dosage, minutes: 15)
            return
        }

        if response.actionIdentifier == ReminderService.actionMarkTaken {
            await MainActor.run {
                guard let container = self.container else { return }
                let context = container.mainContext
                guard let schedules = try? context.fetch(FetchDescriptor<LocalSchedule>()),
                      let schedule = schedules.first(where: { $0.id == scheduleID && $0.deletedAt == nil }) else { return }
                let now = Date.now
                let calendar = Calendar.current
                let existingLogs = (try? context.fetch(FetchDescriptor<LocalIntakeLog>())) ?? []
                let alreadyTakenToday = existingLogs.contains {
                    $0.isTaken && $0.scheduleID == scheduleID && calendar.isDate($0.date, inSameDayAs: now)
                }
                guard !alreadyTakenToday else {
                    Task { await MedicationLiveActivityManager.syncUpcoming(context: context) }
                    return
                }
                let log = LocalIntakeLog(scheduleID: schedule.id, actualTime: ISO8601DateFormatter().string(from: now))
                log.capture(schedule)
                log.stockDeducted = StockTracker.deductStock(forDrugID: schedule.drugID, dosage: schedule.dosage, context: context)
                context.insert(log)
                try? context.save()
                Task { await MedicationLiveActivityManager.syncUpcoming(context: context) }
            }
        }
    }
}
