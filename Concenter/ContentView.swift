import SwiftUI
import Charts
import UniformTypeIdentifiers
import SwiftData
import PDFKit
import UserNotifications

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.modelContext) private var modelContext
    @Environment(WebDAVSyncCoordinator.self) private var syncCoordinator
    @AppStorage("concenter.hasCompletedOnboarding") private var hasCompletedOnboarding = false
    @AppStorage("concenter.hasRequestedInitialPermissions") private var hasRequestedInitialPermissions = false
    @State private var selection = AppSection.calendar
    @State private var interactionCoordinator = DrugInteractionCoordinator()
    @State private var reminderError: String?
    @State private var showingOnboarding = false

    var body: some View {
        mainInterface
        .environment(interactionCoordinator)
        .tint(Color.accentColor)
        .task {
            if !hasRequestedInitialPermissions {
                hasRequestedInitialPermissions = true
                await InitialPermissionService.requestInitialPermissions()
            }
            if !hasCompletedOnboarding {
                showingOnboarding = true
            }
        }
        #if os(iOS) || os(visionOS)
        .fullScreenCover(isPresented: $showingOnboarding) {
            OnboardingView {
                hasCompletedOnboarding = true
                showingOnboarding = false
            }
        }
        #else
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView {
                hasCompletedOnboarding = true
                showingOnboarding = false
            }
            .frame(minWidth: 520, minHeight: 620)
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await refreshReminders()
                    await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
                    await syncCoordinator.syncIfNeeded(context: modelContext)
                    syncCoordinator.configureSchedule(context: modelContext)
                }
            }
        }
        .onOpenURL { url in
            Task { await handleIncomingURL(url) }
        }
        .alert("通知更新失败", isPresented: Binding(get: { reminderError != nil }, set: { if !$0 { reminderError = nil } })) {
            Button("好", role: .cancel) { reminderError = nil }
        } message: { Text(reminderError ?? "") }
        .alert("药物相互作用提示", isPresented: Binding(get: { interactionCoordinator.assessment != nil || interactionCoordinator.error != nil }, set: { if !$0 { interactionCoordinator.dismissCurrentAlert() } })) {
            Button("我已了解", role: .cancel) { interactionCoordinator.dismissCurrentAlert() }
        } message: {
            if let assessment = interactionCoordinator.assessment { Text(assessment.response) }
            else { Text(interactionCoordinator.error ?? "") }
        }
    }

    private func refreshReminders() async {
        do { try await ReminderService.refresh(context: modelContext) }
        catch { reminderError = error.localizedDescription }
    }

    private func handleIncomingURL(_ url: URL) async {
        guard url.scheme?.lowercased() == "concenter" else { return }
        selection = .calendar
        await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
    }

    private var mainInterface: some View {
        #if os(iOS) || os(visionOS)
        TabView(selection: $selection) {
            ForEach(AppSection.tabCases) { section in
                NavigationStack {
                    section.view
                        .navigationDestination(for: AppSection.self) { $0.view }
                }
                    .tabItem { Label(section.title, systemImage: section.symbol) }
                    .tag(section)
            }
        }
        .toolbarBackground(.visible, for: .tabBar)
        #else
        NavigationSplitView {
            List(selection: $selection) {
                Section("日常用药") {
                    ForEach(AppSection.daily) { section in NavigationLink(value: section) { Label(section.title, systemImage: section.symbol) } }
                }
                Section("资料管理") {
                    ForEach(AppSection.library) { section in NavigationLink(value: section) { Label(section.title, systemImage: section.symbol) } }
                }
                Section("设置与关于") {
                    ForEach(AppSection.settings) { section in NavigationLink(value: section) { Label(section.title, systemImage: section.symbol) } }
                }
            }
            .navigationTitle("Concenter")
            .listStyle(.sidebar)
        } detail: {
            NavigationStack {
                selection.view
                    .navigationDestination(for: AppSection.self) { $0.view }
            }
        }
        #endif
    }
}

enum AppSection: String, CaseIterable, Identifiable {
    case calendar, common, concentration, drugs, records, profile
    var id: String { rawValue }
    static var tabCases: [AppSection] { [.calendar, .common, .concentration, .records, .profile] }
    static var daily: [AppSection] { [.calendar, .common, .concentration] }
    static var library: [AppSection] { [.drugs, .records] }
    static var settings: [AppSection] { [.profile] }
    var title: String {
        switch self {
        case .calendar: "今日"
        case .common: "用药"
        case .concentration: "曲线"
        case .drugs: "药品库"
        case .records: "病历"
        case .profile: "我的"
        }
    }
    var symbol: String {
        switch self {
        case .calendar: "calendar"
        case .common: "pills.fill"
        case .concentration: "chart.xyaxis.line"
        case .drugs: "books.vertical.fill"
        case .records: "cross.case.fill"
        case .profile: "person.crop.circle.fill"
        }
    }
    @ViewBuilder var view: some View {
        switch self {
        case .calendar: CalendarView()
        case .common: CommonMedicationsView()
        case .concentration: ConcentrationView()
        case .drugs: DrugLibraryView()
        case .records: CaseRecordsView()
        case .profile: ProfileView()
        }
    }
}

private struct SingleDayMedicationRequest: Identifiable {
    let id = UUID()
    let date: Date
}

private struct MakeupCheckInRequest: Identifiable {
    let id = UUID()
    let schedule: LocalSchedule
    let date: Date
}

private struct CancelCheckInRequest: Identifiable {
    let id: UUID
    let scheduleName: String
    let date: Date
    let actualTime: Date
    let extraCountSameDay: Int
}

struct CalendarView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalSchedule.reminderTime) private var localSchedules: [LocalSchedule]
    @Query private var localLogs: [LocalIntakeLog]
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var localTraceRecords: [LocalTraceRecord]
    @State private var selectedDate = Calendar.current.startOfDay(for: .now)
    @State private var showingAdd = false
    @State private var showingScanner = false
    @State private var scannerInitialMode: DrugTraceScanSheet.EntryMode = .scan
    @State private var editingSchedule: LocalSchedule?
    @State private var singleDayRequest: SingleDayMedicationRequest?
    @State private var deleteSingleDayTarget: LocalSchedule?
    @State private var permissionWarning: String?
    @State private var isLoading = true
    @State private var error: String?
    @State private var makeupRequest: MakeupCheckInRequest?
    @State private var makeupTime: Date = .now
    @State private var cancelRequest: CancelCheckInRequest?
    @State private var showingBatchTakeConfirm = false
    @State private var previewPDFDrug: LocalDrug?

    private var todaysSchedules: [LocalSchedule] {
        let weekday = Calendar.current.component(.weekday, from: selectedDate)
        let normalized = weekday == 1 ? 7 : weekday - 1
        let selected = ISO8601DateFormatter.concenterDate.string(from: selectedDate)
        return localSchedules.filter {
            $0.deletedAt == nil && !$0.isArchived && ($0.weekdaySet.isEmpty || $0.weekdaySet.contains(normalized)) &&
            ($0.startDate == nil || $0.startDate! <= selected) && ($0.endDate == nil || $0.endDate! >= selected)
        }
    }

    private var isToday: Bool { Calendar.current.isDateInToday(selectedDate) }
    private var isPastDay: Bool {
        Calendar.current.startOfDay(for: selectedDate) < Calendar.current.startOfDay(for: .now)
    }

    private func activeLogs(for scheduleID: Int, on date: Date) -> [LocalIntakeLog] {
        localLogs.filter {
            $0.isTaken &&
            $0.scheduleID == scheduleID &&
            Calendar.current.isDate($0.date, inSameDayAs: date)
        }
    }

    private func activeLog(for schedule: LocalSchedule) -> (latest: LocalIntakeLog, count: Int)? {
        let matches = activeLogs(for: schedule.id, on: selectedDate).sorted { $0.date > $1.date }
        guard let latest = matches.first else { return nil }
        return (latest, matches.count)
    }

    private var drugsByID: [Int: LocalDrug] {
        Dictionary(localDrugs.filter { $0.deletedAt == nil }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var lowStockDrugs: [LocalDrug] {
        let scheduledIDs = Set(localSchedules.filter { $0.deletedAt == nil && !$0.isArchived }.compactMap(\.drugID))
        return localDrugs.filter { $0.deletedAt == nil && $0.isLowStock && (scheduledIDs.isEmpty || scheduledIDs.contains($0.id)) }
    }

    private var expiringTraceAlerts: [LocalTraceRecord] {
        let activeByID = drugsByID
        return localTraceRecords.filter { record in
            guard record.deletedAt == nil, (record.isExpired || record.isExpiringSoon) else { return false }
            if let drugID = record.drugID {
                guard let drug = activeByID[drugID] else { return false }
                if let stock = drug.remainingStock, stock <= 0 { return false }
            }
            return true
        }
    }

    var body: some View {
        List {
            Section {
                DatePicker("日期", selection: $selectedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .onChange(of: selectedDate) { _, _ in Task { await loadLogs() } }
            }
            if !lowStockDrugs.isEmpty {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("余药预警")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                            Spacer()
                            NavigationLink {
                                StockManagementView()
                            } label: {
                                Label("库存与效期", systemImage: "shippingbox.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.orange)
                            }
                            .fixedSize()
                        }
                        ForEach(lowStockDrugs, id: \.id) { drug in
                            let unit = DrugBarcodeHelper.defaultUnit(for: drug)
                            HStack(spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.orange)
                                    .frame(width: 28, height: 28)
                                    .background(.orange.opacity(0.14), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("余药不足 · \(drug.displayName)")
                                        .font(.subheadline.weight(.semibold))
                                    Text("当前剩余 \(DrugBarcodeHelper.formatQuantity(drug.remainingStock ?? 0)) \(unit)，请及时复诊或扫码补货")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .concenterGlassCard(tint: .orange)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }
            if !expiringTraceAlerts.isEmpty {
                let hasExpired = expiringTraceAlerts.contains(where: \.isExpired)
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(hasExpired ? "药品已过期提醒" : "药品临期提醒（30天内）")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(hasExpired ? .red : .orange)
                            Spacer()
                            NavigationLink {
                                StockManagementView(initialSegment: .alerts)
                            } label: {
                                Label("查看全部", systemImage: "clock.badge.exclamationmark")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(hasExpired ? .red : .orange)
                            }
                            .fixedSize()
                        }
                        ForEach(expiringTraceAlerts.prefix(3), id: \.traceCode) { record in
                            let days = DrugBarcodeHelper.daysUntilExpiry(expireDate: record.expireDate)
                            HStack(spacing: 10) {
                                Image(systemName: record.isExpired ? "exclamationmark.octagon.fill" : "clock.badge.exclamationmark")
                                    .foregroundStyle(record.isExpired ? .red : .orange)
                                    .frame(width: 28, height: 28)
                                    .background((record.isExpired ? Color.red : Color.orange).opacity(0.14), in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(record.drugName)
                                        .font(.subheadline.weight(.semibold))
                                    if let days {
                                        Text(days < 0 ? "已过期 \(abs(days)) 天（有效期至 \(record.expireDate ?? "")），请勿服用" : (days == 0 ? "今日到期（\(record.expireDate ?? "")）" : "剩余 \(days) 天到期（有效期至 \(record.expireDate ?? "")）"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .concenterGlassCard(tint: hasExpired ? .red : .orange)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }
            if !todaysSchedules.isEmpty {
                let untakenToday = todaysSchedules.filter { activeLog(for: $0) == nil }
                let takenCount = todaysSchedules.count - untakenToday.count
                let allDone = takenCount == todaysSchedules.count
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("已服 \(takenCount) / \(todaysSchedules.count)", systemImage: allDone ? "checkmark.seal.fill" : "pills.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(allDone ? .green : .teal)
                            Spacer()
                            if isToday && untakenToday.count >= 2 {
                                Button {
                                    showingBatchTakeConfirm = true
                                } label: {
                                    Label("一键全服(\(untakenToday.count))", systemImage: "checkmark.circle.badge.checkmark")
                                        .font(.caption.weight(.semibold))
                                }
                                .concenterPrimaryButton()
                                .controlSize(.mini)
                            }
                            NavigationLink {
                                AdherenceHistoryView()
                            } label: {
                                Label("依从性", systemImage: "chart.bar.fill")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.teal)
                            }
                            .fixedSize()
                        }
                        ProgressView(value: Double(takenCount), total: Double(max(1, todaysSchedules.count)))
                            .tint(allDone ? .green : .teal)
                    }
                    .padding(14)
                    .concenterGlassCard(tint: allDone ? .green : .teal)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                }
            }
            Section {
                if isLoading { ProgressView().frame(maxWidth: .infinity) }
                else if todaysSchedules.isEmpty { ContentUnavailableView("今天没有提醒", systemImage: "checkmark.circle") }
                ForEach(todaysSchedules) { item in
                    let active = activeLog(for: item)
                    let linkedDrug = item.drugID.flatMap { drugsByID[$0] }
                    let hasPDF = InstructionPDFStore.resolveURL(linkedDrug?.instructionPDFURL) != nil
                    HStack(spacing: 12) {
                        Button {
                            editingSchedule = item
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: DosageFormIcon.symbol(item.icon))
                                    .foregroundStyle(.teal)
                                    .frame(width: 34, height: 34)
                                    .background(.teal.opacity(0.1), in: Circle())
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(item.drugName).fontWeight(.semibold).foregroundStyle(.primary)
                                        if item.isSingleDay {
                                            Text("仅当日").concenterTag(color: .teal)
                                        }
                                        if linkedDrug?.isLowStock == true {
                                            Text("余药不足").concenterTag(color: .orange)
                                        }
                                        if hasPDF {
                                            Image(systemName: "doc.richtext")
                                                .font(.caption2)
                                                .foregroundStyle(.teal)
                                        }
                                    }
                                    Text("\(item.reminderTime) · \(item.dosage)\(item.specification.isEmpty ? "" : " · \(item.specification)")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let active {
                                        let extraSuffix = active.count > 1 ? "（共 \(active.count) 次）" : ""
                                        Label("已服 · \(active.latest.date.formatted(date: .omitted, time: .shortened))\(extraSuffix)", systemImage: "checkmark.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        if let active {
                            Button("取消打卡") { beginCancel(schedule: item, active: active) }
                                .concenterSecondaryButton()
                                .controlSize(.small)
                        } else if isToday {
                            Button("打卡") {
                                let targetDate = selectedDate
                                Task { await take(item, on: targetDate, at: .now) }
                            }
                                .concenterPrimaryButton()
                                .controlSize(.small)
                        } else if isPastDay {
                            Button("补打卡") { beginMakeup(for: item) }
                                .concenterSecondaryButton()
                                .controlSize(.small)
                        } else {
                            Button("打卡") { }
                                .concenterSecondaryButton()
                                .controlSize(.small)
                                .disabled(true)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        Button("编辑", systemImage: "pencil") {
                            editingSchedule = item
                        }
                        .tint(.blue)
                    }
                    .swipeActions(edge: .trailing) {
                        if let active {
                            Button("取消打卡", role: .destructive) { beginCancel(schedule: item, active: active) }
                        } else if isToday || isPastDay {
                            Button("补打卡") { beginMakeup(for: item) }.tint(.teal)
                        }
                        if item.isSingleDay {
                            Button("删除当日用药", role: .destructive) { deleteSingleDayTarget = item }
                        }
                    }
                    .contextMenu {
                        Button("编辑提醒", systemImage: "pencil") {
                            editingSchedule = item
                        }
                        if let linkedDrug, InstructionPDFStore.resolveURL(linkedDrug.instructionPDFURL) != nil {
                            Button("查看说明书 PDF", systemImage: "doc.richtext") {
                                previewPDFDrug = linkedDrug
                            }
                        }
                        #if os(iOS)
                        if isToday && active == nil && MedicationLiveActivityManager.isEnabled {
                            Button("在灵动岛显示今日提醒", systemImage: "platter.filled.top.iphone") {
                                Task { await MedicationLiveActivityManager.pinTodaySummary(context: modelContext) }
                            }
                        }
                        #endif
                        if let active {
                            Button("取消打卡", systemImage: "arrow.uturn.backward.circle", role: .destructive) {
                                beginCancel(schedule: item, active: active)
                            }
                        } else if isToday || isPastDay {
                            Button("按指定时间补打卡", systemImage: "clock.badge.checkmark") {
                                beginMakeup(for: item)
                            }
                        }
                        if item.isSingleDay {
                            Button("删除当日用药", systemImage: "trash", role: .destructive) {
                                deleteSingleDayTarget = item
                            }
                        }
                    }
                }
            } header: {
                Text("\(selectedDate.formatted(date: .complete, time: .omitted)) · 提醒")
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
        }
        .nativeGroupedListStyle()
        .navigationTitle(selectedDate.formatted(.dateTime.month(.wide)))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if !isToday {
                    Button("今天") {
                        selectedDate = Calendar.current.startOfDay(for: .now)
                    }
                }
                Button {
                    scannerInitialMode = .scan
                    showingScanner = true
                } label: {
                    Label("扫码入库", systemImage: "barcode.viewfinder")
                }
                .help("扫描商品条码快速入库")
                Menu {
                    Button("添加长期提醒", systemImage: "bell.badge.plus") {
                        showingAdd = true
                    }
                    Button("添加当日临时用药", systemImage: "calendar.badge.plus") {
                        singleDayRequest = SingleDayMedicationRequest(date: selectedDate)
                    }
                    Divider()
                    Button("扫商品条码入库", systemImage: "barcode.viewfinder") {
                        scannerInitialMode = .scan
                        showingScanner = true
                    }
                    Button("散片 / 手动入库", systemImage: "pills.fill") {
                        scannerInitialMode = .looseManual
                        showingScanner = true
                    }
                    #if os(iOS)
                    if isToday && MedicationLiveActivityManager.isEnabled && !todaysSchedules.isEmpty {
                        Divider()
                        Button("在灵动岛显示今日提醒", systemImage: "platter.filled.top.iphone") {
                            Task { await MedicationLiveActivityManager.pinTodaySummary(context: modelContext) }
                        }
                    }
                    #endif
                } label: {
                    Label("添加", systemImage: "plus")
                }
                .help("添加提醒或当日用药")
            }
        }
        .sheet(isPresented: $showingScanner) {
            DrugTraceScanSheet(initialMode: scannerInitialMode)
        }
        .sheet(isPresented: $showingAdd) {
            ScheduleEditorView { warning in
                if let warning { permissionWarning = warning }
                Task { await load() }
            }
        }
        .sheet(item: $editingSchedule) { schedule in
            ScheduleEditorView(existingSchedule: schedule) { warning in
                if let warning { permissionWarning = warning }
                Task { await load() }
            }
        }
        .sheet(item: $singleDayRequest) { request in
            SingleDayMedicationSheet(date: request.date) { warning in
                if let warning { permissionWarning = warning }
                Task { await load() }
            }
        }
        .confirmationDialog(
            "删除这条当日用药？",
            isPresented: Binding(get: { deleteSingleDayTarget != nil }, set: { if !$0 { deleteSingleDayTarget = nil } }),
            titleVisibility: .visible
        ) {
            if let schedule = deleteSingleDayTarget {
                Button("删除当日用药", role: .destructive) {
                    deleteSingleDayTarget = nil
                    Task { await deleteSingleDaySchedule(schedule) }
                }
            }
        } message: {
            if let schedule = deleteSingleDayTarget {
                Text("将删除“\(schedule.drugName)”的当日用药计划；已记录的服药打卡会保留。")
            }
        }
        .alert("通知权限未开启", isPresented: Binding(get: { permissionWarning != nil }, set: { if !$0 { permissionWarning = nil } })) {
            Button("好", role: .cancel) { permissionWarning = nil }
        } message: {
            Text(permissionWarning ?? "")
        }
        .sheet(item: $makeupRequest) { request in
            MakeupCheckInSheet(
                schedule: request.schedule,
                date: request.date,
                time: $makeupTime,
                allowedRange: makeupAllowedRange(for: request.date)
            ) { chosenTime in
                let schedule = request.schedule
                let targetDate = request.date
                Task { await take(schedule, on: targetDate, at: chosenTime) }
            }
        }
        .confirmationDialog(
            "取消这次打卡？",
            isPresented: Binding(get: { cancelRequest != nil }, set: { if !$0 { cancelRequest = nil } }),
            titleVisibility: .visible
        ) {
            if let request = cancelRequest {
                Button("取消打卡", role: .destructive) {
                    cancelRequest = nil
                    Task { await cancelCheckIn(request) }
                }
            }
        } message: {
            if let request = cancelRequest {
                let extraNote = request.extraCountSameDay > 0 ? "（当天另有 \(request.extraCountSameDay) 条记录会保留）" : ""
                Text("将取消“\(request.scheduleName)”在 \(request.date.formatted(date: .abbreviated, time: .omitted)) \(request.actualTime.formatted(date: .omitted, time: .shortened)) 的本次服药记录\(extraNote)，并同步更新浓度曲线。")
            }
        }
        .confirmationDialog(
            "一键完成今日剩余服药打卡？",
            isPresented: $showingBatchTakeConfirm,
            titleVisibility: .visible
        ) {
            let remaining = todaysSchedules.filter { activeLog(for: $0) == nil }
            Button("确认全部打卡（\(remaining.count) 项）") {
                let targetDate = selectedDate
                let items = remaining
                Task {
                    for item in items {
                        await take(item, on: targetDate, at: .now)
                    }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("将把今日尚未打卡的提醒按当前时间标记为已服，并自动扣减对应余药库存。")
        }
        .sheet(item: $previewPDFDrug) { drug in
            if let pdfURL = InstructionPDFStore.resolveURL(drug.instructionPDFURL) {
                InstructionPDFViewer(title: "\(drug.displayName) 说明书", fileURL: pdfURL)
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        isLoading = true
        await loadLogs()
        do {
            try await ReminderService.refresh(context: modelContext)
            await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
            error = nil
        } catch { self.error = error.localizedDescription }
        isLoading = false
    }

    private func loadLogs() async {
        guard modelContext.hasChanges else { return }
        do { try modelContext.save() }
        catch { self.error = error.localizedDescription }
    }

    private func beginMakeup(for schedule: LocalSchedule) {
        let capturedDate = selectedDate
        makeupTime = defaultMakeupTime(for: schedule, on: capturedDate)
        makeupRequest = MakeupCheckInRequest(schedule: schedule, date: capturedDate)
    }

    private func beginCancel(schedule: LocalSchedule, active: (latest: LocalIntakeLog, count: Int)) {
        cancelRequest = CancelCheckInRequest(
            id: active.latest.id,
            scheduleName: schedule.drugName,
            date: selectedDate,
            actualTime: active.latest.date,
            extraCountSameDay: max(0, active.count - 1)
        )
    }

    private func defaultMakeupTime(for schedule: LocalSchedule, on date: Date) -> Date {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let parts = schedule.reminderTime.split(separator: ":").compactMap { Int($0) }
        let candidate: Date
        if parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]),
           let scheduled = calendar.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: dayStart) {
            candidate = scheduled
        } else {
            candidate = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: dayStart) ?? dayStart
        }
        return min(candidate, Date.now)
    }

    private func makeupAllowedRange(for date: Date) -> ClosedRange<Date> {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        if calendar.isDateInToday(date) {
            return start...max(start, Date.now)
        }
        let end = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: start) ?? start.addingTimeInterval(86_399)
        return start...end
    }

    private func take(_ schedule: LocalSchedule, on targetDate: Date, at timestamp: Date) async {
        let calendar = Calendar.current
        guard schedule.deletedAt == nil,
              calendar.startOfDay(for: targetDate) <= calendar.startOfDay(for: .now) else { return }
        guard activeLogs(for: schedule.id, on: targetDate).isEmpty else { return }
        let components = calendar.dateComponents([.hour, .minute, .second], from: timestamp)
        let dayStart = calendar.startOfDay(for: targetDate)
        let normalizedTimestamp = calendar.date(
            bySettingHour: components.hour ?? 0,
            minute: components.minute ?? 0,
            second: components.second ?? 0,
            of: dayStart
        ) ?? dayStart
        guard normalizedTimestamp <= Date.now.addingTimeInterval(60) else {
            error = "不能为未来时间打卡"
            return
        }
        let actualDate = min(normalizedTimestamp, Date.now)
        do {
            let log = LocalIntakeLog(scheduleID: schedule.id, actualTime: ISO8601DateFormatter().string(from: actualDate))
            log.capture(schedule)
            log.stockDeducted = StockTracker.deductStock(forDrugID: schedule.drugID, dosage: schedule.dosage, context: modelContext)
            modelContext.insert(log)
            try modelContext.save()
            error = nil
            await loadLogs()
            if calendar.isDateInToday(targetDate) {
                await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
            }
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }

    private func cancelCheckIn(_ request: CancelCheckInRequest) async {
        let targetID = request.id
        do {
            let descriptor = FetchDescriptor<LocalIntakeLog>(predicate: #Predicate { $0.id == targetID })
            guard let target = try modelContext.fetch(descriptor).first, target.isTaken else { return }
            target.status = LocalIntakeLog.statusCancelled
            target.updatedAt = .now
            let fallbackSchedule = localSchedules.first(where: { $0.id == target.scheduleID })
            StockTracker.restoreStock(
                forDrugID: target.drugID ?? fallbackSchedule?.drugID,
                recordedDeduction: target.stockDeducted,
                fallbackDosage: target.dosage ?? fallbackSchedule?.dosage,
                context: modelContext
            )
            target.stockDeducted = 0
            try modelContext.save()
            error = nil
            await loadLogs()
            await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }

    private func deleteSingleDaySchedule(_ schedule: LocalSchedule) async {
        do {
            let logs = try modelContext.fetch(FetchDescriptor<LocalIntakeLog>())
            for log in logs where log.scheduleID == schedule.id { log.capture(schedule, inferred: true) }
            let deletedAt = Date.now
            schedule.deletedAt = deletedAt
            schedule.updatedAt = deletedAt
            try modelContext.save()
            try await ReminderService.refresh(context: modelContext)
            await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
            error = nil
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

private struct SingleDayMedicationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(DrugInteractionCoordinator.self) private var interactionCoordinator
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]

    let date: Date
    let onSave: (String?) -> Void

    @State private var search = ""
    @State private var selectedDrug: Drug?
    @State private var customName = ""
    @State private var customDosageForm = ""
    @State private var specification = ""
    @State private var dosage = ""
    @State private var time: Date
    @State private var logImmediately: Bool
    @State private var notifications: Bool
    @State private var isSaving = false
    @State private var error: String?

    private var isPastDay: Bool {
        Calendar.current.startOfDay(for: date) < Calendar.current.startOfDay(for: .now)
    }
    private var isFutureDay: Bool {
        Calendar.current.startOfDay(for: date) > Calendar.current.startOfDay(for: .now)
    }

    init(date: Date, onSave: @escaping (String?) -> Void) {
        self.date = date
        self.onSave = onSave
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let target = calendar.startOfDay(for: date)
        let defaultTime: Date
        if calendar.isDateInToday(date) {
            defaultTime = .now
        } else {
            defaultTime = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: target) ?? target
        }
        _time = State(initialValue: defaultTime)
        _logImmediately = State(initialValue: target < today)
        _notifications = State(initialValue: target >= today)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("当日用药（仅当日有效）") {
                    LabeledContent("生效日期", value: date.formatted(date: .complete, time: .omitted))
                    TextField("搜索药品库", text: $search)
                    if let selectedDrug {
                        HStack {
                            Image(systemName: DosageFormIcon.symbol(selectedDrug.dosageForm)).foregroundStyle(.teal)
                            VStack(alignment: .leading) {
                                Text(selectedDrug.displayName)
                                Text([selectedDrug.dosageForm, selectedDrug.specification].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("更换") { self.selectedDrug = nil; search = "" }
                        }
                    } else {
                        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !quickPickDrugs.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("从药品库快速点选")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(quickPickDrugs) { drug in
                                            Button {
                                                selectedDrug = drug
                                                customName = drug.name
                                                specification = drug.specification ?? ""
                                                if dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                    dosage = "1 \(inferredDoseUnit(for: drug))"
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                                                        .font(.caption2)
                                                    Text(drug.displayName)
                                                        .font(.caption.weight(.medium))
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Color.teal.opacity(0.12), in: Capsule())
                                                .foregroundStyle(.teal)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        ForEach(matchingDrugs) { drug in
                            Button {
                                selectedDrug = drug
                                customName = drug.name
                                specification = drug.specification ?? ""
                                if dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    dosage = "1 \(inferredDoseUnit(for: drug))"
                                }
                                search = ""
                            } label: {
                                HStack {
                                    Image(systemName: DosageFormIcon.symbol(drug.dosageForm)).foregroundStyle(.teal)
                                    VStack(alignment: .leading) {
                                        Text(drug.displayName)
                                        Text([drug.dosageForm, drug.specification].compactMap { $0 }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "plus.circle")
                                }
                            }.foregroundStyle(.primary)
                        }
                        if matchingDrugs.isEmpty && !search.isEmpty {
                            Text("未找到药品；可直接填写自定义药名。").font(.caption).foregroundStyle(.secondary)
                        }
                        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || matchingDrugs.isEmpty {
                            TextField("自定义药品名称", text: $customName)
                        }
                    }
                    TextField("规格（选填）", text: $specification)
                    if selectedDrug == nil {
                        TextField("剂型（片剂、喷剂等，选填）", text: $customDosageForm)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("本次剂量（如 1 片、200 mg）", text: $dosage)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(dosagePresets, id: \.self) { preset in
                                    let active = (dosage.trimmingCharacters(in: .whitespacesAndNewlines) == preset)
                                    Button(preset) { dosage = preset }
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                        .foregroundStyle(active ? .white : .primary)
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                Section("时间与提醒") {
                    DatePicker("服药时间", selection: $time, displayedComponents: .hourAndMinute)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Self.timePresets, id: \.label) { preset in
                                Button(preset.label) {
                                    if let updated = Calendar.current.date(bySettingHour: preset.hour, minute: preset.minute, second: 0, of: time) {
                                        time = updated
                                    }
                                }
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.teal.opacity(0.12), in: Capsule())
                                .foregroundStyle(.teal)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    if !isFutureDay {
                        Toggle("保存并立即打卡", isOn: $logImmediately)
                    }
                    if !isPastDay && !logImmediately {
                        Toggle("设置本机通知", isOn: $notifications)
                    }
                }
                Section {
                    Text("仅在 \(date.formatted(date: .abbreviated, time: .omitted)) 当天显示，不会重复到其他日期，也不会加入“常用药”列表。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .concenterDismissableKeyboard()
            .navigationTitle("添加当日用药")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { Task { await save() } }
                        .disabled(isSaving || (selectedDrug == nil && customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(minWidth: 340, minHeight: 460)
    }

    private static let timePresets: [(label: String, hour: Int, minute: Int)] = [
        ("早 08:00", 8, 0), ("午 12:30", 12, 30), ("晚 18:30", 18, 30), ("睡前 22:00", 22, 0)
    ]

    private var quickPickDrugs: [Drug] {
        Array(localDrugs.filter { $0.deletedAt == nil }.prefix(10).map(Drug.init(local:)))
    }

    private func inferredDoseUnit(for drug: Drug?) -> String {
        if let u = drug?.stockUnit?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return u }
        if let parsed = DrugBarcodeHelper.parsePackSpec(nil, specification: drug?.specification ?? specification, dosageForm: drug?.dosageForm ?? customDosageForm).unit {
            return parsed
        }
        return "片"
    }

    private var dosagePresets: [String] {
        let unit = inferredDoseUnit(for: selectedDrug)
        if unit == "ml" { return ["5 ml", "10 ml", "15 ml", "20 ml"] }
        if unit == "片" { return ["0.5 片", "1 片", "1.5 片", "2 片", "3 片"] }
        return ["1 \(unit)", "2 \(unit)", "3 \(unit)"]
    }

    private var matchingDrugs: [Drug] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Array(localDrugs.filter {
            $0.deletedAt == nil && (
                $0.displayName.localizedCaseInsensitiveContains(query) ||
                ($0.companyCN?.localizedCaseInsensitiveContains(query) ?? false) ||
                ($0.specification?.localizedCaseInsensitiveContains(query) ?? false)
            )
        }.prefix(12).map(Drug.init(local:)))
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        let components = calendar.dateComponents([.hour, .minute], from: time)
        let hour = components.hour ?? 9
        let minute = components.minute ?? 0
        let chosenTimestamp = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: dayStart) ?? dayStart
        if logImmediately && chosenTimestamp > Date.now.addingTimeInterval(60) {
            error = "立即打卡的时间不能晚于当前时间"
            return
        }

        let shouldNotify = !isPastDay && !logImmediately && notifications
        var permissionWarning: String? = nil
        if shouldNotify {
            let granted = await ReminderService.requestPermission()
            if !granted {
                permissionWarning = "当日用药已保存，但系统通知权限未开启；可在系统设置中允许 Concenter 发送通知。"
            }
        }

        let dayString = ISO8601DateFormatter.concenterDate.string(from: dayStart)
        let weekday = (calendar.component(.weekday, from: dayStart) + 5) % 7 + 1
        let timeString = String(format: "%02d:%02d", hour, minute)
        let drugName = selectedDrug?.name ?? customName.trimmingCharacters(in: .whitespacesAndNewlines)
        let form = selectedDrug?.dosageForm ?? customDosageForm

        let schedule = LocalSchedule(
            drugID: selectedDrug?.id,
            drugName: drugName,
            specification: specification.trimmingCharacters(in: .whitespacesAndNewlines),
            dosage: dosage.trimmingCharacters(in: .whitespacesAndNewlines),
            reminderTime: timeString,
            weekdays: String(weekday),
            icon: DosageFormIcon.symbol(form),
            notificationEnabled: shouldNotify,
            startDate: dayString,
            endDate: dayString
        )
        do {
            modelContext.insert(schedule)
            if logImmediately && !isFutureDay {
                let actualDate = min(chosenTimestamp, Date.now)
                let log = LocalIntakeLog(scheduleID: schedule.id, actualTime: ISO8601DateFormatter().string(from: actualDate))
                log.capture(schedule)
                log.stockDeducted = StockTracker.deductStock(forDrugID: schedule.drugID, dosage: schedule.dosage, context: modelContext)
                modelContext.insert(log)
            }
            try modelContext.save()
            await ReminderService.schedule(schedule, context: modelContext)
            let coordinator = interactionCoordinator
            let context = modelContext
            Task { await coordinator.autoCheck(schedule: schedule, context: context) }
            onSave(permissionWarning)
            dismiss()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

private struct MakeupCheckInSheet: View {
    @Environment(\.dismiss) private var dismiss
    let schedule: LocalSchedule
    let date: Date
    @Binding var time: Date
    let allowedRange: ClosedRange<Date>
    let onConfirm: (Date) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section("补打卡信息") {
                    LabeledContent("药品", value: schedule.drugName)
                    LabeledContent("剂量", value: schedule.dosage)
                    LabeledContent("日期", value: date.formatted(date: .complete, time: .omitted))
                    DatePicker("实际服药时间", selection: $time, in: allowedRange, displayedComponents: .hourAndMinute)
                }
                Section {
                    Text("将按所选日期和实际服药时间补记打卡，并纳入浓度曲线与 WebDAV 同步。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("补打卡")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("确认补打卡") {
                        onConfirm(time)
                        dismiss()
                    }
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium])
        #else
        .frame(minWidth: 320, minHeight: 280)
        #endif
    }
}

struct ScheduleEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(DrugInteractionCoordinator.self) private var interactionCoordinator
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    var existingSchedule: LocalSchedule? = nil
    var onSave: (String?) -> Void
    @State private var search = ""
    @State private var selectedDrug: Drug?
    @State private var customName = ""
    @State private var customDosageForm = ""
    @State private var specification = ""
    @State private var dosage = ""
    @State private var time = Date.now
    @State private var selectedDays = Set(1...7)
    @State private var notifications = true
    @State private var startDate = Date.now
    @State private var endDateEnabled = false
    @State private var endDate = Calendar.current.date(byAdding: .day, value: 30, to: .now) ?? .now
    @State private var didLoadExisting = false
    @State private var isSaving = false
    @State private var error: String?

    private let dayLabels = ["一", "二", "三", "四", "五", "六", "日"]
    private var isEditing: Bool { existingSchedule != nil }

    init(existingSchedule: LocalSchedule? = nil, onSave: @escaping (String?) -> Void) {
        self.existingSchedule = existingSchedule
        self.onSave = onSave
        if let schedule = existingSchedule {
            _customName = State(initialValue: schedule.drugName)
            _specification = State(initialValue: schedule.specification)
            _dosage = State(initialValue: schedule.dosage)
            _notifications = State(initialValue: schedule.notificationEnabled)
            let days = schedule.weekdaySet
            _selectedDays = State(initialValue: days.isEmpty ? Set(1...7) : days)
            let parts = schedule.reminderTime.split(separator: ":").compactMap { Int($0) }
            if parts.count == 2,
               let parsedTime = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: .now) {
                _time = State(initialValue: parsedTime)
            }
            if let startStr = schedule.startDate, let parsedStart = LocalSchedule.localDate(startStr) {
                _startDate = State(initialValue: parsedStart)
            }
            if let endStr = schedule.endDate, let parsedEnd = LocalSchedule.localDate(endStr) {
                _endDateEnabled = State(initialValue: true)
                _endDate = State(initialValue: parsedEnd)
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("药品") {
                    TextField("搜索药品库", text: $search)
                    if let selectedDrug {
                        HStack {
                            Image(systemName: DosageFormIcon.symbol(selectedDrug.dosageForm)).foregroundStyle(.teal)
                            VStack(alignment: .leading) { Text(selectedDrug.displayName); Text([selectedDrug.dosageForm, selectedDrug.specification].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                            Spacer(); Button("更换") { self.selectedDrug = nil; search = "" }
                        }
                    } else {
                        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !quickPickDrugs.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("从药品库快速点选")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 8) {
                                        ForEach(quickPickDrugs) { drug in
                                            Button {
                                                selectedDrug = drug
                                                customName = drug.name
                                                specification = drug.specification ?? ""
                                                if dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                                    dosage = "1 \(inferredDoseUnit(for: drug))"
                                                }
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                                                        .font(.caption2)
                                                    Text(drug.displayName)
                                                        .font(.caption.weight(.medium))
                                                }
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 6)
                                                .background(Color.teal.opacity(0.12), in: Capsule())
                                                .foregroundStyle(.teal)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                        }
                        ForEach(matchingDrugs) { drug in
                            Button {
                                selectedDrug = drug
                                customName = drug.name
                                specification = drug.specification ?? ""
                                if dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                    dosage = "1 \(inferredDoseUnit(for: drug))"
                                }
                                search = ""
                            } label: {
                                HStack { Image(systemName: DosageFormIcon.symbol(drug.dosageForm)).foregroundStyle(.teal); VStack(alignment: .leading) { Text(drug.displayName); Text([drug.dosageForm, drug.specification].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }; Spacer(); Image(systemName: "plus.circle") }
                            }.foregroundStyle(.primary)
                        }
                        if matchingDrugs.isEmpty && !search.isEmpty { Text("未找到药品；可填写自定义药名，或继续输入搜索。").font(.caption).foregroundStyle(.secondary) }
                        if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || matchingDrugs.isEmpty {
                            TextField("自定义药品名称", text: $customName)
                        }
                    }
                    TextField("规格", text: $specification)
                    if selectedDrug == nil {
                        TextField("剂型（片剂、喷剂等）", text: $customDosageForm)
                        Label(customDosageForm.isEmpty ? "其他剂型" : customDosageForm,
                              systemImage: DosageFormIcon.symbol(customDosageForm)).foregroundStyle(.teal)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("每次剂量（如 1 片、10 mg）", text: $dosage)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(dosagePresets, id: \.self) { preset in
                                    let active = (dosage.trimmingCharacters(in: .whitespacesAndNewlines) == preset)
                                    Button(preset) { dosage = preset }
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                        .foregroundStyle(active ? .white : .primary)
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
                Section("计划") {
                    DatePicker("开始日期", selection: $startDate, displayedComponents: .date)
                    DatePicker("提醒时间", selection: $time, displayedComponents: .hourAndMinute)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Self.timePresets, id: \.label) { preset in
                                Button(preset.label) {
                                    if let updated = Calendar.current.date(bySettingHour: preset.hour, minute: preset.minute, second: 0, of: time) {
                                        time = updated
                                    }
                                }
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.teal.opacity(0.12), in: Capsule())
                                .foregroundStyle(.teal)
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("重复周期")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            weekdayPresetButton("每天", days: Set(1...7))
                            weekdayPresetButton("工作日", days: Set(1...5))
                            weekdayPresetButton("周末", days: Set([6, 7]))
                        }
                        HStack {
                            let fullDayNames = ["星期一", "星期二", "星期三", "星期四", "星期五", "星期六", "星期日"]
                            ForEach(1...7, id: \.self) { day in
                                let isSelected = selectedDays.contains(day)
                                Button(dayLabels[day - 1]) { if isSelected { selectedDays.remove(day) } else { selectedDays.insert(day) } }
                                    .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                                    .background(isSelected ? Color.teal : Color.secondary.opacity(0.12), in: Circle())
                                    .foregroundStyle(isSelected ? .white : .primary)
                                    .accessibilityLabel(fullDayNames[day - 1])
                                    .accessibilityValue(isSelected ? "已选" : "未选")
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }.buttonStyle(.plain)
                    }
                    Toggle("设置本机通知", isOn: $notifications)
                    Toggle("设置结束日期", isOn: $endDateEnabled)
                    if endDateEnabled { DatePicker("结束日期", selection: $endDate, in: startDate..., displayedComponents: .date) }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .concenterDismissableKeyboard()
            .navigationTitle(isEditing ? "编辑提醒" : "添加提醒")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await save() } }.disabled(isSaving || (selectedDrug == nil && customName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) || dosage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedDays.isEmpty) }
            }
            .onAppear {
                guard !didLoadExisting else { return }
                didLoadExisting = true
                if let drugID = existingSchedule?.drugID,
                   let matched = localDrugs.first(where: { $0.id == drugID && $0.deletedAt == nil }) {
                    selectedDrug = Drug(local: matched)
                }
            }
        }
        .frame(minWidth: 340, minHeight: 520)
    }

    private static let timePresets: [(label: String, hour: Int, minute: Int)] = [
        ("早 08:00", 8, 0), ("午 12:30", 12, 30), ("晚 18:30", 18, 30), ("睡前 22:00", 22, 0)
    ]

    private var quickPickDrugs: [Drug] {
        Array(localDrugs.filter { $0.deletedAt == nil }.prefix(10).map(Drug.init(local:)))
    }

    private func inferredDoseUnit(for drug: Drug?) -> String {
        if let u = drug?.stockUnit?.trimmingCharacters(in: .whitespacesAndNewlines), !u.isEmpty { return u }
        if let parsed = DrugBarcodeHelper.parsePackSpec(nil, specification: drug?.specification ?? specification, dosageForm: drug?.dosageForm ?? customDosageForm).unit {
            return parsed
        }
        return "片"
    }

    private var dosagePresets: [String] {
        let unit = inferredDoseUnit(for: selectedDrug)
        if unit == "ml" { return ["5 ml", "10 ml", "15 ml", "20 ml"] }
        if unit == "片" { return ["0.5 片", "1 片", "1.5 片", "2 片", "3 片"] }
        return ["1 \(unit)", "2 \(unit)", "3 \(unit)"]
    }

    private func weekdayPresetButton(_ title: String, days: Set<Int>) -> some View {
        let active = (selectedDays == days)
        return Button(title) { selectedDays = days }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
            .foregroundStyle(active ? .white : .primary)
            .buttonStyle(.plain)
    }

    private var matchingDrugs: [Drug] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        return Array(localDrugs.filter { $0.deletedAt == nil && ($0.displayName.localizedCaseInsensitiveContains(query) || ($0.companyCN?.localizedCaseInsensitiveContains(query) ?? false) || ($0.specification?.localizedCaseInsensitiveContains(query) ?? false)) }.prefix(12).map(Drug.init(local:)))
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            var permissionGranted = true
            if notifications { permissionGranted = await ReminderService.requestPermission() }
            let timeString = StockTracker.format24HourTime(time)
            let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedSpec = specification.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedDosage = dosage.trimmingCharacters(in: .whitespacesAndNewlines)
            let weekdaysString = selectedDays.sorted().map(String.init).joined(separator: ",")
            let startString = ISO8601DateFormatter.concenterDate.string(from: startDate)
            let endString = endDateEnabled ? ISO8601DateFormatter.concenterDate.string(from: max(startDate, endDate)) : nil

            let targetSchedule: LocalSchedule
            if let existing = existingSchedule {
                existing.drugID = selectedDrug?.id
                existing.drugName = selectedDrug?.name ?? trimmedName
                existing.specification = trimmedSpec
                existing.dosage = trimmedDosage
                existing.reminderTime = timeString
                existing.weekdays = weekdaysString
                if let form = selectedDrug?.dosageForm, !form.isEmpty {
                    existing.icon = DosageFormIcon.symbol(form)
                } else if !customDosageForm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    existing.icon = DosageFormIcon.symbol(customDosageForm)
                }
                existing.notificationEnabled = notifications
                existing.startDate = startString
                existing.endDate = endString
                existing.updatedAt = .now
                try modelContext.save()
                try await ReminderService.refresh(context: modelContext)
                await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
                targetSchedule = existing
            } else {
                let form = selectedDrug?.dosageForm ?? customDosageForm
                let schedule = LocalSchedule(
                    drugID: selectedDrug?.id,
                    drugName: selectedDrug?.name ?? trimmedName,
                    specification: trimmedSpec,
                    dosage: trimmedDosage,
                    reminderTime: timeString,
                    weekdays: weekdaysString,
                    icon: DosageFormIcon.symbol(form),
                    notificationEnabled: notifications,
                    startDate: startString,
                    endDate: endString
                )
                modelContext.insert(schedule)
                try modelContext.save()
                await ReminderService.schedule(schedule, context: modelContext)
                targetSchedule = schedule
            }

            let warning = (notifications && !permissionGranted) ? "提醒已保存，但系统通知权限未开启；可在系统设置中允许 Concenter 发送通知。" : nil
            if !isEditing {
                let coordinator = interactionCoordinator
                let context = modelContext
                Task { await coordinator.autoCheck(schedule: targetSchedule, context: context) }
            }
            onSave(warning)
            dismiss()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

struct CommonMedicationsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalSchedule.reminderTime) private var schedules: [LocalSchedule]
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var localTraces: [LocalTraceRecord]
    @State private var showingAdd = false
    @State private var editingSchedule: LocalSchedule?
    @State private var permissionWarning: String?
    @State private var error: String?
    @State private var selectedSchedule: LocalSchedule?

    private var active: [LocalSchedule] { schedules.filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSingleDay } }
    private var archived: [LocalSchedule] { schedules.filter { $0.deletedAt == nil && $0.isArchived && !$0.isSingleDay } }
    private var activeDrugCount: Int { localDrugs.filter { $0.deletedAt == nil }.count }
    private var activeTraceCount: Int { localTraces.filter { $0.deletedAt == nil }.count }
    private var lowStockCount: Int { localDrugs.filter { $0.deletedAt == nil && $0.isLowStock }.count }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    NavigationLink {
                        DrugLibraryView()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: "books.vertical.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(.teal.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text("药品库")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(activeDrugCount) 种药品")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .concenterGlassCard(tint: .teal)
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        StockManagementView()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: "shippingbox.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background((lowStockCount > 0 ? Color.orange : Color.indigo).gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text("库存效期")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text(lowStockCount > 0 ? "\(lowStockCount) 项预警" : "\(activeTraceCount) 条批次")
                                .font(.caption2)
                                .foregroundStyle(lowStockCount > 0 ? .orange : .secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .concenterGlassCard(tint: lowStockCount > 0 ? .orange : .indigo)
                    }
                    .buttonStyle(.plain)

                    NavigationLink {
                        AdherenceHistoryView()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.headline)
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(.green.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            Text("依从性")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("打卡统计")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .concenterGlassCard(tint: .green)
                    }
                    .buttonStyle(.plain)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                .listRowBackground(Color.clear)
            }
            Section("长期提醒") {
                if active.isEmpty { ContentUnavailableView("还没有常用药", systemImage: "pills", description: Text("点击右上角 + 添加长期用药提醒")) }
                ForEach(active) { schedule in scheduleRow(schedule) }
            }
            if !archived.isEmpty {
                Section("已归档") { ForEach(archived) { schedule in scheduleRow(schedule) } }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .nativeGroupedListStyle()
        .navigationTitle("用药")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showingAdd = true } label: { Label("添加提醒", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showingAdd) {
            ScheduleEditorView { warning in
                if let warning { permissionWarning = warning }
                Task { await load() }
            }
        }
        .sheet(item: $editingSchedule) { schedule in
            ScheduleEditorView(existingSchedule: schedule) { warning in
                if let warning { permissionWarning = warning }
                Task { await load() }
            }
        }
        .alert("通知权限未开启", isPresented: Binding(get: { permissionWarning != nil }, set: { if !$0 { permissionWarning = nil } })) {
            Button("好", role: .cancel) { permissionWarning = nil }
        } message: {
            Text(permissionWarning ?? "")
        }
        .navigationDestination(item: $selectedSchedule) { item in ScheduleActionsView(schedule: item) { Task { await load() } } }
        .task { await load() }
        .refreshable { await load() }
    }

    private func scheduleRow(_ schedule: LocalSchedule) -> some View {
        let linkedDrug = schedule.drugID.flatMap { id in localDrugs.first(where: { $0.id == id && $0.deletedAt == nil }) }
        return Button { selectedSchedule = schedule } label: {
            HStack {
                Image(systemName: DosageFormIcon.symbol(schedule.icon)).foregroundStyle(.teal).frame(width: 34)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(schedule.drugName).fontWeight(.medium)
                        if linkedDrug?.isLowStock == true {
                            Text("余药不足")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.orange.opacity(0.16), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text("\(schedule.dosage) · \(schedule.reminderTime)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !schedule.notificationEnabled {
                    Image(systemName: "bell.slash").font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
        }
        .foregroundStyle(.primary)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button("编辑", systemImage: "pencil") {
                editingSchedule = schedule
            }
            .tint(.blue)
        }
        .contextMenu {
            Button("编辑提醒", systemImage: "pencil") {
                editingSchedule = schedule
            }
        }
    }

    private func load() async { error = nil }
}

struct ScheduleActionsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Bindable var schedule: LocalSchedule
    var onChange: () -> Void
    @State private var showingEditor = false
    @State private var permissionWarning: String?
    @State private var showingDeleteConfirmation = false
    @State private var deletionError: String?

    var body: some View {
        List {
            Section("用药计划") {
                LabeledContent("药品", value: schedule.drugName)
                LabeledContent("剂量", value: schedule.dosage)
                LabeledContent("规格", value: schedule.specification.isEmpty ? "未填写" : schedule.specification)
                LabeledContent("提醒时间", value: schedule.reminderTime)
                LabeledContent("重复", value: weekdayDescription(schedule.weekdaySet))
                if let start = schedule.startDate, !start.isEmpty {
                    LabeledContent("开始日期", value: start)
                }
                LabeledContent("结束日期", value: (schedule.endDate?.isEmpty == false) ? (schedule.endDate ?? "") : "长期有效")
                LabeledContent("本机通知", value: schedule.notificationEnabled ? "已开启" : "已关闭")
            }
            Section("操作") {
                Button("编辑提醒", systemImage: "pencil") {
                    showingEditor = true
                }
                Button(schedule.isArchived ? "取消归档" : "归档提醒", systemImage: schedule.isArchived ? "tray.and.arrow.up" : "archivebox") {
                    let originalArchived = schedule.isArchived
                    let originalUpdatedAt = schedule.updatedAt
                    schedule.isArchived.toggle(); schedule.updatedAt = .now
                    do {
                        try modelContext.save()
                        Task {
                            do {
                                try await ReminderService.refresh(context: modelContext)
                                await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
                                onChange()
                            } catch { deletionError = error.localizedDescription }
                        }
                    } catch {
                        schedule.isArchived = originalArchived
                        schedule.updatedAt = originalUpdatedAt
                        modelContext.rollback()
                        deletionError = error.localizedDescription
                    }
                }
                Button("删除提醒", systemImage: "trash", role: .destructive) { showingDeleteConfirmation = true }
            }
            if let deletionError { Text(deletionError).foregroundStyle(.red) }
        }
        .nativeGroupedListStyle()
        .navigationTitle(schedule.drugName)
        .sheet(isPresented: $showingEditor) {
            ScheduleEditorView(existingSchedule: schedule) { warning in
                if let warning { permissionWarning = warning }
                onChange()
            }
        }
        .alert("通知权限未开启", isPresented: Binding(get: { permissionWarning != nil }, set: { if !$0 { permissionWarning = nil } })) {
            Button("好", role: .cancel) { permissionWarning = nil }
        } message: {
            Text(permissionWarning ?? "")
        }
        .confirmationDialog("删除此用药提醒？", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
            Button("删除提醒", role: .destructive) {
                do {
                    let logs = try modelContext.fetch(FetchDescriptor<LocalIntakeLog>())
                    for log in logs where log.scheduleID == schedule.id { log.capture(schedule, inferred: true) }
                    let deletedAt = Date.now
                    schedule.deletedAt = deletedAt
                    schedule.updatedAt = deletedAt
                    try modelContext.save()
                    onChange()
                    Task {
                        do {
                            try await ReminderService.refresh(context: modelContext)
                            await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
                            dismiss()
                        } catch { deletionError = error.localizedDescription }
                    }
                } catch {
                    modelContext.rollback()
                    deletionError = error.localizedDescription
                }
            }
        }
    }

    private func weekdayDescription(_ days: Set<Int>) -> String {
        if days.isEmpty || days == Set(1...7) { return "每天" }
        let labels = ["一", "二", "三", "四", "五", "六", "日"]
        return "每周" + days.sorted().map { labels[$0 - 1] }.joined(separator: "、")
    }
}

struct ConcentrationView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @Query private var intakeLogs: [LocalIntakeLog]
    @Query private var schedules: [LocalSchedule]
    @AppStorage("concentrationWindowHours") private var windowHours = 24.0
    @State private var selectedDrugID: Int?
    @State private var selectedCurveHour: Double?
    @State private var scrollPosition: Date = Date.now.addingTimeInterval(-12 * 3600)
    @State private var didInitializeScroll = false
    @State private var showingCustomCurveEditor = false
    @State private var error: String?

    private let scrollableHalfSpanHours: Double = 168
    private var clampedHours: Double { min(max(windowHours.rounded(), 6), 24) }
    private var scrollableBounds: (start: Double, end: Double) {
        (-scrollableHalfSpanHours, scrollableHalfSpanHours)
    }

    private var allActiveDrugs: [Drug] { localDrugs.filter { $0.deletedAt == nil }.map(Drug.init(local:)) }
    private var drugs: [Drug] { allActiveDrugs.filter(\.hasCurveModel) }
    private var selectedDrug: Drug? { drugs.first { $0.id == selectedDrugID } ?? drugs.first }

    private func curve(at now: Date) -> (points: [(hour: Double, level: Double)], count: Int, warning: String?) {
        guard let drug = selectedDrug else { return ([], 0, nil) }
        let customCurve = drug.customCurve
        if customCurve == nil {
            guard let halfLife = drug.halflifeHours, halfLife > 0,
                  let tmax = drug.tmaxHours, tmax > 0,
                  halfLife.isFinite, tmax.isFinite else { return ([], 0, nil) }
        }
        let scheduleByID = Dictionary(schedules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let matching = intakeLogs.filter { log in
            log.status == "taken" && (log.drugID ?? scheduleByID[log.scheduleID]?.drugID) == drug.id
        }
        let doses = matching.compactMap { log -> (date: Date, amount: DoseAmount)? in
            guard log.status == "taken",
                  log.date != .distantPast,
                  let dosage = log.dosage ?? scheduleByID[log.scheduleID]?.dosage,
                  let amount = DoseAmount.parse(dosage) else { return nil }
            return (log.date, amount)
        }
        let bounds = scrollableBounds
        let modelDoses = doses.map {
            ConcentrationModel.Dose(hour: $0.date.timeIntervalSince(now) / 3600, amount: $0.amount)
        }
        let result: ConcentrationModel.Curve
        if let customCurve {
            result = ConcentrationModel.curve(doses: modelDoses, customCurve: customCurve, startHour: bounds.start, endHour: bounds.end)
        } else {
            result = ConcentrationModel.curve(doses: modelDoses, halfLife: drug.halflifeHours ?? 0, tmax: drug.tmaxHours ?? 0, startHour: bounds.start, endHour: bounds.end)
        }
        guard !result.incompatibleUnits else {
            return ([], 0, "服药记录的剂量单位无法统一，请核对质量、体积或片数单位。")
        }
        var warnings: [String] = []
        if doses.count < matching.count {
            warnings.append("有 \(matching.count - doses.count) 条记录的剂量或时间无法解析，未纳入曲线。支持如 0.5 片、1/2 片、半片、10 mg。")
        }
        if result.excluded > 0 {
            warnings.append("有 \(result.excluded) 条记录在显示窗口外或残留低于单次峰值的百万分之一，未纳入曲线。")
        }
        if result.points.isEmpty && !doses.isEmpty && result.excluded == 0 {
            warnings.append("药代参数超出可计算范围，请核对半衰期和达峰时间。")
        }
        return (result.points, result.count, warnings.isEmpty ? nil : warnings.joined(separator: "\n"))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
        let result = curve(at: timeline.date)
        let bounds = scrollableBounds
        let halfText = (clampedHours / 2).formatted(.number.precision(.fractionLength(0...1)))
        List {
            Section("药代动力学模拟") {
                if drugs.isEmpty { ContentUnavailableView("暂无曲线数据", systemImage: "chart.xyaxis.line", description: Text("药品需要填写达峰时间与半衰期，或在药品详情中通过 DeepSeek 定制曲线")) }
                else {
                    Picker("药品", selection: Binding(get: { selectedDrug?.id }, set: { selectedDrugID = $0 })) {
                        ForEach(drugs) { drug in Text(drug.displayName).tag(Optional(drug.id)) }
                    }
                    Stepper(value: Binding(
                        get: { clampedHours },
                        set: { newValue in
                            let clamped = min(max(newValue.rounded(), 6), 24)
                            let previousCenter = scrollPosition.addingTimeInterval((clampedHours / 2) * 3600)
                            windowHours = clamped
                            scrollPosition = previousCenter.addingTimeInterval(-(clamped / 2) * 3600)
                            selectedCurveHour = nil
                        }
                    ), in: 6...24, step: 1) {
                        LabeledContent("显示时长", value: "\(Int(clampedHours)) 小时（前后各 \(halfText) 小时）")
                    }
                    if let warning = result.warning { Text(warning).foregroundStyle(.orange) }
                     if !result.points.isEmpty {
                         let selectedPoint = selectedCurveHour.flatMap { target in
                             result.points.min(by: { abs($0.hour - target) < abs($1.hour - target) })
                         }
                         HStack {
                             Label(
                                 scrollPosition.formatted(.dateTime.year().month().day().weekday(.abbreviated)),
                                 systemImage: "calendar"
                             )
                             .font(.caption.weight(.medium))
                             .foregroundStyle(.secondary)
                             Spacer()
                             Button("回到现在") {
                                 scrollPosition = timeline.date.addingTimeInterval(-(clampedHours / 2) * 3600)
                             }
                             .font(.caption)
                             .buttonStyle(.borderless)
                         }
                         Chart {
                             ForEach(result.points, id: \.hour) { point in
                                 let date = timeline.date.addingTimeInterval(point.hour * 3600)
                                 AreaMark(x: .value("时间", date), y: .value("相对浓度", point.level))
                                     .foregroundStyle(.teal.opacity(0.15))
                                 LineMark(x: .value("时间", date), y: .value("相对浓度", point.level))
                                     .foregroundStyle(.teal)
                                     .interpolationMethod(.linear)
                             }
                             RuleMark(x: .value("现在", timeline.date))
                                 .foregroundStyle(.teal.opacity(0.45))
                                 .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                             if let selectedPoint {
                                 let selectedDate = timeline.date.addingTimeInterval(selectedPoint.hour * 3600)
                                 RuleMark(x: .value("所选时间", selectedDate))
                                     .foregroundStyle(.secondary.opacity(0.6))
                                 PointMark(x: .value("所选时间", selectedDate), y: .value("相对浓度", selectedPoint.level))
                                     .foregroundStyle(.orange)
                                     .symbolSize(64)
                                     .annotation(position: .top, spacing: 6, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                                         VStack(spacing: 1) {
                                             Text(selectedDate.formatted(date: .omitted, time: .shortened))
                                                 .font(.caption2)
                                                 .foregroundStyle(.secondary)
                                             Text(selectedPoint.level.formatted(.number.precision(.fractionLength(2))))
                                                 .font(.caption.weight(.semibold))
                                                 .foregroundStyle(.primary)
                                         }
                                         .padding(.horizontal, 6)
                                         .padding(.vertical, 3)
                                         .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 6))
                                     }
                             }
                         }
                        .chartScrollableAxes(.horizontal)
                        .chartXVisibleDomain(length: clampedHours * 3600)
                        .chartScrollPosition(x: $scrollPosition)
                        .chartXAxis {
                            AxisMarks(values: .stride(by: .hour, count: clampedHours <= 12 ? 2 : 4)) { value in
                                AxisGridLine()
                                AxisTick()
                                AxisValueLabel {
                                    if let date = value.as(Date.self) {
                                        let hourComponent = Calendar.current.component(.hour, from: date)
                                        let minuteComponent = Calendar.current.component(.minute, from: date)
                                        let isMidnight = hourComponent == 0 && minuteComponent == 0
                                        if isMidnight {
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(date.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits)))
                                                    .font(.caption2.weight(.semibold))
                                                Text(date.formatted(date: .omitted, time: .shortened))
                                                    .font(.caption2)
                                            }
                                        } else {
                                            Text(date.formatted(date: .omitted, time: .shortened))
                                                .font(.caption2)
                                        }
                                    }
                                }
                            }
                        }
                        .chartYAxisLabel("相对浓度（叠加值）")
                        .chartGesture { proxy in
                            SpatialTapGesture().onEnded { value in
                                selectNearestHalfHour(
                                    atX: value.location.x,
                                    proxy: proxy,
                                    referenceDate: timeline.date,
                                    bounds: bounds
                                )
                            }
                        }
                        .frame(height: 260)
                        if let selectedPoint {
                            let selectedDate = timeline.date.addingTimeInterval(selectedPoint.hour * 3600)
                            LabeledContent("所选时间", value: selectedDate.formatted(date: .abbreviated, time: .shortened))
                            LabeledContent("该点相对浓度", value: selectedPoint.level.formatted(.number.precision(.fractionLength(2))))
                        } else {
                            Text("左右滑动浏览曲线，点击任意位置自动吸附至最近 0.5 小时查看浓度。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        LabeledContent("纳入服药记录", value: "\(result.count) 次")
                        if let custom = selectedDrug?.customCurve {
                            LabeledContent("曲线模型", value: "DeepSeek 定制曲线（\(custom.points.count) 点）")
                            if let summary = custom.summary, !summary.isEmpty {
                                Text(summary).font(.caption).foregroundStyle(.secondary)
                            }
                            if let tmax = custom.estimatedTmaxHours ?? selectedDrug?.tmaxHours {
                                LabeledContent("参考达峰时间", value: "\(tmax.formatted(.number.precision(.significantDigits(2)))) 小时")
                            }
                            if let hl = custom.estimatedHalflifeHours ?? selectedDrug?.halflifeHours {
                                LabeledContent("参考半衰期", value: "\(hl.formatted(.number.precision(.significantDigits(2)))) 小时")
                            }
                        } else {
                            LabeledContent("曲线模型", value: "标准单室模型")
                            LabeledContent("达峰时间", value: "\((selectedDrug?.tmaxHours ?? 0).formatted(.number.precision(.significantDigits(2)))) 小时")
                            LabeledContent("半衰期", value: "\((selectedDrug?.halflifeHours ?? 0).formatted(.number.precision(.significantDigits(2)))) 小时")
                        }
                        if selectedDrug != nil {
                            Button("定制药物曲线（DeepSeek）", systemImage: "waveform.path.ecg") {
                                showingCustomCurveEditor = true
                            }
                        }
                          Text("依据实际打卡时间叠加每次服药的吸收与消除曲线；支持左右滑动查看前后 7 天。剂量解析与浓度为估算值，仅供参考，不构成剂量建议。")
                              .font(.caption).foregroundStyle(.secondary)
                     } else {
                         ContentUnavailableView("暂无可绘制服药记录", systemImage: "chart.xyaxis.line", description: Text(result.warning ?? "选择有达峰时间、半衰期或定制曲线且已有服药打卡的药品。剂量需可解析，例如 1 片或 10 mg。"))
                         if selectedDrug != nil {
                             Button("定制药物曲线（DeepSeek）", systemImage: "waveform.path.ecg") {
                                 showingCustomCurveEditor = true
                             }
                         }
                     }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .nativeGroupedListStyle()
        .navigationTitle("浓度曲线")
        .sheet(isPresented: $showingCustomCurveEditor) {
            if let drug = selectedDrug {
                CustomCurveEditorView(drug: drug) { _ in }
            }
        }
        .onAppear {
            windowHours = clampedHours
            if !didInitializeScroll {
                scrollPosition = timeline.date.addingTimeInterval(-(clampedHours / 2) * 3600)
                didInitializeScroll = true
            }
        }
        }
    }

    private func selectNearestHalfHour(
        atX x: CGFloat,
        proxy: ChartProxy,
        referenceDate: Date,
        bounds: (start: Double, end: Double)
    ) {
        guard let tappedDate = proxy.value(atX: x, as: Date.self) else { return }
        let hour = tappedDate.timeIntervalSince(referenceDate) / 3600
        let snapped = min(max((hour * 2).rounded() / 2, bounds.start), bounds.end)
        selectedCurveHour = snapped
    }
}

struct DrugLibraryView: View {
    private enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部"
        case withPDF = "说明书"
        case withCurve = "曲线"
        case lowStock = "低库存"
        var id: String { rawValue }
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(DrugInteractionCoordinator.self) private var interactionCoordinator
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @State private var search = ""
    @State private var filterMode: FilterMode = .all
    @State private var selectedDrug: Drug?
    @State private var showingImport = false
    @State private var showingBatchPDFImport = false
    @State private var showingAdd = false
    @State private var error: String?

    private func hasPDF(_ drug: Drug) -> Bool {
        InstructionPDFStore.resolveURL(drug.instructionPDFURL) != nil
    }

    private var drugs: [Drug] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let active = localDrugs.filter { $0.deletedAt == nil }
        return active.map(Drug.init(local:)).filter { drug in
            let matchesSearch = query.isEmpty ||
                drug.displayName.localizedCaseInsensitiveContains(query) ||
                (drug.companyCN?.localizedCaseInsensitiveContains(query) ?? false) ||
                (drug.drugCode?.localizedCaseInsensitiveContains(query) ?? false) ||
                (drug.approvalNumber?.localizedCaseInsensitiveContains(query) ?? false) ||
                (drug.specification?.localizedCaseInsensitiveContains(query) ?? false)
            guard matchesSearch else { return false }
            switch filterMode {
            case .all: return true
            case .withPDF: return hasPDF(drug)
            case .withCurve: return drug.hasCurveModel
            case .lowStock: return drug.isLowStock
            }
        }
    }

    var body: some View {
        List {
            Section {
                Picker("筛选", selection: $filterMode) {
                    ForEach(FilterMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section {
                if drugs.isEmpty {
                    ContentUnavailableView("没有符合条件的药品", systemImage: "pills")
                }
                ForEach(drugs) { drug in drugRow(drug) }
            } header: { Text("本机药品：\(drugs.count) 项") }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .nativeGroupedListStyle()
        .searchable(text: $search, prompt: "名称、规格、批准文号、厂商或编码")
        .onSubmit(of: .search) { }
        .navigationTitle("药品库")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Menu {
                    Button("导入药品 CSV / XLSX", systemImage: "tablecells") { showingImport = true }
                    Button("批量导入说明书 PDF", systemImage: "doc.on.doc") { showingBatchPDFImport = true }
                } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .help("导入药品表格或批量导入说明书")
                Button { showingAdd = true } label: { Label("添加药品", systemImage: "plus") }.help("添加药品")
            }
        }
        .sheet(isPresented: $showingImport) { DrugImporterView { } }
        .sheet(isPresented: $showingBatchPDFImport) { BatchInstructionImportView() }
        .sheet(isPresented: $showingAdd) {
            AddDrugView { drug in
                let coordinator = interactionCoordinator
                let context = modelContext
                Task { await coordinator.autoCheck(drug, context: context) }
            }
        }
    }

    private func drugSubtitle(_ drug: Drug) -> String {
        [drug.dosageForm, drug.specification, drug.companyCN]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func drugRow(_ drug: Drug) -> some View {
        NavigationLink {
            DrugDetailView(drug: drug) { }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: DosageFormIcon.symbol(drug.dosageForm))
                    .foregroundStyle(.teal).frame(width: 30)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(drug.displayName).fontWeight(.medium)
                        if drug.isLowStock {
                            Text("余药不足")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.orange.opacity(0.16), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(drugSubtitle(drug)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                HStack(spacing: 6) {
                    if hasPDF(drug) {
                        Image(systemName: "doc.richtext")
                            .font(.caption)
                            .foregroundStyle(.teal)
                    }
                    if drug.customCurve != nil {
                        Image(systemName: "waveform.path.ecg")
                            .font(.caption)
                            .foregroundStyle(.blue)
                    } else if drug.hasCurveModel {
                        Image(systemName: "chart.xyaxis.line")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }.foregroundStyle(.primary)
    }

}

struct DrugDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalTraceRecord.scannedAt, order: .reverse) private var allTraceRecords: [LocalTraceRecord]
    @Query(sort: \LocalSchedule.reminderTime) private var allSchedules: [LocalSchedule]
    @Query private var allLocalDrugs: [LocalDrug]
    @State var drug: Drug
    var onChange: () -> Void
    @State private var showingEditor = false
    @State private var showingScanner = false
    @State private var scannerInitialMode: DrugTraceScanSheet.EntryMode = .scan
    @State private var editingTraceRecord: LocalTraceRecord?
    @State private var showingCustomCurve = false
    @State private var showingPDFViewer = false
    @State private var showingPDFPicker = false
    @State private var showingDeleteConfirmation = false
    @State private var error: String?
    @State private var isUploading = false

    private var availablePDFURL: URL? {
        InstructionPDFStore.resolveURL(drug.instructionPDFURL)
    }

    private var currentLocalDrug: LocalDrug? {
        allLocalDrugs.first(where: { $0.id == drug.id && $0.deletedAt == nil })
    }

    private var drugTraceRecords: [LocalTraceRecord] {
        allTraceRecords.filter { $0.deletedAt == nil && $0.drugID == drug.id }
    }

    var body: some View {
        List {
            Section("基本信息") {
                detail("通用名称", drug.name)
                detail("商品名", drug.tradeName)
                detail("剂型", drug.dosageForm)
                detail("规格", drug.specification)
                detail("批准文号", drug.approvalNumber)
                detail("生产厂商", drug.companyCN)
                detail("持有人", drug.mahCN)
                detail("商品条码 / 追溯码前7位", drug.drugCode)
            }
            Section("余药库存与效期") {
                let unit = currentLocalDrug.map { DrugBarcodeHelper.defaultUnit(for: $0) } ?? (drug.stockUnit ?? "份")
                if let stock = drug.remainingStock {
                    LabeledContent("当前剩余") {
                        HStack(spacing: 6) {
                            Text("\(DrugBarcodeHelper.formatQuantity(stock)) \(unit)")
                                .fontWeight(.semibold)
                                .foregroundStyle(drug.isLowStock ? .orange : .primary)
                            if drug.isLowStock {
                                Text("余药不足")
                                    .concenterTag(color: .orange)
                            }
                        }
                    }
                    if let local = currentLocalDrug,
                       let daysLeft = DrugBarcodeHelper.estimatedDaysRemaining(for: local, schedules: allSchedules) {
                        LabeledContent("预计可用") {
                            Text("约 \(Int(daysLeft.rounded(.down))) 天")
                                .fontWeight(.medium)
                                .foregroundStyle(daysLeft <= 7 ? .orange : .green)
                        }
                    }
                    if let pack = drug.packSize, pack > 0 {
                        LabeledContent("每盒/瓶装量", value: "\(DrugBarcodeHelper.formatQuantity(pack)) \(unit)")
                    }
                    LabeledContent("低库存预警", value: "\(DrugBarcodeHelper.formatQuantity(drug.lowStockThreshold ?? 5)) \(unit)")
                    HStack(spacing: 10) {
                        if let pack = drug.packSize, pack > 0 {
                            Button("+1盒(\(DrugBarcodeHelper.formatQuantity(pack)))") { adjustStock(by: pack) }.concenterSecondaryButton()
                        } else {
                            Button("补货 +10") { adjustStock(by: 10) }.concenterSecondaryButton()
                        }
                        Button("-1") { adjustStock(by: -1) }.concenterSecondaryButton()
                        Button {
                            scannerInitialMode = .scan
                            showingScanner = true
                        } label: {
                            Label("扫码入库", systemImage: "barcode.viewfinder")
                        }
                        .concenterSecondaryButton()
                    }
                    .font(.caption)
                    Button("添加批次（生产日期与保质期 / 散片）", systemImage: "calendar.badge.plus") {
                        scannerInitialMode = .looseManual
                        showingScanner = true
                    }
                    .font(.subheadline)
                } else {
                    Text("未开启库存追踪；可直接扫商品码或手动入库，或在「编辑药品」中设置剩余数量与每盒装量。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("扫码 / 手动入库（记录效期）", systemImage: "barcode.viewfinder") {
                        scannerInitialMode = .scan
                        showingScanner = true
                    }
                }
            }
            if !drugTraceRecords.isEmpty {
                Section {
                    ForEach(drugTraceRecords, id: \.traceCode) { record in
                        Button {
                            editingTraceRecord = record
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(DrugBarcodeHelper.displayBarcode(from: record.traceCode, productCode: record.productCode))
                                        .font(.system(.caption, design: .monospaced).weight(.medium))
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Text("+\(DrugBarcodeHelper.formatQuantity(record.addedQuantity)) \(record.unit)")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.green)
                                    Image(systemName: "pencil")
                                        .font(.caption2)
                                        .foregroundStyle(.teal)
                                }
                                HStack(spacing: 8) {
                                    if let prod = record.produceDate, !prod.isEmpty { Text("生产 \(prod)") }
                                    if let batch = record.batchNo, !batch.isEmpty { Text("批号 \(batch)") }
                                    if let exp = record.expireDate, !exp.isEmpty {
                                        Text("效期 \(exp)")
                                            .foregroundStyle(record.isExpired ? .red : (record.isExpiringSoon ? .orange : .secondary))
                                    }
                                    Spacer()
                                    Text(record.scannedAt.formatted(date: .abbreviated, time: .omitted))
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("入库批次与效期（\(drugTraceRecords.count)）")
                } footer: {
                    Text("点击任意批次记录可修改生产日期、保质期、有效期、入库数量或补扫条码/追溯码。")
                }
            }
            Section("药代动力学与说明书") {
                detail("曲线模型", drug.customCurve != nil ? "DeepSeek 定制曲线" : "标准单室模型")
                detail("达峰时间", drug.tmaxHours.map { "\($0) 小时" })
                detail("半衰期", drug.halflifeHours.map { "\($0) 小时" })
                detail("说明书", availablePDFURL == nil ? "未上传" : "已上传")
                if availablePDFURL != nil {
                    Button("查看说明书 PDF", systemImage: "doc.richtext") { showingPDFViewer = true }
                }
                Button("定制药物曲线（DeepSeek）", systemImage: "waveform.path.ecg") { showingCustomCurve = true }
            }
            Section("药品管理") {
                Button("编辑药品", systemImage: "pencil") { showingEditor = true }
                Button(availablePDFURL == nil ? "导入说明书 PDF" : "替换说明书 PDF", systemImage: "doc.badge.plus") { showingPDFPicker = true }
                    .disabled(isUploading)
                Button("删除药品", systemImage: "trash", role: .destructive) { showingDeleteConfirmation = true }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .nativeGroupedListStyle()
        .navigationTitle("药品详情")
        .sheet(isPresented: $showingScanner, onDismiss: {
            if let local = currentLocalDrug {
                drug = Drug(local: local)
                onChange()
            }
        }) {
            DrugTraceScanSheet(preselectedDrug: currentLocalDrug, initialMode: scannerInitialMode)
        }
        .sheet(item: $editingTraceRecord) { record in
            StockRecordEditorSheet(record: record) {
                if let local = currentLocalDrug {
                    drug = Drug(local: local)
                    onChange()
                }
            }
        }
        .sheet(isPresented: $showingPDFViewer) {
            if let pdfURL = availablePDFURL {
                InstructionPDFViewer(title: "\(drug.displayName) 说明书", fileURL: pdfURL)
            }
        }
        .sheet(isPresented: $showingCustomCurve) {
            CustomCurveEditorView(drug: drug) { updated in
                drug = updated
                onChange()
            }
        }
        .sheet(isPresented: $showingEditor) {
            DrugEditorView(drug: drug) { updated in
                drug = updated
                do {
                    guard let local = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == updated.id }) else {
                        throw APIError.server("药品已不存在")
                    }
                    local.name = updated.name; local.tradeName = updated.tradeName; local.approvalNumber = updated.approvalNumber
                    local.companyCN = updated.companyCN; local.dosageForm = updated.dosageForm; local.specification = updated.specification
                    local.companyEN = updated.companyEN; local.mahCN = updated.mahCN; local.mahEN = updated.mahEN
                    local.drugCode = updated.drugCode; local.drugCodeRemark = updated.drugCodeRemark
                    local.halflifeHours = updated.halflifeHours; local.tmaxHours = updated.tmaxHours
                    local.remainingStock = updated.remainingStock; local.lowStockThreshold = updated.lowStockThreshold
                    local.packSize = updated.packSize; local.stockUnit = updated.stockUnit
                    local.updatedAt = .now
                    try modelContext.save(); onChange()
                } catch { modelContext.rollback(); self.error = error.localizedDescription }
            }
        }
        .confirmationDialog("删除此药品？", isPresented: $showingDeleteConfirmation, titleVisibility: .visible) {
            Button("删除药品", role: .destructive) {
                let localDrug: LocalDrug
                do {
                    guard let found = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == drug.id }) else {
                        error = "药品不存在"
                        return
                    }
                    localDrug = found
                } catch {
                    self.error = error.localizedDescription
                    return
                }
                let pdfPath = InstructionPDFStore.resolvePath(localDrug.instructionPDFURL)
                let deletedAt = Date.now
                localDrug.deletedAt = deletedAt
                localDrug.updatedAt = deletedAt
                localDrug.instructionPDFURL = nil
                do {
                    try modelContext.save()
                    if let pdfPath {
                        do { try FileManager.default.removeItem(atPath: pdfPath) }
                        catch { self.error = "药品已删除，但说明书文件清理失败：\(error.localizedDescription)" }
                    }
                    Task { try? await ReminderService.refresh(context: modelContext) }
                    onChange()
                    dismiss()
                } catch {
                    modelContext.rollback()
                    self.error = error.localizedDescription
                }
            }
        } message: {
            Text("此操作无法撤销。已有用药计划会保留。")
        }
        .fileImporter(isPresented: $showingPDFPicker, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { result in
            Task {
                do {
                    guard let url = try result.get().first else { throw APIError.server("未选择 PDF 文件") }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    isUploading = true
                    let destination = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("DrugInstructions", isDirectory: true)
                    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
                    guard let localDrug = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == drug.id }) else { throw APIError.server("药品已不存在") }
                    let localURL = destination.appendingPathComponent("\(drug.id)-\(UUID().uuidString)-\(url.lastPathComponent)")
                    let data = try Data(contentsOf: url)
                    try data.write(to: localURL, options: .atomic)
                    let oldPDFPath = InstructionPDFStore.resolvePath(localDrug.instructionPDFURL)
                    let storedValue = InstructionPDFStore.storageValue(for: localURL)
                    localDrug.instructionPDFURL = storedValue
                    localDrug.updatedAt = .now
                    do { try modelContext.save() }
                    catch {
                        modelContext.rollback()
                        try? FileManager.default.removeItem(at: localURL)
                        throw error
                    }
                    drug.instructionPDFURL = storedValue
                    if let oldPDFPath, oldPDFPath != localURL.path { try? FileManager.default.removeItem(atPath: oldPDFPath) }
                    onChange()
                } catch { self.error = error.localizedDescription }
                isUploading = false
            }
        }
    }

    @ViewBuilder private func detail(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty { LabeledContent(title, value: value) }
    }

    private func adjustStock(by delta: Double) {
        do {
            guard let local = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == drug.id }) else { return }
            let next = max(0, ((local.remainingStock ?? 0) + delta))
            local.remainingStock = (next * 100).rounded() / 100
            local.updatedAt = .now
            try modelContext.save()
            drug = Drug(local: local)
            onChange()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

struct DrugEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @State var drug: Drug
    var onSave: (Drug) -> Void
    @State private var showingBarcodeScanner = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("通用名称", text: $drug.name)
                    TextField("商品名", text: optional(\.tradeName))
                    TextField("批准文号", text: optional(\.approvalNumber))
                    TextField("生产厂商", text: optional(\.companyCN))
                    TextField("生产厂商（英文）", text: optional(\.companyEN))
                    TextField("持有人", text: optional(\.mahCN))
                    TextField("持有人（英文）", text: optional(\.mahEN))
                    TextField("剂型", text: optional(\.dosageForm))
                    Label(drug.dosageForm ?? "其他剂型", systemImage: DosageFormIcon.symbol(drug.dosageForm)).foregroundStyle(.teal)
                    TextField("规格", text: optional(\.specification))
                    HStack {
                        TextField("商品条码（69码）或追溯码前7位", text: optional(\.drugCode))
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button {
                            showingBarcodeScanner = true
                        } label: {
                            Label("扫码", systemImage: "barcode.viewfinder")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    if let code = drug.drugCode, let prefix7 = DrugBarcodeHelper.tracePrefix7(code) {
                        Label("已识别追溯码前 7 位（\(prefix7)），后续扫同款药追溯码将自动匹配。", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.indigo)
                    }
                    TextField("编码备注", text: optional(\.drugCodeRemark))
                }
                Section("药代动力学") {
                    TextField("半衰期（小时）", value: $drug.halflifeHours, format: .number)
                    TextField("达峰时间（小时）", value: $drug.tmaxHours, format: .number)
                }
                Section {
                    TextField("剩余库存（如 30）", value: $drug.remainingStock, format: .number)
                    TextField("低库存预警阈值（默认 5）", value: $drug.lowStockThreshold, format: .number)
                    TextField("每盒/每瓶装量（如 14 或 30）", value: $drug.packSize, format: .number)
                    TextField("库存单位（片 / 粒 / 袋 / ml）", text: optional(\.stockUnit))
                } header: {
                    Text("余药库存（可选）")
                } footer: {
                    Text("填写剩余库存后，每次服药打卡会自动扣减，扫码入库会按每盒装量自动累加；低于预警阈值时会在首页和用药页提醒补药。")
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .concenterDismissableKeyboard()
            .navigationTitle("编辑药品")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { Task { await save() } } }
            }
            .sheet(isPresented: $showingBarcodeScanner) {
                ProductBarcodePickerSheet { code in
                    drug.drugCode = code
                }
            }
        }
    }

    private func optional(_ keyPath: WritableKeyPath<Drug, String?>) -> Binding<String> {
        Binding(get: { drug[keyPath: keyPath] ?? "" }, set: { drug[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }

    private func save() async {
        if let rawCode = drug.drugCode {
            let canonical = DrugBarcodeHelper.canonicalDrugCode(rawCode)
            drug.drugCode = canonical.isEmpty ? nil : canonical
        }
        if let stock = drug.remainingStock { drug.remainingStock = max(0, stock) }
        if let threshold = drug.lowStockThreshold { drug.lowStockThreshold = max(0, threshold) }
        if let pack = drug.packSize, pack <= 0 { drug.packSize = nil }
        if let hl = drug.halflifeHours, hl <= 0 { drug.halflifeHours = nil }
        if let tm = drug.tmaxHours, tm <= 0 { drug.tmaxHours = nil }
        onSave(drug)
        dismiss()
    }
}

struct CustomCurveEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    let drug: Drug
    var onSave: (Drug) -> Void

    @State private var pkText: String
    @State private var generatedCurve: CustomPKCurve?
    @State private var isGenerating = false
    @State private var showingPDFImporter = false
    @State private var statusMessage: String?
    @State private var error: String?

    init(drug: Drug, onSave: @escaping (Drug) -> Void) {
        self.drug = drug
        self.onSave = onSave
        let existing = drug.customCurve
        _pkText = State(initialValue: existing?.sourceExcerpt ?? "")
        _generatedCurve = State(initialValue: existing)
    }

    private var previewSamples: [(hour: Double, level: Double)] {
        guard let curve = generatedCurve?.normalized() else { return [] }
        let maxHour = max(curve.durationHours, 1)
        let steps = 120
        return (0...steps).map { idx in
            let h = maxHour * Double(idx) / Double(steps)
            return (hour: h, level: curve.evaluate(at: h))
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("药品", value: drug.displayName)
                    if let form = drug.dosageForm, !form.isEmpty {
                        LabeledContent("剂型", value: form)
                    }
                }

                Section {
                    TextEditor(text: $pkText)
                        .frame(minHeight: 140)
                    HStack(spacing: 12) {
                        if let pdfPath = InstructionPDFStore.resolvePath(drug.instructionPDFURL) {
                            Button("从已上传说明书提取", systemImage: "doc.text.magnifyingglass") {
                                extractFromPDF(path: pdfPath)
                            }
                            .concenterSecondaryButton()
                        }
                        Button("选择说明书 PDF", systemImage: "doc.badge.plus") {
                            showingPDFImporter = true
                        }
                        .concenterSecondaryButton()
                    }
                    .font(.caption)

                    Button {
                        Task { await generateCurve() }
                    } label: {
                        HStack {
                            if isGenerating {
                                ProgressView().controlSize(.small)
                                Text("正在使用 DeepSeek 生成曲线…")
                            } else {
                                Label("发送给 DeepSeek 生成曲线", systemImage: "sparkles")
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .concenterPrimaryButton()
                    .disabled(isGenerating || pkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } header: {
                    Text("说明书「药代动力学」文本")
                } footer: {
                    Text("粘贴或从说明书 PDF 提取【药代动力学】段落后，发送给 DeepSeek 生成单次给药的相对浓度-时间曲线（如双相缓释、肠溶延迟起效等）。需先在「设置」中配置 DeepSeek API Key。")
                }

                if let statusMessage {
                    Section {
                        Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error {
                    Section {
                        Text(error).foregroundStyle(.red)
                    }
                }

                if let curve = generatedCurve {
                    Section("单次给药曲线预览") {
                        Chart {
                            ForEach(Array(previewSamples.enumerated()), id: \.offset) { _, pt in
                                AreaMark(x: .value("时间（小时）", pt.hour), y: .value("相对浓度", pt.level))
                                    .foregroundStyle(.teal.opacity(0.16))
                                LineMark(x: .value("时间（小时）", pt.hour), y: .value("相对浓度", pt.level))
                                    .foregroundStyle(.teal)
                                    .interpolationMethod(.linear)
                            }
                            ForEach(Array(curve.points.enumerated()), id: \.offset) { _, pt in
                                PointMark(x: .value("时间（小时）", pt.hour), y: .value("相对浓度", pt.level))
                                    .foregroundStyle(.teal.opacity(0.65))
                                    .symbolSize(16)
                            }
                        }
                        .chartXAxisLabel("给药后时间（小时）")
                        .chartYAxisLabel("相对浓度（%）")
                        .frame(height: 210)

                        if let summary = curve.summary, !summary.isEmpty {
                            Text(summary).font(.footnote)
                        }
                        LabeledContent("采样点数", value: "\(curve.points.count) 个（0 ~ \(curve.durationHours.formatted(.number.precision(.fractionLength(0...1)))) 小时）")
                        if let tmax = curve.estimatedTmaxHours {
                            LabeledContent("估算达峰时间", value: "\(tmax.formatted(.number.precision(.significantDigits(2)))) 小时")
                        }
                        if let hl = curve.estimatedHalflifeHours {
                            LabeledContent("估算半衰期", value: "\(hl.formatted(.number.precision(.significantDigits(2)))) 小时")
                        }
                        Text("此定制曲线由 DeepSeek 依据说明书文本估算生成，仅用于可视化参考，不构成临床剂量建议。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if drug.customCurve != nil {
                    Section {
                        Button("清除定制曲线（恢复标准单室模型）", role: .destructive) {
                            clearCustomCurve()
                        }
                    }
                }
            }
            .concenterDismissableKeyboard()
            .navigationTitle("定制药物曲线")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { saveCustomCurve() }
                        .disabled(generatedCurve == nil || isGenerating)
                }
            }
            .fileImporter(isPresented: $showingPDFImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { result in
                do {
                    guard let url = try result.get().first else { return }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    extractFromPDF(path: url.path)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    private func extractFromPDF(path: String) {
        error = nil
        if let extracted = InstructionPDFExtractor.extractPharmacokinetics(fromPath: path) {
            pkText = extracted.text
            statusMessage = extracted.matchedSection
                ? "已自动提取说明书【药代动力学】段落，可核对编辑后生成曲线。"
                : "未定位到【药代动力学】标题，已提取说明书前段文本，请裁剪保留药代动力学相关内容。"
        } else {
            error = "未能从 PDF 提取文字（可能是扫描图片型 PDF，请手动复制粘贴药代动力学段落）。"
        }
    }

    private func generateCurve() async {
        error = nil
        statusMessage = nil
        let apiKey = CredentialVault.load(account: "deepseek-api-key").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            error = "尚未配置 DeepSeek API Key，请先在「设置」中填写。"
            return
        }
        isGenerating = true
        defer { isGenerating = false }
        do {
            let curve = try await DeepSeekService.generatePKCurve(
                drugName: drug.displayName,
                pkText: pkText,
                apiKey: apiKey
            )
            generatedCurve = curve
            statusMessage = "已生成定制曲线，请确认下方预览后点击右上角「保存」。"
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func saveCustomCurve() {
        guard let curve = generatedCurve, let json = curve.encodedJSON() else {
            error = "曲线数据无效，请重新生成。"
            return
        }
        do {
            guard let local = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == drug.id }) else {
                error = "药品已不存在"
                return
            }
            local.customCurveJSON = json
            if local.tmaxHours == nil, let tmax = curve.estimatedTmaxHours {
                local.tmaxHours = tmax
            }
            if local.halflifeHours == nil, let hl = curve.estimatedHalflifeHours {
                local.halflifeHours = hl
            }
            local.updatedAt = .now
            try modelContext.save()
            onSave(Drug(local: local))
            dismiss()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }

    private func clearCustomCurve() {
        do {
            guard let local = try modelContext.fetch(FetchDescriptor<LocalDrug>()).first(where: { $0.id == drug.id }) else {
                error = "药品已不存在"
                return
            }
            local.customCurveJSON = nil
            local.updatedAt = .now
            try modelContext.save()
            onSave(Drug(local: local))
            dismiss()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

struct AddDrugView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var existingDrugs: [LocalDrug]
    var onSave: (LocalDrug) -> Void
    @State private var name = ""
    @State private var tradeName = ""
    @State private var dosageForm = ""
    @State private var specification = ""
    @State private var drugCode = ""
    @State private var halflife = ""
    @State private var tmax = ""
    @State private var remainingStock = ""
    @State private var lowStockThreshold = ""
    @State private var packSize = ""
    @State private var stockUnit = ""
    @State private var showingBarcodeScanner = false
    @State private var error: String?

    private var duplicateBarcodeDrug: LocalDrug? {
        let code = DrugBarcodeHelper.normalizeBarcode(drugCode)
        guard !code.isEmpty else { return nil }
        return DrugBarcodeHelper.matchLocalDrug(barcode: code, in: existingDrugs)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("商品条码（69码）或追溯码前7位", text: $drugCode)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                        Button {
                            showingBarcodeScanner = true
                        } label: {
                            Label("扫码", systemImage: "barcode.viewfinder")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    if let prefix7 = DrugBarcodeHelper.tracePrefix7(drugCode) {
                        Label("已识别追溯码前 7 位（\(prefix7)），无商品码时将按此前缀自动匹配同款药品。", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.indigo)
                    }
                    if let dup = duplicateBarcodeDrug {
                        Label("该编码已绑定药品「\(dup.displayName)」，可直接去首页扫码补货，避免重复建档。", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("商品条码 / 追溯码前缀")
                } footer: {
                    Text("优先扫描药盒上的 69 商品条码；若无商品码，扫描 20 位药品追溯码会自动提取前 7 位用于本地识别。")
                }
                Section("基本信息") {
                    TextField("通用名称", text: $name)
                    TextField("商品名", text: $tradeName)
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("剂型（片剂、喷剂等）", text: $dosageForm)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(["片剂", "胶囊", "颗粒", "口服液", "喷雾剂", "外用"], id: \.self) { form in
                                    let active = (dosageForm == form)
                                    Button(form) { dosageForm = form }
                                        .font(.caption2.weight(.medium))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(active ? Color.teal : Color.primary.opacity(0.06), in: Capsule())
                                        .foregroundStyle(active ? .white : .primary)
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                    Label(dosageForm.isEmpty ? "其他剂型" : dosageForm, systemImage: DosageFormIcon.symbol(dosageForm)).foregroundStyle(.teal)
                    TextField("规格（如 10mg*14片/盒）", text: $specification)
                }
                Section("药代与库存（可选）") {
                    TextField("半衰期（小时）", text: $halflife)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("达峰时间（小时）", text: $tmax)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("剩余库存（如 30）", text: $remainingStock)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("低库存预警阈值（默认 5）", text: $lowStockThreshold)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("每盒/每瓶装量（如 14 或 30）", text: $packSize)
                        #if os(iOS)
                        .keyboardType(.decimalPad)
                        #endif
                    TextField("库存单位（片 / 粒 / 袋 / ml）", text: $stockUnit)
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .concenterDismissableKeyboard()
            .navigationTitle("添加药品")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("添加") { Task { await save() } }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) }
            }
            .sheet(isPresented: $showingBarcodeScanner) {
                ProductBarcodePickerSheet { code in
                    drugCode = code
                }
            }
        }
    }

    private static func parsePositive(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v.isFinite, v > 0 else { return nil }
        return v
    }

    private static func parseNonNegative(_ text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(cleaned), v.isFinite, v >= 0 else { return nil }
        return v
    }

    private func save() async {
        let normalizedCode = DrugBarcodeHelper.canonicalDrugCode(drugCode)
        let parsedSpec = DrugBarcodeHelper.parsePackSpec(nil, specification: specification, dosageForm: dosageForm)
        let resolvedPackSize = Self.parsePositive(packSize) ?? parsedSpec.quantity
        let trimmedUnit = stockUnit.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedUnit = trimmedUnit.isEmpty ? parsedSpec.unit : trimmedUnit
        let drug = LocalDrug(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            tradeName: tradeName.isEmpty ? nil : tradeName,
            dosageForm: dosageForm.isEmpty ? nil : dosageForm,
            specification: specification.isEmpty ? nil : specification,
            drugCode: normalizedCode.isEmpty ? nil : normalizedCode,
            halflifeHours: Self.parsePositive(halflife),
            tmaxHours: Self.parsePositive(tmax),
            remainingStock: Self.parseNonNegative(remainingStock),
            lowStockThreshold: Self.parseNonNegative(lowStockThreshold),
            packSize: resolvedPackSize,
            stockUnit: resolvedUnit
        )
        modelContext.insert(drug)
        do { try modelContext.save(); onSave(drug); dismiss() } catch { self.error = error.localizedDescription }
    }
}

struct DrugImporterView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    var onImport: () -> Void
    @State private var showingPicker = false
    @State private var status = "选择药品 CSV 或 XLSX 文件导入到本机"
    @State private var isImporting = false
    @State private var templateURL: URL?

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                Image(systemName: "tablecells").font(.system(size: 40)).foregroundStyle(.teal)
                Text(status).multilineTextAlignment(.center).padding(.horizontal)
                if isImporting { ProgressView() }
                Button("选择 CSV / XLSX 文件") { showingPicker = true }.concenterPrimaryButton().disabled(isImporting)
                if let templateURL {
                    ShareLink(item: templateURL) {
                        Label("导出药品库 XLSX 模板", systemImage: "square.and.arrow.up")
                    }
                    .concenterSecondaryButton()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("导入药品").toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } } }
                .onAppear {
                    if templateURL == nil { templateURL = XLSXTemplateGenerator.drugTemplateURL() }
                }
        }
        .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.commaSeparatedText, .plainText, UTType(filenameExtension: "xlsx") ?? .data], allowsMultipleSelection: false) { result in
            Task {
                do {
                    guard let url = try result.get().first else { throw APIError.server("未选择导入文件") }
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    isImporting = true
                    let data = try Data(contentsOf: url)
                    if url.pathExtension.lowercased() == "xlsx" {
                        let count = try SpreadsheetDrugImporter.importXLSX(data, into: modelContext)
                        status = "工作簿处理完成：\(count) 种药品已导入或补全"
                    } else {
                        let count = try CSVDrugImporter.importCSV(data, into: modelContext)
                        status = "CSV 导入完成：\(count) 种药品"
                    }
                    onImport()
                } catch { status = error.localizedDescription }
                isImporting = false
            }
        }
    }
}

struct ProfileView: View {
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]
    @Query private var localSchedules: [LocalSchedule]
    @State private var showingOnboarding = false

    private var activeDrugCount: Int { localDrugs.filter { $0.deletedAt == nil }.count }
    private var activeScheduleCount: Int { localSchedules.filter { $0.deletedAt == nil && !$0.isArchived && !$0.isSingleDay }.count }

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    Image(systemName: "pills.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(.teal.gradient)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Concenter")
                                .font(.title3.weight(.bold))
                            Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.2.0")
                                .concenterTag(color: .teal)
                        }
                        Text("药品库 \(activeDrugCount) 种 · 长期提醒 \(activeScheduleCount) 条")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(14)
                .concenterGlassCard(tint: .teal)
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                .listRowBackground(Color.clear)
            }
            Section("药品与数据") {
                NavigationLink {
                    DrugLibraryView()
                } label: {
                    menuRow(title: "药品库与说明书", subtitle: "管理药品、导入表格与 PDF", symbol: "books.vertical.fill", color: .teal)
                }
                NavigationLink {
                    AdherenceHistoryView()
                } label: {
                    menuRow(title: "打卡历史与依从性", subtitle: "7/30 天服药率与记录流水", symbol: "checkmark.seal.fill", color: .green)
                }
                NavigationLink {
                    LocalDataStatsView()
                } label: {
                    menuRow(title: "本地数据量", subtitle: "数据库与说明书空间占用", symbol: "internaldrive.fill", color: .blue)
                }
            }
            Section("提醒与同步") {
                NavigationLink {
                    SyncSettingsView()
                } label: {
                    menuRow(title: "通知、灵动岛与同步", subtitle: "通知、灵动岛、WebDAV 与 DeepSeek", symbol: "arrow.triangle.2.circlepath.circle.fill", color: .indigo)
                }
                NavigationLink {
                    DataPrivacyView()
                } label: {
                    menuRow(title: "数据与隐私", subtitle: "本机优先与钥匙串凭据保护", symbol: "hand.raised.fill", color: .orange)
                }
            }
            Section("帮助与关于") {
                Button {
                    showingOnboarding = true
                } label: {
                    menuRow(title: "新手引导与初始设置", subtitle: "重新查看引导与权限配置", symbol: "sparkles", color: .purple)
                }
                .foregroundStyle(.primary)
                NavigationLink {
                    AboutView()
                } label: {
                    menuRow(title: "关于 Concenter", subtitle: "版本与构建信息", symbol: "info.circle.fill", color: .gray)
                }
            }
        }
        .nativeGroupedListStyle()
        .navigationTitle("我的")
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView {
                showingOnboarding = false
            }
            #if os(macOS)
            .frame(minWidth: 520, minHeight: 620)
            #endif
        }
    }

    private func menuRow(title: String, subtitle: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.medium))
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

struct SyncSettingsView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(WebDAVSyncCoordinator.self) private var syncCoordinator
    @Query private var preferences: [LocalPreferences]
    @State private var settings = AppSettings(notificationsEnabled: true)
    @State private var liveActivityEnabled = MedicationLiveActivityManager.isEnabled
    @State private var error: String?
    @State private var webDAVURL = ""
    @State private var webDAVUsername = ""
    @State private var webDAVPassword = ""
    @State private var remotePath = "Concenter/concenter-sync.json"
    @State private var webDAVAutoSyncEnabled = false
    @State private var webDAVAutoSyncTime = WebDAVAutoSyncSchedule.date(from: WebDAVAutoSyncSchedule.defaultTime)
    @State private var webDAVSaveStatus: String?
    @State private var showingOverwriteConfirmation = false
    @State private var deepSeekKey = ""
    @State private var aiStatus: String?
    @State private var isTestingAI = false
    @State private var didLoadPreferences = false

    private var preference: LocalPreferences? { preferences.first }
    private var hasSavedWebDAVConfig: Bool {
        guard let preference else { return false }
        return WebDAVAutoSyncSchedule.isConfigured(preference)
    }

    var body: some View {
        Form {
            Section("用药通知") {
                Toggle("用药通知", isOn: $settings.notificationsEnabled).onChange(of: settings.notificationsEnabled) { _, enabled in
                    guard didLoadPreferences else { return }
                    Task {
                        if enabled, !(await ReminderService.requestPermission()) {
                            self.error = "系统通知权限未开启。请在系统设置中允许 Concenter 发送通知。"
                        }
                        do {
                            let item = preference ?? LocalPreferences()
                            let now = Date.now
                            item.notificationsEnabled = enabled
                            item.notificationsUpdatedAt = now
                            item.updatedAt = now
                            if preference == nil { modelContext.insert(item) }
                            try modelContext.save()
                            try await ReminderService.refresh(context: modelContext)
                        } catch { self.error = error.localizedDescription }
                    }
                }
                #if os(iOS)
                Toggle("灵动岛 / 锁屏实时活动", isOn: $liveActivityEnabled)
                    .onChange(of: liveActivityEnabled) { _, enabled in
                        MedicationLiveActivityManager.isEnabled = enabled
                        Task {
                            if enabled {
                                await MedicationLiveActivityManager.syncUpcoming(context: modelContext)
                            } else {
                                await MedicationLiveActivityManager.endAll()
                            }
                        }
                    }
                Text(MedicationLiveActivityManager.isSupportedOnDevice
                     ? "开启后将在服药提醒前 1 小时起于灵动岛和锁屏实时展示今日「已服用/总药物」进度与倒计时（仅提醒，不直接打卡）。"
                     : "请在 iOS「设置 → Concenter → 实时活动」中允许实时活动，即可在灵动岛显示服药提醒。")
                    .font(.caption).foregroundStyle(.secondary)
                #endif
            }
            Section("药物安全") {
                Toggle("自动分析药物相互作用", isOn: Binding(
                    get: { preference?.drugInteractionCheckEnabled ?? true },
                    set: { enabled in
                        let item = preference ?? LocalPreferences()
                        if item.notificationsUpdatedAt == nil { item.notificationsUpdatedAt = item.updatedAt }
                        item.drugInteractionCheckEnabled = enabled
                        item.updatedAt = .now
                        if preference == nil { modelContext.insert(item) }
                        do { try modelContext.save() }
                        catch { self.error = error.localizedDescription }
                    }))
                Text("启用并配置 DeepSeek API Key 后，添加新药品或用药计划时将自动分析与当前常用药的潜在相互作用。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("WebDAV 跨设备同步") {
                TextField("WebDAV 地址（https://…）", text: $webDAVURL)
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                TextField("用户名", text: $webDAVUsername)
                SecureField("密码 / 应用专用密码", text: $webDAVPassword)
                TextField("远程文件路径", text: $remotePath)
                Text("支持标准 WebDAV。建议使用 HTTPS 和专用应用密码。同步文件包含药品、提醒、打卡、部分设置及说明书 PDF；病历不会同步。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("保存 WebDAV 设置") { saveWebDAV() }
                Toggle("每天自动同步 WebDAV", isOn: $webDAVAutoSyncEnabled)
                    .disabled(!hasSavedWebDAVConfig)
                    .onChange(of: webDAVAutoSyncEnabled) { _, enabled in
                        guard didLoadPreferences else { return }
                        saveAutoSyncSettings(enabled: enabled, time: webDAVAutoSyncTime)
                    }
                if webDAVAutoSyncEnabled && hasSavedWebDAVConfig {
                    DatePicker("每日同步时间", selection: $webDAVAutoSyncTime, displayedComponents: .hourAndMinute)
                        .onChange(of: webDAVAutoSyncTime) { _, newTime in
                            guard didLoadPreferences else { return }
                            saveAutoSyncSettings(enabled: webDAVAutoSyncEnabled, time: newTime)
                        }
                    if let next = syncCoordinator.nextAutoSyncDate {
                        LabeledContent("最早自动同步", value: next.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Text(hasSavedWebDAVConfig
                     ? "开启后将在每天设定时间后尽力自动同步：应用处于前台时会按计划触发；未运行时 iOS/visionOS 会请求系统后台刷新（执行时机由系统调度，不保证准点），macOS 及所有设备会在下次打开应用时自动补同步。"
                     : "请先填写并点击“保存 WebDAV 设置”，再开启每天自动同步。")
                    .font(.caption).foregroundStyle(.secondary)
                Button { Task { await syncWebDAV() } } label: {
                    if syncCoordinator.isSyncing { ProgressView() } else { Label("立即同步到 WebDAV", systemImage: "arrow.triangle.2.circlepath") }
                }.disabled(syncCoordinator.isSyncing || webDAVURL.isEmpty || remotePath.isEmpty)
                Button { Task { await pullWebDAV(mode: .merge) } } label: {
                    Label("从 WebDAV 读取（合并到本机）", systemImage: "arrow.down.circle")
                }.disabled(syncCoordinator.isSyncing || !hasSavedWebDAVConfig)
                Button(role: .destructive) { showingOverwriteConfirmation = true } label: {
                    Label("从 WebDAV 覆盖恢复本机", systemImage: "arrow.down.doc")
                }.disabled(syncCoordinator.isSyncing || !hasSavedWebDAVConfig)
                Text("“从 WebDAV 读取”仅下载远端数据，不会上传或改写远端文件；覆盖恢复会保留本机就诊病历。")
                    .font(.caption).foregroundStyle(.secondary)
                if let last = preference?.lastSyncedAt {
                    LabeledContent("上次 WebDAV 同步", value: last.formatted(date: .abbreviated, time: .shortened))
                }
                if let lastPulled = preference?.lastPulledAt {
                    LabeledContent("上次 WebDAV 读取", value: lastPulled.formatted(date: .abbreviated, time: .shortened))
                }
                if let displayedStatus = syncCoordinator.statusMessage ?? webDAVSaveStatus {
                    Text(displayedStatus).font(.caption).foregroundStyle(syncCoordinator.lastError != nil ? .red : .secondary)
                }
            }
            Section("DeepSeek AI 配置") {
                SecureField("DeepSeek API Key", text: $deepSeekKey)
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
                Text("模型：DeepSeek Flash（deepseek-flash）。API Key 保存在系统钥匙串；用于自动分析药物相互作用及按需将说明书药代动力学生成定制曲线，病历不会发送到 DeepSeek。AI 输出仅供参考，不能替代医生或药师判断。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("保存 DeepSeek API Key") { saveDeepSeekKey() }
                Button { Task { await testDeepSeek() } } label: {
                    if isTestingAI { ProgressView() } else { Label("测试 API 连接", systemImage: "network") }
                }.disabled(isTestingAI || deepSeekKey.isEmpty)
                if let aiStatus { Text(aiStatus).font(.caption).foregroundStyle(.secondary) }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .concenterDismissableKeyboard()
        .nativeGroupedListStyle()
        .navigationTitle("通知与同步")
        .confirmationDialog("从 WebDAV 覆盖恢复本机数据？", isPresented: $showingOverwriteConfirmation, titleVisibility: .visible) {
            Button("确认覆盖恢复", role: .destructive) {
                Task { await pullWebDAV(mode: .overwriteLocal) }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text("将使用 WebDAV 远端备份覆盖本机的药品、用药计划、服药打卡及说明书 PDF；本机就诊病历与 WebDAV 远端文件不会被修改。")
        }
        .task {
            didLoadPreferences = false
            settings.notificationsEnabled = preferences.first?.notificationsEnabled ?? true
            webDAVURL = preferences.first?.webDAVURL ?? ""
            webDAVUsername = preferences.first?.webDAVUsername ?? ""
            remotePath = preferences.first?.webDAVRemotePath ?? "Concenter/concenter-sync.json"
            webDAVAutoSyncEnabled = preferences.first?.webDAVAutoSyncEnabled ?? false
            webDAVAutoSyncTime = WebDAVAutoSyncSchedule.date(from: preferences.first?.webDAVAutoSyncTime ?? WebDAVAutoSyncSchedule.defaultTime)
            webDAVPassword = CredentialVault.load(account: credentialAccount)
            deepSeekKey = CredentialVault.load(account: "deepseek-api-key")
            syncCoordinator.configureSchedule(context: modelContext)
            didLoadPreferences = true
        }
    }

    private func saveWebDAV() {
        do {
            webDAVURL = webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
            webDAVUsername = webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedPath = remotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            remotePath = cleanedPath
            try CredentialVault.save(webDAVPassword, account: credentialAccount)
            let item = preference ?? LocalPreferences()
            if item.notificationsUpdatedAt == nil { item.notificationsUpdatedAt = item.updatedAt }
            item.webDAVURL = webDAVURL
            item.webDAVUsername = webDAVUsername
            item.webDAVRemotePath = cleanedPath
            if !WebDAVAutoSyncSchedule.isConfigured(item) {
                item.webDAVAutoSyncEnabled = false
                webDAVAutoSyncEnabled = false
            }
            item.updatedAt = .now
            if preference == nil { modelContext.insert(item) }
            try modelContext.save()
            syncCoordinator.configureSchedule(context: modelContext)
            syncCoordinator.lastError = nil
            syncCoordinator.statusMessage = nil
            webDAVSaveStatus = "WebDAV 设置已保存"
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func saveAutoSyncSettings(enabled: Bool, time: Date) {
        do {
            let item = preference ?? LocalPreferences()
            if item.notificationsUpdatedAt == nil { item.notificationsUpdatedAt = item.updatedAt }
            let components = Calendar.current.dateComponents([.hour, .minute], from: time)
            item.webDAVAutoSyncEnabled = enabled && WebDAVAutoSyncSchedule.isConfigured(item)
            item.webDAVAutoSyncTime = WebDAVAutoSyncSchedule.formatTime(
                hour: components.hour ?? 21,
                minute: components.minute ?? 0
            )
            item.updatedAt = .now
            if preference == nil { modelContext.insert(item) }
            try modelContext.save()
            syncCoordinator.configureSchedule(context: modelContext)
            if item.webDAVAutoSyncEnabled {
                Task { await syncCoordinator.syncIfNeeded(context: modelContext, ignoreBackoff: true) }
            }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private var credentialAccount: String {
        webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines) + "|" + webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func saveDeepSeekKey() {
        do {
            try CredentialVault.save(deepSeekKey.trimmingCharacters(in: .whitespacesAndNewlines), account: "deepseek-api-key")
            aiStatus = deepSeekKey.isEmpty ? "API Key 已清除" : "API Key 已安全保存"
        } catch { aiStatus = error.localizedDescription }
    }

    private func testDeepSeek() async {
        isTestingAI = true; defer { isTestingAI = false }
        do {
            let response = try await DeepSeekService.request(prompt: "请只回复：DeepSeek 连接成功", apiKey: deepSeekKey)
            aiStatus = "连接成功：\(response.prefix(120))"
        } catch { aiStatus = error.localizedDescription }
    }

    private func syncWebDAV() async {
        await syncCoordinator.syncManual(context: modelContext)
        refreshNotificationsToggleFromStore()
        error = nil
    }

    private func pullWebDAV(mode: WebDAVReadMode) async {
        await syncCoordinator.pullFromWebDAV(context: modelContext, mode: mode)
        refreshNotificationsToggleFromStore()
        error = nil
    }

    private func refreshNotificationsToggleFromStore() {
        let updated = preferences.first?.notificationsEnabled ?? true
        guard settings.notificationsEnabled != updated else { return }
        didLoadPreferences = false
        settings.notificationsEnabled = updated
        didLoadPreferences = true
    }
}

struct LocalDataStatsView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var snapshot: LocalStorageSnapshot?
    @State private var isLoading = false
    @State private var error: String?

    var body: some View {
        List {
            if let snapshot {
                Section("存储空间占用") {
                    LabeledContent("本机总占用") {
                        Text(snapshot.formattedTotalSize)
                            .fontWeight(.semibold)
                    }
                    LabeledContent("本机数据库", value: snapshot.formattedDatabaseSize)
                    LabeledContent("药品说明书 PDF", value: "\(snapshot.instructionPDFCount) 份 · \(snapshot.formattedPDFSize)")
                    if snapshot.orphanOrOtherFileCount > 0 {
                        LabeledContent("其他 / 未引用文件", value: "\(snapshot.orphanOrOtherFileCount) 个 · \(snapshot.formattedOrphanOrOtherFileSize)")
                    }
                }
                Section("本机记录数量") {
                    LabeledContent("药品库", value: "\(snapshot.activeDrugCount) 种")
                    LabeledContent("活动提醒计划", value: "\(snapshot.activeScheduleCount) 条")
                    LabeledContent("已归档计划", value: "\(snapshot.archivedScheduleCount) 条")
                    LabeledContent("服药打卡记录", value: "\(snapshot.takenLogCount) 次")
                    if snapshot.otherLogCount > 0 {
                        LabeledContent("其他状态打卡", value: "\(snapshot.otherLogCount) 条")
                    }
                    LabeledContent("库存入库批次", value: "\(snapshot.activeTraceCount) 条")
                    LabeledContent("就诊病历（仅本机）", value: "\(snapshot.caseRecordCount) 条")
                    LabeledContent("有效记录合计") {
                        Text("\(snapshot.activeRecordTotal) 条")
                            .fontWeight(.semibold)
                    }
                }
                if snapshot.tombstoneRecordTotal > 0 {
                    Section {
                        if snapshot.cancelledLogCount > 0 {
                            LabeledContent("已取消打卡", value: "\(snapshot.cancelledLogCount) 条")
                        }
                        if snapshot.deletedDrugCount > 0 {
                            LabeledContent("已删除药品标记", value: "\(snapshot.deletedDrugCount) 条")
                        }
                        if snapshot.deletedScheduleCount > 0 {
                            LabeledContent("已删除计划标记", value: "\(snapshot.deletedScheduleCount) 条")
                        }
                        if snapshot.deletedTraceCount > 0 {
                            LabeledContent("已删除入库批次标记", value: "\(snapshot.deletedTraceCount) 条")
                        }
                    } header: {
                        Text("同步保留标记")
                    } footer: {
                        Text("已取消的打卡和已删除的记录会以轻量标记保留，以便 WebDAV 同步时将取消或删除同步到其他设备。")
                    }
                }
                Section {
                    LabeledContent("统计时间", value: snapshot.measuredAt.formatted(date: .abbreviated, time: .standard))
                }
            } else if error == nil {
                ProgressView("正在统计本机数据…")
                    .frame(maxWidth: .infinity)
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .nativeGroupedListStyle()
        .navigationTitle("本地数据量")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { Task { await loadStats() } } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .disabled(isLoading)
            }
        }
        .refreshable { await loadStats() }
        .task { await loadStats() }
    }

    private func loadStats() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let container = modelContext.container
        do {
            snapshot = try await LocalStorageService.measure(container: container)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct DataPrivacyView: View {
    var body: some View {
        List {
            Section("本机数据") {
                Label("数据默认保存在本机", systemImage: "iphone.gen3")
                Text("提醒、药品、打卡记录和病历默认保存在此设备。未开启自动同步时，应用不会自动上传数据。")
                    .font(.subheadline).foregroundStyle(.secondary)
                NavigationLink {
                    LocalDataStatsView()
                } label: {
                    Label("查看本地数据量", systemImage: "internaldrive")
                }
            }
            Section("WebDAV 同步") {
                Text("配置 WebDAV 后，你可以手动同步、只读拉取，或开启“每天自动同步 WebDAV”（按尽力而为策略在设定时间后触发，不保证后台准点执行）。药品、提醒、打卡、通知开关及说明书 PDF 会上传到你配置的服务器；病历不会同步。建议使用 HTTPS 和专用应用密码。")
                    .font(.subheadline).foregroundStyle(.secondary)
                Label("WebDAV 密码保存在系统钥匙串", systemImage: "key.horizontal")
            }
        }
        .nativeGroupedListStyle()
        .navigationTitle("数据与隐私")
    }
}

struct AboutView: View {
    var body: some View {
        List {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Concenter").font(.headline)
                        Text("用药管理与提醒").font(.subheadline).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "cross.case.fill").font(.title2).foregroundStyle(.tint)
                }
                .padding(.vertical, 8)
            }
            Section("版本") {
                LabeledContent("版本号", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.1.0")
                LabeledContent("构建版本", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-")
            }
        }
        .nativeGroupedListStyle()
        .navigationTitle("关于")
    }
}

struct AdherenceHistoryView: View {
    @Query(sort: \LocalSchedule.reminderTime) private var schedules: [LocalSchedule]
    @Query private var logs: [LocalIntakeLog]

    private var scheduleByID: [Int: LocalSchedule] {
        Dictionary(schedules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private var takenLogs: [LocalIntakeLog] {
        logs.filter(\.isTaken).sorted { $0.date > $1.date }
    }

    private func adherence(lastDays days: Int) -> (taken: Int, expected: Int) {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let activeSchedules = schedules.filter { $0.deletedAt == nil && !$0.isArchived }
        var expectedTotal = 0
        var takenTotal = 0
        for offset in 0..<days {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { continue }
            let dayString = ISO8601DateFormatter.concenterDate.string(from: day)
            let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            let daySchedules = activeSchedules.filter { s in
                (s.weekdaySet.isEmpty || s.weekdaySet.contains(weekday)) &&
                (s.startDate == nil || s.startDate! <= dayString) &&
                (s.endDate == nil || s.endDate! >= dayString)
            }
            expectedTotal += daySchedules.count
            for s in daySchedules {
                let didTake = takenLogs.contains { $0.scheduleID == s.id && calendar.isDate($0.date, inSameDayAs: day) }
                if didTake { takenTotal += 1 }
            }
        }
        return (takenTotal, expectedTotal)
    }

    private var streakDays: Int {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let activeSchedules = schedules.filter { $0.deletedAt == nil && !$0.isArchived }
        var streak = 0
        for offset in 0..<365 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else { break }
            let dayString = ISO8601DateFormatter.concenterDate.string(from: day)
            let weekday = (calendar.component(.weekday, from: day) + 5) % 7 + 1
            let daySchedules = activeSchedules.filter { s in
                (s.weekdaySet.isEmpty || s.weekdaySet.contains(weekday)) &&
                (s.startDate == nil || s.startDate! <= dayString) &&
                (s.endDate == nil || s.endDate! >= dayString)
            }
            if daySchedules.isEmpty { continue }
            let allTaken = daySchedules.allSatisfy { s in
                takenLogs.contains { $0.scheduleID == s.id && calendar.isDate($0.date, inSameDayAs: day) }
            }
            if allTaken {
                streak += 1
            } else if offset == 0 {
                // Today might not be finished yet; check starting from yesterday.
                continue
            } else {
                break
            }
        }
        return streak
    }

    private func rateText(_ stats: (taken: Int, expected: Int)) -> String {
        guard stats.expected > 0 else { return "暂无计划" }
        let pct = (Double(stats.taken) / Double(stats.expected) * 100).rounded()
        return "\(Int(pct))%（\(stats.taken)/\(stats.expected)）"
    }

    var body: some View {
        let week = adherence(lastDays: 7)
        let month = adherence(lastDays: 30)
        List {
            Section("服药依从性") {
                LabeledContent("近 7 天依从率", value: rateText(week))
                LabeledContent("近 30 天依从率", value: rateText(month))
                LabeledContent("连续全勤天数", value: "\(streakDays) 天")
                LabeledContent("累计已服打卡", value: "\(takenLogs.count) 次")
            }
            Section("最近打卡记录") {
                if takenLogs.isEmpty {
                    ContentUnavailableView("暂无打卡记录", systemImage: "checkmark.circle", description: Text("在日历页或通知栏完成服药打卡后会显示在这里"))
                }
                ForEach(takenLogs.prefix(100)) { log in
                    let schedule = scheduleByID[log.scheduleID]
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(schedule?.drugName ?? "用药计划 #\(log.scheduleID)")
                                .fontWeight(.medium)
                            Text(log.dosage ?? schedule?.dosage ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(log.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .nativeGroupedListStyle()
        .navigationTitle("打卡历史与依从性")
    }
}

enum InitialPermissionService {
    static func requestInitialPermissions() async {
        _ = await ReminderService.requestPermission()
        await triggerNetworkPermissionPrompt()
    }

    static func triggerNetworkPermissionPrompt() async {
        guard let url = URL(string: "https://captive.apple.com/hotspot-detect.html") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 5
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        _ = try? await URLSession.shared.data(for: request)
    }

    static func notificationStatusDescription() async -> String {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return "已开启"
        case .denied: return "已拒绝（可在系统设置中开启）"
        case .notDetermined: return "未请求"
        @unknown default: return "未知"
        }
    }
}

#if os(macOS)
private struct PDFKitRepresentedView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document?.documentURL != url {
            nsView.document = PDFDocument(url: url)
        }
    }
}
#else
private struct PDFKitRepresentedView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = PDFDocument(url: url)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            uiView.document = PDFDocument(url: url)
        }
    }
}
#endif

struct InstructionPDFViewer: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let fileURL: URL

    var body: some View {
        NavigationStack {
            Group {
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    PDFKitRepresentedView(url: fileURL)
                        .ignoresSafeArea(edges: .bottom)
                } else {
                    ContentUnavailableView("无法打开说明书", systemImage: "doc.questionmark", description: Text("本地说明书 PDF 文件不存在或已被移除。"))
                }
            }
            .navigationTitle(title)
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: fileURL) {
                            Label("分享", systemImage: "square.and.arrow.up")
                        }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 760)
        #endif
    }
}

struct BatchInstructionImportView: View {
    private struct StagedPDF: Identifiable {
        let id = UUID()
        let originalFilename: String
        let stagedURL: URL
        var matchedDrugID: Int?
        var matchReason: String
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \LocalDrug.name) private var localDrugs: [LocalDrug]

    @State private var stagedFiles: [StagedPDF] = []
    @State private var showingPicker = false
    @State private var isImporting = false
    @State private var resultMessage: String?
    @State private var error: String?

    private var activeDrugs: [LocalDrug] {
        localDrugs.filter { $0.deletedAt == nil }
    }

    private var matchedCount: Int {
        stagedFiles.filter { $0.matchedDrugID != nil }.count
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        showingPicker = true
                    } label: {
                        Label(stagedFiles.isEmpty ? "选择多个说明书 PDF" : "重新选择 PDF 文件", systemImage: "doc.on.doc")
                            .frame(maxWidth: .infinity)
                    }
                    .concenterPrimaryButton()
                    .disabled(isImporting)
                } footer: {
                    Text("可一次选择多份说明书 PDF，系统会按文件名自动匹配药品库中的商品名、通用名称或批准文号；你也可以手动调整对应药品。")
                }

                if !stagedFiles.isEmpty {
                    Section("已选文件（已匹配 \(matchedCount) / \(stagedFiles.count)）") {
                        ForEach($stagedFiles) { $item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Image(systemName: item.matchedDrugID == nil ? "doc.badge.ellipsis" : "doc.fill")
                                        .foregroundStyle(item.matchedDrugID == nil ? .orange : .teal)
                                    Text(item.originalFilename)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                }
                                Picker("对应药品", selection: $item.matchedDrugID) {
                                    Text("跳过（不导入）").tag(Optional<Int>.none)
                                    ForEach(activeDrugs, id: \.id) { drug in
                                        Text(drug.displayName + (drug.specification.map { " (\($0))" } ?? ""))
                                            .tag(Optional(drug.id))
                                    }
                                }
                                .font(.caption)
                                Text(item.matchReason)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    Section {
                        Button {
                            Task { await performBatchImport() }
                        } label: {
                            HStack {
                                if isImporting {
                                    ProgressView().controlSize(.small)
                                    Text("正在导入…")
                                } else {
                                    Label("开始导入（\(matchedCount) 份）", systemImage: "square.and.arrow.down.on.square")
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .concenterPrimaryButton()
                        .disabled(isImporting || matchedCount == 0)
                    }
                }

                if let resultMessage {
                    Section { Text(resultMessage).foregroundStyle(.teal) }
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .nativeGroupedListStyle()
            .navigationTitle("批量导入说明书")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        cleanupStagedFiles()
                        dismiss()
                    }
                }
            }
            .fileImporter(isPresented: $showingPicker, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
                handlePickedFiles(result)
            }
            .onDisappear { cleanupStagedFiles() }
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 580)
        #endif
    }

    private func handlePickedFiles(_ result: Result<[URL], Error>) {
        error = nil
        resultMessage = nil
        do {
            let urls = try result.get()
            guard !urls.isEmpty else { return }
            cleanupStagedFiles()
            let stageDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("concenter-batch-pdf-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)

            var items: [StagedPDF] = []
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let data = try Data(contentsOf: url)
                let stagedURL = stageDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
                try data.write(to: stagedURL, options: .atomic)
                let (matchedID, reason) = autoMatchDrug(forFilename: url.lastPathComponent)
                items.append(StagedPDF(
                    originalFilename: url.lastPathComponent,
                    stagedURL: stagedURL,
                    matchedDrugID: matchedID,
                    matchReason: reason
                ))
            }
            stagedFiles = items
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func normalizeForMatch(_ text: String) -> String {
        var s = text.lowercased()
            .replacingOccurrences(of: ".pdf", with: "")
            .replacingOccurrences(of: "说明书", with: "")
        // Strip trailing duplicate suffixes like (1), （1）, _1
        if let regex = try? NSRegularExpression(pattern: #"[（(]\s*\d+\s*[)）]$"#) {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        let removeChars = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return s.unicodeScalars.filter { !removeChars.contains($0) }.map(String.init).joined()
    }

    private func autoMatchDrug(forFilename filename: String) -> (Int?, String) {
        let stem = normalizeForMatch(filename)
        guard !stem.isEmpty else { return (nil, "文件名无法识别，请手动选择") }

        let drugs = activeDrugs
        // 1. Exact tradeName or name match
        if let exact = drugs.first(where: {
            let trade = normalizeForMatch($0.tradeName ?? "")
            let name = normalizeForMatch($0.name)
            return (!trade.isEmpty && trade == stem) || (!name.isEmpty && name == stem)
        }) {
            return (exact.id, "自动精确匹配：\(exact.displayName)")
        }
        // 2. Filename contains tradeName or name (prefer longer match)
        let contained = drugs.compactMap { drug -> (LocalDrug, Int)? in
            let trade = normalizeForMatch(drug.tradeName ?? "")
            let name = normalizeForMatch(drug.name)
            var best = 0
            if trade.count >= 2 && stem.contains(trade) { best = max(best, trade.count) }
            if name.count >= 2 && stem.contains(name) { best = max(best, name.count) }
            if let approval = drug.approvalNumber.map(normalizeForMatch), approval.count >= 6, stem.contains(approval) {
                best = max(best, approval.count)
            }
            return best > 0 ? (drug, best) : nil
        }.max(by: { $0.1 < $1.1 })
        if let match = contained?.0 {
            return (match.id, "自动包含匹配：\(match.displayName)")
        }
        // 3. Drug name or tradeName contains filename stem
        if stem.count >= 2, let reverse = drugs.first(where: {
            let trade = normalizeForMatch($0.tradeName ?? "")
            let name = normalizeForMatch($0.name)
            return (!trade.isEmpty && trade.contains(stem)) || (!name.isEmpty && name.contains(stem))
        }) {
            return (reverse.id, "自动模糊匹配：\(reverse.displayName)")
        }
        return (nil, "未找到匹配药品，请手动选择或跳过")
    }

    private func performBatchImport() async {
        error = nil
        resultMessage = nil
        isImporting = true
        defer { isImporting = false }

        do {
            let destination = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("DrugInstructions", isDirectory: true)
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

            let drugsByID = Dictionary(uniqueKeysWithValues: activeDrugs.map { ($0.id, $0) })
            var importedCount = 0
            var createdPaths: [String] = []
            var oldPathsToDelete: [String] = []

            for item in stagedFiles {
                guard let drugID = item.matchedDrugID, let drug = drugsByID[drugID] else { continue }
                let data = try Data(contentsOf: item.stagedURL)
                let targetURL = destination.appendingPathComponent("\(drug.id)-\(UUID().uuidString)-\(item.originalFilename)")
                try data.write(to: targetURL, options: .atomic)
                createdPaths.append(targetURL.path)
                if let oldPath = InstructionPDFStore.resolvePath(drug.instructionPDFURL), oldPath != targetURL.path {
                    oldPathsToDelete.append(oldPath)
                }
                drug.instructionPDFURL = InstructionPDFStore.storageValue(for: targetURL)
                drug.updatedAt = .now
                importedCount += 1
            }

            do {
                try modelContext.save()
            } catch {
                modelContext.rollback()
                for path in createdPaths { try? FileManager.default.removeItem(atPath: path) }
                throw error
            }
            for oldPath in Set(oldPathsToDelete) {
                try? FileManager.default.removeItem(atPath: oldPath)
            }
            cleanupStagedFiles()
            stagedFiles = []
            resultMessage = "已成功批量导入 \(importedCount) 份药品说明书 PDF。"
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func cleanupStagedFiles() {
        let dirs = Set(stagedFiles.map { $0.stagedURL.deletingLastPathComponent() })
        for dir in dirs {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

struct OnboardingView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(WebDAVSyncCoordinator.self) private var syncCoordinator
    @Query private var preferences: [LocalPreferences]
    var onComplete: () -> Void

    @State private var step = 0
    @State private var notificationStatus = "检查中…"
    @State private var networkRequested = false

    @State private var notificationsEnabled = true
    @State private var drugInteractionEnabled = true
    @State private var deepSeekKey = ""
    @State private var webDAVURL = ""
    @State private var webDAVUsername = ""
    @State private var webDAVPassword = ""
    @State private var webDAVRemotePath = "Concenter/concenter-sync.json"
    @State private var webDAVAutoSyncEnabled = false
    @State private var webDAVAutoSyncTime = WebDAVAutoSyncSchedule.date(from: WebDAVAutoSyncSchedule.defaultTime)
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ProgressView(value: Double(step + 1), total: 3)
                    .tint(.teal)
                    .padding(.horizontal)
                    .padding(.top, 8)

                Group {
                    if step == 0 {
                        welcomeStep
                    } else if step == 1 {
                        permissionsStep
                    } else {
                        settingsStep
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let error {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                        .padding(.bottom, 6)
                }

                Divider()
                HStack {
                    if step > 0 {
                        Button("上一步") {
                            withAnimation { step -= 1 }
                        }
                        .concenterSecondaryButton()
                    } else {
                        Button("跳过引导") {
                            onComplete()
                        }
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if step < 2 {
                        Button("下一步") {
                            withAnimation { step += 1 }
                        }
                        .concenterPrimaryButton()
                    } else {
                        Button("保存并开始使用") {
                            saveAndFinish()
                        }
                        .concenterPrimaryButton()
                    }
                }
                .padding()
            }
            .navigationTitle(step == 0 ? "欢迎使用 Concenter" : (step == 1 ? "权限配置" : "初始设置（可选）"))
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .task {
                await loadInitialState()
            }
        }
    }

    private var welcomeStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 10) {
                    Image(systemName: "pills.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(.teal)
                    Text("Concenter 用药管理")
                        .font(.title2.bold())
                    Text("本地优先的个人用药提醒、血药浓度模拟与病历记录工具。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 12)

                onboardingRow(icon: "calendar.badge.clock", title: "日历打卡与当日临时用药",
                              detail: "管理长期常用药与单日临时用药，支持补打卡与精准取消。")
                onboardingRow(icon: "chart.xyaxis.line", title: "浓度曲线与 DeepSeek 定制",
                              detail: "支持左右滑动浏览前后 7 天浓度曲线，并可将说明书药代动力学发送给 DeepSeek 定制专属曲线。")
                onboardingRow(icon: "doc.richtext", title: "药品库、说明书 PDF 与病历",
                              detail: "支持 CSV/XLSX 导入药品与病历、批量导入及内置查看说明书 PDF。")
                onboardingRow(icon: "lock.shield", title: "本机优先与 WebDAV 同步",
                              detail: "所有数据默认仅保存在本机，密码与 API Key 存储在系统钥匙串。")
            }
            .padding()
        }
    }

    private func onboardingRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.teal)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var permissionsStep: some View {
        Form {
            Section {
                LabeledContent("通知权限状态", value: notificationStatus)
                Button("请求用药通知权限", systemImage: "bell.badge") {
                    Task {
                        _ = await ReminderService.requestPermission()
                        notificationStatus = await InitialPermissionService.notificationStatusDescription()
                    }
                }
            } header: {
                Text("用药通知权限")
            } footer: {
                Text("用于在设定的服药时间准时推送本地提醒，不依赖网络。")
            }

            Section {
                LabeledContent("网络权限请求", value: networkRequested ? "已触发" : "未触发")
                Button("触发网络权限请求", systemImage: "network") {
                    Task {
                        await InitialPermissionService.triggerNetworkPermissionPrompt()
                        networkRequested = true
                    }
                }
            } header: {
                Text("网络访问权限")
            } footer: {
                Text("仅在你使用 WebDAV 跨设备同步或 DeepSeek 药物分析/曲线定制时需要联网。")
            }
        }
    }

    private var settingsStep: some View {
        Form {
            Section("基础偏好") {
                Toggle("开启用药通知", isOn: $notificationsEnabled)
                Toggle("自动分析药物相互作用", isOn: $drugInteractionEnabled)
            }
            Section {
                SecureField("DeepSeek API Key（可选）", text: $deepSeekKey)
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    #endif
            } header: {
                Text("DeepSeek AI（可选）")
            } footer: {
                Text("用于自动检查药物相互作用与根据说明书定制药代曲线，保存在系统钥匙串。可稍后在「我的 → 通知与同步」填写。")
            }
            Section {
                TextField("WebDAV 地址（https://…）", text: $webDAVURL)
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never).keyboardType(.URL)
                    #endif
                TextField("用户名", text: $webDAVUsername)
                SecureField("密码 / 应用专用密码", text: $webDAVPassword)
                TextField("远程文件路径", text: $webDAVRemotePath)
                Toggle("开启每天自动同步", isOn: $webDAVAutoSyncEnabled)
                    .disabled(webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if webDAVAutoSyncEnabled && !webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DatePicker("每日同步时间", selection: $webDAVAutoSyncTime, displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("WebDAV 跨设备同步（可选）")
            } footer: {
                Text("如暂不需要跨设备同步可直接留空，点击右下角「保存并开始使用」即可。")
            }
        }
    }

    private func loadInitialState() async {
        notificationStatus = await InitialPermissionService.notificationStatusDescription()
        if let pref = preferences.first {
            notificationsEnabled = pref.notificationsEnabled
            drugInteractionEnabled = pref.drugInteractionCheckEnabled
            webDAVURL = pref.webDAVURL
            webDAVUsername = pref.webDAVUsername
            webDAVRemotePath = pref.webDAVRemotePath.isEmpty ? "Concenter/concenter-sync.json" : pref.webDAVRemotePath
            webDAVAutoSyncEnabled = pref.webDAVAutoSyncEnabled
            webDAVAutoSyncTime = WebDAVAutoSyncSchedule.date(from: pref.webDAVAutoSyncTime)
        }
        deepSeekKey = CredentialVault.load(account: "deepseek-api-key")
        let account = webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines) + "|" +
            webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
        webDAVPassword = account == "|" ? "" : CredentialVault.load(account: account)
    }

    private func saveAndFinish() {
        error = nil
        do {
            let trimmedKey = deepSeekKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                try CredentialVault.save(trimmedKey, account: "deepseek-api-key")
            }
            let trimmedURL = webDAVURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedUser = webDAVUsername.trimmingCharacters(in: .whitespacesAndNewlines)
            let trimmedPath = webDAVRemotePath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if !trimmedURL.isEmpty && !webDAVPassword.isEmpty {
                let account = trimmedURL + "|" + trimmedUser
                try CredentialVault.save(webDAVPassword, account: account)
            }
            let pref = preferences.first ?? LocalPreferences()
            let now = Date.now
            pref.notificationsEnabled = notificationsEnabled
            pref.notificationsUpdatedAt = now
            pref.drugInteractionCheckEnabled = drugInteractionEnabled
            if !trimmedURL.isEmpty {
                pref.webDAVURL = trimmedURL
                pref.webDAVUsername = trimmedUser
                pref.webDAVRemotePath = trimmedPath.isEmpty ? "Concenter/concenter-sync.json" : trimmedPath
                pref.webDAVAutoSyncEnabled = webDAVAutoSyncEnabled
                let comps = Calendar.current.dateComponents([.hour, .minute], from: webDAVAutoSyncTime)
                pref.webDAVAutoSyncTime = WebDAVAutoSyncSchedule.formatTime(hour: comps.hour ?? 21, minute: comps.minute ?? 0)
            }
            pref.updatedAt = now
            if preferences.first == nil { modelContext.insert(pref) }
            try modelContext.save()
            syncCoordinator.configureSchedule(context: modelContext)
            onComplete()
        } catch {
            modelContext.rollback()
            self.error = error.localizedDescription
        }
    }
}

extension Color {
    init(uiColorOrNS color: PlatformColor) { self.init(platformColor: color) }
}

extension View {
    @ViewBuilder func nativeGroupedListStyle() -> some View {
        #if os(iOS)
        self.listStyle(.insetGrouped)
        #else
        self.listStyle(.inset)
        #endif
    }

    @ViewBuilder func concenterGlassCard(tint: Color = .teal) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        #if os(iOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            self
                .glassEffect(.regular.tint(tint.opacity(0.14)), in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(tint.opacity(0.18), lineWidth: 1))
        }
        #else
        self
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.stroke(tint.opacity(0.18), lineWidth: 1))
        #endif
    }

    @ViewBuilder func concenterPrimaryButton() -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glassProminent).tint(.teal)
        } else {
            self.buttonStyle(.borderedProminent).tint(.teal)
        }
        #else
        self.buttonStyle(.borderedProminent).tint(.teal)
        #endif
    }

    @ViewBuilder func concenterSecondaryButton() -> some View {
        #if os(iOS) || os(macOS)
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
        #else
        self.buttonStyle(.bordered)
        #endif
    }

    func concenterTag(color: Color) -> some View {
        self
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder func concenterDismissableKeyboard() -> some View {
        #if os(iOS)
        self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    .fontWeight(.semibold)
                }
            }
        #else
        self
        #endif
    }
}


#if os(macOS)
import AppKit
typealias PlatformColor = NSColor
private extension Color { init(platformColor: NSColor) { self.init(nsColor: platformColor) } }
#else
import UIKit
typealias PlatformColor = UIColor
private extension Color { init(platformColor: UIColor) { self.init(uiColor: platformColor) } }
#endif

#Preview { ContentView().environment(WebDAVSyncCoordinator()) }
