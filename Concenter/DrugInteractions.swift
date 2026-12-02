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
    static func assess(newDrug: LocalDrug, context: ModelContext, apiKey: String) async throws -> InteractionAssessment? {
        let schedules = try context.fetch(FetchDescriptor<LocalSchedule>()).filter { $0.deletedAt == nil && !$0.isArchived }
        let existingNames = Array(Set(schedules.map(\.drugName).filter { !$0.isEmpty })).sorted()
        guard !existingNames.isEmpty else { return nil }
        let medications = existingNames + [newDrug.displayName]
        let prompt = "请筛查以下患者正在使用的药物与新添加药物之间已知的临床重要相互作用。请简要分级并说明相互作用机制、可能风险、需要向医生或药师确认的信息；明确指出资料不足，不给出停药或自行调整剂量指令。药物列表：\(medications.joined(separator: "、"))。此结果仅作安全提示，不构成诊断或治疗建议。"
        let response = try await DeepSeekService.request(prompt: prompt, apiKey: apiKey)
        return InteractionAssessment(medications: medications, response: response, createdAt: .now)
    }
}

@MainActor @Observable final class DrugInteractionCoordinator {
    var assessment: InteractionAssessment?
    var error: String?
    var isChecking = false
    var pendingDrug: LocalDrug?
    private var checkedDrugIDs: Set<Int> = []

    func check(_ drug: LocalDrug, context: ModelContext) async {
        guard !checkedDrugIDs.contains(drug.id), !isChecking else { return }
        checkedDrugIDs.insert(drug.id)
        guard InteractionPreference.enabled(context: context) else { return }
        let key = CredentialVault.load(account: "deepseek-api-key")
        guard !key.isEmpty else { return }
        isChecking = true
        defer { isChecking = false }
        do { assessment = try await DrugInteractionService.assess(newDrug: drug, context: context, apiKey: key) }
        catch { self.error = error.localizedDescription }
    }

    func requestCheck(_ drug: LocalDrug, context: ModelContext) {
        guard !checkedDrugIDs.contains(drug.id), InteractionPreference.enabled(context: context) else { return }
        let schedules = (try? context.fetch(FetchDescriptor<LocalSchedule>())) ?? []
        guard schedules.contains(where: { $0.deletedAt == nil && !$0.isArchived }) else { return }
        pendingDrug = drug
    }

    func confirm(_ context: ModelContext) async {
        guard let drug = pendingDrug else { return }
        pendingDrug = nil
        await check(drug, context: context)
    }
}
