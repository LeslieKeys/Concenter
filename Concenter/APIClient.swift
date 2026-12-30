import Foundation
import SwiftData
import UniformTypeIdentifiers
import Compression
import PDFKit

enum APIError: LocalizedError {
    case server(String)
    var errorDescription: String? {
        if case .server(let message) = self { return message }
        return nil
    }
}

enum CSVDrugImporter {
    static func importCSV(_ data: Data, into context: ModelContext) throws -> Int {
        guard var text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw APIError.server("无法读取文件编码，请将 CSV 保存为 UTF-8")
        }
        text = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        let rows = parse(text)
        guard let headers = rows.first, rows.count > 1 else { throw APIError.server("CSV 文件没有可导入的数据") }
        func normalize(_ header: String) -> String {
            header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
        }
        let normalizedHeaders = headers.map(normalize)
        let existing = try context.fetch(FetchDescriptor<LocalDrug>())
        var importedByKey: [String: LocalDrug] = [:]
        var seenExistingByKey: [String: LocalDrug] = [:]
        func drugKey(_ name: String, _ tradeName: String?) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines) + "|" +
                (tradeName ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for drug in existing where drug.deletedAt == nil {
            let key = drugKey(drug.name, drug.tradeName)
            if seenExistingByKey[key] == nil { seenExistingByKey[key] = drug }
        }
        var imported = 0
        for cells in rows.dropFirst() {
            func value(_ hints: [String]) -> String? {
                for hint in hints {
                    let normalized = normalize(hint)
                    guard let column = normalizedHeaders.firstIndex(where: { $0 == normalized }) ??
                        normalizedHeaders.firstIndex(where: { $0.contains(normalized) }),
                        let result = cells.indices.contains(column) ? cells[column].trimmingCharacters(in: .whitespacesAndNewlines) : nil,
                        !result.isEmpty else { continue }
                    return result
                }
                return nil
            }
            guard let name = value(["产品名称", "通用名称", "药品名称", "名称", "name", "generic name", "product name", "drug name"]) else { continue }
            func number(_ hints: [String]) -> Double? { value(hints).flatMap(Double.init) }
            let tradeName = value(["商品名", "trade name", "brand name"])
            let approvalNumber = value(["批准文号", "approval number", "approval no"])
            let companyCN = value(["公司名称中文", "生产厂商", "manufacturer", "公司", "company"])
            let companyEN = value(["公司名称英文", "生产厂商英文", "company en"])
            let mahCN = value(["上市许可持有人中文", "上市许可持有人", "许可持有人"])
            let mahEN = value(["上市许可持有人英文", "mah en"])
            let dosageForm = value(["剂型", "dosage form", "form"])
            let specification = value(["规格", "specification", "strength"])
            let drugCode = value(["药品编码", "溯源编码", "drug code", "编码"])
            let drugCodeRemark = value(["编码备注", "code remark"])
            let halflifeHours = number(["半衰期", "half-life", "halflife"])
            let tmaxHours = number(["达峰", "最高疗效", "tmax", "time to peak"])

            let key = drugKey(name, tradeName)
            if let match = importedByKey[key] ?? seenExistingByKey[key] {
                if match.approvalNumber == nil { match.approvalNumber = approvalNumber }
                if match.companyCN == nil { match.companyCN = companyCN }
                if match.companyEN == nil { match.companyEN = companyEN }
                if match.mahCN == nil { match.mahCN = mahCN }
                if match.mahEN == nil { match.mahEN = mahEN }
                if match.dosageForm == nil { match.dosageForm = dosageForm }
                if match.specification == nil { match.specification = specification }
                if match.drugCode == nil { match.drugCode = drugCode }
                if match.drugCodeRemark == nil { match.drugCodeRemark = drugCodeRemark }
                if match.halflifeHours == nil { match.halflifeHours = halflifeHours }
                if match.tmaxHours == nil { match.tmaxHours = tmaxHours }
                match.updatedAt = .now
                importedByKey[key] = match
            } else {
                let drug = LocalDrug(
                    name: name, tradeName: tradeName, approvalNumber: approvalNumber,
                    companyCN: companyCN, companyEN: companyEN, mahCN: mahCN, mahEN: mahEN,
                    dosageForm: dosageForm, specification: specification,
                    drugCode: drugCode, drugCodeRemark: drugCodeRemark,
                    halflifeHours: halflifeHours, tmaxHours: tmaxHours
                )
                context.insert(drug)
                importedByKey[key] = drug
            }
            imported += 1
        }
        do { try context.save() }
        catch { context.rollback(); throw error }
        return imported
    }

    static func parse(_ text: String) -> [[String]] {
        var rows: [[String]] = []; var row: [String] = []; var field = ""; var quoted = false
        let characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")); var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "\"" {
                if quoted, index + 1 < characters.count, characters[index + 1] == "\"" { field.append("\""); index += 1 }
                else { quoted.toggle() }
            } else if character == "," && !quoted { row.append(field.trimmingCharacters(in: .whitespacesAndNewlines)); field = "" }
            else if (character == "\n" || character == "\r") && !quoted {
                if character == "\r", index + 1 < characters.count, characters[index + 1] == "\n" { index += 1 }
                row.append(field.trimmingCharacters(in: .whitespacesAndNewlines)); field = ""
                if row.contains(where: { !$0.isEmpty }) { rows.append(row) }; row = []
            } else { field.append(character) }
            index += 1
        }
        row.append(field.trimmingCharacters(in: .whitespacesAndNewlines))
        if row.contains(where: { !$0.isEmpty }) { rows.append(row) }
        return rows
    }
}

enum SpreadsheetDrugImporter {
    static func importXLSX(_ data: Data, into context: ModelContext) throws -> Int {
        let extractor = XLSXExtractor(data: data)
        let rows = try extractor.rows()
        guard let headers = rows.first, !headers.isEmpty else {
            throw APIError.server("工作簿没有表头或可导入的数据")
        }
        guard rows.count > 1 else { return 0 }
        func normalizeHeader(_ header: String) -> String {
            header.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: " ", with: "")
                .replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
                .replacingOccurrences(of: "（", with: "(")
                .replacingOccurrences(of: "）", with: ")")
        }
        let normalizedHeaders = headers.map(normalizeHeader)
        func columnIndex(_ hints: [String], fallback: Int?) -> Int? {
            for hint in hints {
                let target = normalizeHeader(hint)
                if let exact = normalizedHeaders.firstIndex(of: target) { return exact }
            }
            for hint in hints {
                let target = normalizeHeader(hint)
                if let partial = normalizedHeaders.firstIndex(where: { $0.contains(target) }) { return partial }
            }
            if let fallback, headers.count >= 6, fallback < headers.count { return fallback }
            return nil
        }

        let nameCol = columnIndex(["通用名称", "产品名称", "药品名称", "名称", "name", "genericname", "drugname"], fallback: 0)
        guard let nameCol else {
            throw APIError.server("工作簿缺少“通用名称”或“名称”列")
        }
        let tradeCol = columnIndex(["商品名", "tradename", "brandname"], fallback: 1)
        let formCol = columnIndex(["剂型", "dosageform", "form"], fallback: 2)
        let specCol = columnIndex(["规格", "specification", "strength"], fallback: 3)
        let halfCol = columnIndex(["半衰期(小时)", "半衰期", "halflife", "halflifehours"], fallback: 4)
        let peakCol = columnIndex(["达峰时间(小时)", "达峰时间", "达峰", "最高疗效", "tmax", "tmaxhours", "timetopeak"], fallback: 5)
        let approvalCol = columnIndex(["批准文号", "approvalnumber", "approvalno"], fallback: nil)
        let companyCNCol = columnIndex(["生产厂商", "公司名称中文", "生产企业", "manufacturer", "companycn"], fallback: nil)
        let companyENCol = columnIndex(["生产厂商(英文)", "生产厂商英文", "公司名称英文", "companyen"], fallback: nil)
        let mahCNCol = columnIndex(["上市许可持有人", "上市许可持有人中文", "持有人", "许可持有人", "mahcn"], fallback: nil)
        let mahENCol = columnIndex(["上市许可持有人(英文)", "上市许可持有人英文", "持有人英文", "mahen"], fallback: nil)
        let codeCol = columnIndex(["药品编码", "溯源编码", "drugcode", "编码"], fallback: nil)
        let remarkCol = columnIndex(["编码备注", "drugcoderemark", "coderemark"], fallback: nil)

        var inserted = 0
        let existing = try context.fetch(FetchDescriptor<LocalDrug>())
        var importedByKey: [String: LocalDrug] = [:]
        var seenExistingByKey: [String: LocalDrug] = [:]
        func drugKey(_ name: String, _ tradeName: String?) -> String {
            name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines) + "|" +
                (tradeName ?? "").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        for drug in existing where drug.deletedAt == nil {
            let key = drugKey(drug.name, drug.tradeName)
            if seenExistingByKey[key] == nil { seenExistingByKey[key] = drug }
        }
        for cells in rows.dropFirst() {
            func cell(_ index: Int?) -> String? {
                guard let index, cells.indices.contains(index) else { return nil }
                let value = cells[index].trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
            guard let name = cell(nameCol) else { continue }
            let trade = cell(tradeCol), form = cell(formCol), specification = cell(specCol)
            let approval = cell(approvalCol), companyCN = cell(companyCNCol), companyEN = cell(companyENCol)
            let mahCN = cell(mahCNCol), mahEN = cell(mahENCol), drugCode = cell(codeCol), remark = cell(remarkCol)
            func hours(_ value: String?) -> Double? {
                guard let value else { return nil }
                let normalized = value.replacingOccurrences(of: ",", with: ".")
                let number = normalized.split(whereSeparator: { !$0.isNumber && $0 != "." && $0 != "-" }).first
                    .flatMap { Double($0) }
                guard let number, number > 0 else { return nil }
                let suffix = normalized.lowercased()
                if suffix.contains("分钟") || suffix.contains("min") { return number / 60 }
                if suffix.contains("天") || suffix.contains("day") { return number * 24 }
                return number
            }
            let half = hours(cell(halfCol)), peak = hours(cell(peakCol))
            let key = drugKey(name, trade)
            let match = importedByKey[key] ?? seenExistingByKey[key]
            if let match {
                if match.approvalNumber == nil { match.approvalNumber = approval }
                if match.companyCN == nil { match.companyCN = companyCN }
                if match.companyEN == nil { match.companyEN = companyEN }
                if match.mahCN == nil { match.mahCN = mahCN }
                if match.mahEN == nil { match.mahEN = mahEN }
                if match.dosageForm == nil { match.dosageForm = form }
                if match.specification == nil { match.specification = specification }
                if match.drugCode == nil { match.drugCode = drugCode }
                if match.drugCodeRemark == nil { match.drugCodeRemark = remark }
                if match.halflifeHours == nil { match.halflifeHours = half }
                if match.tmaxHours == nil { match.tmaxHours = peak }
                match.updatedAt = .now
                importedByKey[key] = match
            } else {
                let drug = LocalDrug(
                    name: name, tradeName: trade, approvalNumber: approval,
                    companyCN: companyCN, companyEN: companyEN, mahCN: mahCN, mahEN: mahEN,
                    dosageForm: form, specification: specification, drugCode: drugCode,
                    drugCodeRemark: remark, halflifeHours: half, tmaxHours: peak
                )
                context.insert(drug)
                importedByKey[key] = drug
            }
            inserted += 1
        }
        do { try context.save() }
        catch { context.rollback(); throw error }
        return inserted
    }
}

private struct XLSXExtractor {
    let data: Data

    func rows() throws -> [[String]] {
        guard data.count <= 32 * 1024 * 1024 else { throw APIError.server("XLSX 文件超过 32 MB，无法导入") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("concenter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try ZIPArchive.extract(data: data, to: root)
        let extractedFiles = allExtractedFiles(under: root)
        let shared = try sharedStrings(in: extractedFiles)
        guard let sheetURL = resolveFirstWorksheet(in: extractedFiles) else {
            throw APIError.server("工作簿不包含第一个工作表")
        }
        let parser = SheetXMLParser(shared: shared)
        let xml = XMLParser(contentsOf: sheetURL)
        guard let xml else { throw APIError.server("无法读取 Excel 工作表") }
        xml.delegate = parser
        guard xml.parse() else { throw APIError.server(xml.parserError?.localizedDescription ?? "Excel XML 解析失败") }
        return parser.rows
    }

    private func allExtractedFiles(under root: URL) -> [String: URL] {
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
        let basePath = resolvedRoot.path
        var map: [String: URL] = [:]
        guard let enumerator = FileManager.default.enumerator(at: resolvedRoot, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return map
        }
        for case let fileURL as URL in enumerator {
            guard (try? fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let full = fileURL.resolvingSymlinksInPath().standardizedFileURL.path
            guard full.hasPrefix(basePath + "/") else { continue }
            let relative = String(full.dropFirst(basePath.count + 1))
            map[relative.lowercased()] = fileURL
        }
        return map
    }

    private func resolveFirstWorksheet(in files: [String: URL]) -> URL? {
        // 1. Try resolving via xl/workbook.xml + xl/_rels/workbook.xml.rels
        if let wbURL = files["xl/workbook.xml"],
           let relsURL = files["xl/_rels/workbook.xml.rels"],
           let firstRelID = WorkbookFirstSheetParser.firstSheetRelID(at: wbURL),
           let target = WorkbookRelsParser.target(forRelID: firstRelID, at: relsURL) {
            let normalizedTarget = target
                .replacingOccurrences(of: "\\", with: "/")
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let candidate = normalizedTarget.lowercased().hasPrefix("xl/")
                ? normalizedTarget.lowercased()
                : "xl/\(normalizedTarget.lowercased())"
            if let found = files[candidate] { return found }
        }
        // 2. Standard path (case-insensitive)
        if let standard = files["xl/worksheets/sheet1.xml"] { return standard }
        // 3. Fallback: first worksheet XML in xl/worksheets/ (e.g. sheet2.xml or sheet.xml)
        let worksheetKeys = files.keys
            .filter { $0.hasPrefix("xl/worksheets/") && $0.hasSuffix(".xml") && !$0.contains("/_rels/") }
            .sorted()
        if let first = worksheetKeys.first { return files[first] }
        return nil
    }

    private func sharedStrings(in files: [String: URL]) throws -> [String] {
        guard let url = files["xl/sharedstrings.xml"] else { return [] }
        let parser = SharedStringsXMLParser()
        let xml = XMLParser(contentsOf: url)
        guard let xml else { return [] }
        xml.delegate = parser
        guard xml.parse() else { throw APIError.server("Excel 字符串表解析失败") }
        return parser.values
    }
}

private final class WorkbookFirstSheetParser: NSObject, XMLParserDelegate {
    private var relID: String?

    static func firstSheetRelID(at url: URL) -> String? {
        guard let xml = XMLParser(contentsOf: url) else { return nil }
        let parser = WorkbookFirstSheetParser()
        xml.delegate = parser
        _ = xml.parse()
        return parser.relID
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        guard relID == nil else { return }
        if elementName == "sheet" || elementName.hasSuffix(":sheet") {
            if let id = attributes["r:id"] ?? attributes["id"] {
                relID = id
            }
        }
    }
}

private final class WorkbookRelsParser: NSObject, XMLParserDelegate {
    private var targets: [String: String] = [:]

    static func target(forRelID id: String, at url: URL) -> String? {
        guard let xml = XMLParser(contentsOf: url) else { return nil }
        let parser = WorkbookRelsParser()
        xml.delegate = parser
        _ = xml.parse()
        return parser.targets[id]
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        if elementName == "Relationship", let id = attributes["Id"], let target = attributes["Target"] {
            targets[id] = target
        }
    }
}

private enum ZIPArchive {
    private static let maximumEntries = 512
    private static let maximumEntrySize = 64 * 1024 * 1024
    private static let maximumTotalSize = 128 * 1024 * 1024

    static func extract(data: Data, to root: URL) throws {
        let bytes = [UInt8](data)
        let eocd = max(0, bytes.count - 65_557)
        guard let end = (eocd..<max(eocd, bytes.count - 3)).reversed().first(where: { bytes[$0] == 0x50 && bytes[$0+1] == 0x4b && bytes[$0+2] == 0x05 && bytes[$0+3] == 0x06 }) else {
            throw APIError.server("XLSX 压缩目录无效")
        }
        let count = Int(u16(bytes, end + 10))
        guard count <= maximumEntries else { throw APIError.server("XLSX 包含过多文件") }
        var cursor = Int(u32(bytes, end + 16))
        var totalOutputSize = 0
        for _ in 0..<count {
            guard cursor + 46 <= bytes.count, u32(bytes, cursor) == 0x02014b50 else { throw APIError.server("XLSX 压缩目录已损坏") }
            let method = u16(bytes, cursor + 10)
            let compressedSize = Int(u32(bytes, cursor + 20))
            let uncompressedSize = Int(u32(bytes, cursor + 24))
            let nameLength = Int(u16(bytes, cursor + 28)), extraLength = Int(u16(bytes, cursor + 30)), commentLength = Int(u16(bytes, cursor + 32))
            let localOffset = Int(u32(bytes, cursor + 42))
            guard cursor + 46 + nameLength + extraLength + commentLength <= bytes.count,
                  uncompressedSize <= maximumEntrySize,
                  totalOutputSize <= maximumTotalSize - uncompressedSize else {
                throw APIError.server("XLSX 解压内容超过大小限制或压缩目录无效")
            }
            let rawPath = String(bytes: bytes[(cursor + 46)..<(cursor + 46 + nameLength)], encoding: .utf8) ?? ""
            var path = rawPath.replacingOccurrences(of: "\\", with: "/")
            while path.hasPrefix("./") { path = String(path.dropFirst(2)) }
            while path.hasPrefix("/") { path = String(path.dropFirst()) }
            totalOutputSize += uncompressedSize
            cursor += 46 + nameLength + extraLength + commentLength
            guard !path.isEmpty, !path.split(separator: "/").contains(".."), localOffset + 30 <= bytes.count,
                  u32(bytes, localOffset) == 0x04034b50 else { continue }
            let localName = Int(u16(bytes, localOffset + 26)), localExtra = Int(u16(bytes, localOffset + 28))
            let start = localOffset + 30 + localName + localExtra
            guard start >= 0, compressedSize >= 0, start <= bytes.count, compressedSize <= bytes.count - start else { throw APIError.server("XLSX 文件内容截断") }
            let compressed = Data(bytes[start..<(start + compressedSize)])
            let output: Data
            switch method {
            case 0: output = compressed
            case 8: output = try inflate(compressed, expectedSize: uncompressedSize)
            default: continue
            }
            guard output.count == uncompressedSize else { throw APIError.server("XLSX 解压后的文件大小不匹配") }
            let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL
            let destination = resolvedRoot.appendingPathComponent(path).standardizedFileURL
            guard destination.path.hasPrefix(resolvedRoot.path + "/") else { continue }
            if path.hasSuffix("/") { try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true) }
            else {
                try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try output.write(to: destination, options: .atomic)
            }
        }
    }

    private static func inflate(_ input: Data, expectedSize: Int) throws -> Data {
        if expectedSize == 0 { return Data() }
        guard expectedSize > 0, expectedSize <= maximumEntrySize else {
            throw APIError.server("XLSX 解压内容超过大小限制")
        }
        // Apple's COMPRESSION_ZLIB decodes raw DEFLATE (RFC 1951), which ZIP method 8 uses.
        // Stream decoding ensures high compression ratios never silently truncate and verifies stream end.
        return try inflateStream(input, expectedSize: expectedSize)
    }

    private static func inflateStream(_ input: Data, expectedSize: Int) throws -> Data {
        var stream = compression_stream(dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1), dst_size: 0, src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!, src_size: 0, state: nil)
        let dummy = stream.dst_ptr
        defer { dummy.deallocate() }
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw APIError.server("XLSX 解压初始化失败")
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(min(expectedSize, 4 * 1024 * 1024))
        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)

        return try input.withUnsafeBytes { rawInput in
            guard let baseAddress = rawInput.bindMemory(to: UInt8.self).baseAddress else {
                throw APIError.server("XLSX 压缩数据无效")
            }
            stream.src_ptr = baseAddress
            stream.src_size = input.count
            while true {
                let status: compression_status = chunk.withUnsafeMutableBufferPointer { buffer in
                    stream.dst_ptr = buffer.baseAddress!
                    stream.dst_size = chunkSize
                    let result = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                    let produced = chunkSize - stream.dst_size
                    if produced > 0 {
                        output.append(buffer.baseAddress!, count: produced)
                    }
                    return result
                }
                if output.count > maximumEntrySize {
                    throw APIError.server("XLSX 解压内容超过大小限制")
                }
                if status == COMPRESSION_STATUS_END {
                    return output
                }
                if status != COMPRESSION_STATUS_OK {
                    throw APIError.server("XLSX 解压失败或压缩流已损坏")
                }
            }
        }
    }
    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 { UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8 }
    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 { UInt32(u16(bytes, offset)) | UInt32(u16(bytes, offset + 2)) << 16 }
}

private final class SharedStringsXMLParser: NSObject, XMLParserDelegate {
    var values: [String] = []
    private var current = ""
    private var inString = false
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        if name == "si" { current = ""; inString = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inString { current += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "si" { values.append(current); inString = false }
    }
}

private final class SheetXMLParser: NSObject, XMLParserDelegate {
    let shared: [String]
    var rows: [[String]] = []
    private var cells: [Int: String] = [:]
    private var cellIndex = 0
    private var cellType = ""
    private var value = ""
    private var inValue = false
    init(shared: [String]) { self.shared = shared }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName qName: String?, attributes: [String: String]) {
        if name == "row" { cells = [:] }
        if name == "c" {
            cellType = attributes["t"] ?? ""
            let reference = attributes["r"] ?? "A1"
            cellIndex = Self.columnIndex(reference)
            value = ""
        }
        if name == "v" || name == "t" { inValue = true }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if inValue { value += string } }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName qName: String?) {
        if name == "v" || name == "t" {
            inValue = false
            if cellType == "inlineStr" && name == "t" { cells[cellIndex, default: ""] += value; value = "" }
        }
        if name == "c" {
            if cellType == "s", let index = Int(value), shared.indices.contains(index) { cells[cellIndex] = shared[index] }
            else if cellType == "inlineStr" { if cells[cellIndex] == nil { cells[cellIndex] = value } }
            else { cells[cellIndex] = value }
        }
        if name == "row", let maxColumn = cells.keys.max() {
            rows.append((0...maxColumn).map { cells[$0] ?? "" })
        }
    }
    private static func columnIndex(_ reference: String) -> Int {
        var result = 0
        for scalar in reference.unicodeScalars.prefix(while: { CharacterSet.letters.contains($0) }) {
            let value = scalar.value
            let upper = (97...122).contains(value) ? value - 32 : value
            result = result * 26 + Int(upper - 64)
        }
        return max(0, result - 1)
    }
}

enum CaseCSVImporter {
    static let fields = ["日期", "时间", "科室", "主诉", "诊断", "配药名录", "医院名称", "医师"]
    static func importCSV(_ data: Data, into context: ModelContext) throws -> Int {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
            throw APIError.server("无法读取病历 CSV 编码")
        }
        let rows = CSVDrugImporter.parse(text.replacingOccurrences(of: "\u{FEFF}", with: ""))
        return try importRows(rows, sourceLabel: "病历 CSV", into: context)
    }

    static func importXLSX(_ data: Data, into context: ModelContext) throws -> Int {
        let rows = try XLSXExtractor(data: data).rows()
        return try importRows(rows, sourceLabel: "病历 XLSX", into: context)
    }

    private static func importRows(_ rows: [[String]], sourceLabel: String, into context: ModelContext) throws -> Int {
        guard let headers = rows.first, rows.count > 1 else { throw APIError.server("病历文件没有数据行") }
        func normalize(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                .replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "")
        }
        let normalizedHeaders = headers.map(normalize)
        func index(_ hints: [String]) -> Int? {
            for hint in hints {
                if let match = normalizedHeaders.firstIndex(of: normalize(hint)) { return match }
            }
            return nil
        }
        let indexes = [index(["日期", "就诊日期"]), index(["时间", "就诊时间"]), index(["科室"]), index(["主诉"]), index(["诊断"]), index(["配药名录", "处方", "药品"]), index(["医院名称", "医院"]), index(["医师", "医生"])]
        let nonEmptyRows = rows.dropFirst().filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        let records = try nonEmptyRows.map { row -> LocalCaseRecord in
            func value(_ i: Int) -> String { guard let column = indexes[i], row.indices.contains(column) else { return "" }; return row[column].trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let date = parseDate(value(0)) else {
                throw APIError.server("\(sourceLabel) 日期无效或缺失：\(value(0).isEmpty ? "空日期" : value(0))。未保存本次导入，请检查日期格式（如 2026-12-08）。")
            }
            return LocalCaseRecord(date: date, time: parseTime(value(1)), department: value(2), chiefComplaint: value(3), diagnosis: value(4), prescriptions: value(5), hospital: value(6), physician: value(7))
        }
        records.forEach(context.insert)
        do { try context.save() }
        catch { context.rollback(); throw error }
        return records.count
    }

    private static func parseTime(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let fraction = Double(trimmed), fraction >= 0, fraction < 1 {
            let totalMinutes = Int((fraction * 24 * 60).rounded())
            return String(format: "%02d:%02d", (totalMinutes / 60) % 24, totalMinutes % 60)
        }
        return trimmed
    }

    private static func parseDate(_ value: String) -> Date? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for format in ["yyyy-MM-dd", "yyyy/MM/dd", "yyyy-M-d", "yyyy/M/d", "yyyy年M月d日", "MM/dd/yyyy"] {
            let formatter = DateFormatter(); formatter.locale = Locale(identifier: "zh_CN"); formatter.timeZone = .current
            formatter.isLenient = false
            formatter.dateFormat = format
            if let date = formatter.date(from: trimmed) { return date }
        }
        // Excel serial date (days since 1899-12-30)
        if let serial = Double(trimmed), serial >= 20000, serial <= 100000 {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            if let base = calendar.date(from: DateComponents(year: 1899, month: 12, day: 30)) {
                return calendar.date(byAdding: .day, value: Int(serial.rounded(.down)), to: base)
            }
        }
        return nil
    }
}

struct DeepSeekService {
    static func request(
        prompt: String,
        apiKey: String,
        systemPrompt: String? = nil,
        jsonMode: Bool = false,
        temperature: Double? = nil,
        maxTokens: Int = 1200
    ) async throws -> String {
        guard let url = URL(string: "https://api.deepseek.com/chat/completions"), !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw APIError.server("请先填写 DeepSeek API Key")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var messages: [[String: String]] = []
        if let systemPrompt, !systemPrompt.isEmpty {
            messages.append(["role": "system", "content": systemPrompt])
        }
        messages.append(["role": "user", "content": prompt])

        var payload: [String: Any] = [
            "model": "deepseek-flash",
            "messages": messages,
            "stream": false,
            "max_tokens": maxTokens
        ]
        if jsonMode {
            payload["response_format"] = ["type": "json_object"]
        }
        if let temperature {
            payload["temperature"] = temperature
        }

        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw APIError.server("DeepSeek 未返回有效响应") }
        guard (200..<300).contains(response.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw APIError.server("DeepSeek 请求失败（HTTP \(response.statusCode)）：\(body.prefix(300))")
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let choices = object?["choices"] as? [[String: Any]]
        let message = choices?.first?["message"] as? [String: Any]
        guard let content = message?["content"] as? String else { throw APIError.server("DeepSeek 响应格式不正确") }
        return content
    }

    // MARK: - DeepSeek Second-Pass Medical Record Proofreading & Structuring

    /// Uses DeepSeek (`json_object` mode) with fault-tolerant dynamic JSON parsing to proofread OCR typos
    /// against Chinese medical terminology and re-verify all 11 standard outpatient record fields.
    static func refineMedicalRecord(
        rawOCRText: String,
        secondaryOCRText: String? = nil,
        preliminary: ParsedMedicalRecord,
        matchedTerms: [String],
        knownDrugs: [String],
        apiKey: String
    ) async throws -> ParsedMedicalRecord {
        let trimmedRaw = rawOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else { return preliminary }

        let systemPrompt = """
        你是一个严谨的中文临床病历 OCR 校对与结构化引擎。你的唯一输出是一个严格合法的 JSON 对象，禁止输出 Markdown 代码块、思考过程或任何额外文字。

        核心原则：
        1. 忠实于 OCR 原文，严禁编造原文中不存在的日期、药名、剂量或检查结果。
        2. 结合医学用语词库与上下文，修正明显的 OCR 识别错别字（尤其是红章遮挡、塑封反光、网格线压字造成的形近字，例如“南汇粉城镇→南汇新城镇”、“卫生照务中心→卫生服务中心”、“过敏性弹炎→过敏性鼻炎”、“失眠牌炎→失眠、鼻炎”、“肌酥獨定（酸法）→肌酐测定（酶法）”、“尿囊測定→尿素测定”、“不适辦诊→不适随诊”、“心情愉说→心情愉悦”、“安想→妄想”、“自知万→自知力”等）。
        3. 若同时提供了两份引擎的 OCR 原文，请交叉比对取更准确完整的词句。
        4. 精准提取以下 11 项标准栏目及表头信息；原文未出现的栏目留空字符串 "" 或空数组 []：
           - "date": "YYYY-MM-DD" 或 ""
           - "time": "HH:mm"（24小时制）或 ""
           - "hospital": 医院完整名称
           - "department": 科室名称（可保留院区括号，如“全科（申港）”）
           - "physician": 结尾医师签名或接诊医师姓名（仅姓名，不含日期）
           - "chief_complaint": 主诉内容
           - "present_history": 现病史内容
           - "past_history": 既往史内容
           - "drug_allergy": 药物过敏史内容（若写“无/否认过敏史”请如实保留）
           - "mental_exam": 精神检查内容
           - "physical_exam": 体格检查内容
           - "auxiliary_exam": 辅助检查内容
           - "diagnosis": 字符串数组，每项一条临床诊断
           - "medications": 对象数组，每种药品单独一项：{"name": "药品标准名", "detail": "规格/数量/剂量/频次/用法"}
           - "orders": 字符串数组，处理意见与医嘱，每条一句
           - "lab_tests": 字符串数组，检验/化验项目，每项一条（如“肝功能组合”、“肌酐测定（酶法）”）
           - "precautions": 字符串数组，注意事项与健康宣教，每项一条
        """

        let termHint = matchedTerms.prefix(40).joined(separator: "、")
        let drugHint = knownDrugs.prefix(40).joined(separator: "、")
        let secondarySection: String
        if let sec = secondaryOCRText?.trimmingCharacters(in: .whitespacesAndNewlines), !sec.isEmpty {
            secondarySection = "\n\n【辅助 Vision 引擎 OCR 交叉参考】\n\(String(sec.prefix(2600)))"
        } else {
            secondarySection = ""
        }

        let userPrompt = """
        请对以下门诊病历 OCR 识别文本进行医学用语校对，并严格按 JSON 对象返回结构化结果。

        【本机已匹配医学词库参考】
        \(termHint.isEmpty ? "无" : termHint)

        【本机药品库参考】
        \(drugHint.isEmpty ? "无" : drugHint)

        【主引擎（实况文本）OCR 全文】
        \(String(trimmedRaw.prefix(3400)))\(secondarySection)
        """

        let rawResponse = try await request(
            prompt: userPrompt,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            jsonMode: true,
            temperature: 0.1,
            maxTokens: 2500
        )

        return try parseRefinedMedicalRecordResponse(rawResponse, onto: preliminary)
    }

    /// Fault-tolerant dynamic JSON parser for DeepSeek medical record refinement.
    /// Tolerates markdown fences, `<think>` tags, string-vs-array variations, snake_case/camelCase keys,
    /// wrapper objects (`{"data": {...}}`), and plain-string medication arrays.
    static func parseRefinedMedicalRecordResponse(
        _ rawResponse: String,
        onto base: ParsedMedicalRecord
    ) throws -> ParsedMedicalRecord {
        var stripped = rawResponse
        // Strip <think>...</think> reasoning blocks if present
        if let thinkRegex = try? NSRegularExpression(pattern: "<think>[\\s\\S]*?</think>", options: [.caseInsensitive]) {
            let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
            stripped = thinkRegex.stringByReplacingMatches(in: stripped, range: range, withTemplate: "")
        }

        let candidates = extractJSONCandidates(from: stripped)
        var parsedDict: [String: Any]?

        for candidate in candidates {
            for attempt in [candidate, repairCommonJSONIssues(candidate), balanceTruncatedJSON(repairCommonJSONIssues(candidate))] {
                guard let data = attempt.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any] else {
                    continue
                }
                parsedDict = unwrapMedicalRecordDict(obj)
                break
            }
            if parsedDict != nil { break }
        }

        guard let dict = parsedDict else {
            let snippet = stripped.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140)
            throw APIError.server("DeepSeek 复核返回的 JSON 无法解析（返回片段：\(snippet)）")
        }

        return mergeRefinedDictionary(dict, onto: base)
    }

    private static func unwrapMedicalRecordDict(_ obj: [String: Any]) -> [String: Any] {
        for wrapperKey in ["record", "data", "result", "medical_record", "病历"] {
            if let nested = obj[wrapperKey] as? [String: Any] {
                return nested
            }
        }
        return obj
    }

    /// Attempts to close truncated trailing brackets/braces if a response was clipped near max_tokens.
    private static func balanceTruncatedJSON(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.hasPrefix("{") else { return s }
        var inString = false
        var escaped = false
        var stack: [Character] = []
        for ch in s {
            if escaped { escaped = false; continue }
            if ch == "\\" && inString { escaped = true; continue }
            if ch == "\"" { inString.toggle(); continue }
            guard !inString else { continue }
            if ch == "{" { stack.append("}") }
            else if ch == "[" { stack.append("]") }
            else if (ch == "}" || ch == "]"), stack.last == ch { stack.removeLast() }
        }
        if inString { s.append("\"") }
        // Strip dangling trailing comma or colon before closing
        s = s.replacingOccurrences(of: "[,:\\s]+$", with: "", options: .regularExpression)
        for closing in stack.reversed() {
            s.append(closing)
        }
        return s
    }

    private static func mergeRefinedDictionary(
        _ dict: [String: Any],
        onto base: ParsedMedicalRecord
    ) -> ParsedMedicalRecord {
        func value(for keys: [String]) -> Any? {
            for k in keys {
                if let v = dict[k], !(v is NSNull) { return v }
            }
            return nil
        }

        func stringValue(for keys: [String]) -> String {
            guard let v = value(for: keys) else { return "" }
            if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let n = v as? NSNumber { return n.stringValue }
            if let arr = v as? [Any] {
                return arr.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: "\n")
            }
            return ""
        }

        func stringList(for keys: [String]) -> [String] {
            guard let v = value(for: keys) else { return [] }
            if let arr = v as? [Any] {
                return arr.compactMap { item -> String? in
                    if let s = item as? String {
                        let t = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: " ;；")))
                        return t.isEmpty ? nil : t
                    }
                    if let d = item as? [String: Any] {
                        for subKey in ["text", "content", "item", "name", "value"] {
                            if let s = d[subKey] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                return s.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        }
                    }
                    return nil
                }
            }
            if let s = v as? String {
                return s
                    .components(separatedBy: CharacterSet(charactersIn: "\n;；"))
                    .map { $0.replacingOccurrences(of: "^\\d+[\\.、)）]\\s*", with: "", options: .regularExpression) }
                    .map { $0.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: " ;；"))) }
                    .filter { !$0.isEmpty }
            }
            return []
        }

        func medicationList() -> [String] {
            guard let v = value(for: ["medications", "drugs", "prescriptions", "rx", "处方"]) else { return [] }
            if let arr = v as? [Any] {
                return arr.compactMap { item -> String? in
                    if let s = item as? String {
                        let t = s.replacingOccurrences(of: "^\\d+[\\.、)）]\\s*", with: "", options: .regularExpression)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        return t.isEmpty ? nil : t
                    }
                    if let d = item as? [String: Any] {
                        let name = (d["name"] as? String ?? d["drug"] as? String ?? d["drug_name"] as? String ?? d["药名"] as? String ?? "")
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty else { return nil }
                        let detailParts = ["detail", "dosage", "spec", "specification", "usage", "frequency", "用法", "剂量"]
                            .compactMap { key -> String? in
                                if let s = d[key] as? String {
                                    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                                    return t.isEmpty ? nil : t
                                }
                                return nil
                            }
                        let detail = detailParts.joined(separator: " ")
                        return detail.isEmpty ? name : "\(name) — \(detail)"
                    }
                    return nil
                }
            }
            if let s = v as? String {
                return s.components(separatedBy: "\n")
                    .map { $0.replacingOccurrences(of: "^\\d+[\\.、)）]\\s*", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            return []
        }

        var merged = base

        let dateStr = stringValue(for: ["date", "visit_date", "visitDate", "就诊日期"])
        if !dateStr.isEmpty, let parsedDate = LocalSchedule.localDate(dateStr) {
            merged.date = parsedDate
        }
        let timeStr = stringValue(for: ["time", "visit_time", "visitTime", "就诊时间"])
        if !timeStr.isEmpty {
            let parts = timeStr.split(separator: ":").compactMap { Int($0) }
            if parts.count >= 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) {
                merged.time = String(format: "%02d:%02d", parts[0], parts[1])
            }
        }
        let hospital = stringValue(for: ["hospital", "医院"])
        if !hospital.isEmpty { merged.hospital = hospital }
        let department = stringValue(for: ["department", "dept", "科室"])
        if !department.isEmpty { merged.department = department }
        let physician = stringValue(for: ["physician", "doctor", "doctor_signature", "doctorSignature", "signature", "医师", "医师签名"])
        if !physician.isEmpty { merged.physician = physician }

        // Rebuild formatted clinical summary blocks
        let summarySpecs: [(String, String)] = [
            ("【主诉】", stringValue(for: ["chief_complaint", "chiefComplaint", "主诉"])),
            ("【现病史】", stringValue(for: ["present_history", "presentHistory", "present_illness", "presentIllness", "现病史"])),
            ("【既往史】", stringValue(for: ["past_history", "pastHistory", "既往史"])),
            ("【药物过敏史】", stringValue(for: ["drug_allergy", "drugAllergy", "allergy_history", "allergyHistory", "allergy", "药物过敏史"])),
            ("【精神检查】", stringValue(for: ["mental_exam", "mentalExam", "精神检查"])),
            ("【体格检查】", stringValue(for: ["physical_exam", "physicalExam", "体格检查"])),
            ("【辅助检查】", stringValue(for: ["auxiliary_exam", "auxiliaryExam", "辅助检查"]))
        ]
        let summaryBlocks = summarySpecs
            .filter { !$0.1.isEmpty }
            .map { "\($0.0)\n\($0.1)" }
        if !summaryBlocks.isEmpty {
            merged.chiefComplaint = summaryBlocks.joined(separator: "\n\n")
        }

        // Rebuild diagnosis
        let diagItems = stringList(for: ["diagnosis", "diagnoses", "诊断"])
        if !diagItems.isEmpty {
            merged.diagnosis = diagItems.count == 1
                ? diagItems[0]
                : diagItems.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        }

        // Rebuild numbered medications (one drug per row) + orders + labs + precautions
        var rxSections: [String] = []
        let meds = medicationList()
        if !meds.isEmpty {
            rxSections.append("【处方 / 涉及药品】\n" + meds.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        let orders = stringList(for: ["orders", "treatment", "treatment_orders", "处理", "医嘱"])
        if !orders.isEmpty {
            rxSections.append("【处理 / 医嘱】\n" + orders.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        let labs = stringList(for: ["lab_tests", "labTests", "labs", "检验"])
        if !labs.isEmpty {
            rxSections.append("【检验】\n" + labs.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        let precautions = stringList(for: ["precautions", "notes", "health_education", "注意事项", "健康宣教"])
        if !precautions.isEmpty {
            rxSections.append("【注意事项】\n" + precautions.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
        }
        if !rxSections.isEmpty {
            merged.prescriptions = rxSections.joined(separator: "\n\n")
        }

        merged.engineDescription = "原生实况文本 + 词库 + DeepSeek 复核"
        merged.deepSeekRefined = true
        return merged
    }

    static func generatePKCurve(drugName: String, pkText: String, apiKey: String) async throws -> CustomPKCurve {
        let trimmedText = pkText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            throw APIError.server("请先输入或提取药物说明书中的药代动力学内容")
        }
        let clippedText = String(trimmedText.prefix(6000))

        let systemPrompt = """
        你是一个临床药代动力学（PK）数值建模引擎。你的唯一输出是一个严格合法的 JSON 对象，禁止输出任何 Markdown 代码块、注释或额外文字。

        建模规范：
        1. 依据提供的药品名称与说明书「药代动力学」文本，建立单次常规给药后的相对血药浓度-时间曲线（0 小时为给药时刻，最高浓度归一化为 100）。
        2. 必须精准提取并还原说明书中的关键参数与形态特征：
           - 吸收延迟（肠溶片/延迟释放）：给药后前段可维持 0 或极低浓度，随后上升。
           - 速释制剂：按一级吸收与消除，在 Tmax 达到 100，随后按半衰期 t1/2 指数衰减。
           - 双相/渗透泵缓释制剂（如专注达 OROS）：准确体现初峰（如 1~2 小时）、持续上升或平台期及主峰（如 6~8 小时），随后平滑下降。
           - 双室模型：体现达峰后的较快分布相下降及随后的慢速终末消除相。
           - 若说明书缺少部分数值，可结合该剂型常规药代规律做保守估算，并在 summary 中注明。
        3. 采样点（points）数值约束：
           - 共返回 20 到 36 个采样点，按 hour 严格递增。
           - 第 1 个点必须为 {"hour": 0, "level": 0}。
           - 所有 hour >= 0，所有 level 必须在 0 到 100 之间，且至少有一个峰值点 level 为 100。
           - 在上升段、拐点、双峰/平台期加密采样，在消除段覆盖至约 4~5 个半衰期（或浓度降至 2 以下；一般为 24~72 小时，超长半衰期药物可延至 120~240 小时）。
           - 所有数值字段必须为纯 JSON 数字（不要带单位或字符串）。
        4. 输出 JSON 必须严格包含以下 4 个顶级字段：
           - "summary": 字符串，80 字以内的中文药代曲线特征摘要
           - "estimated_tmax_hours": 数字，主峰达峰时间（小时）
           - "estimated_halflife_hours": 数字，终末消除半衰期（小时）
           - "points": 对象数组，每项包含 {"hour": 数字, "level": 数字}
        """

        let userPrompt = """
        请根据以下药品说明书「药代动力学」内容，计算该药单次给药后的相对血药浓度-时间曲线，并严格按 JSON 格式返回结果。

        JSON 输出示例：
        {
          "summary": "双相渗透泵缓释，约1.5小时出现初峰，6.8小时达主峰，终末半衰期约3.5小时。",
          "estimated_tmax_hours": 6.8,
          "estimated_halflife_hours": 3.5,
          "points": [
            {"hour": 0, "level": 0},
            {"hour": 0.5, "level": 28},
            {"hour": 1.5, "level": 62},
            {"hour": 3.0, "level": 68},
            {"hour": 6.8, "level": 100},
            {"hour": 10.0, "level": 65},
            {"hour": 14.0, "level": 30},
            {"hour": 24.0, "level": 4}
          ]
        }

        药品名称：\(drugName)
        说明书药代动力学原文：
        \(clippedText)
        """

        let raw = try await request(
            prompt: userPrompt,
            apiKey: apiKey,
            systemPrompt: systemPrompt,
            jsonMode: true,
            temperature: 0.1,
            maxTokens: 3000
        )
        if let parsed = try? parsePKCurveResponse(raw, sourceExcerpt: clippedText) {
            return parsed
        }
        // Automatic one-shot strict JSON repair retry when the first response is malformed.
        let repairPrompt = """
        你上一次输出的内容不是严格合法的 JSON。请直接输出一个紧凑的纯 JSON 对象（不要任何 Markdown 代码块、不要注释、不要尾随逗号），仅包含 summary、estimated_tmax_hours、estimated_halflife_hours 和 points（20~30个 {"hour":数字,"level":数字} 点，最高峰值 100）。

        原内容参考：
        \(String(raw.prefix(2500)))
        """
        let repairedRaw = try await request(
            prompt: repairPrompt,
            apiKey: apiKey,
            systemPrompt: "你是严格的 JSON 格式化器，只输出单个合法 JSON 对象，禁止输出任何非 JSON 字符。",
            jsonMode: true,
            temperature: 0.0,
            maxTokens: 3000
        )
        return try parsePKCurveResponse(repairedRaw, sourceExcerpt: clippedText)
    }

    static func parsePKCurveResponse(_ raw: String, sourceExcerpt: String) throws -> CustomPKCurve {
        func doubleValue(_ any: Any?) -> Double? {
            if let d = any as? Double { return d }
            if let i = any as? Int { return Double(i) }
            if let s = any as? String {
                let cleaned = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "%", with: "")
                return Double(cleaned)
            }
            return nil
        }

        func parsePointsArray(_ rawArray: [Any]) -> [CustomPKCurvePoint] {
            rawArray.compactMap { element -> CustomPKCurvePoint? in
                if let item = element as? [String: Any] {
                    guard let hour = doubleValue(item["hour"] ?? item["hours"] ?? item["time"] ?? item["t"] ?? item["x"]),
                          let level = doubleValue(item["level"] ?? item["concentration"] ?? item["value"] ?? item["c"] ?? item["y"]),
                          hour.isFinite, level.isFinite, hour >= 0, level >= 0 else { return nil }
                    return CustomPKCurvePoint(hour: hour, level: level)
                }
                if let pair = element as? [Any], pair.count >= 2,
                   let hour = doubleValue(pair[0]),
                   let level = doubleValue(pair[1]),
                   hour.isFinite, level.isFinite, hour >= 0, level >= 0 {
                    return CustomPKCurvePoint(hour: hour, level: level)
                }
                return nil
            }
        }

        let candidates = extractJSONCandidates(from: raw)
        for candidate in candidates {
            let cleaned = repairCommonJSONIssues(candidate)
            guard let data = cleaned.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) else { continue }

            if let object = json as? [String: Any] {
                let rawPointsAny = object["points"] ?? object["curve"] ?? object["data"] ?? object["samples"] ?? object["time_points"] ?? object["concentration_curve"]
                if let rawArray = rawPointsAny as? [Any] {
                    let points = parsePointsArray(rawArray)
                    let summary = (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let tmax = doubleValue(object["estimated_tmax_hours"] ?? object["tmax_hours"] ?? object["tmax"])
                    let halflife = doubleValue(object["estimated_halflife_hours"] ?? object["halflife_hours"] ?? object["half_life_hours"] ?? object["halflife"])
                    let curve = CustomPKCurve(
                        points: points,
                        summary: summary,
                        sourceExcerpt: sourceExcerpt,
                        estimatedTmaxHours: tmax,
                        estimatedHalflifeHours: halflife,
                        generatedAt: .now
                    )
                    if let normalized = curve.normalized(), normalized.points.count >= 3 {
                        return normalized
                    }
                }
            } else if let topArray = json as? [Any] {
                let points = parsePointsArray(topArray)
                let curve = CustomPKCurve(
                    points: points,
                    summary: nil,
                    sourceExcerpt: sourceExcerpt,
                    estimatedTmaxHours: nil,
                    estimatedHalflifeHours: nil,
                    generatedAt: .now
                )
                if let normalized = curve.normalized(), normalized.points.count >= 3 {
                    return normalized
                }
            }
        }

        // Last-resort regex recovery for truncated or slightly malformed JSON streams.
        let recovered = extractPointsByRegex(from: raw)
        if recovered.count >= 3 {
            let curve = CustomPKCurve(
                points: recovered,
                summary: "由 DeepSeek 返回的曲线采样点自动解析生成",
                sourceExcerpt: sourceExcerpt,
                estimatedTmaxHours: nil,
                estimatedHalflifeHours: nil,
                generatedAt: .now
            )
            if let normalized = curve.normalized(), normalized.points.count >= 3 {
                return normalized
            }
        }

        let preview = raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)
        throw APIError.server("DeepSeek 返回的数据不是有效 JSON（片段：\(preview)），请重试。")
    }

    private static func extractJSONCandidates(from text: String) -> [String] {
        var results: [String] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        results.append(trimmed)

        // 1. Extract ```json ... ``` or ``` ... ``` fenced blocks
        if let fenceRegex = try? NSRegularExpression(pattern: #"```(?:json)?\s*([\s\S]*?)```"#, options: [.caseInsensitive]) {
            let matches = fenceRegex.matches(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed))
            for match in matches {
                if let range = Range(match.range(at: 1), in: trimmed) {
                    results.append(String(trimmed[range]).trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
        }

        // 2. Balanced brace extraction for the first complete top-level JSON object or array
        for (openChar, closeChar): (Character, Character) in [("{", "}"), ("[", "]")] {
            var depth = 0
            var inString = false
            var escaped = false
            var startIdx: String.Index?
            var idx = trimmed.startIndex
            while idx < trimmed.endIndex {
                let ch = trimmed[idx]
                if inString {
                    if escaped { escaped = false }
                    else if ch == "\\" { escaped = true }
                    else if ch == "\"" { inString = false }
                } else {
                    if ch == "\"" { inString = true }
                    else if ch == openChar {
                        if depth == 0 { startIdx = idx }
                        depth += 1
                    } else if ch == closeChar && depth > 0 {
                        depth -= 1
                        if depth == 0, let s = startIdx {
                            results.append(String(trimmed[s...idx]))
                            break
                        }
                    }
                }
                idx = trimmed.index(after: idx)
            }
        }

        // 3. Broadest { ... } fallback
        if let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start < end {
            results.append(String(trimmed[start...end]))
        }
        return results
    }

    private static func repairCommonJSONIssues(_ text: String) -> String {
        var s = text
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
        // Remove trailing commas before } or ]
        if let trailingComma = try? NSRegularExpression(pattern: #",\s*([}\]])"#) {
            s = trailingComma.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
        }
        return s
    }

    private static func extractPointsByRegex(from text: String) -> [CustomPKCurvePoint] {
        let patterns = [
            #""(?:hour|hours|time|t)"\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*"(?:level|concentration|value|c)"\s*:\s*([0-9]+(?:\.[0-9]+)?)"#,
            #""(?:level|concentration|value|c)"\s*:\s*([0-9]+(?:\.[0-9]+)?)\s*,\s*"(?:hour|hours|time|t)"\s*:\s*([0-9]+(?:\.[0-9]+)?)"#
        ]
        for (idx, pattern) in patterns.enumerated() {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            let points: [CustomPKCurvePoint] = matches.compactMap { m in
                guard let r1 = Range(m.range(at: 1), in: text),
                      let r2 = Range(m.range(at: 2), in: text),
                      let v1 = Double(text[r1]), let v2 = Double(text[r2]) else { return nil }
                let hour = idx == 0 ? v1 : v2
                let level = idx == 0 ? v2 : v1
                guard hour.isFinite, level.isFinite, hour >= 0, level >= 0 else { return nil }
                return CustomPKCurvePoint(hour: hour, level: level)
            }
            if points.count >= 3 { return points }
        }
        return []
    }
}

enum InstructionPDFExtractor {
    static func extractPharmacokinetics(fromPath path: String) -> (text: String, matchedSection: Bool)? {
        let url = URL(fileURLWithPath: path)
        guard let document = PDFDocument(url: url) else { return nil }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            if let pageText = document.page(at: index)?.string, !pageText.isEmpty {
                pages.append(pageText)
            }
        }
        let fullText = pages.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !fullText.isEmpty else { return nil }

        let startPatterns = [
            #"【\s*药代动力学\s*】"#,
            #"【\s*药物代谢动力学\s*】"#,
            #"(?m)^\s*(?:\d+[\.、]\s*)?药代动力学\s*[:：]?"#,
            #"(?m)^\s*(?:\d+[\.、]\s*)?药物代谢动力学\s*[:：]?"#,
            #"(?i)pharmacokinetics\s*[:：]?"#
        ]
        let endPattern = #"【\s*(?:贮藏|储藏|包装|有效期|执行标准|批准文号|临床试验|药理毒理|不良反应|禁忌|注意事项|药物相互作用|用法用量|规格|性状|生产企业|上市许可持有人|孕妇及哺乳期妇女用药|儿童用药|老年用药|药物过量|核准日期|修改日期)\s*】"#

        for pattern in startPatterns {
            guard let startRegex = try? NSRegularExpression(pattern: pattern),
                  let startMatch = startRegex.firstMatch(in: fullText, range: NSRange(fullText.startIndex..., in: fullText)),
                  let startRange = Range(startMatch.range, in: fullText) else { continue }
            let afterStart = fullText[startRange.lowerBound...]
            let searchStart = startRange.upperBound
            var endBound = fullText.endIndex
            if let endRegex = try? NSRegularExpression(pattern: endPattern) {
                let nsSearchRange = NSRange(searchStart..<fullText.endIndex, in: fullText)
                if let endMatch = endRegex.firstMatch(in: fullText, range: nsSearchRange),
                   let endRange = Range(endMatch.range, in: fullText) {
                    endBound = endRange.lowerBound
                }
            }
            let section = String(fullText[afterStart.startIndex..<endBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if section.count >= 20 {
                return (String(section.prefix(6000)), true)
            }
        }
        return (String(fullText.prefix(4000)), false)
    }
}

extension ISO8601DateFormatter {
    static var concenterDate: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        formatter.timeZone = .current
        return formatter
    }
}

enum XLSXTemplateGenerator {
    static func drugTemplateURL() -> URL? {
        let headers = [
            "通用名称", "商品名", "剂型", "规格", "半衰期(小时)", "达峰时间(小时)",
            "批准文号", "生产厂商", "生产厂商英文", "上市许可持有人", "上市许可持有人英文",
            "药品编码", "编码备注"
        ]
        let rows = [
            ["盐酸哌甲酯缓释片", "专注达", "片剂", "18mg", "3.5", "6.8", "国药准字HJ20170264", "Janssen Pharmaceuticals,Inc.", "", "", "Janssen Pharmaceuticals,Inc.", "86982000000001", "示例行，可删除"],
            ["咪唑斯汀缓释片", "皿治林", "片剂", "10mg", "13", "1.5", "国药准字HJ20171170", "赛诺菲（杭州）制药有限公司", "Sanofi Winthrop Industrie", "", "Therabel Healthcare Limited", "", "示例行，可删除"]
        ]
        return writeTemplate(filename: "药品库导入模板.xlsx", sheetName: "药品库导入模板", headers: headers, rows: rows)
    }

    static func caseTemplateURL() -> URL? {
        let headers = ["日期", "时间", "科室", "主诉", "诊断", "配药名录", "医院名称", "医师"]
        let rows = [
            ["2026-12-01", "09:30", "呼吸内科", "咳嗽、鼻塞 3 天", "过敏性鼻炎", "布地奈德鼻喷雾剂 1支；咪唑斯汀缓释片 1盒", "示例第一人民医院", "张医生"],
            ["2026-12-08", "14:15", "精神心理科", "注意力难以集中复诊", "ADHD 复诊", "盐酸哌甲酯缓释片 18mg 1盒", "示例精神卫生中心", "李医生"]
        ]
        return writeTemplate(filename: "病历导入模板.xlsx", sheetName: "病历导入模板", headers: headers, rows: rows)
    }

    private static func writeTemplate(filename: String, sheetName: String, headers: [String], rows: [[String]]) -> URL? {
        let allRows = [headers] + rows
        var shared: [String] = []
        var sharedIndex: [String: Int] = [:]
        func idx(_ text: String) -> Int {
            if let existing = sharedIndex[text] { return existing }
            let next = shared.count
            sharedIndex[text] = next
            shared.append(text)
            return next
        }
        func xmlEscape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func colLetter(_ c: Int) -> String {
            var n = c + 1
            var result = ""
            while n > 0 {
                let rem = (n - 1) % 26
                result = String(UnicodeScalar(65 + rem)!) + result
                n = (n - 1) / 26
            }
            return result
        }

        var sheetRows = ""
        for (rIdx, row) in allRows.enumerated() {
            let rowNum = rIdx + 1
            var cells = ""
            for (cIdx, val) in row.enumerated() where !val.isEmpty {
                let ref = "\(colLetter(cIdx))\(rowNum)"
                let si = idx(val)
                cells += "<c r=\"\(ref)\" t=\"s\"><v>\(si)</v></c>"
            }
            sheetRows += "<row r=\"\(rowNum)\">\(cells)</row>"
        }

        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
        </Types>
        """
        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="\(xmlEscape(sheetName))" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
        """
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
        </Relationships>
        """
        let sstItems = shared.map { "<si><t xml:space=\"preserve\">\(xmlEscape($0))</t></si>" }.joined()
        let sharedStrings = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="\(shared.count)" uniqueCount="\(shared.count)">\(sstItems)</sst>
        """
        let sheet = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>\(sheetRows)</sheetData></worksheet>
        """

        let entries: [(String, Data)] = [
            ("[Content_Types].xml", Data(contentTypes.utf8)),
            ("_rels/.rels", Data(rels.utf8)),
            ("xl/workbook.xml", Data(workbook.utf8)),
            ("xl/_rels/workbook.xml.rels", Data(wbRels.utf8)),
            ("xl/sharedStrings.xml", Data(sharedStrings.utf8)),
            ("xl/worksheets/sheet1.xml", Data(sheet.utf8))
        ]
        let zipData = buildStoredZIP(entries: entries)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ConcenterTemplates", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(filename)
        do {
            try zipData.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    private static func buildStoredZIP(entries: [(String, Data)]) -> Data {
        func appendLE16(_ data: inout Data, _ v: UInt16) {
            data.append(UInt8(v & 0xFF)); data.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ data: inout Data, _ v: UInt32) {
            data.append(UInt8(v & 0xFF)); data.append(UInt8((v >> 8) & 0xFF))
            data.append(UInt8((v >> 16) & 0xFF)); data.append(UInt8((v >> 24) & 0xFF))
        }
        func crc32(_ input: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in input {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
                }
            }
            return ~crc
        }

        var archive = Data()
        var centralDirectory = Data()

        for (name, content) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(content)
            let offset = UInt32(archive.count)
            let size = UInt32(content.count)

            // Local file header
            appendLE32(&archive, 0x0403_4B50)
            appendLE16(&archive, 20)
            appendLE16(&archive, 0x0800) // UTF-8 flag
            appendLE16(&archive, 0) // store
            appendLE16(&archive, 0)
            appendLE16(&archive, 0)
            appendLE32(&archive, crc)
            appendLE32(&archive, size)
            appendLE32(&archive, size)
            appendLE16(&archive, UInt16(nameData.count))
            appendLE16(&archive, 0)
            archive.append(nameData)
            archive.append(content)

            // Central directory header
            appendLE32(&centralDirectory, 0x0201_4B50)
            appendLE16(&centralDirectory, 20)
            appendLE16(&centralDirectory, 20)
            appendLE16(&centralDirectory, 0x0800)
            appendLE16(&centralDirectory, 0)
            appendLE16(&centralDirectory, 0)
            appendLE16(&centralDirectory, 0)
            appendLE32(&centralDirectory, crc)
            appendLE32(&centralDirectory, size)
            appendLE32(&centralDirectory, size)
            appendLE16(&centralDirectory, UInt16(nameData.count))
            appendLE16(&centralDirectory, 0)
            appendLE16(&centralDirectory, 0)
            appendLE16(&centralDirectory, 0)
            appendLE16(&centralDirectory, 0)
            appendLE32(&centralDirectory, 0)
            appendLE32(&centralDirectory, offset)
            centralDirectory.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        let cdSize = UInt32(centralDirectory.count)
        archive.append(centralDirectory)

        // End of central directory
        appendLE32(&archive, 0x0605_4B50)
        appendLE16(&archive, 0)
        appendLE16(&archive, 0)
        appendLE16(&archive, UInt16(entries.count))
        appendLE16(&archive, UInt16(entries.count))
        appendLE32(&archive, cdSize)
        appendLE32(&archive, cdOffset)
        appendLE16(&archive, 0)
        return archive
    }
}
