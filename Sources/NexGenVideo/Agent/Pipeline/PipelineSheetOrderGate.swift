import Foundation
import NexGenEngine

/// The agent's Bible order: a multi-view sheet only for an element that recurs across planned
/// shots (production-pipeline ch. 3–4). The current shot-planning draft names what each shot shows.
enum PipelineSheetOrderGate {
    static func require(_ bible: Bible, variants: BibleIdentityVariantsV1, dataRoot: URL) throws {
        let previous = try? loadBible(dataRoot: dataRoot)
        guard !ProductionSheetOrderGateV1.newMultiViewOrders(bible: bible, previous: previous).isEmpty else { return }
        let storyboard = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let subjects = ProductionSheetOrderGateV1.subjects(
            in: try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: storyboard))
        let appearances = ProductionSheetOrderGateV1.appearances(bible: bible, subjectsByShot: subjects,
                                                                 variants: variants.variants)
        try ProductionSheetOrderGateV1.requireRecurringSheets(bible: bible, previous: previous,
                                                              appearances: appearances)
    }
}
