import Foundation
import os
import UserNotifications
import SwiftData

enum ReminderService {
    private static let logger = Logger(subsystem: "com.leslie.concenter", category: "ReminderService")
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
        catch { logger.error("Reminder refresh failed: \(error.localizedDescription, privacy: .public)") }
    }

    /// Cancels all pending medication & snooze notifications and ends any active Live Activities.
    @MainActor static func clearAllScheduledNotifications() async {
        refreshGeneration += 1
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        let ids = pending.map(\.identifier).filter {
            $0.hasPrefix("schedule-") || $0.hasPrefix("snooze-") || $0.hasPrefix("expiry-")
        }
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
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter {
            $0.hasPrefix("schedule-") || $0.hasPrefix("expiry-")
        })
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
        // Schedule medication expiry alerts (30 days before, 7 days before, and on expiry day at 09:00)
        // Kept in a separate queue so expiry notices never evict daily medication reminders.
        var expiryRequests: [(date: Date, request: UNNotificationRequest)] = []
        let activeDrugsByID = Dictionary(
            ((try? context.fetch(FetchDescriptor<LocalDrug>())) ?? [])
                .filter { $0.deletedAt == nil }
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let traceRecords = ((try? context.fetch(FetchDescriptor<LocalTraceRecord>())) ?? [])
            .filter { $0.deletedAt == nil && $0.expiryDateValue != nil }
        var scheduledExpiryKeys = Set<String>()
        for record in traceRecords {
            if let drugID = record.drugID {
                // Skip if the linked drug was deleted or its remaining stock has reached zero.
                guard let drug = activeDrugsByID[drugID] else { continue }
                if let stock = drug.remainingStock, stock <= 0 { continue }
            }
            guard let expiryDate = record.expiryDateValue,
                  let normalizedExp = DrugBarcodeHelper.formatISODate(expiryDate) as String? else { continue }
            for leadDays in [30, 7, 0] {
                let dedupKey = "\(record.drugID.map(String.init) ?? record.drugName)|\(normalizedExp)|\(leadDays)"
                guard scheduledExpiryKeys.insert(dedupKey).inserted else { continue }
                guard let alertDay = calendar.date(byAdding: .day, value: -leadDays, to: calendar.startOfDay(for: expiryDate)),
                      let triggerDate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: alertDay),
                      triggerDate > now else { continue }
                let content = UNMutableNotificationContent()
                if leadDays == 0 {
                    content.title = "药品今日到期"
                    content.body = "\(record.drugName)（有效期至 \(normalizedExp)）今日到期，请勿继续服用过期药品。"
                } else {
                    content.title = "药品临期提醒（还剩 \(leadDays) 天）"
                    let batchPart = record.batchNo.map { "批号 \($0) · " } ?? ""
                    content.body = "\(record.drugName)（\(batchPart)有效期至 \(normalizedExp)）即将过期，请及时检查或更换。"
                }
                content.sound = .default
                let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: triggerDate)
                let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
                let sanitizedCode = record.traceCode.replacingOccurrences(of: "/", with: "_")
                let safeID = "\(sanitizedCode)-\(leadDays)-g\(generation)"
                expiryRequests.append((triggerDate, UNNotificationRequest(identifier: "expiry-\(safeID)", content: content, trigger: trigger)))
            }
        }

        let otherCount = pending.filter { !$0.identifier.hasPrefix("schedule-") && !$0.identifier.hasPrefix("expiry-") }.count
        let availableSlots = max(0, 64 - otherCount)
        let sortedScheduleRequests = requests.sorted(by: { $0.date < $1.date })
        let didTruncate = sortedScheduleRequests.count > availableSlots && availableSlots >= 1
        let scheduleLimit = didTruncate ? max(0, availableSlots - 1) : availableSlots
        var scheduledItems = Array(sortedScheduleRequests.prefix(scheduleLimit))
        if didTruncate {
            let refillDate = scheduledItems.last?.date.addingTimeInterval(60)
                ?? sortedScheduleRequests.first?.date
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
        // Use remaining notification slots for upcoming expiry reminders (soonest first)
        let remainingSlots = max(0, availableSlots - scheduledItems.count)
        if remainingSlots > 0 && !expiryRequests.isEmpty {
            let sortedExpiry = expiryRequests.sorted(by: { $0.date < $1.date })
            scheduledItems.append(contentsOf: sortedExpiry.prefix(remainingSlots))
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
