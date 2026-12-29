import Foundation
import Vision
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ParsedMedicalRecord: Equatable, Sendable {
    var date: Date?
    var time: String = ""
    var hospital: String = ""
    var department: String = ""
    var physician: String = ""
    var chiefComplaint: String = ""
    var diagnosis: String = ""
    var prescriptions: String = ""
    var rawText: String = ""
}

enum MedicalRecordOCRError: LocalizedError {
    case invalidImage
    case noTextDetected

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取所选图片，请重新拍照或选择清晰照片。"
        case .noTextDetected:
            return "未识别到清晰文字，请保持光线充足、尽量正对病历单拍摄。"
        }
    }
}

enum MedicalRecordOCRService {
    #if os(iOS)
    static func recognize(images: [UIImage]) async throws -> ParsedMedicalRecord {
        var pageTexts: [String] = []
        for image in images {
            let text = try await recognizeText(from: image)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTexts.append(text)
            }
        }
        let combined = pageTexts.joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MedicalRecordOCRError.noTextDetected
        }
        return MedicalRecordParser.parse(rawText: combined)
    }

    private static func recognizeText(from image: UIImage) async throws -> String {
        guard let cgImage = image.cgImage else {
            throw MedicalRecordOCRError.invalidImage
        }
        let orientation = cgImageOrientation(from: image.imageOrientation)
        return try await performVisionOCR(cgImage: cgImage, orientation: orientation)
    }

    private static func cgImageOrientation(from uiOrientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch uiOrientation {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        case .upMirrored: return .upMirrored
        case .downMirrored: return .downMirrored
        case .leftMirrored: return .leftMirrored
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }
    #elseif os(macOS)
    static func recognize(images: [NSImage]) async throws -> ParsedMedicalRecord {
        var pageTexts: [String] = []
        for image in images {
            var rect = CGRect(origin: .zero, size: image.size)
            guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                throw MedicalRecordOCRError.invalidImage
            }
            let text = try await performVisionOCR(cgImage: cgImage, orientation: .up)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTexts.append(text)
            }
        }
        let combined = pageTexts.joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MedicalRecordOCRError.noTextDetected
        }
        return MedicalRecordParser.parse(rawText: combined)
    }
    #endif

    nonisolated private static func performVisionOCR(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
                request.usesLanguageCorrection = true

                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                    let observations = request.results ?? []
                    let orderedLines = Self.reconstructReadingOrder(observations)
                    continuation.resume(returning: orderedLines.joined(separator: "\n"))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Groups Vision observations into visual lines (top-to-bottom, left-to-right) so multi-column
    /// hospital record tables read naturally.
    nonisolated private static func reconstructReadingOrder(_ observations: [VNRecognizedTextObservation]) -> [String] {
        struct BoxText {
            let text: String
            let box: CGRect
            var midY: CGFloat { box.midY }
            var minX: CGFloat { box.minX }
            var height: CGFloat { box.height }
        }

        let items: [BoxText] = observations.compactMap { obs in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return BoxText(text: trimmed, box: obs.boundingBox)
        }
        guard !items.isEmpty else { return [] }

        // Vision coordinates have origin at bottom-left, so higher midY means higher on the page.
        let sortedByY = items.sorted { $0.midY > $1.midY }
        var rows: [[BoxText]] = []
        for item in sortedByY {
            if let lastRow = rows.last,
               let anchor = lastRow.first,
               abs(anchor.midY - item.midY) <= max(anchor.height, item.height) * 0.42 {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }

        return rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }
}

// MARK: - Structured Parser for Chinese Outpatient Medical Records

enum MedicalRecordParser {
    private enum ActiveSection {
        case none
        case chiefComplaint
        case history
        case exam
        case diagnosis
        case treatment
    }

    nonisolated static func parse(rawText: String) -> ParsedMedicalRecord {
        let rawLines = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var result = ParsedMedicalRecord(rawText: rawText)
        var complaintLines: [String] = []
        var historyLines: [String] = []
        var examLines: [String] = []
        var diagnosisLines: [String] = []
        var treatmentLines: [String] = []

        var section: ActiveSection = .none
        var footerIndex: Int? = nil

        // Pre-pass: locate "本页以下空白无效" footer for physician signature heuristics
        for (idx, line) in rawLines.enumerated() {
            if line.contains("本页以下空白无效") || line.contains("以下空白") {
                footerIndex = idx
                break
            }
        }

        for (idx, originalLine) in rawLines.enumerated() {
            let line = stripLeadingMarginNoise(normalizePunctuation(originalLine))

            // Skip page boilerplate / repeated table headers / UUID fragments
            if isBoilerplateLine(line) {
                continue
            }

            // 1. Hospital name (e.g., "上海市精神卫生中心门诊记录单")
            if result.hospital.isEmpty, let hospital = extractHospital(from: line) {
                result.hospital = hospital
                if line.contains("记录单") || line.contains("门诊病历") || line.contains("病历单") {
                    continue
                }
            }

            // 2. Date, time & trailing department (e.g., "日期时间: 2026-11-25 14:19:00成瘾和疼痛")
            if let dt = extractDateTimeAndDepartment(from: line) {
                if result.date == nil, let d = dt.date { result.date = d }
                if result.time.isEmpty, let t = dt.time { result.time = t }
                if result.department.isEmpty, let dept = dt.department { result.department = dept }
                if line.contains("日期时间") || line.contains("就诊日期") || line.contains("就诊时间") || isPureDateLine(line) {
                    continue
                }
            }

            // 3. Explicit department line (e.g., "科室: 心身医学科", "门诊科室: 呼吸内科")
            if result.department.isEmpty, let dept = extractAfterLabel(line, labels: ["就诊科室", "门诊科室", "挂号科室", "科室", "科别"]) {
                result.department = cleanInlineValue(dept)
                continue
            }

            // 4. Explicit physician line (e.g., "医师: 王钰萍", "开单医师: 张三")
            if result.physician.isEmpty, let doc = extractAfterLabel(line, labels: ["接诊医师", "接诊医生", "主治医师", "主治医生", "经治医师", "开单医师", "医师", "医生", "签名"]) {
                let cleaned = cleanInlineValue(doc)
                if !cleaned.isEmpty {
                    result.physician = cleaned
                    continue
                }
            }

            // 5. Skip hospital metadata rows like "是否抢救: 否", "自来", "姓名 ...", "咨询号数 ..."
            if isMetadataNoiseLine(line) {
                continue
            }

            // 6. Section headers
            if let rest = extractAfterLabel(line, labels: ["主诉"]) {
                section = .chiefComplaint
                if !rest.isEmpty { complaintLines.append(rest) }
                continue
            }
            if let rest = extractAfterLabel(line, labels: ["现病史", "既往史", "病史"]) {
                section = .history
                let label = line.hasPrefix("既往史") ? "既往史：" : "现病史："
                if !rest.isEmpty { historyLines.append(label + rest) }
                continue
            }
            if let rest = extractAfterLabel(line, labels: ["精神检查", "体格检查", "辅助检查", "专科检查", "查体"]) {
                section = .exam
                if let colonIdx = line.firstIndex(of: ":") {
                    let prefix = String(line[..<colonIdx])
                    if !rest.isEmpty && rest != "未查" {
                        examLines.append("\(prefix)：\(rest)")
                    }
                }
                continue
            }
            if let rest = extractAfterLabel(line, labels: ["临床诊断", "初步诊断", "门诊诊断", "诊断"]) {
                section = .diagnosis
                if !rest.isEmpty { diagnosisLines.append(rest) }
                continue
            }
            if let rest = extractAfterLabel(line, labels: ["处理意见", "治疗意见", "用药建议", "药物治疗", "西药处方", "中成药", "处方", "医嘱", "配药", "处置", "处理", "建议"]) {
                section = .treatment
                if !rest.isEmpty { treatmentLines.append(rest) }
                continue
            }

            // 7. Physician signature heuristic near footer (e.g., standalone 2-4 Chinese char name right before "本页以下空白无效")
            if let footerIndex, idx < footerIndex, idx >= max(0, footerIndex - 3),
               result.physician.isEmpty, isLikelyChinesePersonName(line) {
                result.physician = line
                continue
            }

            // 8. Append continuation line to current active section
            switch section {
            case .chiefComplaint:
                complaintLines.append(line)
            case .history:
                historyLines.append(line)
            case .exam:
                if line != "未查" && line != "未査" { examLines.append(line) }
            case .diagnosis:
                diagnosisLines.append(line)
            case .treatment:
                // Stop if we hit footer
                if let footerIndex, idx >= footerIndex { break }
                treatmentLines.append(line)
            case .none:
                break
            }
        }

        // Compose chief complaint + clinical history concisely
        var complaintSections: [String] = []
        let mainComplaint = joinParagraphLines(complaintLines)
        if !mainComplaint.isEmpty { complaintSections.append(mainComplaint) }
        let historyText = joinParagraphLines(historyLines)
        if !historyText.isEmpty { complaintSections.append(historyText) }
        let examText = joinParagraphLines(examLines)
        if !examText.isEmpty { complaintSections.append(examText) }
        result.chiefComplaint = complaintSections.joined(separator: "\n")

        result.diagnosis = diagnosisLines
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ;；,，")) }
            .filter { !$0.isEmpty }
            .joined(separator: "；")

        result.prescriptions = formatTreatmentLines(treatmentLines)

        return result
    }

    // MARK: - Helpers

    nonisolated private static func normalizePunctuation(_ s: String) -> String {
        s.replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func isBoilerplateLine(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        if compact.isEmpty { return true }
        let exactNoise: Set<String> = [
            "粘贴处", "粘帖处", "日期", "记录", "日期记录", "门诊记录单", "门诊病历", "自来"
        ]
        if exactNoise.contains(compact) { return true }
        if compact.contains("本页以下空白无效") || compact.contains("以下空白") { return true }
        if compact.allSatisfy({ $0 == "-" || $0 == "_" || $0 == "—" }) { return true }
        // Left-margin UUID/record number fragments like "No. e5f8e86f-5", "329-4437-a7bf", "-caa2d358500e"
        if compact.lowercased().hasPrefix("no.") { return true }
        if let regex = try? NSRegularExpression(pattern: "^[-a-fA-F0-9]{6,}$"),
           regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) != nil,
           compact.contains("-") {
            return true
        }
        return false
    }

    nonisolated private static func isMetadataNoiseLine(_ line: String) -> Bool {
        let prefixes = ["是否抢救:", "姓名", "性别", "年龄", "咨询号", "门诊号", "病历号", "就诊卡号", "费别", "医保"]
        return prefixes.contains { line.hasPrefix($0) }
    }

    nonisolated private static func extractHospital(from line: String) -> String? {
        let pattern = "([\\u4e00-\\u9fa5]{2,20}(?:人民医院|中心医院|精神卫生中心|卫生服务中心|卫生中心|妇幼保健院|中医院|总医院|附属医院|医院|医疗中心|医学中心|诊所))"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let swiftRange = Range(match.range(at: 1), in: line) else { return nil }
        return String(line[swiftRange])
    }

    nonisolated private static func stripLeadingMarginNoise(_ line: String) -> String {
        var text = line
        // Strip leading left-column UUID/ID tokens like "-caa2d358500e ", "No. e5f8e86f-5 ", "329-4437-a7bf "
        let patterns = [
            "^No\\.?\\s*[a-fA-F0-9-]{4,}\\s+",
            "^-[a-fA-F0-9]{6,}\\s+",
            "^[a-fA-F0-9]{2,}-[a-fA-F0-9-]{4,}\\s+",
            "^日\\s*期\\s+记\\s*录?\\s*"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func extractDateTimeAndDepartment(from line: String) -> (date: Date?, time: String?, department: String?)? {
        // Match YYYY-MM-DD (or / or 年月日) + optional HH:mm(:ss) + optional trailing Chinese department name
        let pattern = "(20\\d{2})[-/年](\\d{1,2})[-/月](\\d{1,2})日?(?:\\s+(\\d{1,2}):(\\d{2})(?::\\d{2})?)?(?:\\s*([\\u4e00-\\u9fa5]{2,12}))?"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        let matches = regex.matches(in: line, range: range)
        guard !matches.isEmpty else { return nil }

        var foundDate: Date?
        var foundTime: String?
        var foundDepartment: String?

        for match in matches {
            func group(_ idx: Int) -> String? {
                let r = match.range(at: idx)
                guard r.location != NSNotFound, let sr = Range(r, in: line) else { return nil }
                return String(line[sr])
            }

            if let yStr = group(1), let mStr = group(2), let dStr = group(3),
               let y = Int(yStr), let m = Int(mStr), let d = Int(dStr),
               let parsedDate = Calendar.current.date(from: DateComponents(year: y, month: m, day: d)) {
                foundDate = parsedDate
            }

            if let hStr = group(4), let minStr = group(5), let h = Int(hStr), let min = Int(minStr),
               (0...23).contains(h), (0...59).contains(min) {
                foundTime = String(format: "%02d:%02d", h, min)
            }

            if let trailing = group(6), !["星期", "周", "门诊", "记录", "日期", "时间"].contains(where: { trailing.hasPrefix($0) }) {
                foundDepartment = trailing
            }
        }

        guard foundDate != nil || foundTime != nil || foundDepartment != nil else { return nil }
        return (foundDate, foundTime, foundDepartment)
    }

    nonisolated private static func isPureDateLine(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        guard let regex = try? NSRegularExpression(pattern: "^20\\d{2}[-/年]\\d{1,2}[-/月]\\d{1,2}日?$") else { return false }
        return regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) != nil
    }

    nonisolated private static func extractAfterLabel(_ line: String, labels: [String]) -> String? {
        for label in labels {
            if line.hasPrefix("\(label):") {
                return String(line.dropFirst(label.count + 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if line == label {
                return ""
            }
        }
        return nil
    }

    nonisolated private static func cleanInlineValue(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-—")))
    }

    nonisolated private static func isLikelyChinesePersonName(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...4).contains(trimmed.count) else { return false }
        guard trimmed.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else { return false }
        let nonNameWords = ["病假", "建议", "复诊", "治疗", "休息", "未查", "处理", "诊断", "主诉", "自来", "门诊"]
        return !nonNameWords.contains { trimmed.contains($0) }
    }

    nonisolated private static func joinParagraphLines(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined()
    }

    nonisolated private static func formatTreatmentLines(_ lines: [String]) -> String {
        // Preserve numbered list items ("1.", "2.", "3.") and "病假单" on new lines while joining wrapped prose
        var paragraphs: [String] = []
        let numberedRegex = try? NSRegularExpression(pattern: "^\\d+[\\.、)）]")
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let startsNewBlock: Bool = {
                if trimmed.hasPrefix("病假") || trimmed.hasPrefix("注:") || trimmed.hasPrefix("注：") { return true }
                if let numberedRegex,
                   numberedRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) != nil {
                    return true
                }
                return false
            }()
            if paragraphs.isEmpty || startsNewBlock {
                paragraphs.append(trimmed)
            } else {
                paragraphs[paragraphs.count - 1] += trimmed
            }
        }
        return paragraphs.joined(separator: "\n")
    }
}
