import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

// MARK: - Medical Records Main List View (就诊病历)

struct CaseRecordsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalCaseRecord.date, order: .reverse) private var records: [LocalCaseRecord]

    @State private var search = ""
    @State private var selectedDepartment: String? = nil
    @State private var showingAdd = false
    @State private var showingOCR = false
    @State private var ocrPrefilledRecord: ParsedMedicalRecord?
    @State private var editingRecord: LocalCaseRecord?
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
                                        editingRecord = record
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
                                        editingRecord = record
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
                    Label("拍照识别病历", systemImage: "doc.viewfinder")
                }
                .help("拍照或选图离线 OCR 识别病历")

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
                    ocrPrefilledRecord = nil
                    showingAdd = true
                } label: {
                    Label("新增病历", systemImage: "plus")
                }
                .help("记录一次就诊病历")
            }
        }
        .onAppear {
            if templateURL == nil { templateURL = XLSXTemplateGenerator.caseTemplateURL() }
        }
        .sheet(isPresented: $showingOCR) {
            MedicalRecordOCRSheet { parsed in
                ocrPrefilledRecord = parsed
                showingAdd = true
            }
        }
        .sheet(isPresented: $showingAdd, onDismiss: {
            ocrPrefilledRecord = nil
        }) {
            CaseEditorView(prefilled: ocrPrefilledRecord) { }
        }
        .sheet(item: $editingRecord) { record in
            CaseEditorView(existingRecord: record) { }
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
                    Label("拍照 / 相册识别病历（离线 OCR）", systemImage: "doc.viewfinder.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .concenterPrimaryButton()

                Button {
                    ocrPrefilledRecord = nil
                    showingAdd = true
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
                    ocrPrefilledRecord = nil
                    showingAdd = true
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
                                Label("设提醒", systemImage: "bell.badge.plus")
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
                        Text(record.prescriptions)
                            .font(.body)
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
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
            Text(content)
                .font(.body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .concenterGlassCard(tint: tint)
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
                        Label("拍照 / 相册离线 OCR 识别填充", systemImage: "doc.viewfinder.fill")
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
                    TextField("主诉（症状与持续时间）", text: $chiefComplaint, axis: .vertical)
                        .lineLimit(2...5)
                    TextField("临床诊断", text: $diagnosis, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section {
                    TextField("处方药品与医嘱", text: $prescriptions, axis: .vertical)
                        .lineLimit(3...8)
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
                    Text("病历仅保存在当前设备，不会通过 WebDAV 同步或发送给 AI。")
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
            entry = "\(drug.displayName)（\(spec)）"
        } else {
            entry = drug.displayName
        }
        let current = prescriptions.trimmingCharacters(in: .whitespacesAndNewlines)
        prescriptions = current.isEmpty ? entry : "\(current)\n\(entry)"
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

// MARK: - Offline Medical Record OCR Sheet (拍照 / 相册多页识别)

struct MedicalRecordOCRSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onApply: (ParsedMedicalRecord) -> Void

    #if os(iOS)
    @State private var images: [UIImage] = []
    @State private var showingCamera = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    #elseif os(macOS)
    @State private var images: [NSImage] = []
    @State private var showingImageImporter = false
    #endif

    @State private var isRecognizing = false
    @State private var parsedResult: ParsedMedicalRecord?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Capture / pick card
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("选择或拍摄病历照片", systemImage: "doc.viewfinder")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("本机离线 OCR")
                                .concenterTag(color: .teal)
                        }

                        Text("支持拍摄多页门诊记录单（按页序自动拼接识别），所有图片仅在本机内存处理，不上传任何服务器。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        #if os(iOS)
                        HStack(spacing: 10) {
                            Button {
                                showingCamera = true
                            } label: {
                                Label(images.isEmpty ? "拍照上传" : "继续拍下一页", systemImage: "camera.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .concenterPrimaryButton()
                            .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))

                            PhotosPicker(selection: $selectedPhotoItems, maxSelectionCount: 6, matching: .images) {
                                Label("从相册选择", systemImage: "photo.on.rectangle.angled")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                            }
                            .concenterSecondaryButton()
                        }
                        #elseif os(macOS)
                        Button {
                            showingImageImporter = true
                        } label: {
                            Label("选择病历图片文件", systemImage: "photo.on.rectangle.angled")
                                .frame(maxWidth: .infinity)
                        }
                        .concenterPrimaryButton()
                        #endif

                        if !images.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 10) {
                                    ForEach(Array(images.enumerated()), id: \.offset) { idx, img in
                                        ZStack(alignment: .topTrailing) {
                                            #if os(iOS)
                                            Image(uiImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 96, height: 128)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            #elseif os(macOS)
                                            Image(nsImage: img)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 96, height: 128)
                                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            #endif

                                            Button {
                                                images.remove(at: idx)
                                                parsedResult = nil
                                            } label: {
                                                Image(systemName: "xmark.circle.fill")
                                                    .foregroundStyle(.white, .black.opacity(0.65))
                                                    .padding(4)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        .overlay(alignment: .bottomLeading) {
                                            Text("第\(idx + 1)页")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(.black.opacity(0.55), in: Capsule())
                                                .padding(4)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }

                            Button {
                                Task { await runOCR() }
                            } label: {
                                HStack(spacing: 8) {
                                    if isRecognizing {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "text.viewfinder")
                                    }
                                    Text(isRecognizing ? "正在本机识别文字…" : "开始识别（共 \(images.count) 页）")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                            }
                            .concenterPrimaryButton()
                            .disabled(isRecognizing)
                        }
                    }
                    .padding(16)
                    .concenterGlassCard(tint: .teal)

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    }

                    if let parsed = parsedResult {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label("结构化识别结果", systemImage: "checkmark.seal.fill")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.green)
                                Spacer()
                                Text("可在下一步微调")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }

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

                            DisclosureGroup("查看 OCR 原始全文（便于核对印章遮挡处）") {
                                Text(parsed.rawText)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 6)
                            }
                            .font(.caption.weight(.medium))

                            Button {
                                onApply(parsed)
                                dismiss()
                            } label: {
                                Label("填入病历表单并核对保存", systemImage: "arrow.right.circle.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .concenterPrimaryButton()
                        }
                        .padding(16)
                        .concenterGlassCard(tint: .green)
                    }
                }
                .padding(16)
            }
            .navigationTitle("拍照识别病历")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            #if os(iOS)
            .fullScreenCover(isPresented: $showingCamera) {
                MedicalRecordCameraPicker { image in
                    images.append(image)
                    parsedResult = nil
                    error = nil
                }
                .ignoresSafeArea()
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
                        parsedResult = nil
                        error = nil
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
                    parsedResult = nil
                    error = nil
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func previewRow(_ label: String, _ value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(trimmed)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .lineLimit(4)
            }
        }
    }

    private func runOCR() async {
        guard !images.isEmpty else { return }
        isRecognizing = true
        error = nil
        defer { isRecognizing = false }
        do {
            let parsed = try await MedicalRecordOCRService.recognize(images: images)
            parsedResult = parsed
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#if os(iOS)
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
