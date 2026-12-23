import Foundation
import NexGenEngine

enum ProductionWorkflowV2 {
    static let corePhases = [
        "project_init", "brief", "production_design", "treatment", "script", "storyboard", "shot_planning",
        "bible", "shotlist", "sanity", "frames", "render_review", "render",
    ]
    static let musicvideoPhases = ["project_init", "analysis"] + Array(corePhases.dropFirst())
    static let newWriterNames: Set<String> = [
        "write_script", "write_storyboard_bundle", "assign_storyboard_sketch", "write_shot_planning_draft", "write_render_review",
    ]

    static let sketchPassTools: Set<String> = [
        "compile_storyboard_sketch", "assign_storyboard_sketch", "generate_image", "prepare_generation_batch",
    ]

    /// Music Video 0.6.0 keeps the capabilities it was published with; the host Bible gate refuses its early sketches.
    static func phaseBound(_ phase: String, superseded: Bool = false) -> Set<String> {
        switch phase {
        case "script": return ["write_script"]
        case "storyboard": return superseded ? ["write_storyboard_bundle", "assign_storyboard_sketch"] : ["write_storyboard_bundle"]
        case "shot_planning": return ["write_shot_planning_draft"]
        case "render_review": return ["write_render_review"]
        default: return Set((PipelineAgentContract.executableTools[phase] ?? []).map(\.rawValue))
        }
    }

    static func supporting(_ phase: String, superseded: Bool = false) -> Set<String> {
        switch phase {
        case "script", "shot_planning": return []
        case "storyboard":
            return superseded
                ? ["compile_storyboard_sketch", "compile_prompt", "generate_image", "prepare_generation_batch", "import_media"]
                : ["compile_prompt", "import_media"]
        case "render_review": return ["compile_prompt", "get_render_review_inputs"]
        case "bible", "shotlist":
            let base = Set((PipelineAgentContract.currentPhaseCapabilities[phase] ?? []).map(\.rawValue)).union(["prepare_production_assets"])
            return phase == "shotlist" && !superseded ? base.union(sketchPassTools) : base
        default: return Set((PipelineAgentContract.currentPhaseCapabilities[phase] ?? []).map(\.rawValue))
        }
    }

    static func validate(_ contract: ResolvedPhaseContract) throws {
        let musicvideo = contract.manifest.contractID == HostWorkflowKey.musicvideoV2Contract
        let superseded = musicvideo && contract.packVersion == HostWorkflowKey.supersededMusicvideoV2Version
        guard (musicvideo && contract.packID == "musicvideo"
                && HostWorkflowKey.musicvideoV2EngineContract(version: contract.packVersion) == contract.engineContract)
                || (!musicvideo && contract.manifest.contractID == "core.production.v2" && contract.packID == "core"),
              contract.order == (musicvideo ? musicvideoPhases : corePhases),
              Set(contract.manifest.postPipelineCapabilities)
                == Set(PipelineAgentContract.postPipelineUtilityCapabilities.map(\.rawValue)) else {
            throw PhaseContractError.registryMismatch("the production workflow identity or phase set differs from its supported contract")
        }
        if musicvideo {
            guard contract.hardSteps.declaredPhases == ["project_init", "brief"],
                  contract.hardSteps.steps(for: "project_init").map(\.kind) == [.song, .lyrics],
                  contract.hardSteps.steps(for: "brief").map(\.kind) == [.script, .character, .location, .style] else {
                throw PhaseContractError.registryMismatch("Music Video startup must retain Track, optional Lyrics, approved Analysis and optional existing material")
            }
        } else if !contract.hardSteps.allSteps.isEmpty {
            throw PhaseContractError.registryMismatch("Core production cannot require Music Video intake")
        }
        for phase in contract.phases {
            let id = phase.declaration.id
            guard Set(phase.phaseBoundCapabilities.map(\.rawValue)) == phaseBound(id, superseded: superseded),
                  Set(phase.supportingCapabilities.map(\.rawValue)) == supporting(id, superseded: superseded) else {
                throw PhaseContractError.registryMismatch("\(id) capabilities differ from the supported production contract")
            }
            let instructions = try contract.instructions(for: id)
            for tool in phaseBound(id, superseded: superseded) where !instructions.contains(tool) {
                throw PhaseContractError.registryMismatch("\(id) instructions omit canonical writer \(tool)")
            }
            for stale in ["shotlist/current.yaml", "`Bash`", ".bak"] where instructions.contains(stale) {
                throw PhaseContractError.registryMismatch("\(id) instructions contain stale operation \(stale)")
            }
        }
    }
}
