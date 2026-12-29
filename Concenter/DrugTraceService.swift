import Foundation
import SwiftData

enum ShelfLifeUnit: String, CaseIterable, Identifiable {
    case months = "个月"
    case years = "年"
    case days = "天"
    var id: String { rawValue }
}

/// Local product barcode (EAN-13 / 69码 / EAN-8 / UPC) and 20-digit drug trace prefix-7 helper.
enum DrugBarcodeHelper {
    enum CodeKind: Equatable {
        case productBarcode
        case traceCode20(prefix7: String)
        case tracePrefix7
        case other
    }

    /// Normalizes a scanned product barcode or 20-digit drug traceability code (including URL-wrapped codes).
    nonisolated static func normalizeBarcode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        // 1. Extract 20-digit code from URL query if scanned from a QR code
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

        // 2. Extract embedded 20-digit China drug traceability code
        if let regex = try? NSRegularExpression(pattern: "(?<!\\d)(\\d{20})(?!\\d)") {
            let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            if let match = regex.firstMatch(in: trimmed, range: range),
               let swiftRange = Range(match.range(at: 1), in: trimmed) {
                return String(trimmed[swiftRange])
            }
        }

        let compact = trimmed
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
        if compact.allSatisfy(\.isNumber), (7...20).contains(compact.count) {
            return compact
        }
        return trimmed
    }

    /// Checks whether a code looks like a standard retail product barcode (EAN-13 / 69码 / EAN-8 / UPC-A).
    nonisolated static func isRetailProductBarcode(_ code: String) -> Bool {
        code.allSatisfy(\.isNumber) && [8, 12, 13, 14].contains(code.count)
    }

    /// Checks whether a code is a 20-digit China drug traceability code.
    nonisolated static func isChina20DigitTraceCode(_ code: String) -> Bool {
        code.count == 20 && code.allSatisfy(\.isNumber)
    }

    /// Returns the first 7 digits of a 20-digit drug traceability code (which identifies drug + pack spec).
    nonisolated static func tracePrefix7(_ raw: String) -> String? {
        let code = normalizeBarcode(raw)
        if isChina20DigitTraceCode(code) {
            return String(code.prefix(7))
        }
        if code.count == 7 && code.allSatisfy(\.isNumber) {
            return code
        }
        return nil
    }

    nonisolated static func classify(_ raw: String) -> CodeKind {
        let code = normalizeBarcode(raw)
        if isRetailProductBarcode(code) { return .productBarcode }
        if isChina20DigitTraceCode(code) { return .traceCode20(prefix7: String(code.prefix(7))) }
        if code.count == 7 && code.allSatisfy(\.isNumber) { return .tracePrefix7 }
        return .other
    }

    /// Returns the canonical code to store on `LocalDrug.drugCode`:
    /// - Product barcode -> stored as-is (e.g. 6901234567890)
    /// - 20-digit trace code -> stored as its first 7 digits (drug identifier prefix)
    nonisolated static func canonicalDrugCode(_ raw: String) -> String {
        let code = normalizeBarcode(raw)
        if isChina20DigitTraceCode(code) {
            return String(code.prefix(7))
        }
        return code
    }

    /// Parses package quantity and stock unit from Chinese pharmaceutical packaging specs:
    /// Examples: "10mg*14片/盒" -> (14, "片"), "12片/板*2板/盒" -> (24, "片"), "120揿/瓶" -> (120, "揿")
    nonisolated static func parsePackSpec(_ pkgSpec: String?, specification: String? = nil, dosageForm: String? = nil) -> (quantity: Double?, unit: String?) {
        let candidates = [pkgSpec, specification]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let unitPattern = "(片|粒|袋|支|丸|揿|喷|贴|颗|枚|吸|包|瓶|ml|mL|ML|毫升|g|克)"

        for text in candidates {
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

            if let directRegex = try? NSRegularExpression(
                pattern: "(\\d+(?:\\.\\d+)?)\\s*\(unitPattern)(?=\\s*(?:/[盒瓶支袋板桶听罐箱]|$|[,，;；)）]))"
            ) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                let matches = directRegex.matches(in: text, range: range)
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

    /// Matches a scanned product barcode or 20-digit trace code (via its first 7 digits) against local drugs.
    static func matchLocalDrug(barcode rawBarcode: String, in drugs: [LocalDrug]) -> LocalDrug? {
        let code = normalizeBarcode(rawBarcode)
        guard !code.isEmpty else { return nil }
        let activeDrugs = drugs.filter { $0.deletedAt == nil }

        // 1. Exact product barcode / drugCode match
        if let exact = activeDrugs.first(where: { drug in
            let stored = normalizeBarcode(drug.drugCode ?? "")
            return !stored.isEmpty && stored == code
        }) {
            return exact
        }

        // 2. Fallback to 7-digit trace prefix matching when scanning a 20-digit trace code (or stored 7-digit prefix)
        if let prefix7 = tracePrefix7(code) {
            if let byPrefix = activeDrugs.first(where: { drug in
                let stored = normalizeBarcode(drug.drugCode ?? "")
                guard !stored.isEmpty else { return false }
                if stored == prefix7 { return true }
                if isChina20DigitTraceCode(stored), String(stored.prefix(7)) == prefix7 { return true }
                if stored.contains(prefix7) { return true }
                return false
            }) {
                return byPrefix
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

    /// Generates a unique stock-in batch key so the same product barcode (EAN-13) can be scanned multiple times.
    nonisolated static func generateStockInRecordKey(barcode: String?) -> String {
        let comps = Calendar.current.dateComponents([.year, .month, .day], from: .now)
        let datePart = String(format: "%04d%02d%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
        let suffix = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6).uppercased()
        if let barcode = barcode?.trimmingCharacters(in: .whitespacesAndNewlines), !barcode.isEmpty {
            return "BAR-\(barcode)-\(suffix)"
        }
        return "LOOSE-\(datePart)-\(suffix)"
    }

    /// Extracts the original product barcode for display from a `BAR-<barcode>-<suffix>` record key
    /// or returns an explicit `productCode` override if present.
    nonisolated static func displayBarcode(from recordKey: String, productCode: String? = nil) -> String {
        if let code = productCode?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty {
            return code
        }
        if recordKey.hasPrefix("BAR-") {
            let parts = recordKey.split(separator: "-")
            if parts.count >= 3 {
                return String(parts[1])
            }
        }
        return recordKey
    }
}
