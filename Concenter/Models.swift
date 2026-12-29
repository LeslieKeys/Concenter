import Foundation
import SwiftData

@Model final class LocalDrug {
    @Attribute(.unique) var id: Int
    var name: String
    var tradeName: String?
    var approvalNumber: String?
    var companyCN: String?
    var companyEN: String?
    var mahCN: String?
    var mahEN: String?
    var dosageForm: String?
    var specification: String?
    var drugCode: String?
    var drugCodeRemark: String?
    var halflifeHours: Double?
    var tmaxHours: Double?
    var instructionPDFURL: String?
    var customCurveJSON: String? = nil
    var remainingStock: Double? = nil
    var lowStockThreshold: Double? = nil
    var packSize: Double? = nil
    var stockUnit: String? = nil
    var updatedAt: Date
    var deletedAt: Date? = nil

    init(id: Int = Int.random(in: 1...Int.max), name: String, tradeName: String? = nil, approvalNumber: String? = nil,
         companyCN: String? = nil, companyEN: String? = nil, mahCN: String? = nil, mahEN: String? = nil,
         dosageForm: String? = nil, specification: String? = nil, drugCode: String? = nil, drugCodeRemark: String? = nil,
         halflifeHours: Double? = nil, tmaxHours: Double? = nil, instructionPDFURL: String? = nil,
         customCurveJSON: String? = nil, remainingStock: Double? = nil, lowStockThreshold: Double? = nil,
         packSize: Double? = nil, stockUnit: String? = nil, updatedAt: Date = .now) {
        self.id = id; self.name = name; self.tradeName = tradeName; self.approvalNumber = approvalNumber
        self.companyCN = companyCN; self.companyEN = companyEN; self.mahCN = mahCN; self.mahEN = mahEN
        self.dosageForm = dosageForm; self.specification = specification; self.drugCode = drugCode
        self.drugCodeRemark = drugCodeRemark; self.halflifeHours = halflifeHours; self.tmaxHours = tmaxHours
        self.instructionPDFURL = instructionPDFURL; self.customCurveJSON = customCurveJSON
        self.remainingStock = remainingStock; self.lowStockThreshold = lowStockThreshold
        self.packSize = packSize; self.stockUnit = stockUnit
        self.updatedAt = updatedAt
    }

    var displayName: String { [name, tradeName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    var customCurve: CustomPKCurve? { CustomPKCurve.decode(from: customCurveJSON) }
    var isLowStock: Bool {
        guard let stock = remainingStock, stock.isFinite else { return false }
        let threshold = (lowStockThreshold?.isFinite == true && (lowStockThreshold ?? 0) >= 0) ? (lowStockThreshold ?? 5) : 5
        return stock <= threshold
    }
}

@Model final class LocalSchedule {
    @Attribute(.unique) var id: Int
    var drugID: Int?
    var drugName: String
    var specification: String
    var dosage: String
    var reminderTime: String
    var weekdays: String
    var icon: String
    var isArchived: Bool
    var notificationEnabled: Bool
    var startDate: String?
    var endDate: String?
    var updatedAt: Date
    var deletedAt: Date? = nil

    init(id: Int = Int.random(in: 1...Int.max), drugID: Int? = nil, drugName: String, specification: String = "", dosage: String,
         reminderTime: String, weekdays: String = "1,2,3,4,5,6,7", icon: String = "favorite", isArchived: Bool = false,
         notificationEnabled: Bool = true, startDate: String? = nil, endDate: String? = nil, updatedAt: Date = .now) {
        self.id = id; self.drugID = drugID; self.drugName = drugName; self.specification = specification
        self.dosage = dosage; self.reminderTime = reminderTime; self.weekdays = weekdays; self.icon = icon
        self.isArchived = isArchived; self.notificationEnabled = notificationEnabled
        self.startDate = startDate; self.endDate = endDate
        self.updatedAt = updatedAt
    }
    var weekdaySet: Set<Int> { Set(weekdays.split(separator: ",").compactMap { Int($0) }) }
    var isSingleDay: Bool {
        guard let startDate, let endDate, !startDate.isEmpty else { return false }
        return startDate == endDate
    }

    func nextOccurrence(after date: Date, calendar: Calendar = .current) -> Date? {
        guard deletedAt == nil, !isArchived else { return nil }
        let parts = reminderTime.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        var day = calendar.startOfDay(for: date)
        if let startDate, let start = Self.localDate(startDate, calendar: calendar) { day = max(day, start) }
        let end = endDate.flatMap { Self.localDate($0, calendar: calendar) }
        for offset in 0..<8 {
            guard let candidateDay = calendar.date(byAdding: .day, value: offset, to: day) else { continue }
            if let end, candidateDay > end { return nil }
            let weekday = (calendar.component(.weekday, from: candidateDay) + 5) % 7 + 1
            guard weekdaySet.isEmpty || weekdaySet.contains(weekday),
                  let candidate = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: candidateDay),
                  candidate > date else { continue }
            return candidate
        }
        return nil
    }

    static func localDate(_ text: String, calendar: Calendar = .current) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        let parts: [Int]
        if normalized.count == 8, normalized.allSatisfy(\.isNumber),
           let y = Int(normalized.prefix(4)),
           let m = Int(normalized.dropFirst(4).prefix(2)),
           let d = Int(normalized.suffix(2)) {
            parts = [y, m, d]
        } else {
            let splitParts = normalized.split(separator: "-")
            guard splitParts.count == 3 else { return nil }
            let nums = splitParts.compactMap { Int($0) }
            guard nums.count == 3 else { return nil }
            parts = nums
        }
        guard (1970...2200).contains(parts[0]),
              (1...12).contains(parts[1]),
              (1...31).contains(parts[2]) else { return nil }
        let comps = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        guard let date = calendar.date(from: comps) else { return nil }
        // Verify round-trip components so invalid dates like 2027-02-31 never overflow into March.
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == parts[0], check.month == parts[1], check.day == parts[2] else { return nil }
        return date
    }
}

@Model final class LocalIntakeLog {
    static let statusTaken = "taken"
    static let statusCancelled = "cancelled"

    @Attribute(.unique) var id: UUID
    var scheduleID: Int
    var actualTime: String
    var status: String
    var drugID: Int? = nil
    var dosage: String? = nil
    var snapshotInferred: Bool? = nil
    var stockDeducted: Double? = nil
    var updatedAt: Date
    init(id: UUID = UUID(), scheduleID: Int, actualTime: String, status: String = LocalIntakeLog.statusTaken, updatedAt: Date = .now) {
        self.id = id; self.scheduleID = scheduleID; self.actualTime = actualTime; self.status = status
        self.updatedAt = updatedAt
    }
    var isTaken: Bool { status == Self.statusTaken }
    var date: Date { ISO8601DateFormatter().date(from: actualTime) ?? .distantPast }

    func capture(_ schedule: LocalSchedule, inferred: Bool = false) {
        guard dosage == nil else { return }
        drugID = schedule.drugID
        dosage = schedule.dosage
        snapshotInferred = inferred
    }
}

@Model final class LocalPreferences {
    @Attribute(.unique) var key: String
    var notificationsEnabled: Bool
    var updatedAt: Date
    var webDAVURL: String
    var webDAVUsername: String
    // Retained for compatibility with existing stores; credentials are stored only in Keychain.
    var webDAVPassword: String
    var webDAVRemotePath: String
    // Retained for compatibility with existing SwiftData stores and WebDAV packages.
    var remindersSyncEnabled: Bool
    var lastSyncedAt: Date?
    var lastPulledAt: Date? = nil
    var notificationsUpdatedAt: Date? = nil
    var drugInteractionCheckEnabled: Bool = true
    var webDAVAutoSyncEnabled: Bool = false
    var webDAVAutoSyncTime: String = "21:00"
    init(key: String = "default", notificationsEnabled: Bool = true, webDAVURL: String = "", webDAVUsername: String = "", webDAVPassword: String = "", webDAVRemotePath: String = "Concenter/concenter-sync.json", remindersSyncEnabled: Bool = false, lastSyncedAt: Date? = nil, lastPulledAt: Date? = nil, notificationsUpdatedAt: Date? = nil, webDAVAutoSyncEnabled: Bool = false, webDAVAutoSyncTime: String = "21:00", updatedAt: Date = .now) {
        self.key = key; self.notificationsEnabled = notificationsEnabled; self.webDAVURL = webDAVURL
        self.webDAVUsername = webDAVUsername; self.webDAVPassword = ""
        self.webDAVRemotePath = webDAVRemotePath; self.remindersSyncEnabled = remindersSyncEnabled
        self.lastSyncedAt = lastSyncedAt; self.lastPulledAt = lastPulledAt
        self.notificationsUpdatedAt = notificationsUpdatedAt ?? updatedAt
        self.webDAVAutoSyncEnabled = webDAVAutoSyncEnabled
        self.webDAVAutoSyncTime = webDAVAutoSyncTime; self.updatedAt = updatedAt
    }

    var effectiveNotificationsUpdatedAt: Date {
        notificationsUpdatedAt ?? updatedAt
    }
}

@Model final class LocalCaseRecord {
    @Attribute(.unique) var id: UUID
    var date: Date
    var time: String
    var department: String
    var chiefComplaint: String
    var diagnosis: String
    var prescriptions: String
    var hospital: String
    var physician: String
    init(id: UUID = UUID(), date: Date, time: String, department: String, chiefComplaint: String,
         diagnosis: String, prescriptions: String, hospital: String, physician: String) {
        self.id = id; self.date = date; self.time = time; self.department = department
        self.chiefComplaint = chiefComplaint; self.diagnosis = diagnosis; self.prescriptions = prescriptions
        self.hospital = hospital; self.physician = physician
    }
}

@Model final class LocalTraceRecord {
    @Attribute(.unique) var traceCode: String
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

    init(traceCode: String, productCode: String? = nil, drugID: Int? = nil, drugName: String, specification: String = "",
         pkgSpec: String = "", addedQuantity: Double, unit: String = "",
         batchNo: String? = nil, produceDate: String? = nil, expireDate: String? = nil,
         factoryName: String? = nil, approvalNumber: String? = nil,
         source: String = "local", scannedAt: Date = .now, updatedAt: Date = .now) {
        self.traceCode = traceCode
        self.productCode = productCode
        self.drugID = drugID
        self.drugName = drugName
        self.specification = specification
        self.pkgSpec = pkgSpec
        self.addedQuantity = addedQuantity
        self.unit = unit
        self.batchNo = batchNo
        self.produceDate = produceDate
        self.expireDate = expireDate
        self.factoryName = factoryName
        self.approvalNumber = approvalNumber
        self.source = source
        self.scannedAt = scannedAt
        self.updatedAt = updatedAt
    }

    var expiryDateValue: Date? {
        guard let expireDate, !expireDate.isEmpty else { return nil }
        return LocalSchedule.localDate(expireDate)
    }

    var isExpired: Bool {
        guard let exp = expiryDateValue else { return false }
        return exp < Calendar.current.startOfDay(for: .now)
    }

    var isExpiringSoon: Bool {
        guard let exp = expiryDateValue, !isExpired else { return false }
        let threshold = Calendar.current.date(byAdding: .day, value: 30, to: Calendar.current.startOfDay(for: .now)) ?? .now
        return exp <= threshold
    }
}

enum DosageFormIcon {
    static func symbol(_ form: String?) -> String {
        let value = (form ?? "").lowercased()
        if ["喷", "气雾", "吸入", "inhaler", "spray"].contains(where: value.contains) { return "lungs.fill" }
        if ["滴眼", "滴鼻", "滴耳", "滴剂"].contains(where: value.contains) { return "drop.fill" }
        if ["注射", "针", "inject"].contains(where: value.contains) { return "syringe.fill" }
        if ["软膏", "乳膏", "外用", "贴"].contains(where: value.contains) { return "bandage.fill" }
        if ["糖浆", "口服液", "溶液", "液"].contains(where: value.contains) { return "waterbottle.fill" }
        if ["胶囊", "capsule"].contains(where: value.contains) { return "pills.fill" }
        if ["片", "丸", "颗粒", "散"].contains(where: value.contains) { return "pills.fill" }
        return "cross.case.fill"
    }
}

@MainActor struct Drug: Codable, Identifiable, Hashable {
    let id: Int
    var name: String
    var tradeName: String?
    var approvalNumber: String?
    var companyCN: String?
    var companyEN: String?
    var mahCN: String?
    var mahEN: String?
    var dosageForm: String?
    var specification: String?
    var drugCode: String?
    var drugCodeRemark: String?
    var halflifeHours: Double?
    var tmaxHours: Double?
    var instructionPDFURL: String?
    var customCurveJSON: String?
    var remainingStock: Double?
    var lowStockThreshold: Double?
    var packSize: Double?
    var stockUnit: String?

    enum CodingKeys: String, CodingKey {
        case id, name, specification
        case tradeName = "trade_name"
        case approvalNumber = "approval_number"
        case companyCN = "company_cn"
        case companyEN = "company_en"
        case mahCN = "mah_cn"
        case mahEN = "mah_en"
        case dosageForm = "dosage_form"
        case drugCode = "drug_code"
        case drugCodeRemark = "drug_code_remark"
        case halflifeHours = "halflife_hours"
        case tmaxHours = "tmax_hours"
        case instructionPDFURL = "instruction_pdf_url"
        case customCurveJSON = "custom_curve_json"
        case remainingStock = "remaining_stock"
        case lowStockThreshold = "low_stock_threshold"
        case packSize = "pack_size"
        case stockUnit = "stock_unit"
    }

    var displayName: String { [name, tradeName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
    var customCurve: CustomPKCurve? { CustomPKCurve.decode(from: customCurveJSON) }
    var hasCurveModel: Bool { customCurve != nil || ((halflifeHours ?? 0) > 0 && (tmaxHours ?? 0) > 0) }
    var isLowStock: Bool {
        guard let stock = remainingStock, stock.isFinite else { return false }
        let threshold = (lowStockThreshold?.isFinite == true && (lowStockThreshold ?? 0) >= 0) ? (lowStockThreshold ?? 5) : 5
        return stock <= threshold
    }

    init(local: LocalDrug) {
        id = local.id; name = local.name; tradeName = local.tradeName; approvalNumber = local.approvalNumber
        companyCN = local.companyCN; companyEN = local.companyEN; mahCN = local.mahCN; mahEN = local.mahEN
        dosageForm = local.dosageForm; specification = local.specification; drugCode = local.drugCode
        drugCodeRemark = local.drugCodeRemark; halflifeHours = local.halflifeHours; tmaxHours = local.tmaxHours
        instructionPDFURL = local.instructionPDFURL; customCurveJSON = local.customCurveJSON
        remainingStock = local.remainingStock; lowStockThreshold = local.lowStockThreshold
        packSize = local.packSize; stockUnit = local.stockUnit
    }

    init(id: Int, name: String, tradeName: String? = nil, approvalNumber: String? = nil,
         companyCN: String? = nil, dosageForm: String? = nil, specification: String? = nil,
         halflifeHours: Double? = nil, tmaxHours: Double? = nil, customCurveJSON: String? = nil,
         remainingStock: Double? = nil, lowStockThreshold: Double? = nil,
         packSize: Double? = nil, stockUnit: String? = nil) {
        self.id = id; self.name = name; self.tradeName = tradeName; self.approvalNumber = approvalNumber
        self.companyCN = companyCN; self.dosageForm = dosageForm; self.specification = specification
        self.halflifeHours = halflifeHours; self.tmaxHours = tmaxHours
        self.companyEN = nil; self.mahCN = nil; self.mahEN = nil; self.drugCode = nil
        self.drugCodeRemark = nil; self.instructionPDFURL = nil; self.customCurveJSON = customCurveJSON
        self.remainingStock = remainingStock; self.lowStockThreshold = lowStockThreshold
        self.packSize = packSize; self.stockUnit = stockUnit
    }
}

struct AppSettings {
    var notificationsEnabled: Bool
}

enum StockTracker {
    /// Parses the numeric dose quantity from a dosage string (e.g., "2片/次" -> 2, "半片" -> 0.5).
    /// Returns `nil` when unparseable so stock is never silently corrupted by assuming 1 unit.
    static func doseUnits(from dosage: String?) -> Double? {
        guard let dosage, !dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        if let parsed = DoseAmount.parse(dosage) {
            return parsed.value
        }
        return nil
    }

    /// Deducts stock for a check-in and returns the actual amount deducted (clamped at 0)
    /// so cancelling the check-in restores only what was actually deducted.
    @discardableResult
    static func deductStock(forDrugID drugID: Int?, dosage: String?, context: ModelContext) -> Double {
        guard let drugID, let amount = doseUnits(from: dosage), amount > 0 else { return 0 }
        guard let drugs = try? context.fetch(FetchDescriptor<LocalDrug>()),
              let drug = drugs.first(where: { $0.id == drugID && $0.deletedAt == nil }),
              let current = drug.remainingStock, current.isFinite, current > 0 else { return 0 }
        let actualDeducted = min(current, amount)
        let updated = max(0, ((current - actualDeducted) * 100).rounded() / 100)
        drug.remainingStock = updated
        drug.updatedAt = .now
        return (actualDeducted * 100).rounded() / 100
    }

    /// Restores stock when a check-in is cancelled, using the exact recorded deduction if present.
    @discardableResult
    static func restoreStock(forDrugID drugID: Int?, recordedDeduction: Double?, fallbackDosage: String?, context: ModelContext) -> Double {
        guard let drugID else { return 0 }
        let amountToRestore: Double
        if let recorded = recordedDeduction, recorded.isFinite {
            guard recorded > 0 else { return 0 }
            amountToRestore = recorded
        } else if let parsed = doseUnits(from: fallbackDosage), parsed > 0 {
            amountToRestore = parsed
        } else {
            return 0
        }
        guard let drugs = try? context.fetch(FetchDescriptor<LocalDrug>()),
              let drug = drugs.first(where: { $0.id == drugID && $0.deletedAt == nil }),
              let current = drug.remainingStock, current.isFinite else { return 0 }
        let updated = ((current + amountToRestore) * 100).rounded() / 100
        drug.remainingStock = updated
        drug.updatedAt = .now
        return amountToRestore
    }

    /// Formats a Date into a locale-independent 24-hour "HH:mm" string (safe under 12-hour locales).
    static func format24HourTime(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        let hour = min(max(components.hour ?? 0, 0), 23)
        let minute = min(max(components.minute ?? 0, 0), 59)
        return String(format: "%02d:%02d", hour, minute)
    }
}

/// Manages drug instruction PDFs using relative filenames inside `Application Support/DrugInstructions/`
/// so references survive iOS sandbox container UUID changes across app updates.
enum InstructionPDFStore {
    nonisolated static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DrugInstructions", isDirectory: true)
    }

    nonisolated static func storageValue(for fileURL: URL) -> String {
        fileURL.lastPathComponent
    }

    nonisolated static func normalizedStoredValue(_ stored: String?) -> String? {
        guard let stored = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty else { return nil }
        let leaf = URL(fileURLWithPath: stored).lastPathComponent
        return leaf.isEmpty ? nil : leaf
    }

    nonisolated static func resolveURL(_ stored: String?) -> URL? {
        guard let stored = stored?.trimmingCharacters(in: .whitespacesAndNewlines), !stored.isEmpty else { return nil }
        let fm = FileManager.default
        let leaf = URL(fileURLWithPath: stored).lastPathComponent
        if !leaf.isEmpty {
            let candidate = directory.appendingPathComponent(leaf).standardizedFileURL
            if fm.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        // Fallback for any legacy absolute path still valid in the current container.
        if stored.hasPrefix("/") {
            let legacy = URL(fileURLWithPath: stored).standardizedFileURL
            if fm.fileExists(atPath: legacy.path) {
                return legacy
            }
        }
        return nil
    }

    nonisolated static func resolvePath(_ stored: String?) -> String? {
        resolveURL(stored)?.path
    }
}
