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
    var matchedLexiconTerms: [String] = []
    var deepSeekRefined: Bool = false
    var deepSeekNote: String? = nil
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
        "阿莫西林", "布洛芬", "对乙酰氨基酚", "奥美拉唑", "二甲双胍", "阿托伐他汀",
        "氯雷他定", "西替利嗪", "孟鲁司特钠", "布地奈德", "沙丁胺醇",
        "心电图", "血常规", "生化常规", "肝肾功能", "注意缺陷与多动障碍"
    ]

    #if os(iOS)
    static func recognize(
        images: [UIImage],
        removeRedStamps: Bool = true,
        customWords: [String] = [],
        useDeepSeekRefine: Bool = false,
        deepSeekAPIKey: String? = nil,
        onProgress: (@MainActor (String) -> Void)? = nil
    ) async throws -> ParsedMedicalRecord {
        let lexicon = mergedVocabulary(customWords: customWords)
        var cgImages: [CGImage] = []
        for image in images {
            guard let cgImage = normalizedCGImage(from: image) else {
                throw MedicalRecordOCRError.invalidImage
            }
            cgImages.append(cgImage)
        }
        return try await recognizeCGImages(
            cgImages,
            removeRedStamps: removeRedStamps,
            customWords: customWords,
            lexicon: lexicon,
            useDeepSeekRefine: useDeepSeekRefine,
            deepSeekAPIKey: deepSeekAPIKey,
            liveTextLabel: "iOS 原生实况文本 + 词库",
            visionLabel: "iOS Vision + 词库",
            onProgress: onProgress
        )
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
        customWords: [String] = [],
        useDeepSeekRefine: Bool = false,
        deepSeekAPIKey: String? = nil,
        onProgress: (@MainActor (String) -> Void)? = nil
    ) async throws -> ParsedMedicalRecord {
        let lexicon = mergedVocabulary(customWords: customWords)
        var cgImages: [CGImage] = []
        for image in images {
            var rect = CGRect(origin: .zero, size: image.size)
            guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
                throw MedicalRecordOCRError.invalidImage
            }
            cgImages.append(cgImage)
        }
        return try await recognizeCGImages(
            cgImages,
            removeRedStamps: removeRedStamps,
            customWords: customWords,
            lexicon: lexicon,
            useDeepSeekRefine: useDeepSeekRefine,
            deepSeekAPIKey: deepSeekAPIKey,
            liveTextLabel: "原生实况文本 + 词库",
            visionLabel: "Vision + 词库",
            onProgress: onProgress
        )
    }
    #endif

    nonisolated private static func recognizeCGImages(
        _ cgImages: [CGImage],
        removeRedStamps: Bool,
        customWords: [String],
        lexicon: [String],
        useDeepSeekRefine: Bool,
        deepSeekAPIKey: String?,
        liveTextLabel: String,
        visionLabel: String,
        onProgress: (@MainActor (String) -> Void)? = nil
    ) async throws -> ParsedMedicalRecord {
        var pageTexts: [String] = []
        var preparedImages: [CGImage] = []
        var usedLiveText = false

        for (index, cgImage) in cgImages.enumerated() {
            await onProgress?(cgImages.count > 1 ? "正在识别第 \(index + 1) / \(cgImages.count) 页…" : "正在增强并识别文字…")
            let prepared = await Task.detached(priority: .userInitiated) {
                enhanceDocumentImage(cgImage, removeRedStamps: removeRedStamps) ?? cgImage
            }.value
            preparedImages.append(prepared)

            let (text, isLiveText) = try await recognizePreparedPage(
                preparedImage: prepared,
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

        await onProgress?("正在匹配医学用语词库…")
        let drugLexicon = customWords + MedicalTerminologyLexicon.drugs
        var parsed = MedicalRecordParser.parse(rawText: combined, knownDrugs: drugLexicon)
        parsed.engineDescription = usedLiveText ? liveTextLabel : visionLabel
        parsed.matchedLexiconTerms = MedicalTerminologyLexicon.matchedTerms(in: combined, customDrugNames: customWords)

        // Dual-engine Vision pass (with medical customWords) for header backfill & DeepSeek cross-verification
        let missingHeaderFields = parsed.date == nil
            || parsed.time.isEmpty
            || parsed.department.isEmpty
            || parsed.hospital.isEmpty
            || parsed.physician.isEmpty
        var visionCombined: String? = nil
        if usedLiveText && (missingHeaderFields || (useDeepSeekRefine && !(deepSeekAPIKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)) {
            var visionPages: [String] = []
            for prepared in preparedImages {
                if let vText = try? await performVisionOCR(cgImage: prepared, orientation: .up, customWords: lexicon) {
                    let norm = MedicalOCRTextNormalizer.normalize(vText, customDrugNames: customWords)
                    if !norm.isEmpty { visionPages.append(norm) }
                }
            }
            if !visionPages.isEmpty {
                let joinedVision = visionPages.joined(separator: "\n")
                visionCombined = joinedVision
                let visionParsed = MedicalRecordParser.parse(rawText: joinedVision, knownDrugs: drugLexicon)
                if parsed.date == nil { parsed.date = visionParsed.date }
                if parsed.time.isEmpty { parsed.time = visionParsed.time }
                if parsed.department.isEmpty { parsed.department = visionParsed.department }
                if parsed.hospital.isEmpty { parsed.hospital = visionParsed.hospital }
                if parsed.physician.isEmpty { parsed.physician = visionParsed.physician }
                if parsed.diagnosis.isEmpty { parsed.diagnosis = visionParsed.diagnosis }
                if parsed.chiefComplaint.isEmpty { parsed.chiefComplaint = visionParsed.chiefComplaint }
                if parsed.prescriptions.isEmpty { parsed.prescriptions = visionParsed.prescriptions }
            }
        }

        // Optional second-pass DeepSeek clinical proofreading & verification (dual-source OCR cross-check)
        if useDeepSeekRefine {
            let key = (deepSeekAPIKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                parsed.deepSeekNote = "未配置 DeepSeek API Key（可在「我的 → 通知与同步」填写），当前已使用本机实况文本与医学词库结果。"
            } else {
                await onProgress?("正在由 DeepSeek 医学复核…")
                do {
                    let refined = try await DeepSeekService.refineMedicalRecord(
                        rawOCRText: combined,
                        secondaryOCRText: visionCombined,
                        preliminary: parsed,
                        matchedTerms: parsed.matchedLexiconTerms,
                        knownDrugs: customWords + MedicalTerminologyLexicon.drugs,
                        apiKey: key
                    )
                    parsed = refined
                    parsed.deepSeekNote = nil
                } catch {
                    parsed.deepSeekNote = "DeepSeek 复核暂不可用（\(error.localizedDescription)），已保留本机实况文本与词库识别结果。"
                }
            }
        }

        return parsed
    }

    nonisolated private static func mergedVocabulary(customWords: [String]) -> [String] {
        MedicalTerminologyLexicon.allTerms(including: customWords)
    }

    nonisolated private static func recognizePreparedPage(
        preparedImage: CGImage,
        customWords: [String]
    ) async throws -> (text: String, usedLiveText: Bool) {
        // 1. Prefer Apple's native iOS/macOS Live Text neural engine (VisionKit.ImageAnalyzer)
        #if canImport(VisionKit) && (os(iOS) || os(macOS))
        if ImageAnalyzer.isSupported {
            do {
                let analyzer = ImageAnalyzer()
                var configuration = ImageAnalyzer.Configuration([.text])
                configuration.locales = ["zh-Hans", "en-US"]
                let analysis: ImageAnalysis
                #if os(iOS)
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
    /// 1) Smoothly suppresses red hospital stamp ink (using Red-channel transmittance) without altering normal black text or paper;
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

        var ci = CIImage(cgImage: workingCG)
        let maxDim = max(width, height)
        let scale = maxDim < 2200 ? min(2.2, 2600.0 / Double(max(1, maxDim))) : 1.0
        if scale > 1.05, let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(ci, forKey: kCIInputImageKey)
            lanczos.setValue(scale, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let upscaled = lanczos.outputImage { ci = upscaled }
        }

        let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
        return ciCtx.createCGImage(ci, from: ci.extent) ?? workingCG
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

// MARK: - Medical OCR Post-Normalizer (Traditional Variant & Clinical Homoglyph Cleanup)

enum MedicalOCRTextNormalizer {
    nonisolated private static let glyphReplacements: [(String, String)] = [
        ("成癮", "成瘾"), ("上癮", "上瘾"), ("葯", "药"), ("藥", "药"),
        ("未査", "未查"), ("检査", "检查"), ("檢査", "检查"), ("檢查", "检查"),
        ("輔助检查", "辅助检查"), ("辅助检査", "辅助检查"),
        ("門診", "门诊"), ("記錄", "记录"), ("診斷", "诊断"), ("珍断", "诊断"), ("處理", "处理"), ("從理", "处理"), ("整验", "检验"),
        ("醫囑", "医嘱"), ("處方", "处方"), ("醫師", "医师"), ("醫院", "医院"),
        ("劑量", "剂量"), ("驚厥", "惊厥"), ("癲癇", "癫痫"),
        ("素往史", "既往史"), ("帮往史", "既往史"), ("蕲物过敏史", "药物过敏史"), ("药物过鳅史", "药物过敏史"),
        ("香认过敏史", "否认过敏史"), ("香认过锹史", "否认过敏史"),
        ("義助检查", "辅助检查"), ("推验 ", "检验 "),
        ("注意奎项", "注意事项"), ("主意查项", "注意事项"), ("主意座项", "注意事项"), ("主意室项", "注意事项"), ("主意事项", "注意事项"),
        ("健感宣教", "健康宣教"), ("健感宣義", "健康宣教"), ("不适辦诊", "不适随诊"), ("不适绣诊", "不适随诊"), ("不适辣诊", "不适随诊"),
        ("心情愉说", "心情愉悦"), ("肠鸣音无六进", "肠鸣音无亢进"), ("腹都平软", "腹部平软"),
        ("疾理征未引出", "病理征未引出"), ("疾姐征未引出", "病理征未引出"),
        ("卫生股务中心", "卫生服务中心"), ("卫生照务中心", "卫生服务中心"), ("两肺未闻及于湿罗音", "两肺未闻及干湿罗音"),
        ("氯硝西洋", "氯硝西泮"), ("劳拉西洋", "劳拉西泮"), ("地西洋", "地西泮"), ("奥沙西洋", "奥沙西泮"),
        ("有佐匹克隆", "右佐匹克隆"), ("瓶伏沙明", "氟伏沙明"), ("氣休沙明", "氟伏沙明"),
        ("喹晓平", "喹硫平"), ("隆硫平", "喹硫平"), ("隆碗平", "喹硫平"),
        ("濟石酸唑吡坦片", "酒石酸唑吡坦片"),
        ("思话思", "思诺思"), ("赈甲酯", "哌甲酯"),
        ("幻觉安想", "幻觉妄想"), ("自知万部分", "自知力部分"), ("驱体不适", "躯体不适"),
        ("谵安", "谵妄"), ("晨颤", "震颤"), ("惠者", "患者"), ("建这", "建议"),
        ("必婆时", "必要时"), ("血液学指杯", "血液学指标"),
        ("心吧图", "心电图"), ("心心图", "心电图"), ("心屯图", "心电图"),
        ("过敏性哮瑞", "过敏性哮喘"), ("过敏性哮嘴", "过敏性哮喘"),
        ("病假参天", "病假叁天"), ("定期米院复诊", "定期来院复诊"),
        ("定期米院复珍", "定期来院复诊"),
        ("500m1/袋", "500ml/袋"), ("500 m1", "500 ml"), ("500 m］", "500 ml"),
        ("mg od 口服", "mg qd 口服"), ("mg ad 口服", "mg qd 口服"),
        ("肝功能組合", "肝功能组合"), ("尿素測定", "尿素测定"), ("血清尿酸測定", "血清尿酸测定")
    ]

    nonisolated static func normalize(_ raw: String, customDrugNames: [String] = []) -> String {
        var text = raw
        // Fix common OCR 'P026-' / 'O026-' -> '2026-' on dates
        if let yearRegex = try? NSRegularExpression(pattern: "(?m)^[PO]0(\\d{2}-\\d{2}-\\d{2})") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = yearRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "20$1")
        }
        for (wrong, right) in glyphReplacements {
            if text.contains(wrong) {
                text = text.replacingOccurrences(of: wrong, with: right)
            }
        }
        // Restore 1-character OCR typos against the full clinical terminology lexicon + user's local drug library
        let lexiconCandidates = MedicalTerminologyLexicon.allTerms(including: customDrugNames)
            .filter { $0.count >= 4 && $0.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) } }
        if !lexiconCandidates.isEmpty {
            text = restoreNearMatchDrugNames(in: text, drugNames: lexiconCandidates)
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

// MARK: - Structured Parser & Readable Formatter for Chinese Outpatient Medical Records

enum MedicalRecordParser {
    private enum ActiveSection {
        case none
        case chiefComplaint
        case presentHistory
        case pastHistory
        case drugAllergy
        case mentalExam
        case physicalExam
        case auxiliaryExam
        case diagnosis
        case treatment
        case labTest
        case precautions
    }

    private enum PendingField {
        case none
        case dateTime
        case department
        case hospital
        case physician
    }

    /// Canonical ordered section-header definitions (longer labels first so prefix matching is unambiguous).
    nonisolated private static let sectionHeaderLabels: [(labels: [String], section: ActiveSection)] = [
        (["主诉"], .chiefComplaint),
        (["现病史"], .presentHistory),
        (["既往史", "个人史", "家族史", "婚育史", "既往病史"], .pastHistory),
        (["药物过敏史", "过敏史及不良反应", "药品过敏史", "过敏史", "过敏情况"], .drugAllergy),
        (["精神检查", "精神状况检查", "心理检查"], .mentalExam),
        (["体格检查", "专科检查", "一般检查", "体征检查", "查体"], .physicalExam),
        (["辅助检查", "影像检查", "检查结果"], .auxiliaryExam),
        (["临床诊断", "初步诊断", "门诊诊断", "中医诊断", "西医诊断", "补充诊断", "诊断意见", "诊断"], .diagnosis),
        (["处理意见", "治疗意见", "治疗方案", "用药建议", "药物治疗", "西药处方", "中成药", "处方", "配药", "处置", "处理", "Rp", "RP"], .treatment),
        (["实验室检查", "检验项目", "化验检查", "检验检查", "化验", "检验"], .labTest),
        (["注意事项", "健康宣教", "健康指导", "随访建议", "用药注意", "生活指导", "医嘱及注意事项", "医嘱", "特别提示"], .precautions)
    ]

    nonisolated private static let physicianLabels: [String] = [
        "医师签名", "医生签名", "接诊医师", "接诊医生", "主治医师", "主治医生",
        "经治医师", "经治医生", "开单医师", "开单医生", "处方医师", "签名医师",
        "医师", "医生", "签名"
    ]

    nonisolated static func parse(rawText: String, knownDrugs: [String] = MedicalRecordOCRService.builtinClinicalVocabulary) -> ParsedMedicalRecord {
        let preprocessed = splitInlineSectionHeaders(rawText)
        let rawLines = preprocessed
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var result = ParsedMedicalRecord(rawText: rawText)
        var complaintLines: [String] = []
        var presentHistoryLines: [String] = []
        var pastHistoryLines: [String] = []
        var drugAllergyLines: [String] = []
        var mentalExamLines: [String] = []
        var physicalExamLines: [String] = []
        var auxiliaryExamLines: [String] = []
        var diagnosisLines: [String] = []
        var treatmentLines: [String] = []
        var labTestLines: [String] = []
        var precautionLines: [String] = []

        var section: ActiveSection = .none
        var pendingField: PendingField = .none
        var footerIndex: Int? = nil
        var bodyStartIndex: Int = rawLines.count

        for (idx, line) in rawLines.enumerated() {
            if footerIndex == nil,
               line.contains("本页以下空白") || line.contains("以下空白") || line.contains("空自无效") || line.contains("空白无效") {
                footerIndex = idx
            }
            if bodyStartIndex == rawLines.count {
                let norm = stripLeadingMarginNoise(normalizePunctuation(line))
                if matchSectionHeader(norm) != nil {
                    bodyStartIndex = idx
                }
            }
        }

        for (idx, originalLine) in rawLines.enumerated() {
            var line = stripLeadingMarginNoise(normalizePunctuation(originalLine))
            if isBoilerplateLine(line) {
                continue
            }

            // 0. Resolve pending single-label field from the previous line (common in scanned table cells!)
            if matchSectionHeader(line) == nil {
                switch pendingField {
                case .dateTime:
                    if let dt = extractDateTimeAndDepartment(from: line) {
                        if result.date == nil, let d = dt.date { result.date = d }
                        if result.time.isEmpty, let t = dt.time { result.time = t }
                        if result.department.isEmpty, let dept = dt.department { result.department = dept }
                        if result.date != nil && !result.time.isEmpty && !result.department.isEmpty {
                            pendingField = .none
                        }
                        continue
                    } else if result.department.isEmpty, isLikelyDepartmentName(line) {
                        result.department = cleanInlineValue(line)
                        pendingField = .none
                        continue
                    }
                    pendingField = .none
                case .department:
                    if result.department.isEmpty, !line.isEmpty, !isMetadataNoiseLine(line) {
                        result.department = cleanInlineValue(line)
                        pendingField = .none
                        continue
                    }
                    pendingField = .none
                case .hospital:
                    if result.hospital.isEmpty, let h = extractHospital(from: line) {
                        result.hospital = h
                        pendingField = .none
                        continue
                    }
                    pendingField = .none
                case .physician:
                    let candidate = cleanPhysicianName(line)
                    if !candidate.isEmpty {
                        result.physician = candidate
                        pendingField = .none
                        continue
                    }
                    pendingField = .none
                case .none:
                    break
                }
            } else {
                pendingField = .none
            }

            // 1. Hospital name (e.g., "上海市精神卫生中心门诊记录单" or left-column "上海市浦东新区南汇..." in 4-column record book)
            if result.hospital.isEmpty, idx <= bodyStartIndex + 6 {
                if let hospital = extractHospital(from: line) {
                    result.hospital = hospital
                    if line.contains("记录单") || line.contains("门诊病历") || line.contains("病历单") || line.contains("处方笺") || line == hospital {
                        continue
                    }
                } else if line.hasPrefix("上海市") || line.hasPrefix("北京市") || line.hasPrefix("广州市") || line.hasPrefix("深圳市"),
                          (line.contains("区") || line.contains("县") || line.contains("社区") || line.contains("卫生")),
                          matchSectionHeader(line) == nil {
                    // Left-column wrapped hospital prefix (e.g., "上海市浦东新区南汇新" + next line "城镇社区卫生服务中心")
                    result.hospital = line
                    continue
                }
            } else if !result.hospital.isEmpty, idx <= bodyStartIndex + 8,
                      !result.hospital.hasSuffix("院") && !result.hospital.hasSuffix("中心") && !result.hospital.hasSuffix("所"),
                      (line.contains("社区") || line.contains("卫生") || line.contains("医院") || line.contains("中心")),
                      matchSectionHeader(line) == nil {
                result.hospital += line
                continue
            }

            // 2. Explicit physician signature / doctor label (can appear in header OR at the very bottom!)
            if let doc = extractAfterLabel(line, labels: physicianLabels, allowSpaceSeparator: true, allowPeriodSeparator: true) {
                let cleaned = cleanPhysicianName(doc)
                if cleaned.isEmpty {
                    pendingField = .physician
                } else {
                    // Prefer explicit trailing "医师签名" over earlier header doctor if present
                    if result.physician.isEmpty || line.contains("签名") {
                        result.physician = cleaned
                    }
                }
                continue
            }

            // 3. Date / Time / Trailing Department (supports single-line, multi-cell split, and standalone time)
            if let rest = extractAfterLabel(line, labels: ["日期时间", "就诊日期", "就诊时间", "开具日期", "挂号时间", "接诊时间", "诊疗日期"], allowSpaceSeparator: true) {
                if rest.isEmpty {
                    pendingField = .dateTime
                    continue
                }
                if let dt = extractDateTimeAndDepartment(from: rest) {
                    if result.date == nil, let d = dt.date { result.date = d }
                    if result.time.isEmpty, let t = dt.time { result.time = t }
                    if result.department.isEmpty, let dept = dt.department { result.department = dept }
                    if result.time.isEmpty || result.department.isEmpty {
                        pendingField = .dateTime
                    }
                    continue
                }
            }
            if idx < bodyStartIndex + 3, let dt = extractDateTimeAndDepartment(from: line) {
                if result.date == nil, let d = dt.date { result.date = d }
                if result.time.isEmpty, let t = dt.time { result.time = t }
                if result.department.isEmpty, let dept = dt.department { result.department = dept }
                if isPureDateOrTimeLine(line) || line.contains("日期") || line.contains("时间") {
                    if result.time.isEmpty || result.department.isEmpty {
                        pendingField = .dateTime
                    }
                    continue
                }
            }

            // 4. Explicit department label (inline, space-separated, or next-line value)
            if result.department.isEmpty, let dept = extractAfterLabel(line, labels: ["就诊科室", "门诊科室", "挂号科室", "临床科室", "科室", "科别"], allowSpaceSeparator: true) {
                let cleaned = cleanInlineValue(dept)
                if cleaned.isEmpty {
                    pendingField = .department
                } else {
                    result.department = cleaned
                }
                continue
            }

            // 5. Header/left-column standalone department fallback (e.g. "全科（申港）", "成瘾和疼痛", "心身医学科")
            if idx <= bodyStartIndex + 6 && result.department.isEmpty && !isMetadataNoiseLine(line) && isLikelyDepartmentName(line) {
                result.department = cleanInlineValue(line)
                continue
            }

            // 6. Skip hospital metadata rows
            if isMetadataNoiseLine(line) {
                continue
            }

            // 7. Match any of the 11 clinical section headers
            if let matched = matchSectionHeader(line) {
                section = matched.section
                pendingField = .none
                if !matched.rest.isEmpty {
                    appendLine(
                        matched.rest,
                        to: section,
                        complaint: &complaintLines,
                        presentHistory: &presentHistoryLines,
                        pastHistory: &pastHistoryLines,
                        drugAllergy: &drugAllergyLines,
                        mentalExam: &mentalExamLines,
                        physicalExam: &physicalExamLines,
                        auxiliaryExam: &auxiliaryExamLines,
                        diagnosis: &diagnosisLines,
                        treatment: &treatmentLines,
                        labTest: &labTestLines,
                        precautions: &precautionLines
                    )
                }
                continue
            }

            // 8. Physician signature heuristic near footer (standalone name OR merged onto end of sick-leave/tail line)
            let nearFooter = (footerIndex != nil && idx < footerIndex! && idx >= max(0, footerIndex! - 4))
                || (footerIndex == nil && idx >= max(0, rawLines.count - 3))
            if nearFooter, result.physician.isEmpty {
                let nameCandidate = cleanPhysicianName(line)
                if !nameCandidate.isEmpty, nameCandidate == line.trimmingCharacters(in: .whitespacesAndNewlines) {
                    result.physician = nameCandidate
                    continue
                }
                if let split = splitTrailingPhysicianFromSickLeaveLine(line) {
                    line = split.prefixLine
                    result.physician = split.physician
                }
            }

            // 9. Append continuation line to active section
            if let footerIndex, idx >= footerIndex { continue }
            appendLine(
                line,
                to: section,
                complaint: &complaintLines,
                presentHistory: &presentHistoryLines,
                pastHistory: &pastHistoryLines,
                drugAllergy: &drugAllergyLines,
                mentalExam: &mentalExamLines,
                physicalExam: &physicalExamLines,
                auxiliaryExam: &auxiliaryExamLines,
                diagnosis: &diagnosisLines,
                treatment: &treatmentLines,
                labTest: &labTestLines,
                precautions: &precautionLines
            )
        }

        // Compose formatted clinical summary (主诉 / 现病史 / 既往史 / 药物过敏史 / 精神检查 / 体格检查 / 辅助检查)
        result.chiefComplaint = formatClinicalSummary(
            complaintLines: complaintLines,
            presentHistoryLines: presentHistoryLines,
            pastHistoryLines: pastHistoryLines,
            drugAllergyLines: drugAllergyLines,
            mentalExamLines: mentalExamLines,
            physicalExamLines: physicalExamLines,
            auxiliaryExamLines: auxiliaryExamLines
        )

        // Compose formatted Diagnosis
        result.diagnosis = formatDiagnosis(diagnosisLines)

        // Compose formatted Prescriptions, Treatment, Lab Tests & Precautions (each drug & item cleanly numbered)
        let fullNarrativeForDrugScan = (presentHistoryLines + treatmentLines).joined(separator: "\n")
        result.prescriptions = formatPrescriptionsAndOrders(
            treatmentLines: treatmentLines,
            labTestLines: labTestLines,
            precautionLines: precautionLines,
            fullClinicalText: fullNarrativeForDrugScan,
            knownDrugs: knownDrugs
        )

        return result
    }

    nonisolated private static func appendLine(
        _ line: String,
        to section: ActiveSection,
        complaint: inout [String],
        presentHistory: inout [String],
        pastHistory: inout [String],
        drugAllergy: inout [String],
        mentalExam: inout [String],
        physicalExam: inout [String],
        auxiliaryExam: inout [String],
        diagnosis: inout [String],
        treatment: inout [String],
        labTest: inout [String],
        precautions: inout [String]
    ) {
        switch section {
        case .chiefComplaint: complaint.append(line)
        case .presentHistory: presentHistory.append(line)
        case .pastHistory: pastHistory.append(line)
        case .drugAllergy: drugAllergy.append(line)
        case .mentalExam: mentalExam.append(line)
        case .physicalExam: physicalExam.append(line)
        case .auxiliaryExam: auxiliaryExam.append(line)
        case .diagnosis: diagnosis.append(line)
        case .treatment: treatment.append(line)
        case .labTest: labTest.append(line)
        case .precautions: precautions.append(line)
        case .none: break
        }
    }

    /// Splits mid-line clinical section headers onto their own lines so compact hospital rows like
    /// `"既往史：无 药物过敏史：否认"` or `"体格检查：未查 辅助检查：血常规正常 医师签名：王钰萍"`
    /// are parsed accurately into separate sections.
    nonisolated private static func splitInlineSectionHeaders(_ raw: String) -> String {
        let allHeaderLabels = sectionHeaderLabels.flatMap(\.labels) + physicianLabels + [
            "日期时间", "就诊日期", "就诊时间", "就诊科室", "门诊科室", "挂号科室", "科室", "科别"
        ]
        // Sort longest first so "药物过敏史" matches before "过敏史", "临床诊断" before "诊断", etc.
        let sortedLabels = Array(Set(allHeaderLabels)).sorted { $0.count > $1.count }
        let escaped = sortedLabels.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        // Match a header preceded by non-newline whitespace or sentence-ending punctuation
        let pattern = "(?<=[^\\n])(?:[ \\t\\u3000]+|(?<=[。；;！!]))(\(escaped))(?=(?:[（(][^）)\\n]{1,14}[）)])?[:：,，])"
        var output = raw
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: "\n$1")
        }
        // Also split when left-column hospital text runs directly into "现病史:" / "主诉:" without a space
        if let gluedRegex = try? NSRegularExpression(pattern: "(?<=[^\\n])(主诉|现病史)(?=[:：,，])") {
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = gluedRegex.stringByReplacingMatches(in: output, range: range, withTemplate: "\n$1")
        }
        return output
    }

    nonisolated private static func matchSectionHeader(_ line: String) -> (section: ActiveSection, rest: String)? {
        for entry in sectionHeaderLabels {
            if let rest = extractAfterLabel(line, labels: entry.labels, allowSpaceSeparator: true, allowCommaSeparator: true, allowParentheticalSuffix: true) {
                return (entry.section, rest)
            }
        }
        return nil
    }

    // MARK: - Readable Formatting

    nonisolated private static func formatClinicalSummary(
        complaintLines: [String],
        presentHistoryLines: [String],
        pastHistoryLines: [String],
        drugAllergyLines: [String],
        mentalExamLines: [String],
        physicalExamLines: [String],
        auxiliaryExamLines: [String]
    ) -> String {
        var blocks: [String] = []
        let ordered: [(title: String, lines: [String])] = [
            ("【主诉】", complaintLines),
            ("【现病史】", presentHistoryLines),
            ("【既往史】", pastHistoryLines),
            ("【药物过敏史】", drugAllergyLines),
            ("【精神检查】", mentalExamLines),
            ("【体格检查】", physicalExamLines),
            ("【辅助检查】", auxiliaryExamLines)
        ]
        for item in ordered {
            let text = cleanProse(joinParagraphLines(item.lines))
            if !text.isEmpty {
                blocks.append("\(item.title)\n\(text)")
            }
        }
        return blocks.joined(separator: "\n\n")
    }

    nonisolated private static func formatDiagnosis(_ lines: [String]) -> String {
        let items = lines
            .flatMap { line -> [String] in
                let byPunct = line.components(separatedBy: CharacterSet(charactersIn: ";；\n"))
                return byPunct.flatMap { part -> [String] in
                    let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Also split space-separated short diagnoses like "失眠 鼻炎"
                    let spaceParts = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    if spaceParts.count >= 2 && spaceParts.allSatisfy({ $0.count >= 2 && $0.count <= 14 }) {
                        return spaceParts
                    }
                    return [trimmed]
                }
            }
            .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，。;；"))) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = items.filter { seen.insert($0).inserted }
        if unique.count <= 1 {
            return unique.first ?? ""
        }
        return unique.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
    }

    /// Formats prescriptions, treatment orders, lab tests & precautions cleanly:
    /// - Extracts each medication onto its own numbered line (`1. 药品名 — 剂量/用法`)
    /// - Numbers each section (`【处理 / 医嘱】`, `【检验】`, `【注意事项】`) clearly for easy reading.
    nonisolated private static func formatPrescriptionsAndOrders(
        treatmentLines: [String],
        labTestLines: [String],
        precautionLines: [String],
        fullClinicalText: String,
        knownDrugs: [String]
    ) -> String {
        let (extractedMedications, remainingTreatmentLines) = extractMedicationLines(
            treatmentLines: treatmentLines,
            fullClinicalText: fullClinicalText,
            knownDrugs: knownDrugs
        )
        let orderItems = extractNumberedOrderItems(from: remainingTreatmentLines)
        let labItems = extractNumberedOrderItems(from: labTestLines)
        let precautionItems = extractNumberedOrderItems(from: precautionLines)

        var sections: [String] = []
        if !extractedMedications.isEmpty {
            let medBlock = extractedMedications.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            sections.append("【处方 / 涉及药品】\n\(medBlock)")
        }

        if !orderItems.isEmpty {
            let orderBlock = orderItems.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            sections.append("【处理 / 医嘱】\n\(orderBlock)")
        }

        if !labItems.isEmpty {
            let labBlock = labItems.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            sections.append("【检验】\n\(labBlock)")
        }

        if !precautionItems.isEmpty {
            let noteBlock = precautionItems.enumerated()
                .map { "\($0.offset + 1). \($0.element)" }
                .joined(separator: "\n")
            sections.append("【注意事项】\n\(noteBlock)")
        }

        return sections.joined(separator: "\n\n")
    }

    /// Extracts individual medications (one entry per drug, preserving dosage when found)
    /// from explicit prescription lines or known drug mentions in the record, and returns remaining non-Rx order lines.
    nonisolated private static func extractMedicationLines(
        treatmentLines: [String],
        fullClinicalText: String,
        knownDrugs: [String]
    ) -> (medications: [String], remainingOrderLines: [String]) {
        var found: [(name: String, detail: String?)] = []
        var remainingOrderLines: [String] = []

        func recordDrug(name: String, detail: String?) {
            let cleanName = name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "、,，.。;；:：")))
            guard cleanName.count >= 2 else { return }
            // Deduplicate exact matches AND substring duplicates (e.g., skip "布洛芬" if "布洛芬缓释胶囊" already recorded, or skip "佐匹克隆" if "右佐匹克隆" already recorded)
            if let existingIdx = found.firstIndex(where: { $0.name == cleanName || $0.name.contains(cleanName) }) {
                if found[existingIdx].detail == nil, let detail, !detail.isEmpty {
                    found[existingIdx].detail = detail
                }
                return
            }
            found.append((cleanName, detail))
        }

        // 1. Explicit prescription lines (e.g. "处方 氯化钠注射液 0.9%*500ml/袋 10袋 500 ml Bid 其他" or "(10mg) 酒石酸唑吡坦片 10mg*7片/盒 7片 10 mg qd 口服")
        let explicitRxRegex = try? NSRegularExpression(
            pattern: "^(?:\\d+[\\.、)）]\\s*)?(?:(?:处方|西药|中成药|配药)[:：\\s]+)?(?:[（(][^）)\\n]{1,12}[）)]\\s*)?([\\u4e00-\\u9fa5]{2,14}(?:缓释胶囊|肠溶胶囊|缓释片|肠溶片|分散片|咀嚼片|口腔崩解片|口服液|注射液|喷雾剂|气雾剂|滴眼液|软膏|贴剂|胶囊|颗粒|滴剂|片))(.*)$"
        )
        for line in treatmentLines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let explicitRxRegex,
               let match = explicitRxRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
               let rName = Range(match.range(at: 1), in: trimmed),
               let rRest = Range(match.range(at: 2), in: trimmed) {
                let name = String(trimmed[rName])
                let rest = String(trimmed[rRest]).trimmingCharacters(in: .whitespacesAndNewlines)
                recordDrug(name: name, detail: rest.isEmpty ? nil : rest)
            } else {
                remainingOrderLines.append(line)
            }
        }

        // 2. Match known drugs (from user's LocalDrug library + built-in pharmacopoeia) with optional preceding/following dosage
        let sortedKnown = knownDrugs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 && !$0.hasSuffix("科") && !$0.contains("障碍") && !$0.contains("常规") && !$0.contains("功能") && $0 != "心电图" && $0 != "成瘾和疼痛" }
            .sorted { $0.count > $1.count }

        let scanText = fullClinicalText
        for drug in sortedKnown {
            guard scanText.contains(drug) else { continue }
            let escaped = NSRegularExpression.escapedPattern(for: drug)
            let prePattern = "(\\d+(?:\\.\\d+)?\\s*(?:mg|g|ml|mL|ug|μg|片|粒|袋|支))\\s*\(escaped)"
            let postPattern = "\(escaped)\\s*[（(]?(\\d+(?:\\.\\d+)?\\s*(?:mg|g|ml|mL|ug|μg|片|粒|袋|支)[^，,。;；\\n]{0,12})[)）]?"
            var doseDetail: String? = nil
            if let regex = try? NSRegularExpression(pattern: prePattern, options: [.caseInsensitive]),
               let match = regex.firstMatch(in: scanText, range: NSRange(scanText.startIndex..<scanText.endIndex, in: scanText)),
               let r = Range(match.range(at: 1), in: scanText) {
                doseDetail = String(scanText[r]).replacingOccurrences(of: " ", with: "")
            } else if let regex = try? NSRegularExpression(pattern: postPattern, options: [.caseInsensitive]),
                      let match = regex.firstMatch(in: scanText, range: NSRange(scanText.startIndex..<scanText.endIndex, in: scanText)),
                      let r = Range(match.range(at: 1), in: scanText) {
                doseDetail = String(scanText[r]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            recordDrug(name: drug, detail: doseDetail)
        }

        let meds = found.map { item in
            if let detail = item.detail, !detail.isEmpty {
                return "\(item.name) — \(detail)"
            }
            return item.name
        }
        return (meds, remainingOrderLines)
    }

    /// Breaks treatment prose & numbered items into clean, readable, individually numbered advice lines.
    nonisolated private static func extractNumberedOrderItems(from lines: [String]) -> [String] {
        var rawBlocks: [String] = []
        let numberedPrefix = try? NSRegularExpression(pattern: "^\\d+[\\.、)）]\\s*")

        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let isExplicitNumbered = numberedPrefix?.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)) != nil
            let startsNewBlock = isExplicitNumbered || trimmed.hasPrefix("病假") || trimmed.hasPrefix("注:") || trimmed.hasPrefix("注：")
            if rawBlocks.isEmpty || startsNewBlock {
                rawBlocks.append(trimmed)
            } else {
                rawBlocks[rawBlocks.count - 1] += trimmed
            }
        }

        var items: [String] = []
        for block in rawBlocks {
            var stripped = block
            if let numberedPrefix {
                stripped = numberedPrefix.stringByReplacingMatches(
                    in: stripped,
                    range: NSRange(stripped.startIndex..<stripped.endIndex, in: stripped),
                    withTemplate: ""
                )
            }
            stripped = cleanProse(stripped)
            guard !stripped.isEmpty else { continue }

            // Split long unnumbered narrative paragraphs (> 42 chars) on sentence boundaries ("。" / "！") so each instruction gets its own number
            let isAlreadySingleInstruction = stripped.count <= 48 || block != stripped
            if isAlreadySingleInstruction {
                items.append(stripped)
            } else {
                let sentences = splitChineseSentences(stripped)
                for sentence in sentences where !sentence.isEmpty {
                    items.append(sentence)
                }
            }
        }
        return items
    }

    nonisolated private static func splitChineseSentences(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ch == "。" || ch == "！" || ch == "!" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result.append(trimmed) }
                current = ""
            }
        }
        let remainder = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !remainder.isEmpty { result.append(remainder) }
        return result
    }

    nonisolated private static func cleanProse(_ text: String) -> String {
        text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: " ,", with: "，")
            .replacingOccurrences(of: " .", with: "。")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Header & Field Helpers

    nonisolated private static func normalizePunctuation(_ s: String) -> String {
        s.replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated private static func looksLikeSectionHeader(_ line: String) -> Bool {
        let headers = ["主诉", "现病史", "既往史", "精神检查", "体格检查", "辅助检查", "临床诊断", "初步诊断", "门诊诊断", "诊断", "处理", "处置", "处方", "医嘱"]
        return headers.contains { line.hasPrefix("\($0):") || line == $0 }
    }

    nonisolated private static func isBoilerplateLine(_ line: String) -> Bool {
        let compact = line
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-_—一"))
        if compact.isEmpty { return true }
        let exactNoise: Set<String> = [
            "粘贴处", "粘帖处", "日期", "记录", "录", "日期记录", "门诊记录单", "门诊病历", "自来",
            "医院名称", "就医记录", "就医記记录", "就医记求", "医师签章", "第"
        ]
        if exactNoise.contains(compact) { return true }
        if compact.contains("本页以下空白") || compact.contains("以下空白") || compact.contains("空自无效") || compact.contains("空白无效") { return true }
        // Page number footers like "第4页共73页", "5页共73页"
        if let pageRegex = try? NSRegularExpression(pattern: "^第?\\d+页(?:共\\d+页)?$"),
           pageRegex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) != nil {
            return true
        }
        // Stray non-medical background tokens (e.g. laptop keyboard keys like "command", "option")
        let lowerCompact = compact.lowercased()
        if ["command", "option", "shift", "control", "return", "delete", "fn"].contains(lowerCompact) {
            return true
        }
        if compact.lowercased().hasPrefix("no.") { return true }
        if let regex = try? NSRegularExpression(pattern: "^(?=[a-fA-F0-9-šŚśęîГ]*[a-fA-FšŚśęîГ])[-a-fA-F0-9šŚśęîГ]{6,}$"),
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
        // Note: UUID fragments MUST contain at least one hex letter [a-fA-F] so we NEVER strip YYYY-MM-DD dates!
        let patterns = [
            "^No\\.?\\s*\\S+\\s+",
            "^-[a-fA-F0-9šŚśę]{6,}\\s+",
            "^(?=[a-fA-F0-9-]*[a-fA-F])[a-fA-F0-9]{2,}-[a-fA-F0-9-]{4,}\\s+",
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

    /// Extracts date (`YYYY-MM-DD`, `YYYY/M/D`, `YYYY.M.D`, `YYYY年M月D日`), time (`HH:mm`, `HH:mm:ss`, `HH时mm分`, even standalone or glued to date),
    /// and optional trailing Chinese department name.
    nonisolated private static func extractDateTimeAndDepartment(from line: String) -> (date: Date?, time: String?, department: String?)? {
        var foundDate: Date?
        var foundTime: String?
        var foundDepartment: String?

        // 1. Date + optional time (with or without space!) + optional trailing department
        let datePattern = "(20\\d{2})\\s*[-/\\.年]\\s*(\\d{1,2})\\s*[-/\\.月]\\s*(\\d{1,2})日?(?:\\s*(\\d{1,2})\\s*[:时]\\s*(\\d{2})(?:\\s*[:分]\\s*\\d{2}秒?)?)?(?:\\s*([\\u4e00-\\u9fa5]{2,12}))?"
        if let regex = try? NSRegularExpression(pattern: datePattern) {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            for match in regex.matches(in: line, range: range) {
                func group(_ idx: Int) -> String? {
                    let r = match.range(at: idx)
                    guard r.location != NSNotFound, let sr = Range(r, in: line) else { return nil }
                    return String(line[sr])
                }
                if let yStr = group(1), let mStr = group(2), let dStr = group(3),
                   let y = Int(yStr), let m = Int(mStr), let d = Int(dStr),
                   (1...12).contains(m), (1...31).contains(d),
                   let parsedDate = Calendar.current.date(from: DateComponents(year: y, month: m, day: d)) {
                    foundDate = parsedDate
                }
                if let hStr = group(4), let minStr = group(5), let h = Int(hStr), let min = Int(minStr),
                   (0...23).contains(h), (0...59).contains(min) {
                    foundTime = String(format: "%02d:%02d", h, min)
                }
                if let trailing = group(6),
                   !["星期", "周", "门诊记录", "记录", "日期", "时间", "是否", "就诊科室", "门诊科室", "挂号科室", "科室", "科别"].contains(where: { trailing.hasPrefix($0) }) {
                    foundDepartment = trailing
                }
            }
        }

        // 2. Standalone time fallback (e.g. "14:19:00" or "14:19 成瘾和疼痛" when date & time split into separate table cells!)
        if foundTime == nil {
            let timePattern = "(?:^|\\s)(\\d{1,2})\\s*[:时]\\s*(\\d{2})(?:\\s*[:分]\\s*\\d{2}秒?)?(?:\\s*([\\u4e00-\\u9fa5]{2,12}))?"
            if let regex = try? NSRegularExpression(pattern: timePattern) {
                let range = NSRange(line.startIndex..<line.endIndex, in: line)
                if let match = regex.firstMatch(in: line, range: range) {
                    func group(_ idx: Int) -> String? {
                        let r = match.range(at: idx)
                        guard r.location != NSNotFound, let sr = Range(r, in: line) else { return nil }
                        return String(line[sr])
                    }
                    if let hStr = group(1), let minStr = group(2), let h = Int(hStr), let min = Int(minStr),
                       (0...23).contains(h), (0...59).contains(min) {
                        foundTime = String(format: "%02d:%02d", h, min)
                        if foundDepartment == nil,
                           let trailing = group(3),
                           !["星期", "周", "记录", "日期", "时间", "是否"].contains(where: { trailing.hasPrefix($0) }) {
                            foundDepartment = trailing
                        }
                    }
                }
            }
        }

        guard foundDate != nil || foundTime != nil || foundDepartment != nil else { return nil }
        return (foundDate, foundTime, foundDepartment)
    }

    nonisolated private static func isPureDateOrTimeLine(_ line: String) -> Bool {
        let compact = line.replacingOccurrences(of: " ", with: "")
        let patterns = [
            "^20\\d{2}[-/\\.年]\\d{1,2}[-/\\.月]\\d{1,2}日?$",
            "^\\d{1,2}[:时]\\d{2}(?:[:分]\\d{2}秒?)?$"
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               regex.firstMatch(in: compact, range: NSRange(compact.startIndex..<compact.endIndex, in: compact)) != nil {
                return true
            }
        }
        return false
    }

    nonisolated private static func isLikelyDepartmentName(_ line: String) -> Bool {
        let trimmed = cleanInlineValue(line)
        // Strip optional parenthetical clinic branch suffix like "全科（申港）" -> "全科"
        let base: String
        if let parenRegex = try? NSRegularExpression(pattern: "[（(][^）)]{1,8}[）)]$"),
           let match = parenRegex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)),
           let sr = Range(match.range, in: trimmed) {
            base = String(trimmed[..<sr.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            base = trimmed
        }
        guard (2...12).contains(base.count) else { return false }
        guard base.unicodeScalars.allSatisfy({ (0x4E00...0x9FFF).contains($0.value) }) else { return false }
        if base.hasSuffix("科") || base.hasSuffix("门诊") || base.hasSuffix("专科") || base.hasSuffix("病区") {
            let exclude = ["门诊记录", "门诊病历"]
            return !exclude.contains(where: { base.contains($0) })
        }
        let knownDepts = ["成瘾和疼痛", "临床心理", "心身医学", "儿少精神", "老年精神", "情感障碍", "睡眠障碍", "焦虑障碍"]
        return knownDepts.contains { base.contains($0) }
    }

    nonisolated private static func extractAfterLabel(
        _ line: String,
        labels: [String],
        allowSpaceSeparator: Bool = false,
        allowCommaSeparator: Bool = false,
        allowPeriodSeparator: Bool = false,
        allowParentheticalSuffix: Bool = false
    ) -> String? {
        for label in labels {
            guard line.hasPrefix(label) else { continue }
            var remainder = String(line.dropFirst(label.count))
            if allowParentheticalSuffix,
               let parenRegex = try? NSRegularExpression(pattern: "^[（(][^）)\\n]{1,16}[）)]"),
               let match = parenRegex.firstMatch(in: remainder, range: NSRange(remainder.startIndex..<remainder.endIndex, in: remainder)),
               let sr = Range(match.range, in: remainder) {
                remainder = String(remainder[sr.upperBound...])
            }
            if remainder.isEmpty {
                return ""
            }
            if remainder.hasPrefix(":") {
                return String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if allowSpaceSeparator && remainder.hasPrefix(" ") {
                return String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if allowCommaSeparator && (remainder.hasPrefix("，") || remainder.hasPrefix(",")) {
                return String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if allowPeriodSeparator && (remainder.hasPrefix("。") || remainder.hasPrefix(".")) {
                return String(remainder.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    nonisolated private static func cleanPhysicianName(_ raw: String) -> String {
        var text = cleanInlineValue(raw)
        // Strip trailing date / time / stamp noise sometimes printed next to signature
        if let regex = try? NSRegularExpression(pattern: "\\s*(?:20\\d{2}[-/\\.年].*|\\d{1,2}:\\d{2}.*|[（(].*[)）])$") {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard isLikelyChinesePersonName(text) else { return "" }
        return text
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
}
