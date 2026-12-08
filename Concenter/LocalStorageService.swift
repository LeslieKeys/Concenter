import Foundation
import SwiftData

struct LocalStorageSnapshot: Sendable {
    let activeDrugCount: Int
    let deletedDrugCount: Int
    let activeScheduleCount: Int
    let archivedScheduleCount: Int
    let deletedScheduleCount: Int
    let takenLogCount: Int
    let cancelledLogCount: Int
    let caseRecordCount: Int
    let instructionPDFCount: Int
    let databaseBytes: Int64
    let pdfDirectoryBytes: Int64
    let measuredAt: Date

    var totalBytes: Int64 { databaseBytes + pdfDirectoryBytes }
    var activeRecordTotal: Int {
        activeDrugCount + activeScheduleCount + archivedScheduleCount + takenLogCount + caseRecordCount
    }
    var tombstoneRecordTotal: Int {
        deletedDrugCount + deletedScheduleCount + cancelledLogCount
    }
    var formattedTotalSize: String { Self.formatBytes(totalBytes) }
    var formattedDatabaseSize: String { Self.formatBytes(databaseBytes) }
    var formattedPDFSize: String { Self.formatBytes(pdfDirectoryBytes) }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

enum LocalStorageService {
    static func measure(context: ModelContext) throws -> LocalStorageSnapshot {
        let drugs = try context.fetch(FetchDescriptor<LocalDrug>())
        let schedules = try context.fetch(FetchDescriptor<LocalSchedule>())
        let logs = try context.fetch(FetchDescriptor<LocalIntakeLog>())
        let cases = try context.fetch(FetchDescriptor<LocalCaseRecord>())

        let activeDrugCount = drugs.filter { $0.deletedAt == nil }.count
        let deletedDrugCount = drugs.count - activeDrugCount
        let activeScheduleCount = schedules.filter { $0.deletedAt == nil && !$0.isArchived }.count
        let archivedScheduleCount = schedules.filter { $0.deletedAt == nil && $0.isArchived }.count
        let deletedScheduleCount = schedules.filter { $0.deletedAt != nil }.count
        let takenLogCount = logs.filter { $0.isTaken }.count
        let cancelledLogCount = logs.filter { $0.status == LocalIntakeLog.statusCancelled }.count

        let storeURL = context.container.configurations.first?.url
            ?? URL.applicationSupportDirectory.appending(path: "ConcenterLocal.store")
        let databaseBytes = measureStoreBytes(at: storeURL)
        let pdfDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DrugInstructions", isDirectory: true)
        let pdfMetrics = measureDirectory(at: pdfDirectory)

        return LocalStorageSnapshot(
            activeDrugCount: activeDrugCount,
            deletedDrugCount: deletedDrugCount,
            activeScheduleCount: activeScheduleCount,
            archivedScheduleCount: archivedScheduleCount,
            deletedScheduleCount: deletedScheduleCount,
            takenLogCount: takenLogCount,
            cancelledLogCount: cancelledLogCount,
            caseRecordCount: cases.count,
            instructionPDFCount: pdfMetrics.fileCount,
            databaseBytes: databaseBytes,
            pdfDirectoryBytes: pdfMetrics.totalBytes,
            measuredAt: .now
        )
    }

    private static func measureStoreBytes(at storeURL: URL) -> Int64 {
        let fileManager = FileManager.default
        var total: Int64 = 0
        for suffix in ["", "-wal", "-shm"] {
            let candidate = URL(fileURLWithPath: storeURL.path + suffix)
            guard fileManager.fileExists(atPath: candidate.path),
                  let values = try? candidate.resourceValues(forKeys: [.fileSizeKey]),
                  let size = values.fileSize else { continue }
            total += Int64(size)
        }
        return total
    }

    private static func measureDirectory(at directory: URL) -> (fileCount: Int, totalBytes: Int64) {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: directory.path),
              let enumerator = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
              ) else {
            return (0, 0)
        }
        var count = 0
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            count += 1
            total += Int64(values.fileSize ?? 0)
        }
        return (count, total)
    }
}
