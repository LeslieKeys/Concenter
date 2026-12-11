import CryptoKit
import Foundation
import SwiftData

/// AliHealth (码上放心) TOP Open API configuration for drug traceability code lookup
/// API reference: https://open.alitrip.com/docs/api.htm?apiId=48561
struct AliHealthTraceConfig: Equatable {
    static let defaultGateway = "https://eco.taobao.com/router/rest"
    static let defaultMethod = "alibaba.alihealth.drugtrace.top.lsyd.query.codedetail"
    static let secretAccount = "alihealth-app-secret"

    private static let appKeyKey = "concenter.alihealth.appKey"
    private static let refEntIDKey = "concenter.alihealth.refEntID"
    private static let methodKey = "concenter.alihealth.method"
    private static let gatewayKey = "concenter.alihealth.gateway"

    var appKey: String
    var appSecret: String
    var refEntID: String
    var method: String
    var gateway: String

    var isConfigured: Bool {
        !appKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !appSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !refEntID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var effectiveMethod: String {
        let trimmed = method.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultMethod : trimmed
    }

    var effectiveGateway: String {
        let trimmed = gateway.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? Self.defaultGateway : trimmed
    }

    static func load() -> AliHealthTraceConfig {
        let defaults = UserDefaults.standard
        return AliHealthTraceConfig(
            appKey: defaults.string(forKey: appKeyKey) ?? "",
            appSecret: CredentialVault.load(account: secretAccount),
            refEntID: defaults.string(forKey: refEntIDKey) ?? "",
            method: defaults.string(forKey: methodKey) ?? defaultMethod,
            gateway: defaults.string(forKey: gatewayKey) ?? defaultGateway
        )
    }

    func save() throws {
        let defaults = UserDefaults.standard
        defaults.set(appKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.appKeyKey)
        defaults.set(refEntID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.refEntIDKey)
        defaults.set(effectiveMethod, forKey: Self.methodKey)
        defaults.set(effectiveGateway, forKey: Self.gatewayKey)
        try CredentialVault.save(appSecret.trimmingCharacters(in: .whitespacesAndNewlines), account: Self.secretAccount)
    }
}

struct DrugTraceInfo: Equatable {
    var traceCode: String
    var drugName: String?
    var tradeName: String?
    var specification: String?
    var pkgSpec: String?
    var dosageForm: String?
    var approvalNumber: String?
    var factoryName: String?
    var batchNo: String?
    var produceDate: String?
    var expireDate: String?
    var codeStatus: String?
    var parsedPackSize: Double?
    var parsedUnit: String?
    var source: String
}

enum DrugTraceError: LocalizedError, Equatable {
    case notConfigured
    case invalidCode
    case invalidGatewayURL
    case networkError(String)
    case apiError(code: String, message: String)
    case emptyResult

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "未配置阿里健康（码上放心）追溯码接口，已切换为本地智能匹配。"
        case .invalidCode:
            return "无法识别有效的药品追溯码或条码。"
        case .invalidGatewayURL:
            return "阿里健康 API 网关地址无效。"
        case .networkError(let text):
            return "追溯码查询失败：\(text)"
        case .apiError(let code, let message):
            return "阿里健康接口返回错误（\(code)）：\(message)"
        case .emptyResult:
            return "未查到该追溯码的药品详情，请手动选择或新建药品。"
        }
    }
}

enum AliHealthTraceClient {
    /// TOP API MD5 signature: MD5(appSecret + sorted(k1v1k2v2...) + appSecret).uppercased()
    nonisolated static func signTOPParameters(_ params: [String: String], appSecret: String) -> String {
        let sorted = params
            .filter { $0.key != "sign" && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
        var raw = appSecret
        for (key, value) in sorted {
            raw += key + value
        }
        raw += appSecret
        let digest = Insecure.MD5.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    static func queryCodeDetail(code rawCode: String, config: AliHealthTraceConfig? = nil) async throws -> DrugTraceInfo {
        let config = config ?? AliHealthTraceConfig.load()
        let code = DrugTraceHelper.normalizeCode(rawCode)
        guard !code.isEmpty else { throw DrugTraceError.invalidCode }
        guard config.isConfigured else { throw DrugTraceError.notConfigured }
        guard let url = URL(string: config.effectiveGateway) else { throw DrugTraceError.invalidGatewayURL }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var params: [String: String] = [
            "method": config.effectiveMethod,
            "app_key": config.appKey.trimmingCharacters(in: .whitespacesAndNewlines),
            "timestamp": formatter.string(from: .now),
            "v": "2.0",
            "sign_method": "md5",
            "format": "json",
            "ref_ent_id": config.refEntID.trimmingCharacters(in: .whitespacesAndNewlines),
            "code": code
        ]
        params["sign"] = signTOPParameters(params, appSecret: config.appSecret.trimmingCharacters(in: .whitespacesAndNewlines))

        var components = URLComponents()
        components.queryItems = params.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        let bodyString = components.percentEncodedQuery ?? ""

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(bodyString.utf8)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw DrugTraceError.networkError(error.localizedDescription)
        }

        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw DrugTraceError.networkError("HTTP \(http.statusCode)")
        }

        return try parseTOPResponse(data: data, traceCode: code)
    }

    /// Parses AliHealth TOP API JSON response (`CodeFullInfoDto` / `drug_ent_base_dto` / `code_produce_info_dto`).
    nonisolated static func parseTOPResponse(data: Data, traceCode: String) throws -> DrugTraceInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DrugTraceError.networkError("接口返回内容不是有效 JSON")
        }

        if let err = root["error_response"] as? [String: Any] {
            let code = stringValue(err["sub_code"]) ?? stringValue(err["code"]) ?? "ERROR"
            let msg = stringValue(err["sub_msg"]) ?? stringValue(err["msg"]) ?? "未知错误"
            throw DrugTraceError.apiError(code: code, message: msg)
        }

        // Flatten all nested dictionaries to locate CodeFullInfoDto fields regardless of wrapper key name
        var collected: [String: String] = [:]
        collectStrings(from: root, into: &collected)

        let drugName = firstNonEmpty(collected, keys: ["drug_name", "physic_name", "common_name", "prod_name"])
        let tradeName = firstNonEmpty(collected, keys: ["trade_name", "brand_name"])
        let spec = firstNonEmpty(collected, keys: ["spec", "prepn_spec", "physic_spec", "drug_spec"])
        let pkgSpec = firstNonEmpty(collected, keys: ["pkg_spec", "pkg_spec_crit", "pack_spec", "package_spec"])
        let dosageForm = firstNonEmpty(collected, keys: ["dosage_form", "prepn_type_desc", "physic_type_desc"])
        let approvalNo = firstNonEmpty(collected, keys: ["approval_license_no", "approve_no", "approval_no", "approval_number"])
        let factoryName = firstNonEmpty(collected, keys: ["factory_name", "produce_ent_name", "ent_name", "ref_ent_name"])
        let batchNo = firstNonEmpty(collected, keys: ["batch_no", "produce_batch_no", "batch_number"])
        let produceDate = normalizeDateString(firstNonEmpty(collected, keys: ["produce_date", "prod_date"]))
        let expireDate = normalizeDateString(firstNonEmpty(collected, keys: ["expire_date", "exprie_date", "valid_end_date", "expiry_date"]))
        let codeStatus = firstNonEmpty(collected, keys: ["code_status", "status", "code_active_status"])

        if drugName == nil && approvalNo == nil && pkgSpec == nil && spec == nil && batchNo == nil {
            if let responseMessage = firstNonEmpty(collected, keys: ["msg_info", "response_msg", "message"]) {
                let responseCode = firstNonEmpty(collected, keys: ["msg_code", "response_code"]) ?? "EMPTY"
                throw DrugTraceError.apiError(code: responseCode, message: responseMessage)
            }
            throw DrugTraceError.emptyResult
        }

        let parsed = DrugTraceHelper.parsePackSpec(pkgSpec, specification: spec, dosageForm: dosageForm)
        return DrugTraceInfo(
            traceCode: traceCode,
            drugName: drugName,
            tradeName: tradeName,
            specification: spec,
            pkgSpec: pkgSpec,
            dosageForm: dosageForm,
            approvalNumber: approvalNo,
            factoryName: factoryName,
            batchNo: batchNo,
            produceDate: produceDate,
            expireDate: expireDate,
            codeStatus: codeStatus,
            parsedPackSize: parsed.quantity,
            parsedUnit: parsed.unit,
            source: "alihealth"
        )
    }

    nonisolated private static func collectStrings(from value: Any, into dict: inout [String: String]) {
        if let map = value as? [String: Any] {
            for (k, v) in map {
                let lower = k.lowercased()
                if let str = stringValue(v), !str.isEmpty, dict[lower] == nil {
                    dict[lower] = str
                } else {
                    collectStrings(from: v, into: &dict)
                }
            }
        } else if let array = value as? [Any] {
            for item in array {
                collectStrings(from: item, into: &dict)
            }
        }
    }

    nonisolated private static func stringValue(_ value: Any?) -> String? {
        if let s = value as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return nil }
            return n.stringValue
        }
        return nil
    }

    nonisolated private static func firstNonEmpty(_ dict: [String: String], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key], !value.isEmpty { return value }
        }
        return nil
    }

    nonisolated static func normalizeDateString(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        // "2027-08-31 00:00:00" -> "2027-08-31"
        if raw.count >= 10, let first = raw.split(separator: " ").first, first.contains("-") || first.contains("/") {
            let normalized = String(first).replacingOccurrences(of: "/", with: "-")
            if normalized.count == 10 { return normalized }
        }
        // "20270831" -> "2027-08-31"
        if raw.count == 8, raw.allSatisfy(\.isNumber) {
            let y = raw.prefix(4)
            let m = raw.dropFirst(4).prefix(2)
            let d = raw.dropFirst(6).prefix(2)
            return "\(y)-\(m)-\(d)"
        }
        return raw
    }
}

enum DrugTraceHelper {
    /// Normalizes a scanned barcode / QR payload into a clean 20-digit China drug traceability code or barcode.
    nonisolated static func normalizeCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 1. Check URL query parameters like ?code=81234567890123456789
        if let components = URLComponents(string: trimmed), let items = components.queryItems {
            for name in ["code", "traceCode", "trace_code", "drugCode", "c"] {
                if let val = items.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty {
                    let digitsOnly = val.filter(\.isNumber)
                    if digitsOnly.count == 20 { return digitsOnly }
                    return val
                }
            }
        }

        // 2. Extract 20-digit China drug traceability code (e.g., 81234567890123456789)
        if let regex = try? NSRegularExpression(pattern: "(?<!\\d)(\\d{20})(?!\\d)") {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               let swiftRange = Range(match.range(at: 1), in: trimmed) {
                return String(trimmed[swiftRange])
            }
        }

        // 3. Pure numeric barcode (EAN-13 / EAN-8 / GS1) after removing spaces/hyphens
        let compact = trimmed.replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        if compact.allSatisfy(\.isNumber), compact.count >= 8 {
            return compact
        }

        return trimmed
    }

    nonisolated static func isChina20DigitTraceCode(_ code: String) -> Bool {
        code.count == 20 && code.allSatisfy(\.isNumber)
    }

    /// First 7 digits of a China 20-digit drug traceability code identify the drug + packaging specification.
    nonisolated static func tracePrefix7(_ code: String) -> String? {
        let normalized = normalizeCode(code)
        guard isChina20DigitTraceCode(normalized) else { return nil }
        return String(normalized.prefix(7))
    }

    /// Parses package quantity and stock unit from Chinese pharmaceutical packaging specs:
    /// Examples:
    /// - "10mg*14片/盒" -> (14, "片")
    /// - "18mg×30片/瓶" -> (30, "片")
    /// - "12片/板*2板/盒" -> (24, "片")
    /// - "120揿/瓶" -> (120, "揿")
    /// - "100ml/瓶" -> (100, "ml")
    /// - "9袋/盒" -> (9, "袋")
    nonisolated static func parsePackSpec(_ pkgSpec: String?, specification: String? = nil, dosageForm: String? = nil) -> (quantity: Double?, unit: String?) {
        let candidates = [pkgSpec, specification].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let unitPattern = "(片|粒|袋|支|丸|揿|喷|贴|颗|枚|吸|包|瓶|ml|mL|ML|毫升|g|克)"

        for text in candidates {
            // Pattern A: multi-blister e.g. "12片/板*2板/盒" or "12片×2板" or "10粒x3板/盒"
            if let multiRegex = try? NSRegularExpression(
                pattern: "(\\d+(?:\\.\\d+)?)\\s*\(unitPattern)(?:/[板排联瓶支])?\\s*[\\*×xX]\\s*(\\d+(?:\\.\\d+)?)\\s*[板排联瓶支盒袋]?"
            ) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                if let match = multiRegex.firstMatch(in: text, range: range),
                   let r1 = Range(match.range(at: 1), in: text),
                   let rUnit = Range(match.range(at: 2), in: text),
                   let r2 = Range(match.range(at: 3), in: text),
                   let v1 = Double(text[r1]),
                   let v2 = Double(text[r2]),
                   v1 > 0, v2 > 0 {
                    let unit = normalizeUnit(String(text[rUnit]))
                    return (((v1 * v2) * 100).rounded() / 100, unit)
                }
            }

            // Pattern B: direct count with unit e.g. "10mg*14片/盒", "30片/瓶", "120揿/瓶", "9袋/盒"
            if let directRegex = try? NSRegularExpression(
                pattern: "(\\d+(?:\\.\\d+)?)\\s*\(unitPattern)(?=\\s*(?:/[盒瓶支袋板桶听罐箱]|$|[,，;；)）]))"
            ) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                let matches = directRegex.matches(in: text, range: range)
                // Prefer the match that isn't a strength unit (mg/ug) and prefer the last count match (after *)
                if let match = matches.last,
                   let rQty = Range(match.range(at: 1), in: text),
                   let rUnit = Range(match.range(at: 2), in: text),
                   let qty = Double(text[rQty]), qty > 0 {
                    let unit = normalizeUnit(String(text[rUnit]))
                    return ((qty * 100).rounded() / 100, unit)
                }
            }
        }

        return (nil, inferUnit(from: dosageForm))
    }

    nonisolated static func normalizeUnit(_ raw: String) -> String {
        switch raw.lowercased() {
        case "ml", "毫升": return "ml"
        case "g", "克": return "g"
        default: return raw
        }
    }

    nonisolated static func inferUnit(from dosageForm: String?) -> String? {
        guard let form = dosageForm?.trimmingCharacters(in: .whitespacesAndNewlines), !form.isEmpty else { return nil }
        let lower = form.lowercased()
        if lower.contains("片") || lower.contains("tablet") { return "片" }
        if lower.contains("胶囊") || lower.contains("capsule") { return "粒" }
        if lower.contains("颗粒") || lower.contains("散") || lower.contains("冲剂") { return "袋" }
        if lower.contains("丸") { return "丸" }
        if lower.contains("气雾") || lower.contains("喷雾") || lower.contains("吸入") { return "揿" }
        if lower.contains("注射") || lower.contains("针") { return "支" }
        if lower.contains("贴") { return "贴" }
        if lower.contains("液") || lower.contains("糖浆") || lower.contains("滴") { return "ml" }
        if lower.contains("膏") { return "g" }
        return nil
    }

    /// Matches a scanned traceability code (and optional remote AliHealth details) to an existing local drug.
    static func matchLocalDrug(code rawCode: String, remoteInfo: DrugTraceInfo?, in drugs: [LocalDrug]) -> LocalDrug? {
        let activeDrugs = drugs.filter { $0.deletedAt == nil }
        let code = normalizeCode(rawCode)
        let prefix7 = tracePrefix7(code)

        // 1. Exact approval number match (国药准字)
        if let remoteApproval = remoteInfo?.approvalNumber?.replacingOccurrences(of: " ", with: ""), !remoteApproval.isEmpty {
            if let found = activeDrugs.first(where: {
                ($0.approvalNumber ?? "").replacingOccurrences(of: " ", with: "")
                    .caseInsensitiveCompare(remoteApproval) == .orderedSame
            }) {
                return found
            }
        }

        // 2. Exact drugCode or 7-digit traceability prefix match
        if !code.isEmpty {
            if let found = activeDrugs.first(where: { drug in
                let stored = (drug.drugCode ?? "").replacingOccurrences(of: " ", with: "")
                guard !stored.isEmpty else { return false }
                if stored == code { return true }
                if let prefix7, stored == prefix7 { return true }
                if stored.count >= 7, code.hasPrefix(stored) { return true }
                if let prefix7, stored.contains(prefix7) { return true }
                return false
            }) {
                return found
            }
        }

        // 3. Name + specification match from remote info
        if let remoteName = remoteInfo?.drugName?.trimmingCharacters(in: .whitespacesAndNewlines), !remoteName.isEmpty {
            let nameMatches = activeDrugs.filter { drug in
                drug.name.localizedCaseInsensitiveContains(remoteName) ||
                remoteName.localizedCaseInsensitiveContains(drug.name) ||
                (drug.tradeName.map { !$0.isEmpty && (remoteName.localizedCaseInsensitiveContains($0) || $0.localizedCaseInsensitiveContains(remoteName)) } ?? false)
            }
            if let remoteSpec = remoteInfo?.specification, !remoteSpec.isEmpty,
               let exactSpec = nameMatches.first(where: { ($0.specification ?? "").localizedCaseInsensitiveContains(remoteSpec) || remoteSpec.localizedCaseInsensitiveContains($0.specification ?? "") }) {
                return exactSpec
            }
            if let first = nameMatches.first {
                return first
            }
        }

        return nil
    }

    /// Estimates remaining supply days based on active schedules linked to this drug.
    static func estimatedDaysRemaining(for drug: LocalDrug, schedules: [LocalSchedule], referenceDate: Date = .now) -> Double? {
        guard let stock = drug.remainingStock, stock.isFinite, stock >= 0 else { return nil }
        let today = Calendar.current.startOfDay(for: referenceDate)
        var averageDailyDose: Double = 0

        for schedule in schedules where !schedule.isArchived && schedule.deletedAt == nil && schedule.drugID == drug.id {
            if let startStr = schedule.startDate, let start = LocalSchedule.localDate(startStr), today < start {
                continue
            }
            if let endStr = schedule.endDate, let end = LocalSchedule.localDate(endStr), today > end {
                continue
            }
            guard let dose = StockTracker.doseUnits(from: schedule.dosage), dose > 0 else { continue }
            let activeDaysPerWeek = Double(max(1, schedule.weekdaySet.count))
            averageDailyDose += dose * (activeDaysPerWeek / 7.0)
        }

        guard averageDailyDose > 0 else { return nil }
        return stock / averageDailyDose
    }

    static func defaultUnit(for drug: LocalDrug) -> String {
        if let unit = drug.stockUnit?.trimmingCharacters(in: .whitespacesAndNewlines), !unit.isEmpty {
            return unit
        }
        if let parsed = parsePackSpec(nil, specification: drug.specification, dosageForm: drug.dosageForm).unit {
            return parsed
        }
        return "份"
    }

    nonisolated static func formatQuantity(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let rounded = (value * 100).rounded() / 100
        if abs(rounded.rounded() - rounded) < 0.001 {
            return String(Int(rounded.rounded()))
        }
        return String(format: "%.2g", rounded)
    }
}

enum ShelfLifeUnit: String, CaseIterable, Identifiable {
    case months = "个月"
    case years = "年"
    case days = "天"
    var id: String { rawValue }
}

extension DrugTraceHelper {
    nonisolated static func calculateExpiryDate(
        from produceDate: Date,
        value: Int,
        unit: ShelfLifeUnit,
        calendar: Calendar = .current
    ) -> Date? {
        guard value > 0 else { return nil }
        switch unit {
        case .months:
            return calendar.date(byAdding: .month, value: value, to: produceDate)
        case .years:
            return calendar.date(byAdding: .year, value: value, to: produceDate)
        case .days:
            return calendar.date(byAdding: .day, value: value, to: produceDate)
        }
    }

    nonisolated static func formatISODate(_ date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
    }

    static func daysUntilExpiry(expireDate: String?, referenceDate: Date = .now, calendar: Calendar = .current) -> Int? {
        guard let expireDate, !expireDate.isEmpty, let exp = LocalSchedule.localDate(expireDate) else { return nil }
        let today = calendar.startOfDay(for: referenceDate)
        let target = calendar.startOfDay(for: exp)
        return calendar.dateComponents([.day], from: today, to: target).day
    }

    nonisolated static func generateManualTraceCode(prefix: String = "LOOSE") -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        let datePart = String(format: "%04d%02d%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6).uppercased()
        return "\(prefix)-\(datePart)-\(suffix)"
    }
}
