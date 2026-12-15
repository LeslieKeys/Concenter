import Foundation
import SwiftData
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

@MainActor
enum MedicationLiveActivityManager {
    private static let enabledKey = "concenter.liveActivityEnabled"
    /// Activate Dynamic Island starting 1 hour before the next untaken medication reminder.
    static let leadWindowSeconds: TimeInterval = 3600
    /// Keep showing overdue untaken reminders for up to 3 hours past scheduled time.
    static let overdueWindowSeconds: TimeInterval = 3 * 3600
    private static var pendingLeadTask: Task<Void, Never>?

    static var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
        }
    }

    static var isSupportedOnDevice: Bool {
        #if canImport(ActivityKit) && os(iOS)
        ActivityAuthorizationInfo().areActivitiesEnabled
        #else
        false
        #endif
    }

    /// Evaluates whether a reminder at `targetDate` should be shown on Dynamic Island at `now`
    /// (within 1 hour before scheduled time, or overdue by up to 3 hours).
    static func isWithinDisplayWindow(targetDate: Date, now: Date = .now) -> Bool {
        let delta = targetDate.timeIntervalSince(now)
        return delta <= leadWindowSeconds && delta >= -overdueWindowSeconds
    }

    static func syncUpcoming(context: ModelContext, forceShowToday: Bool = false) async {
        WatchSyncManager.shared.pushTodaySnapshot(context: context, forceTransferUserInfo: true)
        #if canImport(ActivityKit) && os(iOS)
        pendingLeadTask?.cancel()
        pendingLeadTask = nil

        guard isEnabled, ActivityAuthorizationInfo().areActivitiesEnabled else {
            await endAll()
            return
        }

        let calendar = Calendar.current
        let now = Date.now
        let todayStart = calendar.startOfDay(for: now)
        let todayString = ISO8601DateFormatter.concenterDate.string(from: todayStart)
        let weekday = (calendar.component(.weekday, from: todayStart) + 5) % 7 + 1

        guard let allSchedules = try? context.fetch(FetchDescriptor<LocalSchedule>()),
              let allLogs = try? context.fetch(FetchDescriptor<LocalIntakeLog>()) else { return }

        let todaysSchedules = allSchedules.filter { s in
            s.deletedAt == nil && !s.isArchived && s.notificationEnabled &&
            (s.weekdaySet.isEmpty || s.weekdaySet.contains(weekday)) &&
            (s.startDate == nil || s.startDate! <= todayString) &&
            (s.endDate == nil || s.endDate! >= todayString)
        }

        let totalCount = todaysSchedules.count
        guard totalCount > 0 else {
            await endAll()
            return
        }

        let takenTodayScheduleIDs = Set(
            allLogs.filter { $0.isTaken && calendar.isDate($0.date, inSameDayAs: todayStart) }
                .map(\.scheduleID)
        )
        let takenCount = todaysSchedules.filter { takenTodayScheduleIDs.contains($0.id) }.count

        let untaken: [(schedule: LocalSchedule, date: Date)] = todaysSchedules.compactMap { s in
            guard !takenTodayScheduleIDs.contains(s.id) else { return nil }
            let parts = s.reminderTime.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2,
                  let target = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: todayStart) else { return nil }
            return (s, target)
        }.sorted { $0.date < $1.date }

        if untaken.isEmpty {
            // All today's doses taken: show brief completion state if an activity is currently active, then dismiss.
            for activity in Activity<MedicationReminderAttributes>.activities {
                let doneState = MedicationReminderAttributes.ContentState(
                    takenCount: totalCount,
                    totalCount: totalCount,
                    nextReminderTime: "已完成",
                    targetDate: now,
                    isAllTaken: true
                )
                await activity.end(
                    ActivityContent(state: doneState, staleDate: nil),
                    dismissalPolicy: .after(.now.addingTimeInterval(6))
                )
            }
            return
        }

        let candidate = untaken.first(where: { $0.date >= now.addingTimeInterval(-overdueWindowSeconds) }) ?? untaken.first!
        if forceShowToday || isWithinDisplayWindow(targetDate: candidate.date, now: now) {
            await upsertDailyActivity(
                dayKey: todayString,
                takenCount: takenCount,
                totalCount: totalCount,
                nextReminderTime: candidate.schedule.reminderTime,
                targetDate: candidate.date
            )
        } else {
            await endAll()
            // Schedule an in-process wakeup right at 1 hour before the next reminder while app is alive.
            let activateAt = candidate.date.addingTimeInterval(-leadWindowSeconds)
            let delay = activateAt.timeIntervalSince(now)
            if delay > 1, delay <= 24 * 3600 {
                let container = context.container
                pendingLeadTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled else { return }
                    await syncUpcoming(context: container.mainContext)
                }
            }
        }
        #endif
    }

    static func pinTodaySummary(context: ModelContext) async {
        // Always honor app-level opt-out setting.
        guard isEnabled, isSupportedOnDevice else { return }
        await syncUpcoming(context: context, forceShowToday: true)
    }

    static func endAll() async {
        #if canImport(ActivityKit) && os(iOS)
        pendingLeadTask?.cancel()
        pendingLeadTask = nil
        for activity in Activity<MedicationReminderAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    private static func upsertDailyActivity(
        dayKey: String,
        takenCount: Int,
        totalCount: Int,
        nextReminderTime: String,
        targetDate: Date
    ) async {
        let state = MedicationReminderAttributes.ContentState(
            takenCount: takenCount,
            totalCount: totalCount,
            nextReminderTime: nextReminderTime,
            targetDate: targetDate,
            isAllTaken: takenCount >= totalCount
        )
        let content = ActivityContent(state: state, staleDate: targetDate.addingTimeInterval(overdueWindowSeconds))

        if let existing = Activity<MedicationReminderAttributes>.activities.first(where: { $0.attributes.dayKey == dayKey }) {
            await existing.update(content)
            for other in Activity<MedicationReminderAttributes>.activities where other.id != existing.id {
                await other.end(nil, dismissalPolicy: .immediate)
            }
            return
        }

        for existing in Activity<MedicationReminderAttributes>.activities {
            await existing.end(nil, dismissalPolicy: .immediate)
        }

        let attributes = MedicationReminderAttributes(dayKey: dayKey)
        _ = try? Activity<MedicationReminderAttributes>.request(
            attributes: attributes,
            content: content,
            pushType: nil
        )
    }
    #endif
}
