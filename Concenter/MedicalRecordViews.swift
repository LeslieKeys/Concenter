import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if canImport(VisionKit)
import VisionKit
#endif
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Medical Records Main List View (就诊病历)

struct CaseRecordsView: View {
    private struct CaseEditorSheetItem: Identifiable {
        let id = UUID()
        let existingRecord: LocalCaseRecord?
        let prefilled: ParsedMedicalRecord?
    }

    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalCaseRecord.date, order: .reverse) private var records: [LocalCaseRecord]

    @State private var search = ""
    @State private var selectedDepartment: String? = nil
    @State private var showingOCR = false
    @State private var pendingOCRRecord: ParsedMedicalRecord?
    @State private var editorSheetItem: CaseEditorSheetItem?
    @State private var deletingRecord: LocalCaseRecord?
    @State private var showingImport = false
    @State private var templateURL: URL?
    @State private var error: String?
    @State private var importStatus: String?

    private var allDepartments: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for record in records {
            let dept = record.department.trimmingCharacters(in: .whitespacesAndNewlines)
            if !dept.isEmpty, seen.insert(dept).inserted {
                result.append(dept)
            }
        }
        return result
    }

    private var filteredRecords: [LocalCaseRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { r in
            if let dept = selectedDepartment,
               r.department.trimmingCharacters(in: .whitespacesAndNewlines) != dept {
                return false
            }
            guard !query.isEmpty else { return true }
            return r.diagnosis.localizedCaseInsensitiveContains(query) ||
                r.department.localizedCaseInsensitiveContains(query) ||
                r.hospital.localizedCaseInsensitiveContains(query) ||
                r.chiefComplaint.localizedCaseInsensitiveContains(query) ||
                r.prescriptions.localizedCaseInsensitiveContains(query) ||
                r.physician.localizedCaseInsensitiveContains(query)
        }
    }

    private var groupedByYear: [(year: Int, items: [LocalCaseRecord])] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: filteredRecords) { record in
            calendar.component(.year, from: record.date)
        }
        return grouped
            .map { (year: $0.key, items: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.year > $1.year }
    }

    var body: some View {
        List {
            if let importStatus {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(importStatus)
                            .font(.subheadline)
                        Spacer()
                        Button {
                            self.importStatus = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                }
            }

            if records.isEmpty {
                Section {
                    emptyStateCard
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                        .listRowBackground(Color.clear)
                }
            } else {
                Section {
                    summaryHeaderCard
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear)
                }

                if !allDepartments.isEmpty {
                    Section {
                        departmentFilterStrip
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                            .listRowBackground(Color.clear)
                    }
                }

                if filteredRecords.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "没有匹配的病历",
                            systemImage: "magnifyingglass",
                            description: Text("尝试更换搜索关键词或清除科室筛选。")
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    ForEach(groupedByYear, id: \.year) { group in
                        Section("\(String(group.year)) 年（\(group.items.count)）") {
                            ForEach(group.items) { record in
                                NavigationLink {
                                    CaseDetailView(record: record)
                                } label: {
                                    recordCard(record)
                                }
                                .buttonStyle(.plain)
                                .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                    Button("编辑", systemImage: "pencil") {
                                        editorSheetItem = CaseEditorSheetItem(existingRecord: record, prefilled: nil)
                                    }
                                    .tint(.teal)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("删除", systemImage: "trash", role: .destructive) {
                                        deletingRecord = record
                                    }
                                }
                                .contextMenu {
                                    Button("编辑病历", systemImage: "pencil") {
                                        editorSheetItem = CaseEditorSheetItem(existingRecord: record, prefilled: nil)
                                    }
                                    if !record.prescriptions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        Button("复制处方与医嘱", systemImage: "doc.on.doc") {
                                            copyToClipboard(record.prescriptions)
                                        }
                                    }
                                    Button("删除病历", systemImage: "trash", role: .destructive) {
                                        deletingRecord = record
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .nativeGroupedListStyle()
        .searchable(text: $search, prompt: "搜索诊断、科室、医院、主诉或处方")
        .navigationTitle("就诊病历")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    showingOCR = true
                } label: {
                    Label("扫描病历", systemImage: "doc.viewfinder")
                }
                .help("扫描或选图，自动识别病历")

                Menu {
                    Button("导入病历 CSV / XLSX", systemImage: "square.and.arrow.down") {
                        showingImport = true
                    }
                    if let templateURL {
                        ShareLink(item: templateURL) {
                            Label("导出病历 XLSX 模板", systemImage: "square.and.arrow.up")
                        }
                    }
                } label: {
                    Label("导入与模板", systemImage: "square.and.arrow.down")
                }
                .help("导入病历表格或下载模板")

                Button {
                    editorSheetItem = CaseEditorSheetItem(existingRecord: nil, prefilled: nil)
                } label: {
                    Label("新增病历", systemImage: "plus")
                }
                .help("记录一次就诊病历")
            }
        }
        .onAppear {
            if templateURL == nil { templateURL = XLSXTemplateGenerator.caseTemplateURL() }
        }
        .sheet(isPresented: $showingOCR, onDismiss: {
            if let parsed = pendingOCRRecord {
                pendingOCRRecord = nil
                editorSheetItem = CaseEditorSheetItem(existingRecord: nil, prefilled: parsed)
            }
        }) {
            MedicalRecordOCRSheet { parsed in
                pendingOCRRecord = parsed
            }
        }
        .sheet(item: $editorSheetItem) { item in
            CaseEditorView(existingRecord: item.existingRecord, prefilled: item.prefilled) { }
        }
        .confirmationDialog(
            "删除这条就诊病历？",
            isPresented: Binding(
                get: { deletingRecord != nil },
                set: { if !$0 { deletingRecord = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let record = deletingRecord {
                Button("确认删除", role: .destructive) {
                    modelContext.delete(record)
                    do { try modelContext.save() }
                    catch { modelContext.rollback(); self.error = error.localizedDescription }
                    deletingRecord = nil
                }
            }
            Button("取消", role: .cancel) { deletingRecord = nil }
        } message: {
            Text("删除后无法恢复（本机病历不参与 WebDAV 云端同步）。")
        }
        .fileImporter(
            isPresented: $showingImport,
            allowedContentTypes: [.commaSeparatedText, .plainText, UTType(filenameExtension: "xlsx") ?? .data],
            allowsMultipleSelection: false,
            onCompletion: importCases
        )
    }

    // MARK: - Subviews

    private var emptyStateCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 42))
                .foregroundStyle(.teal)
                .frame(width: 72, height: 72)
                .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack(spacing: 6) {
                Text("暂无就诊病历")
                    .font(.title3.weight(.semibold))
                Text("记录每次就诊的诊断、主诉与处方医嘱，复诊时随时回溯。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Label("仅保存在本机 · 不同步云端", systemImage: "lock.shield.fill")
                .concenterTag(color: .teal)

            VStack(spacing: 10) {
                Button {
                    showingOCR = true
                } label: {
                    Label("扫描病历，自动提取并归档", systemImage: "doc.viewfinder.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .concenterPrimaryButton()

                Button {
                    editorSheetItem = CaseEditorSheetItem(existingRecord: nil, prefilled: nil)
                } label: {
                    Label("手动记录一次就诊", systemImage: "plus.circle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .concenterSecondaryButton()

                Button {
                    showingImport = true
                } label: {
                    Label("导入病历表格（CSV / XLSX）", systemImage: "square.and.arrow.down")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .concenterSecondaryButton()

                if let templateURL {
                    ShareLink(item: templateURL) {
                        Label("下载病历 XLSX 导入模板", systemImage: "doc.badge.arrow.up")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.teal)
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.top, 4)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .concenterGlassCard(tint: .teal)
    }

    private var summaryHeaderCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("共 \(records.count) 份就诊病历")
                        .font(.subheadline.weight(.semibold))
                    Text("仅存本机")
                        .concenterTag(color: .teal)
                }
                if let latest = records.first {
                    let deptPart = allDepartments.isEmpty ? "" : "\(allDepartments.count) 个科室 · "
                    Text("\(deptPart)最近就诊 \(latest.date.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                Button {
                    showingOCR = true
                } label: {
                    Label("拍照识别", systemImage: "doc.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .concenterSecondaryButton()
                .controlSize(.small)

                Button {
                    editorSheetItem = CaseEditorSheetItem(existingRecord: nil, prefilled: nil)
                } label: {
                    Label("记一笔", systemImage: "plus")
                        .font(.caption.weight(.semibold))
                }
                .concenterPrimaryButton()
                .controlSize(.small)
            }
        }
        .padding(14)
        .concenterGlassCard(tint: .teal)
    }

    private var departmentFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(title: "全部（\(records.count)）", isSelected: selectedDepartment == nil) {
                    selectedDepartment = nil
                }
                ForEach(allDepartments, id: \.self) { dept in
                    let count = records.filter { $0.department.trimmingCharacters(in: .whitespacesAndNewlines) == dept }.count
                    filterPill(title: "\(dept) \(count)", isSelected: selectedDepartment == dept) {
                        selectedDepartment = (selectedDepartment == dept) ? nil : dept
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? Color.teal : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? Color.white : Color.primary)
        }
        .buttonStyle(.plain)
    }

    private func recordCard(_ record: LocalCaseRecord) -> some View {
        let dept = record.department.trimmingCharacters(in: .whitespacesAndNewlines)
        let titleText: String = {
            let diag = record.diagnosis.trimmingCharacters(in: .whitespacesAndNewlines)
            if !diag.isEmpty { return diag }
            let complaint = record.chiefComplaint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !complaint.isEmpty { return complaint }
            return dept.isEmpty ? "门诊就诊记录" : "\(dept)就诊"
        }()

        return VStack(alignment: .leading, spacing: 10) {
            // Top bar: date + department tag
            HStack(spacing: 8) {
                Label(
                    record.date.formatted(.dateTime.month().day()) + (record.time.isEmpty ? "" : " · \(record.time)"),
                    systemImage: "calendar"
                )
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.teal)

                Spacer()

                if !dept.isEmpty {
                    Text(dept)
                        .concenterTag(color: departmentTint(for: dept))
                }
            }

            // Diagnosis / primary title
            Text(titleText)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)

            // Chief complaint preview (if distinct from title)
            let complaint = record.chiefComplaint.trimmingCharacters(in: .whitespacesAndNewlines)
            if !complaint.isEmpty && complaint != titleText {
                Text("主诉：\(complaint)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            // Prescriptions snippet
            let rx = record.prescriptions.trimmingCharacters(in: .whitespacesAndNewlines)
            if !rx.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "pills.fill")
                        .font(.caption2)
                        .foregroundStyle(.teal)
                        .padding(.top, 2)
                    Text(rx)
                        .font(.caption)
                        .foregroundStyle(.primary.opacity(0.85))
                        .lineLimit(2)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Footer: hospital & physician
            let metaParts = [record.hospital, record.physician]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            if !metaParts.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "building.2")
                        .font(.caption2)
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption)
                        .lineLimit(1)
                    Spacer()
                }
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .concenterGlassCard(tint: dept.isEmpty ? .teal : departmentTint(for: dept))
    }

    private func departmentTint(for department: String) -> Color {
        let lower = department.lowercased()
        if lower.contains("精神") || lower.contains("心身") || lower.contains("心理") { return .indigo }
        if lower.contains("神经") { return .purple }
        if lower.contains("心") || lower.contains("血") { return .red }
        if lower.contains("皮肤") || lower.contains("美容") { return .orange }
        if lower.contains("体检") || lower.contains("保健") { return .green }
        return .teal
    }

    private func importCases(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { throw APIError.server("未选择病历导入文件") }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let count: Int
            if url.pathExtension.lowercased() == "xlsx" {
                count = try CaseCSVImporter.importXLSX(data, into: modelContext)
            } else {
                count = try CaseCSVImporter.importCSV(data, into: modelContext)
            }
            importStatus = "已成功导入 \(count) 份病历"
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func copyToClipboard(_ text: String) {
        #if os(iOS)
        UIPasteboard.general.string = text
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: - Medical Record Detail View (病历详情)

struct CaseDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext

    let record: LocalCaseRecord

    @State private var showingEditor = false
    @State private var showingAddReminder = false
    @State private var permissionWarning: String?
    @State private var showingDeleteConfirm = false
    @State private var copiedPrescriptions = false
    @State private var error: String?

    private var shareSummary: String {
        var lines: [String] = []
        let dateText = record.date.formatted(date: .complete, time: .omitted) + (record.time.isEmpty ? "" : " \(record.time)")
        lines.append("【就诊病历】\(dateText)")
        if !record.hospital.isEmpty { lines.append("医院：\(record.hospital)") }
        if !record.department.isEmpty { lines.append("科室：\(record.department)") }
        if !record.physician.isEmpty { lines.append("接诊医师：\(record.physician)") }
        if !record.chiefComplaint.isEmpty { lines.append("主诉：\(record.chiefComplaint)") }
        if !record.diagnosis.isEmpty { lines.append("诊断：\(record.diagnosis)") }
        if !record.prescriptions.isEmpty { lines.append("处方与医嘱：\n\(record.prescriptions)") }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Header card
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label(
                            record.date.formatted(date: .long, time: .omitted) + (record.time.isEmpty ? "" : " · \(record.time)"),
                            systemImage: "calendar.badge.clock"
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.teal)
                        Spacer()
                        if !record.department.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(record.department)
                                .concenterTag(color: .teal)
                        }
                    }

                    if !record.diagnosis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text(record.diagnosis)
                            .font(.title3.weight(.bold))
                            .textSelection(.enabled)
                    }

                    Divider()

                    HStack(spacing: 16) {
                        if !record.hospital.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Label(record.hospital, systemImage: "building.2")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if !record.physician.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Label(record.physician, systemImage: "stethoscope")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                }
                .padding(16)
                .concenterGlassCard(tint: .teal)

                // Chief complaint
                if !record.chiefComplaint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailBlock(title: "主诉", icon: "text.bubble.fill", tint: .blue, content: record.chiefComplaint)
                }

                // Diagnosis
                if !record.diagnosis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailBlock(title: "临床诊断", icon: "cross.case.fill", tint: .indigo, content: record.diagnosis)
                }

                // Prescriptions
                if !record.prescriptions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Label("处方与医嘱", systemImage: "pills.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.teal)
                            Spacer()
                            Button {
                                showingAddReminder = true
                            } label: {
                                Label("设提醒", systemImage: "bell.badge.fill")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(.teal)

                            Button {
                                #if os(iOS)
                                UIPasteboard.general.string = record.prescriptions
                                #elseif os(macOS)
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(record.prescriptions, forType: .string)
                                #endif
                                copiedPrescriptions = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                                    copiedPrescriptions = false
                                }
                            } label: {
                                Label(copiedPrescriptions ? "已复制" : "复制", systemImage: copiedPrescriptions ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        formattedClinicalContentView(record.prescriptions, tint: .teal)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                    .concenterGlassCard(tint: .teal)
                }

                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                // Actions footer
                HStack(spacing: 12) {
                    Button {
                        showingEditor = true
                    } label: {
                        Label("编辑病历", systemImage: "pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .concenterPrimaryButton()

                    Button(role: .destructive) {
                        showingDeleteConfirm = true
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    .concenterSecondaryButton()
                }
                .padding(.top, 4)
            }
            .padding(16)
        }
        .navigationTitle("病历详情")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                ShareLink(item: shareSummary) {
                    Label("分享病历", systemImage: "square.and.arrow.up")
                }
                Button("编辑") {
                    showingEditor = true
                }
            }
        }
        .sheet(isPresented: $showingEditor) {
            CaseEditorView(existingRecord: record) { }
        }
        .sheet(isPresented: $showingAddReminder) {
            ScheduleEditorView { warning in
                if let warning { permissionWarning = warning }
            }
        }
        .alert("通知权限未开启", isPresented: Binding(get: { permissionWarning != nil }, set: { if !$0 { permissionWarning = nil } })) {
            Button("好", role: .cancel) { permissionWarning = nil }
        } message: {
            Text(permissionWarning ?? "")
        }
        .confirmationDialog("删除这条就诊病历？", isPresented: $showingDeleteConfirm, titleVisibility: .visible) {
            Button("确认删除", role: .destructive) {
                modelContext.delete(record)
                do {
                    try modelContext.save()
                    dismiss()
                } catch {
                    modelContext.rollback()
                    self.error = error.localizedDescription
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("删除后无法恢复。")
        }
    }

    private func detailBlock(title: String, icon: String, tint: Color, content: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            formattedClinicalContentView(content, tint: tint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .concenterGlassCard(tint: tint)
    }

    @ViewBuilder
    private func formattedClinicalContentView(_ text: String, tint: Color) -> some View {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, rawLine in
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    Spacer().frame(height: 2)
                } else if trimmed.hasPrefix("【") && trimmed.hasSuffix("】") {
                    Text(trimmed)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(tint)
                        .padding(.top, 2)
                } else if let numbered = parseNumberedItem(trimmed) {
                    HStack(alignment: .top, spacing: 8) {
                        Text(numbered.index)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(tint)
                            .frame(minWidth: 20, minHeight: 20)
                            .background(tint.opacity(0.14), in: Circle())
                            .padding(.top, 1)
                        Text(numbered.body)
                            .font(.body)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text(trimmed)
                        .font(.body)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func parseNumberedItem(_ line: String) -> (index: String, body: String)? {
        guard let regex = try? NSRegularExpression(pattern: "^(\\d+)[\\.、)）]\\s*(.+)$") else { return nil }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        guard let match = regex.firstMatch(in: line, range: range),
              let rIdx = Range(match.range(at: 1), in: line),
              let rBody = Range(match.range(at: 2), in: line) else { return nil }
        return (String(line[rIdx]), String(line[rBody]))
    }
}

// MARK: - Medical Record Editor Sheet (新增 / 编辑病历)

struct CaseEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @Query(sort: \LocalCaseRecord.date, order: .reverse) private var existingCases: [LocalCaseRecord]

    var existingRecord: LocalCaseRecord? = nil
    var prefilled: ParsedMedicalRecord? = nil
    var onSave: () -> Void

    @State private var date = Date.now
    @State private var time = Date.now
    @State private var department = ""
    @State private var chiefComplaint = ""
    @State private var diagnosis = ""
    @State private var prescriptions = ""
    @State private var hospital = ""
    @State private var physician = ""
    @State private var showingOCR = false
    @State private var error: String?

    private static let presetDepartments = ["心身医学科", "神经内科", "内科", "呼吸内科", "皮肤科", "眼科", "口腔科", "体检"]

    private var isEditing: Bool { existingRecord != nil }

    private var activeDrugs: [LocalDrug] {
        localDrugs.filter { $0.deletedAt == nil }
    }

    private var suggestedDepartments: [String] {
        var seen = Set<String>()
        var items: [String] = []
        for record in existingCases {
            let d = record.department.trimmingCharacters(in: .whitespacesAndNewlines)
            if !d.isEmpty, seen.insert(d).inserted { items.append(d) }
        }
        for preset in Self.presetDepartments where seen.insert(preset).inserted {
            items.append(preset)
        }
        return items
    }

    private var recentHospitals: [String] {
        var seen = Set<String>()
        var items: [String] = []
        for record in existingCases {
            let h = record.hospital.trimmingCharacters(in: .whitespacesAndNewlines)
            if !h.isEmpty, seen.insert(h).inserted { items.append(h) }
            if items.count >= 5 { break }
        }
        return items
    }

    init(existingRecord: LocalCaseRecord? = nil, prefilled: ParsedMedicalRecord? = nil, onSave: @escaping () -> Void) {
        self.existingRecord = existingRecord
        self.prefilled = prefilled
        self.onSave = onSave
        if let record = existingRecord {
            _date = State(initialValue: record.date)
            let parts = record.time.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2,
               let parsed = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: record.date) {
                _time = State(initialValue: parsed)
            }
            _department = State(initialValue: record.department)
            _chiefComplaint = State(initialValue: record.chiefComplaint)
            _diagnosis = State(initialValue: record.diagnosis)
            _prescriptions = State(initialValue: record.prescriptions)
            _hospital = State(initialValue: record.hospital)
            _physician = State(initialValue: record.physician)
        } else if let prefilled {
            let baseDate = prefilled.date ?? Date.now
            _date = State(initialValue: baseDate)
            let parts = prefilled.time.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2,
               let parsed = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: baseDate) {
                _time = State(initialValue: parsed)
            }
            _department = State(initialValue: prefilled.department)
            _chiefComplaint = State(initialValue: prefilled.chiefComplaint)
            _diagnosis = State(initialValue: prefilled.diagnosis)
            _prescriptions = State(initialValue: prefilled.prescriptions)
            _hospital = State(initialValue: prefilled.hospital)
            _physician = State(initialValue: prefilled.physician)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        showingOCR = true
                    } label: {
                        Label("扫描病历，自动填充表单", systemImage: "doc.viewfinder.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.teal)
                    }
                } footer: {
                    Text("支持拍摄多页门诊记录单，系统 Vision 引擎完全在本机离线识别，不上传任何图片。")
                }

                Section("就诊信息") {
                    DatePicker("就诊日期", selection: $date, displayedComponents: .date)
                    DatePicker("就诊时间", selection: $time, displayedComponents: .hourAndMinute)

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("医院名称", text: $hospital)
                        if !recentHospitals.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(recentHospitals, id: \.self) { h in
                                        Button(h) { hospital = h }
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(Color.teal.opacity(0.12), in: Capsule())
                                            .foregroundStyle(.teal)
                                            .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        TextField("科室（如 心身医学科）", text: $department)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(suggestedDepartments.prefix(10), id: \.self) { dept in
                                    let selected = (department.trimmingCharacters(in: .whitespacesAndNewlines) == dept)
                                    Button(dept) { department = dept }
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(selected ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                        .foregroundStyle(selected ? Color.white : Color.primary)
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    TextField("接诊医师（选填）", text: $physician)
                }

                Section("诊疗内容") {
                    TextField("主诉与病史", text: $chiefComplaint, axis: .vertical)
                        .lineLimit(3...10)
                    TextField("临床诊断", text: $diagnosis, axis: .vertical)
                        .lineLimit(2...6)
                }

                Section {
                    TextField("处方药品（每种一列编号）与医嘱", text: $prescriptions, axis: .vertical)
                        .lineLimit(4...14)
                    if !activeDrugs.isEmpty {
                        Menu {
                            ForEach(activeDrugs) { drug in
                                Button {
                                    appendDrugToPrescriptions(drug)
                                } label: {
                                    Text(drug.specification.map { !$0.isEmpty ? "\(drug.displayName)（\($0)）" : drug.displayName } ?? drug.displayName)
                                }
                            }
                        } label: {
                            Label("从本机药品库快速插入处方药", systemImage: "pills.fill")
                                .font(.subheadline)
                                .foregroundStyle(.teal)
                        }
                    }
                } header: {
                    Text("处方与医嘱")
                } footer: {
                    Text("病历仅保存在当前设备，不会通过 WebDAV 同步；仅在扫描页开启「DeepSeek 医学二次复核」时才会发送本次识别文本进行校对。")
                }

                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .concenterDismissableKeyboard()
            .navigationTitle(isEditing ? "编辑病历" : "新增病历")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() } }
            }
            .sheet(isPresented: $showingOCR) {
                MedicalRecordOCRSheet { parsed in
                    applyParsedOCR(parsed)
                }
            }
        }
    }

    private func applyParsedOCR(_ parsed: ParsedMedicalRecord) {
        if let d = parsed.date { date = d }
        let parts = parsed.time.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2,
           let t = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: date) {
            time = t
        }
        if !parsed.hospital.isEmpty { hospital = parsed.hospital }
        if !parsed.department.isEmpty { department = parsed.department }
        if !parsed.physician.isEmpty { physician = parsed.physician }
        if !parsed.chiefComplaint.isEmpty { chiefComplaint = parsed.chiefComplaint }
        if !parsed.diagnosis.isEmpty { diagnosis = parsed.diagnosis }
        if !parsed.prescriptions.isEmpty { prescriptions = parsed.prescriptions }
    }

    private func appendDrugToPrescriptions(_ drug: LocalDrug) {
        let entry: String
        if let spec = drug.specification?.trimmingCharacters(in: .whitespacesAndNewlines), !spec.isEmpty {
            entry = "\(drug.displayName) — \(spec)"
        } else {
            entry = drug.displayName
        }
        let current = prescriptions.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty {
            prescriptions = "【处方 / 涉及药品】\n1. \(entry)"
            return
        }
        // Compute next sequential number in existing numbered lines
        let lines = current.components(separatedBy: "\n")
        var maxNum = 0
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let dot = trimmed.firstIndex(of: "."),
               let n = Int(trimmed[..<dot]) {
                maxNum = max(maxNum, n)
            }
        }
        prescriptions = "\(current)\n\(maxNum + 1). \(entry)"
    }

    private func save() {
        let calendar = Calendar.current
        let components = calendar.dateComponents([.hour, .minute], from: time)
        let timeString = String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
        if let record = existingRecord {
            record.date = date
            record.time = timeString
            record.department = department.trimmingCharacters(in: .whitespacesAndNewlines)
            record.chiefComplaint = chiefComplaint.trimmingCharacters(in: .whitespacesAndNewlines)
            record.diagnosis = diagnosis.trimmingCharacters(in: .whitespacesAndNewlines)
            record.prescriptions = prescriptions.trimmingCharacters(in: .whitespacesAndNewlines)
            record.hospital = hospital.trimmingCharacters(in: .whitespacesAndNewlines)
            record.physician = physician.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            modelContext.insert(LocalCaseRecord(
                date: date,
                time: timeString,
                department: department.trimmingCharacters(in: .whitespacesAndNewlines),
                chiefComplaint: chiefComplaint.trimmingCharacters(in: .whitespacesAndNewlines),
                diagnosis: diagnosis.trimmingCharacters(in: .whitespacesAndNewlines),
                prescriptions: prescriptions.trimmingCharacters(in: .whitespacesAndNewlines),
                hospital: hospital.trimmingCharacters(in: .whitespacesAndNewlines),
                physician: physician.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }
        do {
            try modelContext.save()
            onSave()
            dismiss()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

#if os(iOS)
private typealias PlatformImage = UIImage
#elseif os(macOS)
private typealias PlatformImage = NSImage
#endif

// MARK: - Offline Medical Record OCR Sheet (iOS 原生文档扫描 + VisionKit 实况文本引擎)

struct MedicalRecordOCRSheet: View {
    private struct LiveTextPreviewTarget: Identifiable {
        let id = UUID()
        let pageIndex: Int
    }

    enum QuickFillField: String, CaseIterable, Identifiable {
        case department = "科室"
        case diagnosis = "诊断"
        case chiefComplaint = "主诉"
        case prescriptions = "处方"
        var id: String { rawValue }
    }

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    var onApply: (ParsedMedicalRecord) -> Void

    #if os(iOS)
    @State private var images: [UIImage] = []
    @State private var showingDocumentScanner = false
    @State private var showingFallbackCamera = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var liveTextPreviewTarget: LiveTextPreviewTarget?
    #elseif os(macOS)
    @State private var images: [NSImage] = []
    @State private var showingImageImporter = false
    #endif

    @AppStorage("concenter.ocr.removeRedStamps") private var removeRedStamps = true
    @AppStorage("concenter.ocr.autoLaunchScanner") private var autoLaunchScanner = true
    @AppStorage("concenter.ocr.useDeepSeekRefine") private var useDeepSeekRefine = true
    @State private var didAutoLaunch = false
    @State private var progressText = "正在识别…"
    @State private var isRecognizing = false
    @State private var isRefiningWithDeepSeek = false
    @State private var parsedResult: ParsedMedicalRecord?
    @State private var error: String?

    private var customDrugWords: [String] {
        localDrugs
            .filter { $0.deletedAt == nil }
            .flatMap { [$0.name, $0.tradeName].compactMap { $0 } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if images.isEmpty {
                        landingCard
                    } else {
                        pagesCard
                    }

                    if isRecognizing {
                        recognizingCard
                    }

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    if let parsed = parsedResult, !isRecognizing {
                        resultCard(parsed)
                    }
                }
                .padding(16)
            }
            .navigationTitle("扫描病历")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Toggle("DeepSeek 医学二次复核", isOn: $useDeepSeekRefine)
                        Toggle("智能去红章与低清增强", isOn: $removeRedStamps)
                        #if os(iOS)
                        Toggle("打开时自动启动扫描仪", isOn: $autoLaunchScanner)
                        #endif
                        if !images.isEmpty {
                            Divider()
                            Button("清空全部页面", systemImage: "trash", role: .destructive) {
                                images.removeAll()
                                parsedResult = nil
                                error = nil
                            }
                        }
                    } label: {
                        Label("选项", systemImage: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) { bottomActionBar }
            .onChange(of: removeRedStamps) { _, _ in
                if !images.isEmpty {
                    Task { await runOCR() }
                }
            }
            .onChange(of: useDeepSeekRefine) { _, enabled in
                if enabled, let current = parsedResult, !current.deepSeekRefined, !isRecognizing {
                    Task { await runDeepSeekRefineOnly() }
                }
            }
            #if os(iOS)
            .task { await autoLaunchScannerIfNeeded() }
            .onChange(of: parsedResult) { _, newValue in
                if newValue != nil {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            }
            .fullScreenCover(isPresented: $showingDocumentScanner) {
                NativeDocumentScannerView(
                    onScannedPages: { scanned in
                        guard !scanned.isEmpty else { return }
                        images.append(contentsOf: scanned)
                        error = nil
                        Task { await runOCR() }
                    },
                    onError: { err in
                        error = err
                    }
                )
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showingFallbackCamera) {
                MedicalRecordCameraPicker { image in
                    images.append(image)
                    error = nil
                    Task { await runOCR() }
                }
                .ignoresSafeArea()
            }
            .sheet(item: $liveTextPreviewTarget) { target in
                if images.indices.contains(target.pageIndex) {
                    NativeLiveTextPreviewSheet(
                        image: images[target.pageIndex],
                        pageTitle: "第 \(target.pageIndex + 1) 页 · 原生实况文本",
                        defaultRemoveRedStamps: removeRedStamps
                    ) { field, selectedSnippet in
                        applyLiveTextSnippet(selectedSnippet, to: field)
                    }
                }
            }
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    var loaded: [UIImage] = []
                    for item in newItems {
                        if let data = try? await item.loadTransferable(type: Data.self),
                           let uiImage = UIImage(data: data) {
                            loaded.append(uiImage)
                        }
                    }
                    await MainActor.run {
                        images.append(contentsOf: loaded)
                        selectedPhotoItems = []
                        error = nil
                    }
                    if !loaded.isEmpty {
                        await runOCR()
                    }
                }
            }
            #elseif os(macOS)
            .fileImporter(isPresented: $showingImageImporter, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                if let urls = try? result.get() {
                    for url in urls {
                        let access = url.startAccessingSecurityScopedResource()
                        defer { if access { url.stopAccessingSecurityScopedResource() } }
                        if let img = NSImage(contentsOf: url) {
                            images.append(img)
                        }
                    }
                    error = nil
                    Task { await runOCR() }
                }
            }
            #endif
        }
    }

    // MARK: - Guided flow sections

    private var landingCard: some View {
        VStack(spacing: 16) {
            Image(systemName: "doc.viewfinder.fill")
                .font(.system(size: 44))
                .foregroundStyle(.teal)
                .frame(width: 76, height: 76)
                .background(.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            VStack(spacing: 6) {
                Text("拍一拍，病历自动归档")
                    .font(.title3.weight(.semibold))
                Text("自动提取医院、科室、就诊时间、主诉、诊断与处方，并整理成清晰的栏目。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 10) {
                #if os(iOS)
                Button {
                    startScanning()
                } label: {
                    Label("开始扫描病历", systemImage: "camera.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .concenterPrimaryButton()
                .disabled(!VNDocumentCameraViewController.isSupported && !UIImagePickerController.isSourceTypeAvailable(.camera))

                PhotosPicker(selection: $selectedPhotoItems, maxSelectionCount: 6, matching: .images) {
                    Label("从相册选择", systemImage: "photo.on.rectangle.angled")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .concenterSecondaryButton()
                #elseif os(macOS)
                Button {
                    showingImageImporter = true
                } label: {
                    Label("选择病历图片文件", systemImage: "photo.on.rectangle.angled")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .concenterPrimaryButton()
                #endif
            }

            VStack(alignment: .leading, spacing: 10) {
                Text("拍摄小贴士")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                tipRow("doc.viewfinder", "平放纸张、四周留边，系统会自动找边并矫正歪斜")
                tipRow("sun.max.fill", "光线均匀，避开手机阴影和反光")
                tipRow("viewfinder", "盖章处尽量靠近拍摄，App 会自动淡化红章")
                tipRow("square.stack.3d.up.fill", "多页病历可连续扫描，自动合并识别")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Label("全程在本机离线识别，图片不会上传", systemImage: "lock.shield.fill")
                .concenterTag(color: .teal)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .concenterGlassCard(tint: .teal)
    }

    private func tipRow(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.subheadline)
                .foregroundStyle(.teal)
                .frame(width: 22)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pagesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("已添加 \(images.count) 页", systemImage: "doc.on.doc.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                #if os(iOS)
                Text("点缩略图可放大并涂抹选词")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                #endif
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                        thumbnail(idx: idx, image: img)
                    }
                }
                .padding(.vertical, 4)
            }

            HStack(spacing: 10) {
                #if os(iOS)
                Button {
                    startScanning()
                } label: {
                    Label("继续扫描", systemImage: "camera.viewfinder")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .concenterSecondaryButton()
                .disabled(isRecognizing)

                PhotosPicker(selection: $selectedPhotoItems, maxSelectionCount: 6, matching: .images) {
                    Label("相册加图", systemImage: "photo.on.rectangle.angled")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .concenterSecondaryButton()
                .disabled(isRecognizing)
                #elseif os(macOS)
                Button {
                    showingImageImporter = true
                } label: {
                    Label("继续添加图片", systemImage: "photo.on.rectangle.angled")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .concenterSecondaryButton()
                .disabled(isRecognizing)
                #endif
            }
        }
        .padding(16)
        .concenterGlassCard(tint: .teal)
    }

    @ViewBuilder
    private func thumbnail(idx: Int, image: PlatformImage) -> some View {
        ZStack(alignment: .topTrailing) {
            #if os(iOS)
            Button {
                liveTextPreviewTarget = LiveTextPreviewTarget(pageIndex: idx)
            } label: {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 96, height: 128)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            #elseif os(macOS)
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 96, height: 128)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            #endif

            Button {
                images.remove(at: idx)
                if images.isEmpty {
                    parsedResult = nil
                } else {
                    Task { await runOCR() }
                }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.white, .black.opacity(0.65))
                    .padding(4)
            }
            .buttonStyle(.plain)
            .disabled(isRecognizing)
        }
        .overlay(alignment: .bottomLeading) {
            Text("第 \(idx + 1) 页")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.black.opacity(0.6), in: Capsule())
                .padding(4)
                .allowsHitTesting(false)
        }
    }

    private var recognizingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
            VStack(alignment: .leading, spacing: 2) {
                Text(progressText)
                    .font(.subheadline.weight(.semibold))
                Text("通常几秒即可完成，请保持页面打开")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .concenterGlassCard(tint: .teal)
    }

    private func resultCard(_ parsed: ParsedMedicalRecord) -> some View {
        let checks: [(title: String, ok: Bool)] = [
            ("医院", !parsed.hospital.isEmpty),
            ("科室", !parsed.department.isEmpty),
            ("就诊日期", parsed.date != nil),
            ("就诊时间", !parsed.time.isEmpty),
            ("医师", !parsed.physician.isEmpty),
            ("诊断", !parsed.diagnosis.isEmpty),
            ("主诉/病史", !parsed.chiefComplaint.isEmpty),
            ("处方/医嘱", !parsed.prescriptions.isEmpty)
        ]
        let missing = checks.filter { !$0.ok }.map(\.title)
        let okCount = checks.count - missing.count
        let tint: Color = missing.isEmpty ? .green : .orange

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("识别完成 · 已提取 \(okCount)/\(checks.count) 项", systemImage: missing.isEmpty ? "checkmark.seal.fill" : "checkmark.circle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
                if !parsed.engineDescription.isEmpty {
                    Text(parsed.engineDescription)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 8) {
                if !parsed.matchedLexiconTerms.isEmpty {
                    Label("医学词库匹配 \(parsed.matchedLexiconTerms.count) 项", systemImage: "book.closed.fill")
                        .concenterTag(color: .teal)
                }
                if parsed.deepSeekRefined {
                    Label("DeepSeek 已复核", systemImage: "sparkles")
                        .concenterTag(color: .indigo)
                }
                Spacer()
                if !parsed.deepSeekRefined {
                    Button {
                        Task { await runDeepSeekRefineOnly() }
                    } label: {
                        if isRefiningWithDeepSeek {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("DeepSeek 复核", systemImage: "sparkles")
                                .font(.caption2.weight(.semibold))
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .tint(.indigo)
                    .disabled(isRefiningWithDeepSeek)
                }
            }

            if let note = parsed.deepSeekNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(checks, id: \.title) { item in
                    Label(item.title, systemImage: item.ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((item.ok ? Color.green : Color.orange).opacity(0.14), in: Capsule())
                        .foregroundStyle(item.ok ? Color.green : Color.orange)
                }
            }

            if !missing.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("未识别到：\(missing.joined(separator: "、"))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(parsed.date == nil
                         ? "就诊日期缺失时将默认为今天。可点上方缩略图用「实况文本」涂抹补填，也可在下一步表单里直接修改。"
                         : "可点上方缩略图用「实况文本」涂抹补填，也可在下一步表单里直接修改。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            previewRow("医院", parsed.hospital)
            previewRow("科室", parsed.department)
            previewRow("日期时间", [
                parsed.date?.formatted(date: .abbreviated, time: .omitted),
                parsed.time.isEmpty ? nil : parsed.time
            ].compactMap { $0 }.joined(separator: " "))
            previewRow("医师", parsed.physician)
            previewRow("诊断", parsed.diagnosis)
            previewRow("主诉/病史", parsed.chiefComplaint)
            previewRow("处方/处理", parsed.prescriptions)

            DisclosureGroup("查看识别原文（便于核对红章遮挡处）") {
                Text(parsed.rawText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 6)
            }
            .font(.caption.weight(.medium))
        }
        .padding(16)
        .concenterGlassCard(tint: tint)
    }

    @ViewBuilder
    private var bottomActionBar: some View {
        if !images.isEmpty {
            VStack(spacing: 8) {
                if let parsed = parsedResult, !isRecognizing {
                    Button {
                        onApply(parsed)
                        dismiss()
                    } label: {
                        Label("确认并填入病历表单", systemImage: "checkmark.circle.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .concenterPrimaryButton()

                    Button {
                        Task { await runOCR() }
                    } label: {
                        Label("重新识别", systemImage: "arrow.clockwise")
                            .font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                } else {
                    Button {
                        Task { await runOCR() }
                    } label: {
                        HStack(spacing: 8) {
                            if isRecognizing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "sparkles")
                            }
                            Text(isRecognizing ? progressText : "开始识别（共 \(images.count) 页）")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .concenterPrimaryButton()
                    .disabled(isRecognizing)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.bar)
        }
    }

    #if os(iOS)
    private func startScanning() {
        if VNDocumentCameraViewController.isSupported {
            showingDocumentScanner = true
        } else {
            showingFallbackCamera = true
        }
    }

    /// Opens the native scanner right away the first time the sheet appears, so "scan" really is one tap.
    private func autoLaunchScannerIfNeeded() async {
        guard autoLaunchScanner, !didAutoLaunch, images.isEmpty else { return }
        didAutoLaunch = true
        try? await Task.sleep(for: .milliseconds(350))
        guard images.isEmpty, !showingDocumentScanner, !showingFallbackCamera else { return }
        if VNDocumentCameraViewController.isSupported || UIImagePickerController.isSourceTypeAvailable(.camera) {
            startScanning()
        }
    }
    #endif

    @ViewBuilder
    private func previewRow(_ label: String, _ value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(trimmed)
                    .font(.caption)
                    .lineSpacing(3)
                    .foregroundStyle(.primary)
                    .lineLimit(12)
            }
        }
    }

    private func applyLiveTextSnippet(_ snippet: String, to field: QuickFillField) {
        let cleaned = MedicalOCRTextNormalizer.normalize(
            snippet.trimmingCharacters(in: .whitespacesAndNewlines),
            customDrugNames: customDrugWords
        )
        guard !cleaned.isEmpty else { return }
        var current = parsedResult ?? ParsedMedicalRecord()
        switch field {
        case .department:
            current.department = cleaned
        case .diagnosis:
            current.diagnosis = current.diagnosis.isEmpty ? cleaned : "\(current.diagnosis)；\(cleaned)"
        case .chiefComplaint:
            current.chiefComplaint = current.chiefComplaint.isEmpty ? cleaned : "\(current.chiefComplaint)\n\(cleaned)"
        case .prescriptions:
            current.prescriptions = current.prescriptions.isEmpty ? cleaned : "\(current.prescriptions)\n\(cleaned)"
        }
        parsedResult = current
    }

    private func runOCR() async {
        guard !images.isEmpty else { return }
        isRecognizing = true
        error = nil
        progressText = "正在准备识别…"
        defer { isRecognizing = false }
        let apiKey = CredentialVault.load(account: "deepseek-api-key")
        do {
            let parsed = try await MedicalRecordOCRService.recognize(
                images: images,
                removeRedStamps: removeRedStamps,
                customWords: customDrugWords,
                useDeepSeekRefine: useDeepSeekRefine,
                deepSeekAPIKey: apiKey,
                onProgress: { text in progressText = text }
            )
            parsedResult = parsed
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runDeepSeekRefineOnly() async {
        guard let current = parsedResult, !current.rawText.isEmpty, !isRefiningWithDeepSeek else { return }
        let apiKey = CredentialVault.load(account: "deepseek-api-key").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            var updated = current
            updated.deepSeekNote = "未配置 DeepSeek API Key，请先在「我的 → 通知与同步」填写后即可一键复核。"
            parsedResult = updated
            return
        }
        isRefiningWithDeepSeek = true
        defer { isRefiningWithDeepSeek = false }
        do {
            let refined = try await DeepSeekService.refineMedicalRecord(
                rawOCRText: current.rawText,
                preliminary: current,
                matchedTerms: current.matchedLexiconTerms,
                knownDrugs: customDrugWords + MedicalTerminologyLexicon.drugs,
                apiKey: apiKey
            )
            parsedResult = refined
        } catch {
            var updated = current
            updated.deepSeekNote = "DeepSeek 复核失败：\(error.localizedDescription)"
            parsedResult = updated
        }
    }
}

#if os(iOS)
/// Apple's native iOS Document Scanner (`VNDocumentCameraViewController` — same engine as Apple Notes / Files).
/// Automatically detects paper edges, flattens perspective, removes shadows, boosts document contrast, and scans multiple pages.
private struct NativeDocumentScannerView: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    var onScannedPages: ([UIImage]) -> Void
    var onError: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: NativeDocumentScannerView
        init(parent: NativeDocumentScannerView) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
            var pages: [UIImage] = []
            for idx in 0..<scan.pageCount {
                pages.append(scan.imageOfPage(at: idx))
            }
            parent.onScannedPages(pages)
            parent.dismiss()
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.dismiss()
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            parent.onError("文档扫描失败：\(error.localizedDescription)")
            parent.dismiss()
        }
    }
}

/// Interactive iOS Native Live Text (`ImageAnalysisInteraction` + `ImageAnalyzer`) viewer.
/// Gives users the exact iOS Photos Live Text experience: pinch-to-zoom, native blue selection handles directly on the image,
/// native Live Text corner button, toggleable red-stamp removal view, and one-tap field insertion.
private struct NativeLiveTextPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let image: UIImage
    let pageTitle: String
    let defaultRemoveRedStamps: Bool
    var onInsertSnippet: (MedicalRecordOCRSheet.QuickFillField, String) -> Void

    @State private var useEnhancedImage: Bool
    @State private var enhancedImage: UIImage?
    @State private var selectedText: String = ""
    @State private var insertedToast: String?

    init(
        image: UIImage,
        pageTitle: String,
        defaultRemoveRedStamps: Bool,
        onInsertSnippet: @escaping (MedicalRecordOCRSheet.QuickFillField, String) -> Void
    ) {
        self.image = image
        self.pageTitle = pageTitle
        self.defaultRemoveRedStamps = defaultRemoveRedStamps
        self.onInsertSnippet = onInsertSnippet
        _useEnhancedImage = State(initialValue: defaultRemoveRedStamps)
    }

    private var displayedImage: UIImage {
        if useEnhancedImage, let enhancedImage {
            return enhancedImage
        }
        return image
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                Picker("图像模式", selection: $useEnhancedImage) {
                    Text("去红章增强图").tag(true)
                    Text("原始照片").tag(false)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 6)

                LiveTextInteractiveImageView(
                    image: displayedImage,
                    selectedText: $selectedText
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(.horizontal, 12)

                VStack(alignment: .leading, spacing: 8) {
                    if let insertedToast {
                        Label(insertedToast, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                    }
                    let trimmed = selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        Text("提示：双指可放大图片，长按或拖动图片上的文字即可使用 iOS 原生「实况文本」精准选词。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("已选：\(trimmed)")
                            .font(.caption)
                            .lineLimit(2)
                            .foregroundStyle(.primary)
                        HStack(spacing: 8) {
                            ForEach(MedicalRecordOCRSheet.QuickFillField.allCases) { field in
                                Button("填入\(field.rawValue)") {
                                    onInsertSnippet(field, trimmed)
                                    insertedToast = "已填入「\(field.rawValue)」"
                                }
                                .font(.caption.weight(.semibold))
                                .concenterSecondaryButton()
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }
            .navigationTitle(pageTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .task {
                if enhancedImage == nil,
                   let cg = MedicalRecordOCRService.normalizedCGImage(from: image),
                   let out = await Task.detached(priority: .userInitiated, operation: {
                       MedicalRecordOCRService.enhanceDocumentImage(cg, removeRedStamps: true)
                   }).value {
                    enhancedImage = UIImage(cgImage: out)
                }
            }
        }
    }
}

private struct LiveTextInteractiveImageView: UIViewRepresentable {
    let image: UIImage
    @Binding var selectedText: String

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIView(context: Context) -> LiveTextContainerView {
        let view = LiveTextContainerView()
        view.configure(with: image, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: LiveTextContainerView, context: Context) {
        context.coordinator.parent = self
        uiView.updateImageIfNeeded(image, coordinator: context.coordinator)
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, ImageAnalysisInteractionDelegate {
        var parent: LiveTextInteractiveImageView
        weak var imageView: UIImageView?
        private var analyzeTask: Task<Void, Never>?

        init(parent: LiveTextInteractiveImageView) {
            self.parent = parent
        }

        deinit {
            analyzeTask?.cancel()
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            imageView
        }

        func contentView(for interaction: ImageAnalysisInteraction) -> UIView? {
            imageView
        }

        func textSelectionDidChange(_ interaction: ImageAnalysisInteraction) {
            parent.selectedText = interaction.selectedText
        }

        func analyze(image: UIImage, interaction: ImageAnalysisInteraction) {
            analyzeTask?.cancel()
            interaction.analysis = nil
            parent.selectedText = ""
            guard ImageAnalyzer.isSupported else { return }
            analyzeTask = Task {
                let analyzer = ImageAnalyzer()
                var config = ImageAnalyzer.Configuration([.text])
                config.locales = ["zh-Hans", "en-US"]
                if let analysis = try? await analyzer.analyze(image, configuration: config),
                   !Task.isCancelled {
                    interaction.analysis = analysis
                    interaction.preferredInteractionTypes = .textSelection
                }
            }
        }
    }

    final class LiveTextContainerView: UIView {
        private let scrollView = UIScrollView()
        private let imageView = UIImageView()
        private let interaction = ImageAnalysisInteraction()
        private var currentImage: UIImage?

        override init(frame: CGRect) {
            super.init(frame: frame)
            backgroundColor = .secondarySystemBackground
            scrollView.minimumZoomScale = 1.0
            scrollView.maximumZoomScale = 4.0
            scrollView.showsHorizontalScrollIndicator = false
            scrollView.showsVerticalScrollIndicator = false
            scrollView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(scrollView)

            imageView.contentMode = .scaleAspectFit
            imageView.isUserInteractionEnabled = true
            imageView.translatesAutoresizingMaskIntoConstraints = false
            scrollView.addSubview(imageView)

            NSLayoutConstraint.activate([
                scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
                scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
                scrollView.topAnchor.constraint(equalTo: topAnchor),
                scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
                imageView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
                imageView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
                imageView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
                imageView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
                imageView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
                imageView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
            ])

            imageView.addInteraction(interaction)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        func configure(with image: UIImage, coordinator: Coordinator) {
            coordinator.imageView = imageView
            scrollView.delegate = coordinator
            interaction.delegate = coordinator
            updateImageIfNeeded(image, coordinator: coordinator)
        }

        func updateImageIfNeeded(_ image: UIImage, coordinator: Coordinator) {
            guard currentImage !== image else { return }
            currentImage = image
            scrollView.setZoomScale(1.0, animated: false)
            imageView.image = image
            coordinator.analyze(image: image, interaction: interaction)
        }
    }
}

private struct MedicalRecordCameraPicker: UIViewControllerRepresentable {
    @Environment(\.dismiss) private var dismiss
    var onCapture: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: MedicalRecordCameraPicker
        init(parent: MedicalRecordCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage {
                parent.onCapture(image)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif
