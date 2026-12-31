import Foundation
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Model choice shortlist and catalog presentation")
struct ModelChoicePresentationTests {
    private func index() async -> ModelCatalogIndex {
        let catalog = ModelCatalog()
        catalog.load(entries: ModelChoiceOwnerAcceptance.entries())
        catalog.setDiscovered([.fal: ModelChoiceOwnerAcceptance.entries()])
        return await catalog.currentIndex(
            activation: ProviderActivation(active: [.init(provider: .fal, transport: .api)]))
    }

    @Test("The recommendation precedes three evidence-ranked alternatives from distinct families")
    func recommendationAndAlternatives() async throws {
        let index = await index()
        let ids = ProjectModelRouting.choices(for: .imageEdit,
            state: ModelSetupState(index: index, choices: ModelSetupChoices(), protectedIDs: []))
        let proposed = ModelChoiceOwnerAcceptance.recommended
        let alternatives = ProjectModelRouting.alternatives(to: proposed, for: .imageEdit, choices: ids, index: index)
        #expect(alternatives.count == 3)
        #expect(!alternatives.contains(proposed))
        #expect(Set(([proposed] + alternatives).compactMap { index.listing($0)?.identity.familyKey }).count == 3)
        let plan = ProjectModelChoicePlan(task: .imageEdit, modelIDs: ids, proposedID: proposed,
            currentID: ModelChoiceOwnerAcceptance.current, alternativeIDs: alternatives)
        let dialog = plan.dialog(reason: ModelChoiceOwnerAcceptance.reason,
            displayName: { ProjectModelRouting.displayName($0, index: index) }, listing: { index.listing($0) })
        guard case .modelChoice(let options, let rows, let shortlist) = dialog.sections[0].kind else {
            Issue.record("Model dialog did not build its host-owned row section"); return
        }
        #expect(shortlist == [proposed] + alternatives)
        #expect(options.count == 6 && rows.count == 6)
        #expect(Set(rows.map(\.title)).count == rows.count)
        let row = try #require(rows.first { $0.id == proposed })
        #expect(row.recommended && row.reason == ModelChoiceOwnerAcceptance.reason)
        #expect(row.strength?.isEmpty == false)
        #expect(row.price == "from 4 credits per image")
        #expect(rows.first { $0.id == ModelChoiceOwnerAcceptance.current }?.title.hasSuffix("(current)") == true)
        #expect(rows.filter { $0.matches("nano banana edit") }.count == 2)
        #expect(rows.filter { $0.matches("nano missing") }.isEmpty)
        #expect(rows.filter { $0.title.hasPrefix("Nano Banana Edit") }.allSatisfy { $0.price == "Price unknown" })
    }

    @Test("Full-list identities and labels survive dialog submission and storage")
    func fullListSemantics() async throws {
        let index = await index(), ids = index.overview.listings.map(\.id)
        let plan = ProjectModelChoicePlan(task: .imageEdit, modelIDs: ids,
            proposedID: ModelChoiceOwnerAcceptance.recommended, currentID: nil, alternativeIDs: [])
        let dialog = plan.dialog(reason: "Preserve the subject.",
            displayName: { ProjectModelRouting.displayName($0, index: index) }, listing: { index.listing($0) })
        let decoded = try JSONDecoder().decode(AgentDialog.self, from: JSONEncoder().encode(dialog))
        #expect(decoded == dialog)
        let option = try #require(decoded.sections[0].kind.options?.first { $0.id.contains("gemini-25") })
        let selections: [String: Set<String>] = ["model": [option.id], "scope": ["always"]]
        #expect(try plan.decision(from: selections, index: index).modelID == option.id)
        let response = AgentService.dialogResponse(from: decoded, result: .init(
            selectedLabels: ["model": [option.label]], toggles: [:], direction: "", selectedOptionIDs: selections))
        #expect(response.presentation.choiceRecord?.selections.first?.values == [option.shortLabel])
        #expect(decoded.sections[0].transcriptValue(for: option.label) == option.shortLabel)
        #expect(throws: ToolError.self) {
            try plan.decision(from: selections, index: .empty)
        }
    }

    @Test("Existing saved plans without shortlist metadata remain readable")
    func legacyPlan() throws {
        let bytes = Data(#"{"task":"image_edit","modelIDs":["one","two"],"proposedID":"two","currentID":"one"}"#.utf8)
        let plan = try JSONDecoder().decode(ProjectModelChoicePlan.self, from: bytes)
        let dialog = plan.dialog(reason: "Fits the shot.", displayName: { $0 })
        guard case .modelChoice(_, let rows, let shortlist) = dialog.sections[0].kind else {
            Issue.record("Legacy plan did not produce model rows"); return
        }
        #expect(shortlist == ["two", "one"])
        #expect(rows.allSatisfy { $0.price == "Price unknown" && $0.strength == nil })
        #expect(plan.initialSelections["model"] == ["two"])
        #expect(!AgentDialogCard.showsIntro(dialog), "the rows carry the reason")
    }

    @Test("A card saved with plain model choices still shows why a model is recommended")
    func legacyCardKeepsItsReason() {
        let plan = ProjectModelChoicePlan(task: .imageEdit, modelIDs: ["one"], proposedID: "one", currentID: nil, alternativeIDs: [])
        let current = plan.dialog(reason: "Fits the shot.", displayName: { $0 })
        let saved = AgentDialog(id: current.id, title: current.title, symbol: current.symbol, intro: "Fits the shot.", costHint: nil,
            confirmLabel: current.confirmLabel, textField: nil, sections: [.init(id: "model", label: "Model",
                kind: .choices(options: [.init(id: "one", label: "One")], multiSelect: false))],
            purpose: .modelChoice, modelChoice: plan)
        #expect(AgentDialogCard.showsIntro(saved))
    }

    @Test("The use of a model is asked before the full catalog, which can be a long scroll")
    func scopeComesBeforeTheCatalog() {
        let plan = ProjectModelChoicePlan(task: .imageEdit, modelIDs: ["one", "two"], proposedID: "one", currentID: nil, alternativeIDs: [])
        let dialog = plan.dialog(reason: "Fits the shot.", displayName: { $0 })
        #expect(AgentDialogCard.bodyParts(dialog.sections) == [.section("model"), .section("scope"), .allModels("model")])
    }
}
