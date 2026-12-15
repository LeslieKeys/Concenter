import SwiftUI

struct WatchContentView: View {
    @Environment(WatchConnectivityStore.self) private var store
    @State private var pendingCancelItem: WatchMedicationItem?

    private var items: [WatchMedicationItem] { store.todayItems }
    private var untakenItems: [WatchMedicationItem] { items.filter { !$0.isTaken } }
    private var takenItems: [WatchMedicationItem] { items.filter(\.isTaken) }
    private var allDone: Bool { !items.isEmpty && untakenItems.isEmpty }

    var body: some View {
        NavigationStack {
            List {
                if !items.isEmpty {
                    Section {
                        progressHeader
                    }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
                }

                if items.isEmpty {
                    emptyStateSection
                } else {
                    if !untakenItems.isEmpty {
                        Section("待服用（\(untakenItems.count)）") {
                            ForEach(untakenItems) { item in
                                medicationRow(item)
                            }
                        }
                    }
                    if !takenItems.isEmpty {
                        Section("已服用（\(takenItems.count)）") {
                            ForEach(takenItems) { item in
                                medicationRow(item)
                            }
                        }
                    }
                }

                Section {
                    NavigationLink {
                        WatchAboutView()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("版本与同步")
                                    .font(.footnote.weight(.medium))
                                Text(store.appVersionDisplay)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Circle()
                                .fill(store.isPhoneReachable ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                        }
                    }
                    syncFooter
                        .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("今日用药")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        store.requestSyncFromPhone()
                    } label: {
                        Image(systemName: store.isSyncing ? "arrow.triangle.2.circlepath.circle.fill" : "arrow.clockwise")
                            .font(.caption)
                    }
                    .disabled(store.isSyncing)
                }
            }
            .confirmationDialog(
                "取消这次打卡？",
                isPresented: Binding(
                    get: { pendingCancelItem != nil },
                    set: { if !$0 { pendingCancelItem = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let item = pendingCancelItem {
                    Button("取消打卡", role: .destructive) {
                        store.toggleCheckIn(for: item)
                        pendingCancelItem = nil
                    }
                }
                Button("保留", role: .cancel) {
                    pendingCancelItem = nil
                }
            } message: {
                if let item = pendingCancelItem {
                    Text("\(item.drugName)（\(item.dosage)）将恢复为待服用状态，并同步回 iPhone。")
                }
            }
        }
    }

    private var progressHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(
                    allDone ? "今日全部完成" : "已服 \(takenItems.count) / \(items.count)",
                    systemImage: allDone ? "checkmark.seal.fill" : "pills.fill"
                )
                .font(.footnote.weight(.semibold))
                .foregroundStyle(allDone ? Color.green : Color.teal)
                Spacer()
            }
            ProgressView(value: Double(takenItems.count), total: Double(max(1, items.count)))
                .tint(allDone ? .green : .teal)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            (allDone ? Color.green : Color.teal).opacity(0.16),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var emptyStateSection: some View {
        VStack(spacing: 8) {
            Image(systemName: store.isSnapshotStaleDate ? "arrow.triangle.2.circlepath" : "pills.circle")
                .font(.title2)
                .foregroundStyle(.teal)
            Text(store.snapshot == nil ? "等待从 iPhone 同步" : (store.isSnapshotStaleDate ? "新的一天，正在等待同步" : "今日没有用药计划"))
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
            Text("在 iPhone 上打开 Concenter 即可自动同步今日用药列表。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("立即同步") {
                store.requestSyncFromPhone()
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .listRowBackground(Color.clear)
    }

    private func medicationRow(_ item: WatchMedicationItem) -> some View {
        Button {
            if item.isTaken {
                pendingCancelItem = item
            } else {
                store.toggleCheckIn(for: item)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.isTaken ? "checkmark.circle.fill" : symbol(for: item.icon))
                    .font(.title3)
                    .foregroundStyle(item.isTaken ? Color.green : Color.teal)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.drugName)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(item.isTaken ? .secondary : .primary)
                        .strikethrough(item.isTaken, color: .secondary)
                        .lineLimit(2)

                    HStack(spacing: 4) {
                        Text(item.reminderTime)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(item.isTaken ? Color.secondary : Color.teal)
                        Text("·")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Text(item.dosage)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if item.isTaken, let takenAt = item.takenAt {
                        Text("已服 \(takenAt.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.green)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
        }
    }

    private var syncFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let notice = store.statusNotice {
                Text(notice)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if let last = store.lastSyncedAt {
                Text("同步于 \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func symbol(for form: String) -> String {
        let value = form.lowercased()
        if ["喷", "气雾", "吸入", "inhaler", "spray"].contains(where: value.contains) { return "lungs.fill" }
        if ["滴眼", "滴鼻", "滴耳", "滴剂"].contains(where: value.contains) { return "drop.fill" }
        if ["注射", "针", "inject"].contains(where: value.contains) { return "syringe.fill" }
        if ["软膏", "乳膏", "外用", "贴"].contains(where: value.contains) { return "bandage.fill" }
        if ["糖浆", "口服液", "溶液", "液"].contains(where: value.contains) { return "waterbottle.fill" }
        if ["胶囊", "capsule", "片", "丸", "颗粒", "散"].contains(where: value.contains) { return "pills.fill" }
        return "cross.case.fill"
    }
}

struct WatchAboutView: View {
    @Environment(WatchConnectivityStore.self) private var store

    var body: some View {
        List {
            Section("应用版本") {
                LabeledContent("版本", value: store.appVersionShort)
                LabeledContent("构建号", value: store.appBuildNumber)
            }

            Section("同步状态") {
                LabeledContent("连接会话", value: store.sessionStateText)
                LabeledContent("iPhone 状态") {
                    Text(store.isPhoneReachable ? "在线" : "后台/离线")
                        .foregroundStyle(store.isPhoneReachable ? Color.green : Color.orange)
                }
                LabeledContent("今日计划", value: "\(store.todayItems.count) 条")
                if let last = store.lastSyncedAt {
                    LabeledContent("上次同步", value: last.formatted(date: .omitted, time: .shortened))
                } else {
                    LabeledContent("上次同步", value: "尚未同步")
                }
                if let err = store.lastErrorText {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
            }

            Section {
                Button {
                    store.requestSyncFromPhone()
                } label: {
                    Label(store.isSyncing ? "正在同步…" : "立即同步 iPhone 数据", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(store.isSyncing)
            }
        }
        .navigationTitle("关于 Concenter")
    }
}
