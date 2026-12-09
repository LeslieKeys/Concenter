import Foundation
import SwiftData

struct InteractionAssessment {
    var medications: [String]
    var response: String
    var createdAt: Date
}

enum InteractionPreference {
    @MainActor static func enabled(context: ModelContext) -> Bool {
        (try? context.fetch(FetchDescriptor<LocalPreferences>()).first?.drugInteractionCheckEnabled) ?? true
    }
}

enum DrugInteractionService {
    static func activeMedicationNames(excludingScheduleID: Int? = nil, context: ModelContext, on date: Date = .now) throws -> [String] {
        let todayString = ISO8601DateFormatter.concenterDate.string(from: date)
        let schedules = try context.fetch(FetchDescriptor<LocalSchedule>()).filter { s in
            s.deletedAt == nil && !s.isArchived && s.id != excludingScheduleID &&
            (s.startDate == nil || s.startDate! <= todayString) &&
            (s.endDate == nil || s.endDate! >= todayString)
        }
        return Array(Set(schedules.map { $0.drugName.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })).sorted()
    }

    static func assess(newDrugName: String, excludingScheduleID: Int? = nil, context: ModelContext, apiKey: String) async throws -> InteractionAssessment? {
        let trimmed = newDrugName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let existingNames = try activeMedicationNames(excludingScheduleID: excludingScheduleID, context: context)
            .filter { $0.localizedCaseInsensitiveCompare(trimmed) != .orderedSame }
        guard !existingNames.isEmpty else { return nil }
        let medications = existingNames + [trimmed]
        let prompt = "请筛查以下患者正在使用的药物与新添加药物之间已知的临床重要相互作用。请简要分级并说明相互作用机制、可能风险、需要向医生或药师确认的信息；明确指出资料不足，不给出停药或自行调整剂量指令。药物列表：\(medications.joined(separator: "、"))。此结果仅作安全提示，不构成诊断或治疗建议。"
        let response = try await DeepSeekService.request(prompt: prompt, apiKey: apiKey)
        return InteractionAssessment(medications: medications, response: response, createdAt: .now)
    }
}

@MainActor @Observable final class DrugInteractionCoordinator {
    private struct PendingCheck {
        let drugName: String
        let dedupeKey: String
        let excludingScheduleID: Int?
    }

    var assessment: InteractionAssessment?
    var error: String?
    var isChecking = false

    private var completedKeys: Set<String> = []
    private var queuedKeys: Set<String> = []
    private var pendingChecks: [PendingCheck] = []
    private var queuedAssessments: [InteractionAssessment] = []
    private var drainTask: Task<Void, Never>?

    func autoCheck(_ drug: LocalDrug, context: ModelContext) async {
        enqueue(drugName: drug.displayName, dedupeKey: "drug-\(drug.id)", excludingScheduleID: nil, context: context)
    }

    func autoCheck(schedule: LocalSchedule, context: ModelContext) async {
        enqueue(drugName: schedule.drugName, dedupeKey: "schedule-\(schedule.id)", excludingScheduleID: schedule.id, context: context)
    }

    func dismissCurrentAlert() {
        error = nil
        if !queuedAssessments.isEmpty {
            assessment = queuedAssessments.removeFirst()
        } else {
            assessment = nil
        }
    }

    private func enqueue(drugName: String, dedupeKey: String, excludingScheduleID: Int?, context: ModelContext) {
        let activeMeds = (try? DrugInteractionService.activeMedicationNames(excludingScheduleID: excludingScheduleID, context: context)) ?? []
        let fingerprint = activeMeds.joined(separator: "|")
        let fullDedupeKey = "\(dedupeKey)|\(fingerprint)"
        guard !completedKeys.contains(fullDedupeKey), !queuedKeys.contains(fullDedupeKey) else { return }
        guard InteractionPreference.enabled(context: context) else { return }
        let key = CredentialVault.load(account: "deepseek-api-key").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }

        queuedKeys.insert(fullDedupeKey)
        pendingChecks.append(PendingCheck(drugName: drugName, dedupeKey: fullDedupeKey, excludingScheduleID: excludingScheduleID))
        startDrainingIfNeeded(context: context)
    }

    private func startDrainingIfNeeded(context: ModelContext) {
        guard drainTask == nil else { return }
        drainTask = Task { [weak self] in
            defer {
                self?.isChecking = false
                self?.drainTask = nil
            }
            while let self, !self.pendingChecks.isEmpty {
                let next = self.pendingChecks.removeFirst()
                self.isChecking = true
                let key = CredentialVault.load(account: "deepseek-api-key").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, InteractionPreference.enabled(context: context) else {
                    self.queuedKeys.remove(next.dedupeKey)
                    continue
                }
                do {
                    let result = try await DrugInteractionService.assess(
                        newDrugName: next.drugName,
                        excludingScheduleID: next.excludingScheduleID,
                        context: context,
                        apiKey: key
                    )
                    self.queuedKeys.remove(next.dedupeKey)
                    self.completedKeys.insert(next.dedupeKey)
                    if let result {
                        if self.assessment == nil {
                            self.assessment = result
                        } else {
                            self.queuedAssessments.append(result)
                        }
                    }
                } catch {
                    // Do not record in completedKeys on failure so future attempts can retry.
                    self.queuedKeys.remove(next.dedupeKey)
                    self.error = error.localizedDescription
                }
            }
        }
    }
}
