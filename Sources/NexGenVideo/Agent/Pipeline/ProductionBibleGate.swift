import Foundation
import NexGenEngine

/// No paid Storyboard, Frames or Render content before the Bible is approved. Production Design and the Bible itself
/// may generate images, because those are the anchors.
enum ProductionBibleGate {
    private static let anchorPhases: Set<String> = ["production_design", "bible"]

    static func require(tool: ToolName, phase: String, order: [String], dataRoot: URL, superseded: Bool = false) throws {
        switch tool {
        case .compileStoryboardSketch, .assignStoryboardSketch, .generateVideo: break
        case .generateImage, .prepareGenerationBatch:
            if anchorPhases.contains(phase) { return }
        default: return
        }
        guard let bible = order.firstIndex(of: "bible"), let current = order.firstIndex(of: phase), current <= bible else { return }
        let open = order[current...bible].map(PhaseDisplay.label).joined(separator: ", ")
        let anchors = missingAnchors(dataRoot: dataRoot)
        throw ToolError("\(tool.rawValue) is locked until the Bible is approved. Phases still to approve: \(open)."
            + (anchors.isEmpty ? "" : " Missing in the Bible: " + anchors.joined(separator: "; ") + ".")
            + (superseded ? " This project's Music Video version has no sketch pass after the Bible; update the project to create sketches." : ""))
    }

    private static func missingAnchors(dataRoot: URL) -> [String] {
        guard let storyboard = try? PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false),
              let draft = try? ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: storyboard) else { return [] }
        return BibleAnchorCoverageV1.missing(bible: (try? loadBible(dataRoot: dataRoot)) ?? nil, draft: draft)
    }
}
