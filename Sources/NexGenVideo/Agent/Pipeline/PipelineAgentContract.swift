import Foundation
import NexGenEngine

enum PipelineAgentContract {
    static let executableTools: [String: Set<ToolName>] = [
        "analysis": [
            .runPhase,
            .attachSong,
            .writeAnalysisInterpretation,
        ],
        "brief": [.recordAffect, .writeBrief],
        "production_design": [.writeProductionDesign],
        "treatment": [.writeTreatment],
        "storyboard": [.writeStoryboardBundle],
        "bible": [.extractScene3dPovs, .writeBible],
        "shotlist": [.writeShotlist],
        "sanity": [.runSanity],
        "frames": [
            .runPhase,
            .nextRenderShot,
            .recordRender,
            .saveFrameAudit,
        ],
        "render": [
            .runPhase,
            .nextRenderShot,
            .recordRender,
            .assembleTimeline,
        ],
    ]

    static let currentPhaseCapabilities: [String: Set<ToolName>] = [
        "production_design": [
            .compilePrompt,
            .generateImage,
            .prepareGenerationBatch,
            .importMedia,
            .upscaleMedia,
            .copyProjectFile,
            .runProviderTool,
        ],
        "bible": [
            .compilePrompt,
            .generateImage,
            .prepareGenerationBatch,
            .importMedia,
            .upscaleMedia,
            .copyProjectFile,
            .runProviderTool,
            .setLedgerAttribute,
            .lockLedgerAttribute,
            .removeLedgerAttribute,
        ],
        "frames": [
            .compilePrompt,
            .generateImage,
            .prepareGenerationBatch,
            .importMedia,
            .upscaleMedia,
            .cropToAspect,
            .setLedgerAttribute,
            .lockLedgerAttribute,
            .removeLedgerAttribute,
        ],
        "render": [
            .compilePrompt,
            .generateVideo,
            .generateImage,
            .prepareGenerationBatch,
            .generateAudio,
            .importMedia,
            .upscaleMedia,
            .runProviderTool,
        ],
    ]

    static let postPipelineUtilityCapabilities: Set<ToolName> = [
        .compilePrompt,
        .generateImage,
        .prepareGenerationBatch,
        .importMedia,
    ]

    static func coverDocumentFailures(_ cover: String?) -> [String] {
        guard let cover else { return ["cover has no packaged post-pipeline utility document"] }
        var failures: [String] = []
        for required in ["compile_prompt", "generate_image", "list_models"]
        where !cover.contains(required) {
            failures.append("cover utility instructions don't name required tool \(required)")
        }
        for forbidden in ["approve_gate", "`Bash`", "record_render("]
        where cover.contains(forbidden) {
            failures.append(
                "cover utility instructions contain forbidden pipeline operation \(forbidden)"
            )
        }
        return failures
    }
}
