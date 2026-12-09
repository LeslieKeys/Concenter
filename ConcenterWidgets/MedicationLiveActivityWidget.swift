import WidgetKit
import SwiftUI
#if canImport(ActivityKit) && os(iOS)
import ActivityKit

struct MedicationLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: MedicationReminderAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(Color(.systemBackground).opacity(0.92))
                .activitySystemActionForegroundColor(.teal)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Image(systemName: context.state.isTaken ? "checkmark.circle.fill" : context.attributes.iconSymbol)
                            .font(.title3)
                            .foregroundStyle(context.state.isTaken ? .green : .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(context.attributes.drugName)
                                .font(.headline)
                                .lineLimit(1)
                            Text(context.attributes.dosage + (context.attributes.specification.isEmpty ? "" : " · \(context.attributes.specification)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.attributes.reminderTimeText)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(context.state.isTaken ? .green : .teal)
                        statusCountdown(context: context)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        if context.state.isTaken {
                            Label("已完成服药打卡", systemImage: "checkmark.seal.fill")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.green)
                        } else {
                            if context.state.remainingCountToday > 1 {
                                Text("今日待服 \(context.state.remainingCountToday) 次")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("点击右侧按钮立即打卡")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let url = checkInURL(scheduleID: context.attributes.scheduleID) {
                                Link(destination: url) {
                                    Label("已服打卡", systemImage: "checkmark.circle.fill")
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(.teal, in: Capsule())
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: context.state.isTaken ? "checkmark.circle.fill" : context.attributes.iconSymbol)
                    .foregroundStyle(context.state.isTaken ? .green : .teal)
            } compactTrailing: {
                if context.state.isTaken {
                    Text("已服")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.green)
                } else if context.state.targetDate > .now {
                    Text(timerInterval: Date.now...context.state.targetDate, countsDown: true)
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.teal)
                        .frame(maxWidth: 46)
                } else {
                    Text("请服药")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            } minimal: {
                Image(systemName: context.state.isTaken ? "checkmark.circle.fill" : context.attributes.iconSymbol)
                    .foregroundStyle(context.state.isTaken ? .green : (context.state.targetDate <= .now ? .orange : .teal))
            }
            .widgetURL(checkInURL(scheduleID: context.attributes.scheduleID))
        }
    }

    @ViewBuilder
    private func lockScreenView(context: ActivityViewContext<MedicationReminderAttributes>) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill((context.state.isTaken ? Color.green : Color.teal).opacity(0.15))
                    .frame(width: 42, height: 42)
                Image(systemName: context.state.isTaken ? "checkmark.circle.fill" : context.attributes.iconSymbol)
                    .font(.title3)
                    .foregroundStyle(context.state.isTaken ? .green : .teal)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(context.attributes.drugName)
                        .font(.headline)
                        .lineLimit(1)
                    Text(context.attributes.reminderTimeText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.teal)
                }
                Text(context.attributes.dosage + (context.attributes.specification.isEmpty ? "" : " · \(context.attributes.specification)"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                statusCountdown(context: context)
                    .font(.caption)
                    .foregroundStyle(context.state.isTaken ? .green : (context.state.targetDate <= .now ? .orange : .secondary))
            }
            Spacer()
            if !context.state.isTaken, let url = checkInURL(scheduleID: context.attributes.scheduleID) {
                Link(destination: url) {
                    Text("打卡")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.teal, in: Capsule())
                        .foregroundStyle(.white)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func statusCountdown(context: ActivityViewContext<MedicationReminderAttributes>) -> some View {
        if context.state.isTaken {
            Text("已服药")
        } else if context.state.targetDate > .now {
            HStack(spacing: 3) {
                Text("距服药")
                Text(timerInterval: Date.now...context.state.targetDate, countsDown: true)
                    .monospacedDigit()
            }
        } else {
            Text("已到服药时间")
        }
    }

    private func checkInURL(scheduleID: Int) -> URL? {
        URL(string: "concenter://checkin?scheduleID=\(scheduleID)")
    }
}
#endif
