import Foundation
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

nonisolated struct MedicationReminderAttributes: ActivityAttributes, Sendable {
    nonisolated struct ContentState: Codable, Hashable, Sendable {
        var takenCount: Int
        var totalCount: Int
        var nextReminderTime: String
        var targetDate: Date
        var isAllTaken: Bool
    }

    var dayKey: String
}
#endif
