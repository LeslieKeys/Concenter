import Foundation
import SwiftData
#if canImport(ActivityKit) && os(iOS)
import ActivityKit
#endif

@MainActor
enum MedicationLiveActivityManager {
    private static let enabledKey = "concenter.liveActivityEnabled"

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

    static func syncUpcoming(context: ModelContext) async {
        #if canImport(ActivityKit) && os(iOS)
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
            s.deletedAt == nil && !s.isArchived &&
            (s.weekdaySet.isEmpty || s.weekdaySet.contains(weekday)) &&
            (s.startDate == nil || s.startDate! <= todayString) &&
            (s.endDate == nil || s.endDate! >= todayString)
        }

        let takenTodayScheduleIDs = Set(
            allLogs.filter { $0.isTaken && calendar.isDate($0.date, inSameDayAs: todayStart) }
                .map(\.scheduleID)
        )

        let untaken: [(schedule: LocalSchedule, date: Date)] = todaysSchedules.compactMap { s in
            guard !takenTodayScheduleIDs.contains(s.id) else { return nil }
            let parts = s.reminderTime.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 2,
                  let target = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: todayStart) else { return nil }
            return (s, target)
        }.sorted { $0.date < $1.date }

        guard !untaken.isEmpty else {
            await endAll()
            return
        }

        // Prefer the earliest overdue dose within the past 3 hours, otherwise the next upcoming dose today.
        let candidate = untaken.first(where: { $0.date >= now.addingTimeInterval(-3 * 3600) }) ?? untaken.first!
        await show(
            schedule: candidate.schedule,
            targetDate: candidate.date,
            remainingCountToday: untaken.count
        )
        #endif
    }

    static func pinToDynamicIsland(schedule: LocalSchedule, on date: Date, context: ModelContext) async {
        #if canImport(ActivityKit) && os(iOS)
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let parts = schedule.reminderTime.split(separator: ":").compactMap { Int($0) }
        let targetDate: Date
        if parts.count == 2,
           let scheduled = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: dayStart) {
            targetDate = scheduled
        } else {
            targetDate = Date.now.addingTimeInterval(600)
        }
        await show(schedule: schedule, targetDate: targetDate, remainingCountToday: 1)
        #endif
    }

    static func handleTaken(scheduleID: Int, at takenAt: Date, context: ModelContext) async {
        #if canImport(ActivityKit) && os(iOS)
        for activity in Activity<MedicationReminderAttributes>.activities where activity.attributes.scheduleID == scheduleID {
            let doneState = MedicationReminderAttributes.ContentState(
                targetDate: activity.content.state.targetDate,
                isTaken: true,
                takenAt: takenAt,
                remainingCountToday: max(0, activity.content.state.remainingCountToday - 1)
            )
            await activity.end(
                ActivityContent(state: doneState, staleDate: nil),
                dismissalPolicy: .after(.now.addingTimeInterval(8))
            )
        }
        // After marking taken, if another untaken reminder exists today, promote it to the Dynamic Island.
        await syncUpcoming(context: context)
        #endif
    }

    static func endAll() async {
        #if canImport(ActivityKit) && os(iOS)
        for activity in Activity<MedicationReminderAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        #endif
    }

    #if canImport(ActivityKit) && os(iOS)
    private static func show(schedule: LocalSchedule, targetDate: Date, remainingCountToday: Int) async {
        let state = MedicationReminderAttributes.ContentState(
            targetDate: targetDate,
            isTaken: false,
            takenAt: nil,
            remainingCountToday: remainingCountToday
        )
        let content = ActivityContent(state: state, staleDate: targetDate.addingTimeInterval(4 * 3600))

        if let existing = Activity<MedicationReminderAttributes>.activities.first(where: { $0.attributes.scheduleID == schedule.id }) {
            await existing.update(content)
            for other in Activity<MedicationReminderAttributes>.activities where other.id != existing.id {
                await other.end(nil, dismissalPolicy: .immediate)
            }
            return
        }

        for existing in Activity<MedicationReminderAttributes>.activities {
            await existing.end(nil, dismissalPolicy: .immediate)
        }

        let attributes = MedicationReminderAttributes(
            scheduleID: schedule.id,
            drugName: schedule.drugName,
            dosage: schedule.dosage,
            specification: schedule.specification,
            iconSymbol: DosageFormIcon.symbol(schedule.icon),
            reminderTimeText: schedule.reminderTime
        )
        _ = try? Activity<MedicationReminderAttributes>.request(
            attributes: attributes,
            content: content,
            pushType: nil
        )
    }
    #endif
}
