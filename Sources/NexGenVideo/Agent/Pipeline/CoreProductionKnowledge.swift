import Foundation
import NexGenEngine

/// The host-owned production-knowledge consumer of Generic (core V2) projects pinned to a revision after 3.1.1.
enum CoreProductionKnowledge {
    static let packID = "core"

    static let profiles: [ProductionProfile] = [
        StandardProductionProfiles.generativeFilm,
        StandardProductionProfiles.narrativeStorytelling,
    ]

    static func activeProfileIDs(metadata: [String: String]) -> Set<ProductionProfileID> {
        Set(profiles.filter { $0.activation.matches(metadata) }.map(\.id))
    }

    static let registration = ProductionKnowledgeConsumerRegistrationV1(
        descriptor: CoreProductionKnowledge.descriptor,
        metadataProvider: { dataRoot, phase in try CoreProductionKnowledge.metadata(dataRoot: dataRoot, phase: phase) }
    )

    static let descriptor = ProductionKnowledgeConsumerDescriptorV1(
        id: "core-production-knowledge",
        version: "1.0.0",
        packID: packID,
        profileResourceIDs: ["generative_film", "narrative_storytelling"],
        phaseSelections: [
            ProductionKnowledgePhaseSelectionV1(
                phase: "project_init", knowledgePhase: "init",
                libraryIDs: ["film-production-skill"],
                intentTags: ["skill"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "brief",
                libraryIDs: ["film-production-skill"],
                intentTags: ["skill"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "production_design",
                libraryIDs: [
                    "film-craft-baseline", "production-sheet-templates", "stylized-3d-animation",
                    "film-production-film-craft", "film-production-production-bible",
                    "film-production-style-control", "film-production-image-model-logic",
                    "film-production-pixar-look", "film-production-director-recipes",
                ],
                intentTags: [
                    "camera", "cinematography", "lighting", "color", "visual-strategy",
                    "character-sheet", "location-sheet", "style-sheet", "film-craft", "production-bible",
                    "style-control", "image-model-logic", "pixar-look", "director-recipes",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "treatment",
                libraryIDs: [
                    "film-craft-baseline", "story-containers", "film-production-story-structures",
                    "film-production-film-craft", "film-production-genre-baselines", "film-production-workflows",
                ],
                intentTags: [
                    "craft", "story-development", "structure", "goal-driven", "short-form", "color", "pacing",
                    "story-structures", "film-craft", "genre-baselines", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "script", knowledgePhase: "treatment",
                libraryIDs: ["story-containers", "film-production-story-structures", "film-production-film-craft"],
                intentTags: ["story-development", "story-structures", "film-craft"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "storyboard",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline", "stylized-3d-animation",
                    "film-production-film-craft", "film-production-production-pipeline",
                    "film-production-renderability", "film-production-workflows",
                ],
                intentTags: [
                    "camera", "cinematography", "continuity", "coverage", "editing", "lighting", "pacing",
                    "spatial-clarity", "visual-strategy", "film-craft", "production-pipeline", "renderability",
                    "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "shot_planning", knowledgePhase: "shotlist",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline", "film-production-renderability",
                    "film-production-video-prompting",
                ],
                intentTags: ["craft", "camera", "continuity", "coverage", "renderability", "video-prompting"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "bible",
                libraryIDs: [
                    "continuity-and-coverage", "production-sheet-templates", "stylized-3d-animation",
                    "film-production-production-bible", "film-production-image-model-logic",
                    "film-production-style-control", "film-production-pixar-look",
                ],
                intentTags: [
                    "continuity", "character-sheet", "location-sheet", "style-sheet", "continuity-sheet",
                    "production-bible", "image-model-logic", "style-control", "pixar-look",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "shotlist",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline", "film-production-film-craft",
                    "film-production-production-pipeline", "film-production-renderability",
                    "film-production-video-prompting", "film-production-workflows",
                ],
                intentTags: [
                    "camera", "continuity", "editing", "craft", "spatial-clarity", "film-craft",
                    "production-pipeline", "renderability", "video-prompting", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "sanity", knowledgePhase: "review",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline", "stylized-3d-animation",
                    "film-production-post-audio-legal", "film-production-film-craft",
                    "film-production-renderability", "film-production-sources",
                ],
                intentTags: [
                    "quality-control", "continuity", "craft", "cinematography", "spatial-clarity", "editing",
                    "lighting", "color", "pacing", "camera", "visual-strategy", "post-audio-legal", "film-craft",
                    "renderability", "sources",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "frames",
                libraryIDs: [
                    "production-sheet-templates", "stylized-3d-animation", "film-production-image-model-logic",
                    "film-production-style-control", "film-production-production-bible",
                    "film-production-renderability", "film-production-workflows",
                ],
                intentTags: [
                    "character-sheet", "location-sheet", "style-sheet", "image-model-logic", "style-control",
                    "production-bible", "renderability", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "render_review", knowledgePhase: "review",
                libraryIDs: [
                    "film-craft-baseline", "film-production-renderability", "film-production-video-prompting",
                    "film-production-post-audio-legal",
                ],
                intentTags: ["craft", "editing", "quality-control", "renderability", "video-prompting", "post-audio-legal"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "render",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline", "film-production-video-prompting",
                    "film-production-style-control", "film-production-production-pipeline",
                    "film-production-workflows", "film-production-post-audio-legal",
                ],
                intentTags: [
                    "continuity", "craft", "video-prompting", "style-control", "production-pipeline", "workflows",
                    "post-audio-legal", "camera", "lighting", "color", "pacing", "visual-strategy",
                ]
            ),
        ],
        budget: ProductionKnowledgeBudgetV1(maximumUTF8Bytes: 16_384, maximumEstimatedTokens: 4_096)
    )

    /// Intent tags and profile activation from the Brief; a phase after Brief without one is blocked.
    static func metadata(dataRoot: URL, phase: String) throws -> ProductionKnowledgeActivationMetadataV1 {
        let brief: Brief?
        do {
            brief = try ProductionKnowledgeLoadingMapV1.brief(dataRoot: dataRoot)
        } catch {
            throw GateBlocked("The Brief is unreadable. Repair or restore it before continuing: " + error.localizedDescription)
        }
        guard let brief else {
            if let phaseIndex = ProductionWorkflowV2.corePhases.firstIndex(of: phase),
               let briefIndex = ProductionWorkflowV2.corePhases.firstIndex(of: "brief"), phaseIndex > briefIndex {
                throw GateBlocked("The approved Brief is missing. Repair or restore it before continuing.")
            }
            return ProductionKnowledgeActivationMetadataV1()
        }
        var tags = Set(brief.tone.map(\.rawValue))
        tags.insert(brief.conceptType.rawValue)
        tags.insert(brief.visualMedium.rawValue)
        switch brief.visualMedium {
        case .cg3d, .animation2d, .stopMotion: tags.formUnion(["stylized-3d", "animation", "shape-language"])
        case .illustration: tags.formUnion(["animation", "shape-language"])
        case .liveActionRealistic, .liveActionStylized: tags.formUnion(["naturalism", "cinematography"])
        case .mixed: tags.formUnion(["cinematography", "animation"])
        case .other: break
        }
        var values = ["concept_type": brief.conceptType.rawValue]
        if brief.conceptType == .documentary { values[ProductionKnowledgeLoadingMapV1.genreValueKey] = "documentary" }
        return ProductionKnowledgeActivationMetadataV1(values: values, intentTags: tags)
    }
}
