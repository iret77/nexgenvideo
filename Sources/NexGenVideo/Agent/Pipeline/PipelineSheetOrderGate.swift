import Foundation
import NexGenEngine

/// The agent's Bible order on knowledge 3.6.0: a multi-view sheet only for an element that recurs across planned
/// shots (production-pipeline ch. 3–4). Production V2 workflows plan their shots before the Bible, so the current
/// shot-planning draft names what each shot shows. Workflows without that draft count the requests of the current
/// storyboard v1; with neither, no element has a planned shot yet and only single views pass.
enum PipelineSheetOrderGate {
    static func require(_ bible: Bible, variants: BibleIdentityVariantsV1, productionV2: Bool, dataRoot: URL) throws {
        let revision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard ProductionReferencePlanningRevisionV1.applies(revision) else { return }
        let previous = try? loadBible(dataRoot: dataRoot)
        guard !ProductionSheetOrderGateV1.newMultiViewOrders(bible: bible, previous: previous).isEmpty else { return }
        let subjects: [String: [String]]
        if productionV2 {
            let storyboard = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
            subjects = ProductionSheetOrderGateV1.subjects(
                in: try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: storyboard))
        } else if let storyboard = try StoryboardStore.load(dataRoot: dataRoot, version: .current) {
            subjects = ProductionSheetOrderGateV1.subjects(in: storyboard)
        } else {
            subjects = [:]
        }
        let appearances = ProductionSheetOrderGateV1.appearances(bible: bible, subjectsByShot: subjects,
                                                                 variants: variants.variants)
        try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: previous,
                                                              appearances: appearances, revision: revision)
    }
}
