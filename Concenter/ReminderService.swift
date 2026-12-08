import Foundation
import UserNotifications
import SwiftData

enum ReminderService {
    @MainActor private static var refreshGeneration = 0
    static func calendarWeekday(_ weekday: Int) -> Int { weekday % 7 + 1 }

    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    @MainActor static func schedule(_ schedule: LocalSchedule, context: ModelContext) async {
        do { try await refresh(context: context) }
        catch { print("Reminder refresh failed: \(error.localizedDescription)") }
    }

    @MainActor static func refresh(context: ModelContext) async throws {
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
        let didTruncate = sortedRequests.count > availableSlots && availableSlots > 1
        let scheduleLimit = didTruncate ? availableSlots - 1 : availableSlots
        var scheduledItems = Array(sortedRequests.prefix(scheduleLimit))
        if didTruncate, let lastScheduledDate = scheduledItems.last?.date {
            let refillDate = lastScheduledDate.addingTimeInterval(60)
            let refillContent = UNMutableNotificationContent()
            refillContent.title = "用药提醒需要续期"
            refillContent.body = "系统通知队列即将用完，请打开 Concenter 以自动安排后续有限期用药提醒。"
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
