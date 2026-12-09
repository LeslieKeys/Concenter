import WidgetKit
import SwiftUI
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

struct MedicationLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MedicationReminderAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(Color(.systemBackground).opacity(0.88))
                .activitySystemActionForegroundColor(.teal)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Image(systemName: context.state.isAllTaken ? "checkmark.seal.fill" : "pills.fill")
                            .font(.title3)
                            .foregroundStyle(context.state.isAllTaken ? .green : .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("今日服药提醒")
                                .font(.headline)
                                .lineLimit(1)
                            Text("已服用 \(context.state.takenCount) / \(context.state.totalCount)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.state.nextReminderTime)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(context.state.isAllTaken ? .green : .teal)
                        countdownLabel(context: context)
                            .font(.caption2)
                            .foregroundStyle(context.state.isAllTaken ? .green : (context.state.targetDate <= .now ? .orange : .secondary))
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(
                            value: Double(context.state.takenCount),
                            total: Double(max(1, context.state.totalCount))
                        )
                        .tint(context.state.isAllTaken ? .green : .teal)
                        HStack {
                            Text(context.state.isAllTaken ? "今日全部药物已完成服用" : "请按时服药，打开 Concenter 查看详情")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(context.state.takenCount)/\(context.state.totalCount)")
                                .font(.caption2.monospacedDigit().weight(.semibold))
                                .foregroundStyle(context.state.isAllTaken ? .green : .teal)
                        }
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: context.state.isAllTaken ? "checkmark.circle.fill" : "pills.fill")
                    .foregroundStyle(context.state.isAllTaken ? .green : (context.state.targetDate <= .now ? .orange : .teal))
            } compactTrailing: {
                Text("\(context.state.takenCount)/\(context.state.totalCount)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(context.state.isAllTaken ? .green : (context.state.targetDate <= .now ? .orange : .teal))
            } minimal: {
                Text("\(context.state.takenCount)/\(context.state.totalCount)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(context.state.isAllTaken ? .green : (context.state.targetDate <= .now ? .orange : .teal))
            }
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<MedicationReminderAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill((context.state.isAllTaken ? Color.green : Color.teal).opacity(0.16))
                        .frame(width: 40, height: 40)
                    Image(systemName: context.state.isAllTaken ? "checkmark.seal.fill" : "pills.fill")
                        .font(.title3)
                        .foregroundStyle(context.state.isAllTaken ? .green : .teal)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("今日服药提醒")
                        .font(.headline)
                    countdownLabel(context: context)
                        .font(.caption)
                        .foregroundStyle(context.state.isAllTaken ? .green : (context.state.targetDate <= .now ? .orange : .secondary))
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(context.state.takenCount) / \(context.state.totalCount)")
                        .font(.title3.monospacedDigit().weight(.bold))
                        .foregroundStyle(context.state.isAllTaken ? .green : .teal)
                    Text("已服用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(
                value: Double(context.state.takenCount),
                total: Double(max(1, context.state.totalCount))
            )
            .tint(context.state.isAllTaken ? .green : .teal)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func countdownLabel(context: ActivityViewContext<MedicationReminderAttributes>) -> some View {
        if context.state.isAllTaken {
            Text("今日全部药物已服用")
        } else if context.state.targetDate > .now {
            HStack(spacing: 3) {
                Text("下次 \(context.state.nextReminderTime) · 倒计时")
                Text(timerInterval: Date.now...context.state.targetDate, countsDown: true)
                    .monospacedDigit()
            }
        } else {
            Text("已到 \(context.state.nextReminderTime) 服药时间")
        }
    }
}
#endif
