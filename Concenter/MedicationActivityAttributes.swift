import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

nonisolated struct MedicationReminderAttributes: ActivityAttributes, Sendable {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var targetDate: Date
        var isTaken: Bool
        var takenAt: Date?
        var remainingCountToday: Int
    }

    var scheduleID: Int
    var drugName: String
    var dosage: String
    var specification: String
    var iconSymbol: String
    var reminderTimeText: String
}
#endif
