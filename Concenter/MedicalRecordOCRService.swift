import CoreImage
import Foundation
import Vision
#if canImport(VisionKit)
import VisionKit
#endif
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
    var engineDescription: String = ""
}

enum MedicalRecordOCRError: LocalizedError {
    case invalidImage
    case noTextDetected

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "无法读取所选图片，请使用文档扫描或选择清晰照片。"
        case .noTextDetected:
            return "未识别到清晰文字，请保持光线充足、尽量使用「扫描病历文档」正对拍摄。"
        }
    }
}

enum MedicalRecordOCRService {
    /// Common clinical terms and drug names frequently misread by 1 stroke under hospital red stamps.
    nonisolated static let builtinClinicalVocabulary: [String] = [
        "成瘾和疼痛", "心身医学科", "精神科", "临床心理科", "神经内科",
        "氟伏沙明", "喹硫平", "艾司唑仑", "思诺思", "右佐匹克隆", "佐匹克隆",
        "劳拉西泮", "氯硝西泮", "阿普唑仑", "地西泮", "奥沙西泮", "哌甲酯",
        "托莫西汀", "舍曲林", "氟西汀", "帕罗西汀", "西酞普兰", "艾司西酞普兰",
        "文拉法辛", "度洛西汀", "米氮平", "曲唑酮", "阿立哌唑", "奥氮平",
        "利培酮", "丙戊酸钠", "拉莫三嗪", "碳酸锂", "普瑞巴林", "加巴喷丁",
        "心电图", "血常规", "生化常规", "肝肾功能", "注意缺陷与多动障碍"
    ]

    #if os(iOS)
    static func recognize(
        images: [UIImage],
        removeRedStamps: Bool = true,
        customWords: [String] = []
    ) async throws -> ParsedMedicalRecord {
        var pageTexts: [String] = []
        var usedLiveText = false
        let lexicon = mergedVocabulary(customWords: customWords)

        for image in images {
            guard let cgImage = normalizedCGImage(from: image) else {
                throw MedicalRecordOCRError.invalidImage
            }
            let (text, isLiveText) = try await recognizePage(
                cgImage: cgImage,
                removeRedStamps: removeRedStamps,
                customWords: lexicon
            )
            if isLiveText { usedLiveText = true }
            let cleaned = MedicalOCRTextNormalizer.normalize(text, customDrugNames: customWords)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTexts.append(cleaned)
            }
        }
        let combined = pageTexts.joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MedicalRecordOCRError.noTextDetected
        }
        var parsed = MedicalRecordParser.parse(rawText: combined)
        parsed.engineDescription = usedLiveText ? "iOS 原生实况文本（Live Text）" : "iOS Vision 离线引擎"
        return parsed
    }

    /// Renders `UIImage` into an upright `.up` `CGImage` so pixel filters and VisionKit always match visual orientation.
    nonisolated static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        if let ci = CIImage(image: image, options: [.applyOrientationProperty: true]) {
            let ctx = CIContext(options: [.useSoftwareRenderer: false])
            return ctx.createCGImage(ci, from: ci.extent)
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = image.scale
        let renderer = UIGraphicsImageRenderer(size: image.size, format: format)
        let rendered = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        return rendered.cgImage
    }
    #elseif os(macOS)
    static func recognize(
        images: [NSImage],
        removeRedStamps: Bool = true,
        customWords: [String] = []
    ) async throws -> ParsedMedicalRecord {
        var pageTexts: [String] = []
        var usedLiveText = false
        let lexicon = mergedVocabulary(customWords: customWords)

        for image in images {
            var rect = CGRect(origin: .zero, size: image.size)
            guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                throw MedicalRecordOCRError.invalidImage
            }
            let (text, isLiveText) = try await recognizePage(
                cgImage: cgImage,
                removeRedStamps: removeRedStamps,
                customWords: lexicon
            )
            if isLiveText { usedLiveText = true }
            let cleaned = MedicalOCRTextNormalizer.normalize(text, customDrugNames: customWords)
            if !cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pageTexts.append(cleaned)
            }
        }
        let combined = pageTexts.joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MedicalRecordOCRError.noTextDetected
        }
        var parsed = MedicalRecordParser.parse(rawText: combined)
        parsed.engineDescription = usedLiveText ? "原生实况文本（Live Text）" : "Vision 离线引擎"
        return parsed
    }
    #endif

    nonisolated private static func mergedVocabulary(customWords: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for word in customWords + builtinClinicalVocabulary {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= 2, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    nonisolated static func recognizePage(
        cgImage: CGImage,
        removeRedStamps: Bool,
        customWords: [String]
    ) async throws -> (text: String, usedLiveText: Bool) {
        let preparedImage = await Task.detached(priority: .userInitiated) {
            enhanceDocumentImage(cgImage, removeRedStamps: removeRedStamps) ?? cgImage
        }.value

        // 1. Prefer Apple's native iOS/macOS Live Text neural engine (VisionKit.ImageAnalyzer)
        #if canImport(VisionKit) && (os(iOS) || os(macOS))
        if ImageAnalyzer.isSupported {
            do {
                let analyzer = ImageAnalyzer()
                var configuration = ImageAnalyzer.Configuration([.text])
                configuration.locales = ["zh-Hans", "en-US"]
                let analysis: ImageAnalysis
                #if os(iOS)
                // Pass UIImage so VisionKit uses its optimal IOSurface/CVPixelBuffer pipeline on iOS.
                let uiImage = UIImage(cgImage: preparedImage)
                analysis = try await analyzer.analyze(uiImage, configuration: configuration)
                #else
                analysis = try await analyzer.analyze(preparedImage, orientation: .up, configuration: configuration)
                #endif
                let transcript = analysis.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                if !transcript.isEmpty {
                    return (transcript, true)
                }
            } catch {
                // Fall back seamlessly to VNRecognizeTextRequest if Live Text encounters a transient error.
            }
        }
        #endif

        // 2. Fallback: Vision VNRecognizeTextRequest with custom medical/drug lexicon
        let fallbackText = try await performVisionOCR(
            cgImage: preparedImage,
            orientation: .up,
            customWords: customWords
        )
        return (fallbackText, false)
    }

    /// Enhances medical record photos before OCR:
    /// 1) Smoothly suppresses red hospital stamp ink (using the Red channel transmittance) without touching normal black text or paper;
    /// 2) Lanczos-upscales low-resolution photos (< 2200 px) with gentle unsharp masking so small Chinese characters decode accurately.
    nonisolated static func enhanceDocumentImage(_ cgImage: CGImage, removeRedStamps: Bool) -> CGImage? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        var workingCG: CGImage = cgImage

        if removeRedStamps {
            let bytesPerPixel = 4
            let bytesPerRow = width * bytesPerPixel
            var buffer = [UInt8](repeating: 0, count: height * bytesPerRow)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: &buffer,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
                for i in stride(from: 0, to: buffer.count, by: 4) {
                    let r = Double(buffer[i])
                    let g = Double(buffer[i + 1])
                    let b = Double(buffer[i + 2])
                    let redness = r - (g * 0.6 + b * 0.4)
                    if redness > 6.0 {
                        let alpha = min(1.0, (redness - 6.0) / 16.0)
                        let minGB = min(g, b)
                        let paperLift = (r > 95.0 && minGB > 40.0) ? (redness * 0.35) : 0.0
                        let targetGray = min(255.0, max(0.0, r + paperLift))
                        buffer[i]     = UInt8((1.0 - alpha) * r + alpha * targetGray)
                        buffer[i + 1] = UInt8((1.0 - alpha) * g + alpha * targetGray)
                        buffer[i + 2] = UInt8((1.0 - alpha) * b + alpha * targetGray)
                    }
                }
                if let desat = ctx.makeImage() {
                    workingCG = desat
                }
            }
        }

        let maxDim = max(width, height)
        let scale = maxDim < 2200 ? min(2.2, 2600.0 / Double(max(1, maxDim))) : 1.0
        guard scale > 1.05 else { return workingCG }

        let ci = CIImage(cgImage: workingCG)
        guard let lanczos = CIFilter(name: "CILanczosScaleTransform") else { return workingCG }
        lanczos.setValue(ci, forKey: kCIInputImageKey)
        lanczos.setValue(scale, forKey: kCIInputScaleKey)
        lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard var out = lanczos.outputImage else { return workingCG }

        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(out, forKey: kCIInputImageKey)
            unsharp.setValue(1.1, forKey: kCIInputRadiusKey)
            unsharp.setValue(0.4, forKey: kCIInputIntensityKey)
            if let sharpened = unsharp.outputImage { out = sharpened }
        }
        let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
        return ciCtx.createCGImage(out, from: out.extent) ?? workingCG
    }

    nonisolated private static func performVisionOCR(
        cgImage: CGImage,
        orientation: CGImagePropertyOrientation,
        customWords: [String]
    ) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.recognitionLanguages = ["zh-Hans", "en-US"]
                request.usesLanguageCorrection = true
                request.customWords = customWords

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

        let sortedByY = items.sorted { $0.midY > $1.midY }
        var rows: [[BoxText]] = []
        for item in sortedByY {
            if let lastRow = rows.last {
                let avgMidY = lastRow.map(\.midY).reduce(0, +) / CGFloat(lastRow.count)
                let maxH = max(lastRow.map(\.height).max() ?? item.height, item.height)
                if abs(avgMidY - item.midY) <= maxH * 0.52 {
                    rows[rows.count - 1].append(item)
                    continue
                }
            }
            rows.append([item])
        }

        return rows.map { row in
            row.sorted { $0.minX < $1.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }
}

// MARK: - Medical OCR Post-Normalizer (Traditional Variant & Pharmacopoeia Homoglyph Cleanup)

enum MedicalOCRTextNormalizer {
    nonisolated private static let glyphReplacements: [(String, String)] = [
        ("成癮", "成瘾"), ("上癮", "上瘾"), ("葯", "药"), ("藥", "药"),
        ("未査", "未查"), ("检査", "检查"), ("檢査", "检查"), ("檢查", "检查"),
        ("門診", "门诊"), ("記錄", "记录"), ("診斷", "诊断"), ("處理", "处理"),
        ("醫囑", "医嘱"), ("處方", "处方"), ("醫師", "医师"), ("醫院", "医院"),
        ("劑量", "剂量"), ("驚厥", "惊厥"), ("癲癇", "癫痫"),
        ("氯硝西洋", "氯硝西泮"), ("劳拉西洋", "劳拉西泮"), ("地西洋", "地西泮"), ("奥沙西洋", "奥沙西泮"),
        ("有佐匹克隆", "右佐匹克隆"), ("瓶伏沙明", "氟伏沙明"), ("氣休沙明", "氟伏沙明"),
        ("思话思", "思诺思"), ("赈甲酯", "哌甲酯"),
        ("谵安", "谵妄"), ("心吧图", "心电图"), ("心心图", "心电图"), ("心屯图", "心电图"),
        ("过敏性哮瑞", "过敏性哮喘"), ("过敏性哮嘴", "过敏性哮喘"),
        ("病假参天", "病假叁天"), ("定期米院复诊", "定期来院复诊")
    ]

    nonisolated static func normalize(_ raw: String, customDrugNames: [String] = []) -> String {
        var text = raw
        for (wrong, right) in glyphReplacements {
            if text.contains(wrong) {
                text = text.replacingOccurrences(of: wrong, with: right)
            }
        }
        // Restore 1-character OCR typos for multi-character drug names (>= 4 chars) in the user's local library
        let candidateDrugs = customDrugNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 4 && $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }
        if !candidateDrugs.isEmpty {
            text = restoreNearMatchDrugNames(in: text, drugNames: candidateDrugs)
        }
        return text
    }

    nonisolated private static func restoreNearMatchDrugNames(in text: String, drugNames: [String]) -> String {
        var chars = Array(text)
        guard !chars.isEmpty else { return text }
        for drug in drugNames {
            let target = Array(drug)
            let len = target.count
            guard chars.count >= len else { continue }
            var i = 0
            while i <= chars.count - len {
                var diffCount = 0
                var allCJK = true
                for j in 0..<len {
                    let c = chars[i + j]
                    if !(c.unicodeScalars.first.map({ (0x4E00...0x9FFF).contains($0.value) }) ?? false) {
                        allCJK = false
                        break
                    }
                    if c != target[j] {
                        diffCount += 1
                        if diffCount > 1 { break }
                    }
                }
                if allCJK && diffCount == 1 {
                    for j in 0..<len { chars[i + j] = target[j] }
                    i += len
                } else {
                    i += 1
                }
            }
        }
        return String(chars)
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

        for (idx, line) in rawLines.enumerated() {
            if line.contains("本页以下空白") || line.contains("以下空白") || line.contains("空自无效") || line.contains("空白无效") {
                footerIndex = idx
                break
            }
        }

        for (idx, originalLine) in rawLines.enumerated() {
            var line = stripLeadingMarginNoise(normalizePunctuation(originalLine))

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

            // 3. Explicit department line
            if result.department.isEmpty, let dept = extractAfterLabel(line, labels: ["就诊科室", "门诊科室", "挂号科室", "科室", "科别"]) {
                result.department = cleanInlineValue(dept)
                continue
            }

            // 4. Explicit physician line
            if result.physician.isEmpty, let doc = extractAfterLabel(line, labels: ["接诊医师", "接诊医生", "主治医师", "主治医生", "经治医师", "开单医师", "医师", "医生", "签名"]) {
                let cleaned = cleanInlineValue(doc)
                if !cleaned.isEmpty {
                    result.physician = cleaned
                    continue
                }
            }

            // 5. Skip hospital metadata rows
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

            // 7. Physician signature heuristic near footer (standalone name OR merged onto end of sick-leave line by Live Text)
            let nearFooter = (footerIndex != nil && idx < footerIndex! && idx >= max(0, footerIndex! - 3))
                || (footerIndex == nil && idx >= max(0, rawLines.count - 3))
            if nearFooter, result.physician.isEmpty {
                if isLikelyChinesePersonName(line) {
                    result.physician = line
                    continue
                }
                if let split = splitTrailingPhysicianFromSickLeaveLine(line) {
                    line = split.prefixLine
                    result.physician = split.physician
                }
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
                if let footerIndex, idx >= footerIndex { break }
                treatmentLines.append(line)
            case .none:
                break
            }
        }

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
        let compact = line
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_—一"))
        if compact.isEmpty { return true }
        let exactNoise: Set<String> = [
            "粘贴处", "粘帖处", "日期", "记录", "录", "日期记录", "门诊记录单", "门诊病历", "自来"
        ]
        if exactNoise.contains(compact) { return true }
        if compact.contains("本页以下空白") || compact.contains("以下空白") || compact.contains("空自无效") || compact.contains("空白无效") { return true }
        if compact.lowercased().hasPrefix("no.") { return true }
        if let regex = try? NSRegularExpression(pattern: "^[-a-fA-F0-9šŚśęîГ]{6,}$"),
           regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) != nil,
           line.contains("-") {
            return true
        }
        return false
    }

    nonisolated private static func isMetadataNoiseLine(_ line: String) -> Bool {
        let prefixes = ["是否抢救:", "姓名", "性别", "年龄", "咨询号", "谷询号", "门诊号", "病历号", "就诊卡号", "费别", "医保"]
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
        let patterns = [
            "^No\\.?\\s*\\S+\\s+",
            "^-[a-fA-F0-9šŚśę]{6,}\\s+",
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
        let nonNameWords = ["病假", "建议", "复诊", "治疗", "休息", "未查", "处理", "诊断", "主诉", "自来", "门诊", "日期", "记录"]
        return !nonNameWords.contains { trimmed.contains($0) }
    }

    nonisolated private static func splitTrailingPhysicianFromSickLeaveLine(_ line: String) -> (prefixLine: String, physician: String)? {
        // Live Text sometimes merges "病假单建议休息全天，病假叁天" and right-aligned physician "王钰萍" onto one line
        let pattern = "^(.*?(?:病假[一二三四五六七八九十壹贰叁肆伍陆柒捌玖拾两\\d]+天|休息全天))\\s*([\\u4e00-\\u9fa5]{2,4})$"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let r1 = Range(match.range(at: 1), in: line),
              let r2 = Range(match.range(at: 2), in: line) else { return nil }
        let candidate = String(line[r2])
        guard isLikelyChinesePersonName(candidate) else { return nil }
        return (String(line[r1]), candidate)
    }

    nonisolated private static func joinParagraphLines(_ lines: [String]) -> String {
        lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined()
    }

    nonisolated private static func formatTreatmentLines(_ lines: [String]) -> String {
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
