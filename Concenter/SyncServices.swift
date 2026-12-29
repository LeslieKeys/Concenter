import Foundation
import SwiftData
import Security
#if os(iOS) || os(visionOS)
import BackgroundTasks
#elseif os(macOS)
import AppKit
#endif

struct WebDAVConfig {
    var baseURL: String
    var username: String
    var password: String
    var remotePath: String
}

struct SyncDrug: Codable {
    var id: Int; var name: String; var tradeName: String?; var approvalNumber: String?
    var companyCN: String?; var companyEN: String?; var mahCN: String?; var mahEN: String?
    var dosageForm: String?; var specification: String?; var drugCode: String?; var drugCodeRemark: String?
    var halflifeHours: Double?; var tmaxHours: Double?; var pdfFilename: String?; var customCurveJSON: String? = nil; var remainingStock: Double? = nil; var lowStockThreshold: Double? = nil; var packSize: Double? = nil; var stockUnit: String? = nil; var updatedAt: Date
    var deletedAt: Date? = nil
}
struct SyncSchedule: Codable {
    var id: Int; var drugID: Int?; var drugName: String; var specification: String; var dosage: String
    var reminderTime: String; var weekdays: String; var icon: String; var isArchived: Bool
    var notificationEnabled: Bool; var startDate: String?; var endDate: String?; var updatedAt: Date
    var deletedAt: Date? = nil
}
struct SyncLog: Codable {
    var id: UUID; var scheduleID: Int; var actualTime: String; var status: String; var updatedAt: Date
    var drugID: Int? = nil
    var dosage: String? = nil
    var snapshotInferred: Bool? = nil
    var stockDeducted: Double? = nil
}
struct SyncPreferences: Codable {
    var notificationsEnabled: Bool; var remindersSyncEnabled: Bool; var updatedAt: Date
}
struct SyncTraceRecord: Codable {
    var traceCode: String
    var productCode: String? = nil
    var drugID: Int?
    var drugName: String
    var specification: String
    var pkgSpec: String
    var addedQuantity: Double
    var unit: String
    var batchNo: String?
    var produceDate: String?
    var expireDate: String?
    var factoryName: String?
    var approvalNumber: String?
    var source: String
    var scannedAt: Date
    var updatedAt: Date
    var deletedAt: Date? = nil
}
struct SyncPackage: Codable {
    var formatVersion: Int
    var exportedAt: Date
    var drugs: [SyncDrug]
    var schedules: [SyncSchedule]
    var logs: [SyncLog]
    var preferences: SyncPreferences
    var pdfs: [String: String]
    var traceRecords: [SyncTraceRecord]? = nil
}

enum WebDAVReadMode: Sendable {
    case merge
    case overwriteLocal
}

struct WebDAVRemoteSummary: Sendable {
    let exportedAt: Date
    let activeDrugCount: Int
    let activeScheduleCount: Int
    let takenLogCount: Int
    let pdfCount: Int
    let mode: WebDAVReadMode

    var statusText: String {
        let time = exportedAt.formatted(date: .abbreviated, time: .shortened)
        let action = mode == .merge ? "已从 WebDAV 合并读取" : "已从 WebDAV 覆盖恢复"
        return "\(action)（远端时间：\(time) · 药品 \(activeDrugCount) 种 · 计划 \(activeScheduleCount) 条 · 打卡 \(takenLogCount) 次）"
    }
}

enum WebDAVSyncService {
    static func fetchRemote(config: WebDAVConfig) async throws -> SyncPackage {
        let (_, endpoint) = try validatedEndpoint(config: config)
        do {
            let data = try await request(url: endpoint, method: "GET", username: config.username, password: config.password)
            let remote = try JSONDecoder.sync.decode(SyncPackage.self, from: data)
            guard (1...2).contains(remote.formatVersion) else {
                throw SyncError.message("WebDAV 上的数据版本不兼容")
            }
            return remote
        } catch let error as SyncError {
            if case .notFound = error {
                throw SyncError.message("WebDAV 远端路径不存在数据文件，请检查远程文件路径或先在源设备同步一次。")
            }
            throw error
        }
    }

    static func pull(context: ModelContext, config: WebDAVConfig, mode: WebDAVReadMode = .merge) async throws -> WebDAVRemoteSummary {
        let (base, _) = try validatedEndpoint(config: config)
        let remote = try await fetchRemote(config: config)
        switch mode {
        case .merge:
            let (local, _) = try await makePackage(context: context)
            let merged = try merge(local: local, remote: remote)
            do { _ = try await apply(merged, context: context, base: base, config: config) }
            catch {
                context.rollback()
                throw error
            }
        case .overwriteLocal:
            do { try await replaceLocal(with: remote, context: context, base: base, config: config) }
            catch {
                context.rollback()
                throw error
            }
        }
        let remotePDFCount = max(
            remote.pdfs.count,
            remote.drugs.filter { $0.deletedAt == nil && ($0.pdfFilename?.isEmpty == false) }.count
        )
        return WebDAVRemoteSummary(
            exportedAt: remote.exportedAt,
            activeDrugCount: remote.drugs.filter { $0.deletedAt == nil }.count,
            activeScheduleCount: remote.schedules.filter { $0.deletedAt == nil && !$0.isArchived }.count,
            takenLogCount: remote.logs.filter { $0.status == LocalIntakeLog.statusTaken }.count,
            pdfCount: remotePDFCount,
            mode: mode
        )
    }

    private static let maxConflictRetries = 3

    static func synchronize(context: ModelContext, config: WebDAVConfig) async throws -> String {
        let (base, endpoint) = try validatedEndpoint(config: config)

        for attempt in 0..<maxConflictRetries {
            let (local, localPDFPaths) = try await makePackage(context: context)
            let remote: SyncPackage?
            let strongETag: String?
            let hadWeakETag: Bool
            let remoteLastModified: String?
            do {
                let result = try await requestWithResponse(url: endpoint, method: "GET", username: config.username, password: config.password)
                remote = try JSONDecoder.sync.decode(SyncPackage.self, from: result.data)
                let rawETag = result.response.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let rawETag, !rawETag.isEmpty {
                    let isWeak = rawETag.hasPrefix("W/") || rawETag.hasPrefix("w/")
                    hadWeakETag = isWeak
                    strongETag = isWeak ? nil : rawETag
                } else {
                    hadWeakETag = false
                    strongETag = nil
                }
                let rawLastModified = result.response.value(forHTTPHeaderField: "Last-Modified")?.trimmingCharacters(in: .whitespacesAndNewlines)
                remoteLastModified = (rawLastModified?.isEmpty == false) ? rawLastModified : nil
            } catch let error as SyncError {
                if case .notFound = error {
                    remote = nil
                    strongETag = nil
                    hadWeakETag = false
                    remoteLastModified = nil
                } else { throw error }
            }

            let merged = try merge(local: local, remote: remote)

            // Upload all referenced local PDFs as real .pdf files in <parent>/pdfs/ before updating the manifest JSON.
            let uploadedPDFCount = try await uploadMissingPDFs(
                merged: merged,
                localPDFPaths: localPDFPaths,
                base: base,
                config: config
            )

            // Keep JSON lightweight by storing PDFs as separate files in WebDAV pdfs/ folder.
            var manifest = merged
            manifest.pdfs = [:]
            let encoded = try JSONEncoder.sync.encode(manifest)
            var putHeaders: [String: String] = [:]
            if remote == nil {
                putHeaders["If-None-Match"] = "*"
            } else if let strongETag {
                putHeaders["If-Match"] = strongETag
            } else if let remoteLastModified {
                putHeaders["If-Unmodified-Since"] = remoteLastModified
            } else {
                let reason = hadWeakETag ? "服务器仅返回弱 ETag 且缺少 Last-Modified" : "服务器未返回 ETag 或 Last-Modified"
                throw SyncError.message("WebDAV 并发保护已中止上传：\(reason)，无法校验远端是否被其他设备修改。请使用支持强 ETag 或 Last-Modified 的 WebDAV 服务，或改用「从 WebDAV 读取」。")
            }

            do {
                _ = try await putWithCollectionRetry(
                    base: base,
                    endpoint: endpoint,
                    remotePath: config.remotePath,
                    body: encoded,
                    headers: putHeaders,
                    username: config.username,
                    password: config.password
                )
            } catch let error as SyncError {
                if case .status(412, _, _) = error {
                    if attempt < maxConflictRetries - 1 { continue }
                    throw SyncError.message("WebDAV 远端文件正在被其他设备同时修改（HTTP 412 冲突），自动重试合并后仍未完成，请稍后再试。")
                }
                throw error
            }

            // When only second-precision Last-Modified was available, verify via read-back that no same-second
            // concurrent writer overwrote our manifest; if overwritten, loop to re-merge.
            if remote != nil && strongETag == nil {
                if let verifyResult = try? await requestWithResponse(url: endpoint, method: "GET", username: config.username, password: config.password),
                   let verified = try? JSONDecoder.sync.decode(SyncPackage.self, from: verifyResult.data),
                   abs(verified.exportedAt.timeIntervalSince(manifest.exportedAt)) > 0.01 {
                    if attempt < maxConflictRetries - 1 { continue }
                    throw SyncError.message("WebDAV 远端文件在同秒内被其他设备并发修改，自动重试合并后仍未完成，请稍后再试。")
                }
            }

            let downloadedPDFCount: Int
            do { downloadedPDFCount = try await apply(merged, context: context, base: base, config: config) }
            catch {
                context.rollback()
                throw error
            }
            var notes: [String] = []
            if uploadedPDFCount > 0 { notes.append("上传 \(uploadedPDFCount) 份 PDF") }
            if downloadedPDFCount > 0 { notes.append("下载 \(downloadedPDFCount) 份 PDF") }
            if remote != nil && strongETag == nil {
                let reason = hadWeakETag ? "服务器仅返回弱 ETag" : "服务器未返回 ETag"
                notes.append("\(reason)，已降级为秒级 Last-Modified 校验")
            }
            let timestamp = merged.exportedAt.formatted(date: .abbreviated, time: .shortened)
            return notes.isEmpty ? timestamp : "\(timestamp)（\(notes.joined(separator: "；"))）"
        }
        throw SyncError.message("WebDAV 同步冲突重试次数已达上限，请稍后再试。")
    }

    private static func remotePDFRelativePath(remotePath: String, filename: String) -> String {
        let leaf = URL(fileURLWithPath: filename).lastPathComponent
        let parent = remotePath.split(separator: "/").dropLast().map(String.init)
        return (parent + ["pdfs", leaf]).joined(separator: "/")
    }

    private static func uploadMissingPDFs(
        merged: SyncPackage,
        localPDFPaths: [String: String],
        base: URL,
        config: WebDAVConfig
    ) async throws -> Int {
        let referencedFilenames = Set(merged.drugs.filter { $0.deletedAt == nil }.compactMap(\.pdfFilename))
        var uploaded = 0
        for filename in referencedFilenames.sorted() {
            guard let localPath = localPDFPaths[filename],
                  FileManager.default.fileExists(atPath: localPath) else { continue }
            let pdfRelPath = remotePDFRelativePath(remotePath: config.remotePath, filename: filename)
            let pdfURL = try resourceURL(base: base, path: pdfRelPath)
            var existsRemotely = false
            do {
                _ = try await requestWithResponse(
                    url: pdfURL,
                    method: "HEAD",
                    headers: ["Accept": "*/*"],
                    username: config.username,
                    password: config.password,
                    accepted: [200, 204]
                )
                existsRemotely = true
            } catch {
                existsRemotely = false
            }
            if existsRemotely { continue }

            let data = try Data(contentsOf: URL(fileURLWithPath: localPath))
            try await putWithCollectionRetry(
                base: base,
                endpoint: pdfURL,
                remotePath: pdfRelPath,
                body: data,
                headers: ["Content-Type": "application/pdf", "Accept": "*/*"],
                username: config.username,
                password: config.password
            )
            uploaded += 1
        }
        return uploaded
    }

    private static func downloadRemotePDF(
        filename: String,
        inlinePDFs: [String: String],
        base: URL,
        config: WebDAVConfig
    ) async throws -> Data? {
        if let encoded = inlinePDFs[filename], let data = Data(base64Encoded: encoded) {
            return data
        }
        let pdfRelPath = remotePDFRelativePath(remotePath: config.remotePath, filename: filename)
        let pdfURL = try resourceURL(base: base, path: pdfRelPath)
        do {
            return try await request(
                url: pdfURL,
                method: "GET",
                headers: ["Accept": "application/pdf, */*"],
                username: config.username,
                password: config.password
            )
        } catch let error as SyncError {
            if case .notFound = error { return nil }
            throw error
        }
    }

    private static func putWithCollectionRetry(
        base: URL,
        endpoint: URL,
        remotePath: String,
        body: Data,
        headers: [String: String],
        username: String,
        password: String
    ) async throws {
        do {
            _ = try await requestWithResponse(
                url: endpoint,
                method: "PUT",
                body: body,
                headers: headers,
                username: username,
                password: password
            )
        } catch let error as SyncError {
            guard case .status(409, _, _) = error else { throw error }
            do {
                try await makeCollectionIfNeeded(base: base, remotePath: remotePath, username: username, password: password)
                _ = try await requestWithResponse(
                    url: endpoint,
                    method: "PUT",
                    body: body,
                    headers: headers,
                    username: username,
                    password: password
                )
            } catch let retryError as SyncError {
                if case .status(412, _, _) = retryError { throw retryError }
                if case .message(let message) = retryError, message.contains("403") { throw retryError }
                throw SyncError.message("WebDAV 写入返回 409，尝试创建远程父目录后仍失败。请检查远程路径是否正确、父目录是否可创建，以及服务商是否要求使用专用 WebDAV 根地址。原始错误：\(retryError.localizedDescription)")
            }
        }
    }

    private static func validatedEndpoint(config: WebDAVConfig) throws -> (base: URL, endpoint: URL) {
        guard let base = URL(string: config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              base.scheme?.lowercased() == "https", base.host != nil else {
            throw SyncError.message("请填写有效的 HTTPS WebDAV 地址；为保护账号密码，不支持明文 HTTP")
        }
        let endpoint = try resourceURL(base: base, path: config.remotePath)
        return (base, endpoint)
    }

    private static func makePackage(context: ModelContext) async throws -> (package: SyncPackage, localPDFPaths: [String: String]) {
        let drugs = try context.fetch(FetchDescriptor<LocalDrug>())
        let schedules = try context.fetch(FetchDescriptor<LocalSchedule>())
        let logs = try context.fetch(FetchDescriptor<LocalIntakeLog>())
        let traceRecords = (try? context.fetch(FetchDescriptor<LocalTraceRecord>())) ?? []
        let preferences = try context.fetch(FetchDescriptor<LocalPreferences>()).first ?? LocalPreferences()
        var localPDFPaths: [String: String] = [:]
        let syncDrugs = drugs.map { drug -> SyncDrug in
            var pdfFilename: String?
            if drug.deletedAt == nil, let path = InstructionPDFStore.resolvePath(drug.instructionPDFURL) {
                let leaf = URL(fileURLWithPath: path).lastPathComponent
                let prefix = "\(drug.id)-"
                let filename = leaf.hasPrefix(prefix) ? leaf : "\(prefix)\(leaf)"
                localPDFPaths[filename] = path
                pdfFilename = filename
            }
            return SyncDrug(id: drug.id, name: drug.name, tradeName: drug.tradeName, approvalNumber: drug.approvalNumber,
                            companyCN: drug.companyCN, companyEN: drug.companyEN, mahCN: drug.mahCN, mahEN: drug.mahEN,
                            dosageForm: drug.dosageForm, specification: drug.specification, drugCode: drug.drugCode,
                            drugCodeRemark: drug.drugCodeRemark, halflifeHours: drug.halflifeHours,
                             tmaxHours: drug.tmaxHours, pdfFilename: pdfFilename, customCurveJSON: drug.customCurveJSON, remainingStock: drug.remainingStock, lowStockThreshold: drug.lowStockThreshold, packSize: drug.packSize, stockUnit: drug.stockUnit, updatedAt: drug.updatedAt, deletedAt: drug.deletedAt)
        }
        let syncTraces = traceRecords.map {
            SyncTraceRecord(
                traceCode: $0.traceCode, productCode: $0.productCode, drugID: $0.drugID, drugName: $0.drugName,
                specification: $0.specification, pkgSpec: $0.pkgSpec, addedQuantity: $0.addedQuantity,
                unit: $0.unit, batchNo: $0.batchNo, produceDate: $0.produceDate, expireDate: $0.expireDate,
                factoryName: $0.factoryName, approvalNumber: $0.approvalNumber, source: $0.source,
                scannedAt: $0.scannedAt, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt
            )
        }
        let package = SyncPackage(formatVersion: 2, exportedAt: .now, drugs: syncDrugs,
            schedules: schedules.map { SyncSchedule(id: $0.id, drugID: $0.drugID, drugName: $0.drugName, specification: $0.specification,
                dosage: $0.dosage, reminderTime: $0.reminderTime, weekdays: $0.weekdays, icon: $0.icon,
                 isArchived: $0.isArchived, notificationEnabled: $0.notificationEnabled, startDate: $0.startDate, endDate: $0.endDate, updatedAt: $0.updatedAt, deletedAt: $0.deletedAt) },
            logs: logs.map { SyncLog(id: $0.id, scheduleID: $0.scheduleID, actualTime: $0.actualTime, status: $0.status, updatedAt: $0.updatedAt, drugID: $0.drugID, dosage: $0.dosage, snapshotInferred: $0.snapshotInferred, stockDeducted: $0.stockDeducted) },
            preferences: SyncPreferences(notificationsEnabled: preferences.notificationsEnabled, remindersSyncEnabled: preferences.remindersSyncEnabled, updatedAt: preferences.effectiveNotificationsUpdatedAt), pdfs: [:], traceRecords: syncTraces)
        return (package, localPDFPaths)
    }

    static func merge(local: SyncPackage, remote: SyncPackage?) throws -> SyncPackage {
        let remote = remote ?? local
        guard (1...2).contains(remote.formatVersion) else { throw SyncError.message("WebDAV 上的数据版本不兼容") }
        func newer<T>(_ localItems: [T], _ remoteItems: [T], id: (T) -> String, date: (T) -> Date) -> [T] {
            var values = Dictionary(uniqueKeysWithValues: localItems.map { (id($0), $0) })
            for item in remoteItems {
                let key = id(item)
                if let current = values[key], date(current) >= date(item) { continue }
                values[key] = item
            }
            return Array(values.values)
        }
        var drugs = newer(local.drugs, remote.drugs, id: { String($0.id) }, date: \.updatedAt)
        let localDrugsByID = Dictionary(local.drugs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteDrugsByID = Dictionary(remote.drugs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for idx in drugs.indices where drugs[idx].deletedAt == nil && drugs[idx].pdfFilename == nil {
            if let fallback = localDrugsByID[drugs[idx].id]?.pdfFilename ?? remoteDrugsByID[drugs[idx].id]?.pdfFilename {
                drugs[idx].pdfFilename = fallback
            }
        }
        let schedules = newer(local.schedules, remote.schedules, id: { String($0.id) }, date: \.updatedAt)
        var logs = newer(local.logs, remote.logs, id: { $0.id.uuidString }, date: \.updatedAt)
        let snapshots = (local.logs + remote.logs).filter { $0.dosage != nil }.sorted {
            if ($0.snapshotInferred == true) != ($1.snapshotInferred == true) { return $0.snapshotInferred != true }
            return $0.updatedAt > $1.updatedAt
        }
        for index in logs.indices where logs[index].dosage == nil || logs[index].snapshotInferred == true {
            if let snapshot = snapshots.first(where: { $0.id == logs[index].id }) {
                logs[index].drugID = snapshot.drugID
                logs[index].dosage = snapshot.dosage
                logs[index].snapshotInferred = snapshot.snapshotInferred
            } else if let schedule = schedules.first(where: { $0.id == logs[index].scheduleID }) {
                logs[index].drugID = schedule.drugID
                logs[index].dosage = schedule.dosage
                logs[index].snapshotInferred = true
            }
        }
        let preferences = local.preferences.updatedAt >= remote.preferences.updatedAt ? local.preferences : remote.preferences
        var pdfs: [String: String] = [:]
        for drug in drugs {
            guard let filename = drug.pdfFilename else { continue }
            let localDrug = local.drugs.first { $0.id == drug.id }
            let remoteDrug = remote.drugs.first { $0.id == drug.id }
            let remoteIsNewer: Bool
            if let localDrug, let remoteDrug { remoteIsNewer = remoteDrug.updatedAt > localDrug.updatedAt }
            else { remoteIsNewer = localDrug == nil && remoteDrug != nil }
            let source = remoteIsNewer ? remote : local
            if let file = source.pdfs[filename] ?? local.pdfs[filename] ?? remote.pdfs[filename] {
                pdfs[filename] = file
            }
        }
        let referenced = Set(drugs.filter { $0.deletedAt == nil }.compactMap(\.pdfFilename))
        pdfs = pdfs.filter { referenced.contains($0.key) }
        let localTraces = local.traceRecords ?? []
        let remoteTraces = remote.traceRecords ?? []
        let traceRecords = newer(localTraces, remoteTraces, id: { $0.traceCode }, date: \.updatedAt)

        // Preserve concurrent stock-in, batch-edit/delete, and intake check-in deltas from the non-winning side
        // so two devices operating offline never overwrite one side's stock changes.
        let localTracesByCode = Dictionary(localTraces.map { ($0.traceCode, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteTracesByCode = Dictionary(remoteTraces.map { ($0.traceCode, $0) }, uniquingKeysWith: { first, _ in first })
        let localLogsByID = Dictionary(local.logs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteLogsByID = Dictionary(remote.logs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let schedulesByID = Dictionary(schedules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        for idx in drugs.indices where drugs[idx].deletedAt == nil {
            let drugID = drugs[idx].id
            guard let localDrug = localDrugsByID[drugID], let remoteDrug = remoteDrugsByID[drugID] else { continue }
            let remoteWon = remoteDrug.updatedAt > localDrug.updatedAt
            let winnerDrug = remoteWon ? remoteDrug : localDrug
            let loserDrug = remoteWon ? localDrug : remoteDrug
            let winnerHasTraceList = (remoteWon ? remote.traceRecords : local.traceRecords) != nil
            let winnerTraces = remoteWon ? remoteTracesByCode : localTracesByCode
            let loserTraces = remoteWon ? localTracesByCode : remoteTracesByCode
            let winnerLogs = remoteWon ? remoteLogsByID : localLogsByID
            let loserLogs = remoteWon ? localLogsByID : remoteLogsByID

            var traceDelta: Double = 0
            for (code, loserRecord) in loserTraces where loserRecord.drugID == drugID {
                if let winnerRecord = winnerTraces[code] {
                    if winnerRecord.deletedAt == nil, loserRecord.deletedAt != nil, loserRecord.updatedAt > winnerRecord.updatedAt {
                        traceDelta -= winnerRecord.addedQuantity
                    } else if winnerRecord.deletedAt == nil, loserRecord.deletedAt == nil, loserRecord.updatedAt > winnerRecord.updatedAt {
                        traceDelta += (loserRecord.addedQuantity - winnerRecord.addedQuantity)
                    }
                } else if loserRecord.deletedAt == nil {
                    // If winner came from an older package without traceRecords, only apply batches scanned after winner's snapshot.
                    if winnerHasTraceList || loserRecord.scannedAt > winnerDrug.updatedAt {
                        traceDelta += loserRecord.addedQuantity
                    }
                }
            }

            var logDelta: Double = 0
            let hasStockTracking = (drugs[idx].remainingStock != nil) || (loserDrug.remainingStock != nil && abs(traceDelta) > 0.0001)
            if hasStockTracking {
                for (logID, loserLog) in loserLogs {
                    let resolvedDrugID = loserLog.drugID ?? schedulesByID[loserLog.scheduleID]?.drugID
                    guard resolvedDrugID == drugID else { continue }
                    if let winnerLog = winnerLogs[logID] {
                        if winnerLog.status == LocalIntakeLog.statusTaken,
                           loserLog.status == LocalIntakeLog.statusCancelled,
                           loserLog.updatedAt > winnerLog.updatedAt {
                            let restored = winnerLog.stockDeducted
                                ?? loserLog.stockDeducted
                                ?? StockTracker.doseUnits(from: loserLog.dosage ?? winnerLog.dosage ?? schedulesByID[loserLog.scheduleID]?.dosage)
                                ?? 0
                            logDelta += restored
                        }
                    } else if loserLog.status == LocalIntakeLog.statusTaken, loserDrug.remainingStock != nil {
                        let deducted = loserLog.stockDeducted
                            ?? StockTracker.doseUnits(from: loserLog.dosage ?? schedulesByID[loserLog.scheduleID]?.dosage)
                            ?? 0
                        logDelta -= deducted
                    }
                }
            }

            let totalDelta = traceDelta + logDelta
            if abs(totalDelta) > 0.0001, hasStockTracking {
                let base = (drugs[idx].remainingStock?.isFinite == true) ? (drugs[idx].remainingStock ?? 0) : 0
                drugs[idx].remainingStock = max(0, ((base + totalDelta) * 100).rounded() / 100)
                drugs[idx].updatedAt = max(drugs[idx].updatedAt, .now)
                if drugs[idx].packSize == nil { drugs[idx].packSize = loserDrug.packSize }
                if (drugs[idx].stockUnit ?? "").isEmpty { drugs[idx].stockUnit = loserDrug.stockUnit }
                if (drugs[idx].drugCode ?? "").isEmpty { drugs[idx].drugCode = loserDrug.drugCode }
            }
        }

        return SyncPackage(formatVersion: 2, exportedAt: .now, drugs: drugs, schedules: schedules, logs: logs, preferences: preferences, pdfs: pdfs, traceRecords: traceRecords)
    }

    private static func apply(_ package: SyncPackage, context: ModelContext, base: URL, config: WebDAVConfig) async throws -> Int {
        var filesToDelete: [String] = []
        var filesCreated: [String] = []
        var downloadedPDFCount = 0
        let pdfDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DrugInstructions", isDirectory: true)
        let currentDrugs = try context.fetch(FetchDescriptor<LocalDrug>())
        for item in package.drugs {
            let existing = currentDrugs.first(where: { $0.id == item.id })
            let existingResolvedPath = InstructionPDFStore.resolvePath(existing?.instructionPDFURL)
            let existingHasValidPDF = existingResolvedPath != nil
            let needsPDFBackfill = item.deletedAt == nil && item.pdfFilename != nil && !existingHasValidPDF
            if let existing, existing.updatedAt >= item.updatedAt, !needsPDFBackfill { continue }
            if let deletedAt = item.deletedAt {
                let drug = existing ?? LocalDrug(id: item.id, name: item.name)
                let path = InstructionPDFStore.resolvePath(drug.instructionPDFURL)
                drug.deletedAt = deletedAt
                drug.updatedAt = item.updatedAt
                drug.instructionPDFURL = nil
                if drug.modelContext == nil { context.insert(drug) }
                if let path { filesToDelete.append(path) }
                continue
            }
            let pdfStoredValue: String?
            if let filename = item.pdfFilename {
                let leaf = URL(fileURLWithPath: filename).lastPathComponent
                if let currentPath = existingResolvedPath,
                   URL(fileURLWithPath: currentPath).lastPathComponent == leaf
                       || URL(fileURLWithPath: currentPath).lastPathComponent.hasSuffix("-\(leaf)")
                       || leaf.hasSuffix("-\(URL(fileURLWithPath: currentPath).lastPathComponent)") {
                    pdfStoredValue = InstructionPDFStore.storageValue(for: URL(fileURLWithPath: currentPath))
                } else if let data = try await downloadRemotePDF(filename: filename, inlinePDFs: package.pdfs, base: base, config: config) {
                    try FileManager.default.createDirectory(at: pdfDirectory, withIntermediateDirectories: true)
                    // Always write to a brand-new unique path so rollback never deletes an existing referenced PDF.
                    let url = pdfDirectory.appendingPathComponent("\(UUID().uuidString)-\(leaf)")
                    try data.write(to: url, options: .atomic)
                    filesCreated.append(url.path)
                    downloadedPDFCount += 1
                    pdfStoredValue = InstructionPDFStore.storageValue(for: url)
                } else {
                    pdfStoredValue = InstructionPDFStore.normalizedStoredValue(existing?.instructionPDFURL)
                }
            } else {
                pdfStoredValue = InstructionPDFStore.normalizedStoredValue(existing?.instructionPDFURL)
            }
            if let drug = existing, drug.updatedAt >= item.updatedAt {
                drug.instructionPDFURL = pdfStoredValue
                continue
            }
            let values = (name: item.name, trade: item.tradeName, approval: item.approvalNumber, company: item.companyCN,
                companyEN: item.companyEN, mah: item.mahCN, mahEN: item.mahEN, form: item.dosageForm, specification: item.specification,
                code: item.drugCode, remark: item.drugCodeRemark, half: item.halflifeHours, peak: item.tmaxHours, pdf: pdfStoredValue, customCurve: item.customCurveJSON, stock: item.remainingStock, lowStock: item.lowStockThreshold, packSize: item.packSize, stockUnit: item.stockUnit, date: item.updatedAt)
            if let drug = currentDrugs.first(where: { $0.id == item.id }) {
                let previousPDFPath = InstructionPDFStore.resolvePath(drug.instructionPDFURL)
                drug.name = values.name; drug.tradeName = values.trade; drug.approvalNumber = values.approval; drug.companyCN = values.company
                drug.companyEN = values.companyEN; drug.mahCN = values.mah; drug.mahEN = values.mahEN; drug.dosageForm = values.form
                drug.specification = values.specification; drug.drugCode = values.code; drug.drugCodeRemark = values.remark
                drug.halflifeHours = values.half; drug.tmaxHours = values.peak; drug.instructionPDFURL = values.pdf; drug.customCurveJSON = values.customCurve
                drug.remainingStock = values.stock; drug.lowStockThreshold = values.lowStock
                drug.packSize = values.packSize; drug.stockUnit = values.stockUnit
                drug.updatedAt = values.date
                drug.deletedAt = nil
                let newResolvedPath = InstructionPDFStore.resolvePath(values.pdf)
                if let previousPDFPath, previousPDFPath != newResolvedPath { filesToDelete.append(previousPDFPath) }
            } else {
                context.insert(LocalDrug(id: item.id, name: values.name, tradeName: values.trade, approvalNumber: values.approval,
                    companyCN: values.company, companyEN: values.companyEN, mahCN: values.mah, mahEN: values.mahEN, dosageForm: values.form,
                    specification: values.specification, drugCode: values.code, drugCodeRemark: values.remark, halflifeHours: values.half,
                    tmaxHours: values.peak, instructionPDFURL: values.pdf, customCurveJSON: values.customCurve, remainingStock: values.stock, lowStockThreshold: values.lowStock, packSize: values.packSize, stockUnit: values.stockUnit, updatedAt: values.date))
            }
        }
        let currentSchedules = try context.fetch(FetchDescriptor<LocalSchedule>())
        for item in package.schedules {
            if let current = currentSchedules.first(where: { $0.id == item.id }), current.updatedAt >= item.updatedAt { continue }
            if let current = currentSchedules.first(where: { $0.id == item.id }) {
                current.drugID = item.drugID; current.drugName = item.drugName; current.specification = item.specification
                current.dosage = item.dosage; current.reminderTime = item.reminderTime; current.weekdays = item.weekdays
                current.icon = item.icon; current.isArchived = item.isArchived; current.notificationEnabled = item.notificationEnabled
                current.startDate = item.startDate; current.endDate = item.endDate; current.updatedAt = item.updatedAt
                current.deletedAt = item.deletedAt
            } else {
                let schedule = LocalSchedule(id: item.id, drugID: item.drugID, drugName: item.drugName, specification: item.specification,
                    dosage: item.dosage, reminderTime: item.reminderTime, weekdays: item.weekdays, icon: item.icon,
                    isArchived: item.isArchived, notificationEnabled: item.notificationEnabled, startDate: item.startDate,
                    endDate: item.endDate, updatedAt: item.updatedAt)
                schedule.deletedAt = item.deletedAt
                context.insert(schedule)
            }
        }
        let currentLogs = try context.fetch(FetchDescriptor<LocalIntakeLog>())
        let mergedSchedules = try context.fetch(FetchDescriptor<LocalSchedule>())
        for item in package.logs {
            let existing = currentLogs.first { $0.id == item.id }
            let log = existing ?? LocalIntakeLog(id: item.id, scheduleID: item.scheduleID, actualTime: item.actualTime, status: item.status, updatedAt: item.updatedAt)
            let incomingIsNewer = existing == nil || log.updatedAt < item.updatedAt
            if existing == nil { context.insert(log) }
            if incomingIsNewer {
                log.scheduleID = item.scheduleID; log.actualTime = item.actualTime
                log.status = item.status; log.updatedAt = item.updatedAt
                if let deducted = item.stockDeducted {
                    log.stockDeducted = deducted
                }
            } else if log.stockDeducted == nil, let deducted = item.stockDeducted {
                log.stockDeducted = deducted
            }
            if let dosage = item.dosage, log.dosage == nil || log.snapshotInferred == true || incomingIsNewer {
                log.dosage = dosage; log.drugID = item.drugID; log.snapshotInferred = item.snapshotInferred
            }
            if let schedule = mergedSchedules.first(where: { $0.id == log.scheduleID }) { log.capture(schedule, inferred: true) }
        }
        if let incomingTraces = package.traceRecords {
            let currentTraces = (try? context.fetch(FetchDescriptor<LocalTraceRecord>())) ?? []
            for item in incomingTraces {
                if let existing = currentTraces.first(where: { $0.traceCode == item.traceCode }) {
                    if existing.updatedAt >= item.updatedAt { continue }
                    existing.productCode = item.productCode
                    existing.drugID = item.drugID
                    existing.drugName = item.drugName
                    existing.specification = item.specification
                    existing.pkgSpec = item.pkgSpec
                    existing.addedQuantity = item.addedQuantity
                    existing.unit = item.unit
                    existing.batchNo = item.batchNo
                    existing.produceDate = item.produceDate
                    existing.expireDate = item.expireDate
                    existing.factoryName = item.factoryName
                    existing.approvalNumber = item.approvalNumber
                    existing.source = item.source
                    existing.scannedAt = item.scannedAt
                    existing.updatedAt = item.updatedAt
                    existing.deletedAt = item.deletedAt
                } else {
                    let record = LocalTraceRecord(
                        traceCode: item.traceCode, productCode: item.productCode, drugID: item.drugID, drugName: item.drugName,
                        specification: item.specification, pkgSpec: item.pkgSpec, addedQuantity: item.addedQuantity,
                        unit: item.unit, batchNo: item.batchNo, produceDate: item.produceDate, expireDate: item.expireDate,
                        factoryName: item.factoryName, approvalNumber: item.approvalNumber, source: item.source,
                        scannedAt: item.scannedAt, updatedAt: item.updatedAt
                    )
                    record.deletedAt = item.deletedAt
                    context.insert(record)
                }
            }
        }
        let preferences = try context.fetch(FetchDescriptor<LocalPreferences>()).first
        if let preferences, preferences.effectiveNotificationsUpdatedAt < package.preferences.updatedAt {
            preferences.notificationsEnabled = package.preferences.notificationsEnabled
            preferences.remindersSyncEnabled = package.preferences.remindersSyncEnabled
            preferences.notificationsUpdatedAt = package.preferences.updatedAt
        } else if preferences == nil {
            context.insert(LocalPreferences(notificationsEnabled: package.preferences.notificationsEnabled, remindersSyncEnabled: package.preferences.remindersSyncEnabled, notificationsUpdatedAt: package.preferences.updatedAt, updatedAt: package.preferences.updatedAt))
        }
        do { try context.save() }
        catch {
            context.rollback()
            for path in filesCreated { try? FileManager.default.removeItem(atPath: path) }
            throw error
        }
        for path in Set(filesToDelete) { try? FileManager.default.removeItem(atPath: path) }
        try? await ReminderService.refresh(context: context)
        await MedicationLiveActivityManager.syncUpcoming(context: context)
        return downloadedPDFCount
    }

    private static func replaceLocal(with package: SyncPackage, context: ModelContext, base: URL, config: WebDAVConfig) async throws {
        var filesToDelete: [String] = []
        var filesCreated: [String] = []
        let pdfDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DrugInstructions", isDirectory: true)

        let currentDrugs = try context.fetch(FetchDescriptor<LocalDrug>())
        let remoteDrugIDs = Set(package.drugs.map(\.id))
        for existing in currentDrugs where !remoteDrugIDs.contains(existing.id) {
            if let path = InstructionPDFStore.resolvePath(existing.instructionPDFURL) { filesToDelete.append(path) }
            context.delete(existing)
        }
        for item in package.drugs {
            let existing = currentDrugs.first { $0.id == item.id }
            let pdfStoredValue: String?
            let newResolvedPath: String?
            if item.deletedAt == nil,
               let filename = item.pdfFilename,
               let data = try await downloadRemotePDF(filename: filename, inlinePDFs: package.pdfs, base: base, config: config) {
                try FileManager.default.createDirectory(at: pdfDirectory, withIntermediateDirectories: true)
                let leaf = URL(fileURLWithPath: filename).lastPathComponent
                // Always write to a brand-new unique path so rollback never deletes an existing referenced PDF.
                let url = pdfDirectory.appendingPathComponent("\(UUID().uuidString)-\(leaf)")
                try data.write(to: url, options: .atomic)
                filesCreated.append(url.path)
                pdfStoredValue = InstructionPDFStore.storageValue(for: url)
                newResolvedPath = url.path
            } else {
                pdfStoredValue = nil
                newResolvedPath = nil
            }
            if let drug = existing {
                if let oldPath = InstructionPDFStore.resolvePath(drug.instructionPDFURL), oldPath != newResolvedPath { filesToDelete.append(oldPath) }
                drug.name = item.name; drug.tradeName = item.tradeName; drug.approvalNumber = item.approvalNumber
                drug.companyCN = item.companyCN; drug.companyEN = item.companyEN; drug.mahCN = item.mahCN
                drug.mahEN = item.mahEN; drug.dosageForm = item.dosageForm; drug.specification = item.specification
                drug.drugCode = item.drugCode; drug.drugCodeRemark = item.drugCodeRemark
                drug.halflifeHours = item.halflifeHours; drug.tmaxHours = item.tmaxHours
                drug.instructionPDFURL = pdfStoredValue; drug.customCurveJSON = item.customCurveJSON
                drug.remainingStock = item.remainingStock; drug.lowStockThreshold = item.lowStockThreshold
                drug.packSize = item.packSize; drug.stockUnit = item.stockUnit
                drug.updatedAt = item.updatedAt; drug.deletedAt = item.deletedAt
            } else {
                let drug = LocalDrug(
                    id: item.id, name: item.name, tradeName: item.tradeName, approvalNumber: item.approvalNumber,
                    companyCN: item.companyCN, companyEN: item.companyEN, mahCN: item.mahCN, mahEN: item.mahEN,
                    dosageForm: item.dosageForm, specification: item.specification, drugCode: item.drugCode,
                    drugCodeRemark: item.drugCodeRemark, halflifeHours: item.halflifeHours, tmaxHours: item.tmaxHours,
                    instructionPDFURL: pdfStoredValue, customCurveJSON: item.customCurveJSON,
                    remainingStock: item.remainingStock, lowStockThreshold: item.lowStockThreshold,
                    packSize: item.packSize, stockUnit: item.stockUnit, updatedAt: item.updatedAt
                )
                drug.deletedAt = item.deletedAt
                context.insert(drug)
            }
        }

        let currentSchedules = try context.fetch(FetchDescriptor<LocalSchedule>())
        let remoteScheduleIDs = Set(package.schedules.map(\.id))
        for existing in currentSchedules where !remoteScheduleIDs.contains(existing.id) {
            context.delete(existing)
        }
        for item in package.schedules {
            if let current = currentSchedules.first(where: { $0.id == item.id }) {
                current.drugID = item.drugID; current.drugName = item.drugName; current.specification = item.specification
                current.dosage = item.dosage; current.reminderTime = item.reminderTime; current.weekdays = item.weekdays
                current.icon = item.icon; current.isArchived = item.isArchived; current.notificationEnabled = item.notificationEnabled
                current.startDate = item.startDate; current.endDate = item.endDate; current.updatedAt = item.updatedAt
                current.deletedAt = item.deletedAt
            } else {
                let schedule = LocalSchedule(
                    id: item.id, drugID: item.drugID, drugName: item.drugName, specification: item.specification,
                    dosage: item.dosage, reminderTime: item.reminderTime, weekdays: item.weekdays, icon: item.icon,
                    isArchived: item.isArchived, notificationEnabled: item.notificationEnabled,
                    startDate: item.startDate, endDate: item.endDate, updatedAt: item.updatedAt
                )
                schedule.deletedAt = item.deletedAt
                context.insert(schedule)
            }
        }

        let currentLogs = try context.fetch(FetchDescriptor<LocalIntakeLog>())
        let remoteLogIDs = Set(package.logs.map(\.id))
        for existing in currentLogs where !remoteLogIDs.contains(existing.id) {
            context.delete(existing)
        }
        let schedulesByID = Dictionary(
            (try context.fetch(FetchDescriptor<LocalSchedule>())).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for item in package.logs {
            let log: LocalIntakeLog
            if let existing = currentLogs.first(where: { $0.id == item.id }) {
                log = existing
                log.scheduleID = item.scheduleID; log.actualTime = item.actualTime
                log.status = item.status; log.updatedAt = item.updatedAt
            } else {
                log = LocalIntakeLog(
                    id: item.id, scheduleID: item.scheduleID, actualTime: item.actualTime,
                    status: item.status, updatedAt: item.updatedAt
                )
                context.insert(log)
            }
            log.drugID = item.drugID
            log.dosage = item.dosage
            log.snapshotInferred = item.snapshotInferred
            log.stockDeducted = item.stockDeducted
            if log.dosage == nil, let schedule = schedulesByID[log.scheduleID] {
                log.capture(schedule, inferred: true)
            }
        }

        let currentTraces = (try? context.fetch(FetchDescriptor<LocalTraceRecord>())) ?? []
        let incomingTraces = package.traceRecords ?? []
        let remoteTraceCodes = Set(incomingTraces.map(\.traceCode))
        for existing in currentTraces where !remoteTraceCodes.contains(existing.traceCode) {
            context.delete(existing)
        }
        for item in incomingTraces {
            if let existing = currentTraces.first(where: { $0.traceCode == item.traceCode }) {
                existing.productCode = item.productCode
                existing.drugID = item.drugID; existing.drugName = item.drugName
                existing.specification = item.specification; existing.pkgSpec = item.pkgSpec
                existing.addedQuantity = item.addedQuantity; existing.unit = item.unit
                existing.batchNo = item.batchNo; existing.produceDate = item.produceDate
                existing.expireDate = item.expireDate; existing.factoryName = item.factoryName
                existing.approvalNumber = item.approvalNumber; existing.source = item.source
                existing.scannedAt = item.scannedAt; existing.updatedAt = item.updatedAt
                existing.deletedAt = item.deletedAt
            } else {
                let record = LocalTraceRecord(
                    traceCode: item.traceCode, productCode: item.productCode, drugID: item.drugID, drugName: item.drugName,
                    specification: item.specification, pkgSpec: item.pkgSpec, addedQuantity: item.addedQuantity,
                    unit: item.unit, batchNo: item.batchNo, produceDate: item.produceDate, expireDate: item.expireDate,
                    factoryName: item.factoryName, approvalNumber: item.approvalNumber, source: item.source,
                    scannedAt: item.scannedAt, updatedAt: item.updatedAt
                )
                record.deletedAt = item.deletedAt
                context.insert(record)
            }
        }

        if let preferences = try context.fetch(FetchDescriptor<LocalPreferences>()).first {
            preferences.notificationsEnabled = package.preferences.notificationsEnabled
            preferences.remindersSyncEnabled = package.preferences.remindersSyncEnabled
            preferences.notificationsUpdatedAt = package.preferences.updatedAt
        } else {
            context.insert(LocalPreferences(
                notificationsEnabled: package.preferences.notificationsEnabled,
                remindersSyncEnabled: package.preferences.remindersSyncEnabled,
                notificationsUpdatedAt: package.preferences.updatedAt,
                updatedAt: package.preferences.updatedAt
            ))
        }

        do { try context.save() }
        catch {
            context.rollback()
            for path in filesCreated { try? FileManager.default.removeItem(atPath: path) }
            throw error
        }
        let createdSet = Set(filesCreated)
        for path in Set(filesToDelete) where !createdSet.contains(path) {
            try? FileManager.default.removeItem(atPath: path)
        }
        try? await ReminderService.refresh(context: context)
        await MedicationLiveActivityManager.syncUpcoming(context: context)
    }

    private static func resourceURL(base: URL, path: String) throws -> URL {
        var url = base
        for component in path.split(separator: "/") { url.append(path: String(component)) }
        return url
    }

    private static func makeCollectionIfNeeded(base: URL, remotePath: String, username: String, password: String) async throws {
        let components = remotePath.split(separator: "/").dropLast()
        guard !components.isEmpty else { return }
        var current = base
        for component in components {
            current.append(path: String(component), directoryHint: .isDirectory)
            do {
                _ = try await request(url: current, method: "MKCOL", username: username, password: password, accepted: [200, 201, 204, 405])
            } catch let error as SyncError {
                if case .status(409, _, _) = error {
                    // Parent collection is missing or inaccessible; surface the actual failing collection.
                    throw SyncError.message("创建 WebDAV 目录失败（409）：\(current.absoluteString)。请确认父目录已存在且路径拼写正确。")
                }
                throw error
            }
        }
    }

    private static func request(url: URL, method: String, body: Data? = nil, headers: [String: String] = [:], username: String, password: String, accepted: Set<Int> = [200, 201, 204]) async throws -> Data {
        try await requestWithResponse(url: url, method: method, body: body, headers: headers, username: username, password: password, accepted: accepted).data
    }

    private static func requestWithResponse(url: URL, method: String, body: Data? = nil, headers: [String: String] = [:], username: String, password: String, accepted: Set<Int> = [200, 201, 204]) async throws -> (data: Data, response: HTTPURLResponse) {
        var request = URLRequest(url: url); request.httpMethod = method; request.httpBody = body
        request.timeoutInterval = 40
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        if !username.isEmpty {
            let credentials = Data("\(username):\(password)".utf8).base64EncodedString()
            request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw SyncError.message("WebDAV 没有返回有效响应") }
        if response.statusCode == 404 { throw SyncError.notFound }
        guard accepted.contains(response.statusCode) else {
            let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines).prefix(280) ?? ""
            if response.statusCode == 403 {
                let suffix = detail.isEmpty ? "" : "\n服务器返回：\(detail)"
                throw SyncError.message("WebDAV 拒绝访问（403）。失败请求：\(method) \(url.absoluteString)。请检查远程路径和读写权限；部分服务商要求 WebDAV 专用根地址，且可能禁止 MKCOL。\(suffix)")
            }
            if response.statusCode == 401 {
                throw SyncError.message("WebDAV 认证失败（401）。失败请求：\(method) \(url.absoluteString)。请检查用户名和密码/应用专用密码。")
            }
            throw SyncError.status(response.statusCode, method: method, url: url.absoluteString)
        }
        return (data, response)
    }
}

enum SyncError: LocalizedError {
    case message(String), status(Int, method: String = "", url: String = ""), notFound
    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .status(let code, let method, let url): "WebDAV 请求失败（HTTP \(code)，\(method) \(url)）"
        case .notFound: "WebDAV 文件不存在"
        }
    }
}

extension JSONEncoder {
    static var sync: JSONEncoder {
        let value = JSONEncoder()
        value.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(date.timeIntervalSince1970)
        }
        value.outputFormatting = [.sortedKeys]
        return value
    }
}
extension JSONDecoder {
    static var sync: JSONDecoder {
        let value = JSONDecoder()
        value.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSince1970: seconds) }
            let text = try container.decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "无效的同步日期")
            }
            return date
        }
        return value
    }
}

enum CredentialLoadResult: Equatable {
    case loaded(String)
    case notFound
    case locked
    case error(OSStatus)
}

enum CredentialVault {
    static func save(_ password: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.leslie.concenter.webdav",
            kSecAttrAccount as String: account
        ]
        if password.isEmpty {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw SyncError.message("无法清除钥匙串中的密码（错误码：\(status)）")
            }
            return
        }
        let data = Data(password.utf8)
        let updateAttributes: [String: Any] = [kSecValueData as String: data]
        let updateStatus = SecItemUpdate(query as CFDictionary, updateAttributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw SyncError.message("无法安全保存 WebDAV 密码（错误码：\(addStatus)）")
            }
            return
        }
        throw SyncError.message("无法安全更新 WebDAV 密码，原密码已保留（错误码：\(updateStatus)）")
    }

    static func loadResult(account: String) -> CredentialLoadResult {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "com.leslie.concenter.webdav", kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess {
            guard let data = result as? Data, let text = String(data: data, encoding: .utf8) else {
                return .error(errSecDecode)
            }
            return .loaded(text)
        }
        if status == errSecItemNotFound {
            return .notFound
        }
        if status == errSecInteractionNotAllowed {
            return .locked
        }
        return .error(status)
    }

    static func load(account: String) -> String {
        if case .loaded(let value) = loadResult(account: account) { return value }
        return ""
    }
}

enum WebDAVAutoSyncSchedule {
    static let defaultTime = "21:00"

    static func parseTime(_ text: String) -> (hour: Int, minute: Int) {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else {
            return (21, 0)
        }
        return (parts[0], parts[1])
    }

    static func formatTime(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", max(0, min(23, hour)), max(0, min(59, minute)))
    }

    static func date(from timeString: String, on day: Date = .now, calendar: Calendar = .current) -> Date {
        let parsed = parseTime(timeString)
        let start = calendar.startOfDay(for: day)
        return calendar.date(bySettingHour: parsed.hour, minute: parsed.minute, second: 0, of: start) ?? start
    }

    static func latestScheduledDate(timeString: String, relativeTo now: Date, calendar: Calendar = .current) -> Date {
        let todaySlot = date(from: timeString, on: now, calendar: calendar)
        if todaySlot <= now { return todaySlot }
        return calendar.date(byAdding: .day, value: -1, to: todaySlot) ?? todaySlot.addingTimeInterval(-86_400)
    }

    static func nextScheduledDate(timeString: String, after now: Date, calendar: Calendar = .current) -> Date {
        let todaySlot = date(from: timeString, on: now, calendar: calendar)
        if todaySlot > now { return todaySlot }
        return calendar.date(byAdding: .day, value: 1, to: todaySlot) ?? todaySlot.addingTimeInterval(86_400)
    }

    static func isConfigured(_ preferences: LocalPreferences) -> Bool {
        !preferences.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !preferences.webDAVRemotePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isSyncDue(preferences: LocalPreferences, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard preferences.webDAVAutoSyncEnabled, isConfigured(preferences) else { return false }
        let latestSlot = latestScheduledDate(timeString: preferences.webDAVAutoSyncTime, relativeTo: now, calendar: calendar)
        guard let lastSyncedAt = preferences.lastSyncedAt else { return true }
        return lastSyncedAt < latestSlot
    }
}

@MainActor @Observable final class WebDAVSyncCoordinator {
    static let backgroundTaskIdentifier = "com.leslie.concenter.webdav.autosync"

    var isSyncing = false
    var statusMessage: String?
    var lastError: String?
    var nextAutoSyncDate: Date?

    private var container: ModelContainer?
    private var lastFailedAutoSyncAttemptAt: Date?
    private var schedulerTask: Task<Void, Never>?
    private var systemObserverTask: Task<Void, Never>?
    private let retryBackoffSeconds: TimeInterval = 15 * 60
    private let maxSleepChunkSeconds: TimeInterval = 15 * 60

    func attach(container: ModelContainer) {
        self.container = container
        configureSchedule(context: container.mainContext)
        startSystemObserversIfNeeded()
    }

    func detach() {
        schedulerTask?.cancel()
        schedulerTask = nil
        systemObserverTask?.cancel()
        systemObserverTask = nil
        container = nil
        nextAutoSyncDate = nil
    }

    func syncManual(context: ModelContext) async {
        guard !isSyncing else { return }
        guard let item = try? context.fetch(FetchDescriptor<LocalPreferences>()).first,
              WebDAVAutoSyncSchedule.isConfigured(item) else {
            lastError = "请先保存 WebDAV 设置"
            statusMessage = lastError
            return
        }
        lastFailedAutoSyncAttemptAt = nil
        await performSync(context: context, preferences: item, automatic: false)
    }

    func pullFromWebDAV(context: ModelContext, mode: WebDAVReadMode) async {
        guard !isSyncing else { return }
        guard let item = try? context.fetch(FetchDescriptor<LocalPreferences>()).first,
              WebDAVAutoSyncSchedule.isConfigured(item) else {
            lastError = "请先保存 WebDAV 设置"
            statusMessage = lastError
            return
        }
        let account = item.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines) + "|" +
            item.webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let password: String
        switch CredentialVault.loadResult(account: account) {
        case .loaded(let value):
            password = value
        case .notFound:
            password = ""
        case .locked:
            lastError = "设备锁定时无法读取钥匙串密码，请解锁后再试"
            statusMessage = lastError
            return
        case .error(let status):
            lastError = "读取系统钥匙串中的 WebDAV 密码失败（错误码：\(status)）"
            statusMessage = lastError
            return
        }

        isSyncing = true
        defer {
            isSyncing = false
            updateNextAutoSyncDate(for: item)
            scheduleBackgroundRefresh(earliestDate: nextAutoSyncDate)
        }
        do {
            let summary = try await WebDAVSyncService.pull(
                context: context,
                config: WebDAVConfig(
                    baseURL: item.webDAVURL,
                    username: item.webDAVUsername,
                    password: password,
                    remotePath: item.webDAVRemotePath
                ),
                mode: mode
            )
            item.lastPulledAt = .now
            try context.save()
            lastError = nil
            statusMessage = summary.statusText
        } catch {
            lastError = error.localizedDescription
            statusMessage = error.localizedDescription
        }
    }

    func syncIfNeeded(context: ModelContext, ignoreBackoff: Bool = false) async {
        guard !isSyncing else { return }
        guard let item = try? context.fetch(FetchDescriptor<LocalPreferences>()).first else {
            nextAutoSyncDate = nil
            return
        }
        updateNextAutoSyncDate(for: item)
        guard WebDAVAutoSyncSchedule.isSyncDue(preferences: item) else { return }
        if !ignoreBackoff, let lastFailure = lastFailedAutoSyncAttemptAt,
           Date.now.timeIntervalSince(lastFailure) < retryBackoffSeconds {
            return
        }
        await performSync(context: context, preferences: item, automatic: true)
    }

    func configureSchedule(context: ModelContext) {
        schedulerTask?.cancel()
        schedulerTask = nil
        guard let item = try? context.fetch(FetchDescriptor<LocalPreferences>()).first,
              item.webDAVAutoSyncEnabled,
              WebDAVAutoSyncSchedule.isConfigured(item) else {
            nextAutoSyncDate = nil
            scheduleBackgroundRefresh(earliestDate: nil)
            return
        }
        let next = WebDAVAutoSyncSchedule.nextScheduledDate(timeString: item.webDAVAutoSyncTime, after: .now)
        nextAutoSyncDate = next
        scheduleBackgroundRefresh(earliestDate: next)
        schedulerTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let container = self.container else { return }
                let mainContext = container.mainContext
                guard let pref = try? mainContext.fetch(FetchDescriptor<LocalPreferences>()).first,
                      pref.webDAVAutoSyncEnabled,
                      WebDAVAutoSyncSchedule.isConfigured(pref) else {
                    self.nextAutoSyncDate = nil
                    return
                }
                let target = WebDAVAutoSyncSchedule.nextScheduledDate(timeString: pref.webDAVAutoSyncTime, after: .now)
                self.nextAutoSyncDate = target
                let remaining = target.timeIntervalSinceNow
                if remaining > 1 {
                    let sleepDuration = min(remaining, self.maxSleepChunkSeconds)
                    do { try await Task.sleep(for: .seconds(sleepDuration)) }
                    catch { return }
                } else {
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                await self.syncIfNeeded(context: mainContext)
            }
        }
    }

    func handleBackgroundRefresh(container: ModelContainer? = nil) async {
        guard let activeContainer = container ?? self.container else { return }
        if self.container == nil { self.container = activeContainer }
        let context = activeContainer.mainContext
        try? await ReminderService.refresh(context: context)
        await syncIfNeeded(context: context, ignoreBackoff: true)
        configureSchedule(context: context)
    }

    private func performSync(context: ModelContext, preferences: LocalPreferences, automatic: Bool) async {
        let account = preferences.webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines) + "|" +
            preferences.webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        let passwordResult = CredentialVault.loadResult(account: account)
        let password: String
        switch passwordResult {
        case .loaded(let value):
            password = value
        case .notFound:
            password = ""
        case .locked:
            lastError = automatic ? nil : "设备锁定时无法读取钥匙串密码，请解锁后再试"
            statusMessage = automatic ? "设备锁定时无法读取钥匙串密码，解锁后将自动重试" : lastError
            return
        case .error(let status):
            if automatic { lastFailedAutoSyncAttemptAt = .now }
            lastError = "读取系统钥匙串中的 WebDAV 密码失败（错误码：\(status)）"
            statusMessage = automatic ? "自动同步失败：\(lastError!)" : lastError
            return
        }

        isSyncing = true
        defer {
            isSyncing = false
            updateNextAutoSyncDate(for: preferences)
            scheduleBackgroundRefresh(earliestDate: nextAutoSyncDate)
        }
        do {
            let date = try await WebDAVSyncService.synchronize(
                context: context,
                config: WebDAVConfig(
                    baseURL: preferences.webDAVURL,
                    username: preferences.webDAVUsername,
                    password: password,
                    remotePath: preferences.webDAVRemotePath
                )
            )
            preferences.lastSyncedAt = .now
            try context.save()
            lastFailedAutoSyncAttemptAt = nil
            lastError = nil
            statusMessage = automatic
                ? "自动同步完成：\(date)（按最后修改时间合并）"
                : "同步完成：\(date)（按最后修改时间合并）"
        } catch {
            if automatic { lastFailedAutoSyncAttemptAt = .now }
            lastError = error.localizedDescription
            statusMessage = automatic
                ? "自动同步失败：\(error.localizedDescription)"
                : error.localizedDescription
        }
    }

    private func updateNextAutoSyncDate(for preferences: LocalPreferences) {
        guard preferences.webDAVAutoSyncEnabled, WebDAVAutoSyncSchedule.isConfigured(preferences) else {
            nextAutoSyncDate = nil
            return
        }
        nextAutoSyncDate = WebDAVAutoSyncSchedule.nextScheduledDate(timeString: preferences.webDAVAutoSyncTime, after: .now)
    }

    private func scheduleBackgroundRefresh(earliestDate: Date?) {
        #if os(iOS) || os(visionOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
        guard let earliestDate else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        request.earliestBeginDate = earliestDate
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in
            // Ignored on Simulator or when Background App Refresh is disabled in system settings.
        }
        #endif
    }

    private func startSystemObserversIfNeeded() {
        guard systemObserverTask == nil else { return }
        systemObserverTask = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor [weak self] in
                    for await _ in NotificationCenter.default.notifications(named: .NSCalendarDayChanged) {
                        guard let self, let container = self.container else { return }
                        try? await ReminderService.refresh(context: container.mainContext)
                        await self.syncIfNeeded(context: container.mainContext)
                        self.configureSchedule(context: container.mainContext)
                    }
                }
                #if os(macOS)
                group.addTask { @MainActor [weak self] in
                    for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.didWakeNotification) {
                        guard let self, let container = self.container else { return }
                        try? await ReminderService.refresh(context: container.mainContext)
                        await self.syncIfNeeded(context: container.mainContext)
                        self.configureSchedule(context: container.mainContext)
                    }
                }
                #endif
            }
        }
    }
}
