import Foundation
import NexGenEngine

/// The minimum NexGenVideo marketing version this pack build needs. This manifest
/// (id/version/minAppVersion/displayName/tagline) mirrors `plugins/musicvideo.json`,
/// which the release assembles into the `.ngvpack`'s Info.plist `NGVMinAppVersion` —
/// the value the load gate checks BEFORE loading this code. Keep the two in lockstep.
let musicvideoMinAppVersion = "1.8.0"

/// The musicvideo pack — registers music-specific behavior into the generic
/// engine. Port of `nexgen_pack_musicvideo/pack.py`.

/// Music shot-duration bands per mode. These were the engine-side
/// `MODE_DURATION_RANGES`; now supplied by the pack, so the engine's
/// Shot/sanity logic stays format-neutral. Port of `pack.py::_DURATION_BANDS`.
private let musicDurationBands: [String: (min: Double, max: Double)] = [
    "beat": (4.0, 15.0),
    "phrase": (4.0, 15.0),
    "section": (6.0, 60.0),
    "multicam": (30.0, 600.0),
]

/// Port of `pack.py::MusicDurationPolicy`.
public struct MusicDurationPolicy: DurationPolicy {
    public init() {}

    public func band(for mode: Mode, context: [String: String]) -> DurationBand {
        let key = mode.rawValue
        let (lo, hi) = musicDurationBands[key] ?? (4.0, 15.0)
        return DurationBand(label: key, minS: lo, maxS: hi)
    }
}

public struct MusicvideoPack: Pack, PackResourceRootProviding {
    public let name = "musicvideo"
    public let version = "0.6.0"

    static let productionProfiles: [ProductionProfile] = [
        StandardProductionProfiles.generativeFilm,
        StandardProductionProfiles.narrativeStorytelling,
    ]

    static let productionKnowledgeDescriptor = ProductionKnowledgeConsumerDescriptorV1(
        id: "musicvideo-production-knowledge",
        version: "1.4.0",
        packID: "musicvideo",
        profileResourceIDs: ["generative_film", "narrative_storytelling"],
        phaseSelections: [
            ProductionKnowledgePhaseSelectionV1(
                phase: "project_init",
                knowledgePhase: "init",
                libraryIDs: [
                    "film-production-skill", "film-production-glossary",
                    "film-production-workflows",
                ],
                intentTags: ["skill", "glossary", "workflows"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "analysis",
                libraryIDs: [
                    "film-production-skill", "film-production-post-audio-legal",
                    "film-production-sources", "film-production-workflows",
                ],
                intentTags: ["skill", "post-audio-legal", "sources", "workflows"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "brief",
                libraryIDs: [
                    "film-production-skill", "film-production-genre-baselines",
                    "film-production-story-structures", "film-production-director-recipes",
                    "film-production-workflows",
                ],
                intentTags: [
                    "skill", "genre-baselines", "story-structures", "director-recipes",
                    "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "production_design",
                libraryIDs: [
                    "film-craft-baseline",
                    "production-sheet-templates", "stylized-3d-animation",
                    "film-production-film-craft", "film-production-production-bible",
                    "film-production-style-control", "film-production-image-model-logic",
                    "film-production-pixar-look", "film-production-director-recipes",
                ],
                intentTags: [
                    "camera", "cinematography", "lighting", "color", "visual-strategy",
                    "character-sheet", "location-sheet", "style-sheet",
                    "film-craft", "production-bible", "style-control", "image-model-logic",
                    "pixar-look", "director-recipes",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "treatment",
                libraryIDs: ["musicvideo-performance-planning",
                    "film-craft-baseline", "story-containers",
                    "film-production-story-structures", "film-production-film-craft",
                    "film-production-genre-baselines", "film-production-workflows",
                ],
                intentTags: ["music-performance", "visual-arc", "performance-coverage",
                    "craft", "story-development", "structure", "goal-driven", "short-form",
                    "color", "pacing", "story-structures", "film-craft",
                    "genre-baselines", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "script", knowledgePhase: "treatment",
                libraryIDs: ["musicvideo-performance-planning", "story-containers", "film-production-story-structures", "film-production-film-craft"],
                intentTags: ["music-performance", "visual-arc", "performance-coverage", "story-development", "story-structures", "film-craft"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "storyboard",
                libraryIDs: ["musicvideo-performance-planning",
                    "continuity-and-coverage", "film-craft-baseline",
                    "stylized-3d-animation",
                    "film-production-film-craft", "film-production-production-pipeline",
                    "film-production-renderability", "film-production-workflows",
                ],
                intentTags: ["music-performance", "visual-arc", "performance-coverage",
                    "camera", "cinematography", "continuity", "coverage",
                    "editing", "lighting", "pacing", "spatial-clarity", "visual-strategy",
                    "film-craft", "production-pipeline", "renderability", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "shot_planning", knowledgePhase: "shotlist",
                libraryIDs: ["musicvideo-performance-planning", "continuity-and-coverage", "film-craft-baseline", "film-production-renderability", "film-production-video-prompting"],
                intentTags: ["music-performance", "visual-arc", "performance-coverage", "craft", "camera", "continuity", "coverage", "renderability", "video-prompting"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "bible",
                libraryIDs: [
                    "continuity-and-coverage", "production-sheet-templates",
                    "stylized-3d-animation",
                    "film-production-production-bible", "film-production-image-model-logic",
                    "film-production-style-control", "film-production-pixar-look",
                ],
                intentTags: [
                    "continuity", "character-sheet", "location-sheet",
                    "style-sheet", "continuity-sheet",
                    "production-bible", "image-model-logic", "style-control", "pixar-look",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "shotlist",
                libraryIDs: ["musicvideo-performance-planning",
                    "continuity-and-coverage", "film-craft-baseline",
                    "film-production-film-craft", "film-production-production-pipeline",
                    "film-production-renderability", "film-production-video-prompting",
                    "film-production-workflows",
                ],
                intentTags: ["music-performance", "visual-arc", "performance-coverage",
                    "camera", "continuity", "editing", "craft", "spatial-clarity",
                    "film-craft", "production-pipeline", "renderability", "video-prompting",
                    "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "sanity",
                knowledgePhase: "review",
                libraryIDs: [
                    "continuity-and-coverage", "film-craft-baseline",
                    "stylized-3d-animation",
                    "film-production-post-audio-legal", "film-production-film-craft",
                    "film-production-renderability", "film-production-sources",
                ],
                intentTags: [
                    "quality-control", "continuity", "craft", "cinematography",
                    "spatial-clarity", "editing", "lighting", "color", "pacing",
                    "camera", "visual-strategy", "post-audio-legal", "film-craft",
                    "renderability", "sources",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "frames",
                libraryIDs: [
                    "production-sheet-templates", "stylized-3d-animation",
                    "film-production-image-model-logic", "film-production-style-control",
                    "film-production-production-bible", "film-production-renderability",
                    "film-production-workflows",
                ],
                intentTags: [
                    "character-sheet", "location-sheet", "style-sheet", "image-model-logic",
                    "style-control", "production-bible", "renderability", "workflows",
                ]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "render_review", knowledgePhase: "review",
                libraryIDs: ["musicvideo-performance-planning", "film-craft-baseline", "film-production-renderability", "film-production-video-prompting", "film-production-post-audio-legal"],
                intentTags: ["music-performance", "visual-arc", "performance-coverage", "craft", "editing", "quality-control", "renderability", "video-prompting", "post-audio-legal"]
            ),
            ProductionKnowledgePhaseSelectionV1(
                phase: "render",
                libraryIDs: ["musicvideo-performance-planning",
                    "continuity-and-coverage", "film-craft-baseline",
                    "film-production-video-prompting", "film-production-style-control",
                    "film-production-production-pipeline", "film-production-workflows",
                    "film-production-post-audio-legal",
                ],
                intentTags: ["music-performance", "visual-arc", "performance-coverage",
                    "continuity", "craft", "video-prompting", "style-control",
                    "production-pipeline", "workflows", "post-audio-legal",
                    "camera", "lighting", "color", "pacing", "visual-strategy",
                ]
            ),
        ],
        budget: ProductionKnowledgeBudgetV1(
            maximumUTF8Bytes: 16_384,
            maximumEstimatedTokens: 4_096
        )
    )

    static func productionKnowledgeMetadata(
        dataRoot: URL,
        phase: String
    ) throws -> ProductionKnowledgeActivationMetadataV1 {
        let briefURL = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: briefURL.path) else {
            if let phaseIndex = MusicvideoProductionLineageV2.phases.firstIndex(of: phase),
               let briefIndex = MusicvideoProductionLineageV2.phases.firstIndex(of: "brief"),
               phaseIndex > briefIndex {
                throw GateBlocked(
                    "The approved Brief is missing. Repair or restore it before continuing."
                )
            }
            return ProductionKnowledgeActivationMetadataV1(values: evidentGenre)
        }
        let brief: Brief
        do {
            brief = try YAMLArtifactStore(dataRoot: dataRoot).load(
                Brief.self,
                at: PipelineLayout.briefFile
            )
        } catch {
            throw GateBlocked(
                "The Brief is unreadable. Repair or restore it before continuing: "
                    + error.localizedDescription
            )
        }
        var tags = Set(brief.tone.map(\.rawValue))
        tags.formUnion(["music-performance", "visual-arc", "performance-coverage"])
        tags.insert(brief.conceptType.rawValue)
        tags.insert(brief.visualMedium.rawValue)
        switch brief.visualMedium {
        case .cg3d, .animation2d, .stopMotion:
            tags.formUnion(["stylized-3d", "animation", "shape-language"])
        case .illustration:
            tags.formUnion(["animation", "shape-language"])
        case .liveActionRealistic, .liveActionStylized:
            tags.formUnion(["naturalism", "cinematography"])
        case .mixed:
            tags.formUnion(["cinematography", "animation"])
        case .other:
            break
        }
        return ProductionKnowledgeActivationMetadataV1(
            values: evidentGenre.merging(["concept_type": brief.conceptType.rawValue]) { _, new in new },
            intentTags: tags
        )
    }

    /// A music video's genre is evident to the skill's loading map: Music Film / Musical.
    static let evidentGenre = [ProductionKnowledgeLoadingMapV1.genreValueKey: "music film"]

    private static func migrateToMeasuredStructure(_ projectURL: URL) throws {
        guard let dataRoot = DataRootResolver.dataRoot(of: projectURL) else {
            throw GateBlocked(
                "Can't upgrade the Music Video project: its pipeline data root is invalid."
            )
        }
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        var gates = try store.load(Gates.self, at: PipelineLayout.gatesFile)
        _ = try GatesOperations.rewindTo(
            &gates,
            target: "analysis",
            order: MusicvideoPipelineLineage.phases
        )
        try store.save(gates, to: PipelineLayout.gatesFile)
    }

    /// Values mirror the retired `plugins/musicvideo/ngv-plugin.json`. The badge ships INSIDE the
    /// pack's resources (self-contained — cut from the owner's badge masters in
    /// `docs/design/plugin-badges/`, one per planned pack, uniform style).
    public let manifest = PackManifest(
        id: "musicvideo",
        displayName: "Music Video",
        tagline: "Structured AI music video production with engine-enforced consistency.",
        headline: "Turn a song into a finished video.",
        benefit: "Reads your track and plans shots to the beat.",
        minAppVersion: musicvideoMinAppVersion,
        badgeURL: PackKnowledge.badgeURL(),
        accentHex: "#D940A0"
    )

    /// Hidden host-to-agent handoff after the ordered startup intake completes.
    public let starters = [
        PackStarter(
            id: "start",
            title: "Start the music video",
            prompt: MusicvideoPack.phasePrompt(
                phase: "project_init",
                handoff: "The host initialized this music-video pipeline and collected the required Track plus optional Lyrics."
            )
        )
    ]

    /// Once anything is approved the chip names the phase that is actually next.
    public func starters(for progress: PackProgress) -> [PackStarter] {
        guard progress.hasStarted else { return starters }
        if let next = progress.nextPhase {
            let label = Self.phaseLabel(next)
            return [PackStarter(
                id: "continue",
                title: "Continue — next: \(label)",
                prompt: Self.phasePrompt(
                    phase: next,
                    handoff: "Continue from the durable project state with \(label). Earlier approved phases stay approved."
                )
            )]
        }
        return [PackStarter(
            id: "cover",
            title: "Create optional cover artwork",
            prompt: Self.utilityPrompt(
                resourceName: "cover",
                handoff: "Every pipeline phase, including Render, is approved. Run the optional post-pipeline Cover utility without changing pipeline state."
            )
        )]
    }

    private static func phasePrompt(phase: String, handoff: String) -> String {
        let resourceName: String
        switch phase {
        case "frames": resourceName = "frame"
        default: resourceName = phase.replacingOccurrences(of: "_", with: "-")
        }
        let packInstructions = (try? PackKnowledge.phaseDoc(name: resourceName))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !packInstructions.isEmpty else {
            return handoff
        }
        return "\(handoff)\n\nFollow these packaged instructions for the current phase:\n\n\(packInstructions)"
    }

    private static func utilityPrompt(resourceName: String, handoff: String) -> String {
        let instructions = (try? PackKnowledge.phaseDoc(name: resourceName))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !instructions.isEmpty else { return handoff }
        return "\(handoff)\n\nFollow these packaged instructions for the optional utility:\n\n\(instructions)"
    }

    /// Pipeline phase name → the wording this pack uses for it in the UI.
    static func phaseLabel(_ phase: String) -> String {
        switch phase {
        case "project_init": return "Project Init"
        case "analysis": return "Audio Analysis"
        case "brief": return "Brief"
        case "production_design": return "Production Design"
        case "treatment": return "Treatment"
        case "script": return "Script"
        case "storyboard": return "Storyboard"
        case "shot_planning": return "Shot Planning"
        case "render_review": return "Render Review"
        case "bible": return "Bible"
        case "shotlist": return "Shot List"
        case "sanity": return "Sanity Check"
        case "frames": return "Frames"
        case "render": return "Render"
        default:
            return phase.split(separator: "_").map(\.capitalized).joined(separator: " ")
        }
    }

    public init() {}

    public var packResourceRootURL: URL? { PackKnowledge.resourceRootURL() }

    private func registerHardenedGate(
        _ phase: String,
        registry: EngineRegistry,
        check: @escaping EngineRegistry.GateRequirement
    ) {
        registry.registerPhaseLineageProvider(phase) {
            try MusicvideoPipelineLineage.snapshot(
                phase: phase,
                dataRoot: $0
            )
        }
        if MusicvideoPipelineLineage.executionInputPhases.contains(phase) {
            registry.registerPhaseArtifactProvider(phase) {
                try MusicvideoPipelineLineage.artifactPaths(
                    phase: phase,
                    dataRoot: $0
                )
            }
        }
        registry.registerGateRequirement(phase) {
            try check($0)
            try MusicvideoPipelineLineage.requireCurrent(
                phase: phase,
                dataRoot: $0
            )
        }
    }

    public func register(_ registry: EngineRegistry) {
        for source in ["musicvideo/legacy", "musicvideo/1.0.0", "musicvideo/2.0.0"] {
            registry.registerProjectSchemaMigration(from: source, to: "musicvideo/3.0.0") { projectURL in
                let values = try projectURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values.isDirectory == true, values.isSymbolicLink != true else {
                    throw GateBlocked("Choose a regular Recovery working copy for this production upgrade.")
                }
            }
        }
        registry.registerPhasePlacement("script", after: "treatment")
        registry.registerPhasePlacement("storyboard", after: "script")
        registry.registerPhasePlacement("shot_planning", after: "storyboard")
        registry.registerPhasePlacement("render_review", after: "frames")
        // Wiring-liveness probe: proves this pack's code is actually installed into the registry the
        // runtime built for a session (not silently absent). See PackWiring.
        registry.registerWiringProbe { PackWiring.token(pack: "musicvideo", nonce: $0) }
        registry.registerDurationPolicy(MusicDurationPolicy())
        registry.registerProductionProfiles(Self.productionProfiles)
        registry.registerProductionKnowledgeConsumer(
            Self.productionKnowledgeDescriptor
        ) { dataRoot, phase in
            try Self.productionKnowledgeMetadata(dataRoot: dataRoot, phase: phase)
        }
        // Agent-callable pattern query surface (suggest/get) — the live path to the pattern library.
        registry.registerPatternProvider(MusicvideoPatternProvider())
        let referencePlanner = MusicvideoReferencePlanProvider()
        registry.registerReferencePlanProvider(referencePlanner)
        registry.registerFrameReferencePlanProvider(referencePlanner)
        registry.registerProjectDirs(["audio", "lyrics", "analysis"])
        registry.registerSanityCheck("tempo", MusicvideoChecks.tempoCheck)
        registry.registerSanityCheck("pacing", MusicvideoChecks.pacingCheck)
        registry.registerSanityCheck("bible_integration", MusicvideoChecks.bibleReferenceIntegrityCheck)
        registry.registerSanityCheck("blocking", MusicvideoChecks.noBlockingAtT0Check)
        registry.registerSanityCheck("content_block", MusicvideoChecks.contentBlockRiskCheck)
        registry.registerSanityCheck("prompt_language", MusicvideoChecks.promptLanguageCheck)
        registry.registerSanityCheck("still_only_discipline", MusicvideoChecks.stillOnlyDisciplineCheck)
        registry.registerSanityCheck("variation", MusicvideoChecks.variationCheck)
        registry.registerSanityCheck("redundancy", MusicvideoChecks.redundancyCheck)
        registry.registerSanityCheck("keyframe_anchor", MusicvideoChecks.keyframeAnchorCheck)
        registry.registerSanityCheck("location_view", MusicvideoChecks.locationViewCheck)
        registry.registerSanityCheck("proportion_anchor", MusicvideoChecks.proportionAnchorCheck)
        registry.registerSanityCheck("composition", MusicvideoChecks.compositionCheck)
        registry.registerSanityCheck("provider_consistency", MusicvideoChecks.providerConsistencyCheck)
        registry.registerSanityCheck("reference_mode_prompt", MusicvideoChecks.referenceModePromptCheck)
        registry.registerSanityCheck("literal", MusicvideoChecks.literalCheck)
        registry.registerSanityCheck("plausibility", MusicvideoChecks.plausibilityCheck)
        registry.registerSanityCheck("compatibility", MusicvideoChecks.compatibilityCheck)
        registry.registerSanityCheck("pattern_drift", MusicvideoChecks.patternDriftCheck)
        registry.registerSanityCheck("expanding_camera", MusicvideoChecks.expandingCameraCheck)
        registry.registerSanityCheck("seedance_camera", MusicvideoChecks.seedanceDisciplineCheck)
        registry.registerSanityCheck("references", MusicvideoChecks.referenceBudgetCheck)
        registry.registerSanityCheck("frame_ratio", MusicvideoChecks.frameRatioCheck)
        registry.registerSanityCheck("frame_size", MusicvideoChecks.frameSizeCheck)
        registry.registerSanityCheck("builder_bypass", MusicvideoChecks.builderBypassCheck)
        registry.registerSanityCheck("plan_adherence", MusicvideoChecks.planAdherenceCheck)
        registry.registerSanityCheck("handle_discipline", MusicvideoChecks.handleDisciplineCheck)
        registry.registerSanityCheck("scene3d_geometry", MusicvideoChecks.scene3dGeometryCheck)
        registry.registerSanityCheck("frame_audit_bridge", MusicvideoChecks.frameAuditBridgeCheck)
        // The runner resolves the audio decoder from the registry at run time
        // (weak capture — the registry outlives the call; no retain cycle). A
        // missing decoder surfaces as an actionable error, not a crash.
        // analysis gates BEFORE brief: the brief interview builds on the song's
        // bpm/beats/sections, so it must sit right after project_init — not
        // appended after render (the Python append-order would be an impossible
        // workflow here).
        registry.registerPhase("analysis", after: "project_init") { [weak registry] dataRoot in
            guard let registry, let decoder = registry.audioDecoder else {
                throw MusicvideoAnalysisRunner.RunError.noDecoder
            }
            if let analyzer = registry.musicUnderstandingAnalyzer {
                _ = try MusicvideoAnalysisRunner.runWithSystemAnalysis(
                    dataRoot: dataRoot,
                    decoder: decoder,
                    transcriber: registry.transcriber,
                    separator: registry.stemSeparator,
                    beatDetector: registry.beatDetector,
                    chordRecognizer: registry.chordRecognizer,
                    musicUnderstandingAnalyzer: analyzer
                )
            } else {
                _ = try MusicvideoAnalysisRunner.run(
                    dataRoot: dataRoot,
                    decoder: decoder,
                    transcriber: registry.transcriber,
                    separator: registry.stemSeparator,
                    beatDetector: registry.beatDetector,
                    chordRecognizer: registry.chordRecognizer
                )
            }
        }
        registry.registerProgressPhaseRunner("analysis") { [weak registry] dataRoot, progress in
            guard let registry, let decoder = registry.audioDecoder else {
                throw MusicvideoAnalysisRunner.RunError.noDecoder
            }
            if let analyzer = registry.musicUnderstandingAnalyzer {
                _ = try MusicvideoAnalysisRunner.runWithSystemAnalysis(
                    dataRoot: dataRoot,
                    decoder: decoder,
                    transcriber: registry.transcriber,
                    separator: registry.stemSeparator,
                    beatDetector: registry.beatDetector,
                    chordRecognizer: registry.chordRecognizer,
                    musicUnderstandingAnalyzer: analyzer,
                    progress: progress
                )
            } else {
                _ = try MusicvideoAnalysisRunner.run(
                    dataRoot: dataRoot,
                    decoder: decoder,
                    transcriber: registry.transcriber,
                    separator: registry.stemSeparator,
                    beatDetector: registry.beatDetector,
                    chordRecognizer: registry.chordRecognizer,
                    progress: progress
                )
            }
        }
        // #174: the one-song contract is load-bearing — analysis is meaningless without exactly one
        // song in audio/. Pin it to the engine so a missing/duplicate song blocks the phase upfront.
        // Runs before the heavy DSP; defense-in-depth with the runner's own locateSong.
        registry.registerDeterministicStep(
            "one_song_contract", phase: "analysis",
            summary: "Exactly one song must be in audio/ (engine-enforced before analysis)."
        ) { dataRoot in
            _ = try MusicvideoAnalysisRunner.locateSong(dataRoot: dataRoot)
        }
        registry.registerDeterministicStep(
            "prepare_frames_manifest",
            phase: "frames",
            summary: "Reconcile the role-aware Frames manifest with the approved shot list."
        ) {
            try MusicvideoProductionPreparationV2.frames(dataRoot: $0)
        }
        registry.registerDeterministicStep(
            "prepare_final_render_manifest",
            phase: "render",
            summary: "Reconcile the final render manifest with the approved shot list."
        ) {
            try MusicvideoProductionPreparationV2.render(dataRoot: $0)
        }
        // Hard gate: the analysis gate can't be stamped until a real analysis artifact (with genuine
        // beats/downbeats) exists — the deterministic backstop against a fabricated song structure.
        registry.registerGateRequirement("project_init") { try MusicvideoGateChecks.requireProjectTrack(dataRoot: $0) }
        for phase in MusicvideoProductionLineageV2.phases {
            registry.registerPhaseLineageProvider(phase) { try MusicvideoProductionLineageV2.snapshot(phase: phase, dataRoot: $0) }
            if MusicvideoProductionLineageV2.executionInputPhases.contains(phase) {
                registry.registerPhaseArtifactProvider(phase) { try MusicvideoProductionLineageV2.artifactPaths(phase: phase, dataRoot: $0) }
            }
            registry.registerGateRequirement(phase) { try MusicvideoProductionGateV2.requireCurrent(phase: phase, dataRoot: $0) }
        }
        registry.registerArtifactCandidateRequirement("analysis") {
            try MusicvideoGateChecks.requireAnalysisCandidate(dataRoot: $0, data: $1)
        }
        registry.registerArtifactWriteRequirement("analysis") {
            try MusicvideoGateChecks.requireMeasuredAnalysis(dataRoot: $0)
            try MusicvideoProductionLineageV2.requireCurrent(
                phase: "analysis",
                dataRoot: $0
            )
        }
        try? registry.registerUIContract(phase: "analysis", surface: "choice", taskClass: "classification")
        registry.registerDeclarativeCockpitSurface(
            DeclarativeCockpitSurface(
                id: "analysis",
                title: "Analysis",
                symbol: "waveform",
                phase: "analysis",
                dataFile: "analysis/{songStem}.json",
                layout: [
                    .statRow(items: [
                        CockpitValueBinding(label: "Track", field: "song_path", format: .fileName),
                        CockpitValueBinding(label: "Duration", field: "duration_s", format: .duration),
                        CockpitValueBinding(
                            label: "Tempo",
                            field: "bpm",
                            format: .bpm,
                            factorField: "tempo_multiplier"
                        ),
                        CockpitValueBinding(
                            label: "Key",
                            field: "key",
                            format: .text,
                            visibility: .whenPresent
                        ),
                        CockpitValueBinding(
                            label: "Sections",
                            field: "sections",
                            format: .count,
                            visibility: .whenCanonicalSections
                        ),
                    ]),
                    .beatTimeline(
                        title: "Beat grid",
                        durationField: "duration_s",
                        beatsField: "beats",
                        downbeatsField: "downbeats",
                        sectionsField: "sections",
                        sectionsVisibility: .whenCanonicalSections
                    ),
                    .sectionList(
                        title: "Song structure",
                        sectionsField: "sections",
                        visibility: .whenCanonicalSections
                    ),
                ]
            )
        )
    }
}

/// The `.ngvpack` entry point. `Info.plist` `NSPrincipalClass` = `MusicvideoPackEntry`;
/// the host instantiates this after the load gate and calls `makePack()`.
@objc(MusicvideoPackEntry)
public final class MusicvideoPackEntry: PackEntry {
    public override func makePack() -> PackBox { PackBox(MusicvideoPack()) }
}
