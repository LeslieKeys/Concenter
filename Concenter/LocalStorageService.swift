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
    let otherLogCount: Int
    let caseRecordCount: Int
    let instructionPDFCount: Int
    let orphanOrOtherFileCount: Int
    let databaseBytes: Int64
    let pdfDirectoryBytes: Int64
    let orphanOrOtherFileBytes: Int64
    let measuredAt: Date

    var totalBytes: Int64 { databaseBytes + pdfDirectoryBytes + orphanOrOtherFileBytes }
    var activeRecordTotal: Int {
        activeDrugCount + activeScheduleCount + archivedScheduleCount + takenLogCount + otherLogCount + caseRecordCount
    }
    var tombstoneRecordTotal: Int {
        deletedDrugCount + deletedScheduleCount + cancelledLogCount
    }
    var formattedTotalSize: String { Self.formatBytes(totalBytes) }
    var formattedDatabaseSize: String { Self.formatBytes(databaseBytes) }
    var formattedPDFSize: String { Self.formatBytes(pdfDirectoryBytes) }
    var formattedOrphanOrOtherFileSize: String { Self.formatBytes(orphanOrOtherFileBytes) }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

enum LocalStorageService {
    static func measure(container: ModelContainer) async throws -> LocalStorageSnapshot {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            return try measureSync(context: context)
        }.value
    }

    nonisolated static func measureSync(context: ModelContext) throws -> LocalStorageSnapshot {
        let takenStatus = LocalIntakeLog.statusTaken
        let cancelledStatus = LocalIntakeLog.statusCancelled

        let activeDrugCount = try context.fetchCount(FetchDescriptor<LocalDrug>(
            predicate: #Predicate { $0.deletedAt == nil }
        ))
        let deletedDrugCount = try context.fetchCount(FetchDescriptor<LocalDrug>(
            predicate: #Predicate { $0.deletedAt != nil }
        ))
        let activeScheduleCount = try context.fetchCount(FetchDescriptor<LocalSchedule>(
            predicate: #Predicate { $0.deletedAt == nil && !$0.isArchived }
        ))
        let archivedScheduleCount = try context.fetchCount(FetchDescriptor<LocalSchedule>(
            predicate: #Predicate { $0.deletedAt == nil && $0.isArchived }
        ))
        let deletedScheduleCount = try context.fetchCount(FetchDescriptor<LocalSchedule>(
            predicate: #Predicate { $0.deletedAt != nil }
        ))
        let takenLogCount = try context.fetchCount(FetchDescriptor<LocalIntakeLog>(
            predicate: #Predicate { $0.status == takenStatus }
        ))
        let cancelledLogCount = try context.fetchCount(FetchDescriptor<LocalIntakeLog>(
            predicate: #Predicate { $0.status == cancelledStatus }
        ))
        let otherLogCount = try context.fetchCount(FetchDescriptor<LocalIntakeLog>(
            predicate: #Predicate { $0.status != takenStatus && $0.status != cancelledStatus }
        ))
        let caseRecordCount = try context.fetchCount(FetchDescriptor<LocalCaseRecord>())

        // Fetch only active drugs that actually reference an instruction PDF path.
        var pdfDrugDescriptor = FetchDescriptor<LocalDrug>(
            predicate: #Predicate { $0.deletedAt == nil && $0.instructionPDFURL != nil }
        )
        pdfDrugDescriptor.propertiesToFetch = [\.instructionPDFURL]
        let drugsWithPDF = try context.fetch(pdfDrugDescriptor)
        let referencedPDFPaths = Set(drugsWithPDF.compactMap { drug -> String? in
            guard let path = drug.instructionPDFURL, !path.isEmpty else { return nil }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard url.pathExtension.lowercased() == "pdf" else { return nil }
            return url.path
        })

        let storeURL = context.container.configurations.first?.url
            ?? URL.applicationSupportDirectory.appending(path: "ConcenterLocal.store")
        let databaseBytes = measureStoreBytes(at: storeURL)
        let pdfDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DrugInstructions", isDirectory: true)
        let fileMetrics = measureInstructionFiles(at: pdfDirectory, referencedPDFPaths: referencedPDFPaths)

        return LocalStorageSnapshot(
            activeDrugCount: activeDrugCount,
            deletedDrugCount: deletedDrugCount,
            activeScheduleCount: activeScheduleCount,
            archivedScheduleCount: archivedScheduleCount,
            deletedScheduleCount: deletedScheduleCount,
            takenLogCount: takenLogCount,
            cancelledLogCount: cancelledLogCount,
            otherLogCount: otherLogCount,
            caseRecordCount: caseRecordCount,
            instructionPDFCount: fileMetrics.referencedPDFCount,
            orphanOrOtherFileCount: fileMetrics.otherFileCount,
            databaseBytes: databaseBytes,
            pdfDirectoryBytes: fileMetrics.referencedPDFBytes,
            orphanOrOtherFileBytes: fileMetrics.otherFileBytes,
            measuredAt: .now
        )
    }

    nonisolated private static func measureStoreBytes(at storeURL: URL) -> Int64 {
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

    nonisolated private static func measureInstructionFiles(
        at directory: URL,
        referencedPDFPaths: Set<String>
    ) -> (referencedPDFCount: Int, referencedPDFBytes: Int64, otherFileCount: Int, otherFileBytes: Int64) {
        let fileManager = FileManager.default
        var referencedCount = 0
        var referencedBytes: Int64 = 0
        var seenPaths: Set<String> = []

        for path in referencedPDFPaths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            guard fileManager.fileExists(atPath: url.path),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            seenPaths.insert(url.path)
            referencedCount += 1
            referencedBytes += Int64(values.fileSize ?? 0)
        }

        var otherCount = 0
        var otherBytes: Int64 = 0
        if fileManager.fileExists(atPath: directory.path),
           let enumerator = fileManager.enumerator(
               at: directory,
               includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
               options: [.skipsHiddenFiles]
           ) {
            for case let fileURL as URL in enumerator {
                let standardized = fileURL.standardizedFileURL
                guard !seenPaths.contains(standardized.path),
                      let values = try? standardized.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                      values.isRegularFile == true else { continue }
                otherCount += 1
                otherBytes += Int64(values.fileSize ?? 0)
            }
        }
        return (referencedCount, referencedBytes, otherCount, otherBytes)
    }
}
