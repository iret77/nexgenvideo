import Foundation
import Testing
@testable import NexGenEngine
@testable import MusicvideoPlugin

/// Port of `plugins/musicvideo/tests/test_pack.py`.
@Suite("Musicvideo Pack", .serialized)
struct MusicvideoPackTests {
    @Test("pack registers music behavior")
    func packRegistersMusicBehavior() {
        let reg = PackRegistry()
        reg.load(MusicvideoPack())
        #expect(reg.engine.durationPolicy != nil)
        #expect(reg.engine.projectDirs.contains("audio"))
        #expect(reg.engine.projectDirs.contains("analysis"))
        #expect(reg.engine.phases["analysis"] != nil)
        #expect(reg.engine.progressPhaseRunners["analysis"] != nil)
        #expect(reg.engine.gateRequirements["analysis"] != nil)
        #expect(reg.engine.artifactWriteRequirements["analysis"] != nil)
        #expect(reg.engine.artifactCandidateRequirements["analysis"] != nil)
        #expect(Set(reg.engine.phaseArtifactProviders.keys) == Set([
            "analysis", "brief", "production_design", "treatment",
            "script", "storyboard", "shot_planning", "bible",
        ]))
        #expect(reg.engine.productionProfiles.map(\.id) == [
            .generativeFilm,
            .narrativeStorytelling,
        ])
        #expect(reg.engine.productionKnowledgeConsumers.count == 1)
    }

    @Test("pack registers a format-neutral selective knowledge descriptor")
    func productionKnowledgeDescriptor() throws {
        let reg = PackRegistry()
        reg.load(MusicvideoPack())
        let consumers = try ProductionKnowledgeConsumerRegistryV1(
            registrations: reg.engine.productionKnowledgeConsumers
        )
        for revision in ProductionKnowledgeRevisionV1.allCases {
            try consumers.validateResources(
                in: EngineProductionKnowledgeResourcesV1.loadCatalog(revision: revision)
            )
        }
        let registration = try #require(consumers.registration(for: "musicvideo"))
        let descriptor = registration.descriptor

        #expect(descriptor.profileResourceIDs == [
            "generative_film", "narrative_storytelling",
        ])
        #expect(descriptor.version == "1.4.0")
        #expect(descriptor.phaseSelections.map(\.phase) == [
            "project_init", "analysis", "brief", "production_design", "treatment", "script",
            "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames",
            "render_review", "render",
        ])
        #expect(descriptor.selection(for: "project_init")?.knowledgePhase == "init")
        #expect(descriptor.selection(for: "analysis")?.libraryIDs.contains(
            "film-production-post-audio-legal"
        ) == true)
        #expect(descriptor.selection(for: "brief")?.libraryIDs.contains(
            "film-production-story-structures"
        ) == true)
        #expect(descriptor.selection(for: "treatment")?.libraryIDs.contains(
            "film-production-film-craft"
        ) == true)
        #expect(descriptor.selection(for: "script")?.knowledgePhase == "treatment")
        #expect(descriptor.selection(for: "script")?.libraryIDs == [
            "musicvideo-performance-planning", "story-containers",
            "film-production-story-structures", "film-production-film-craft",
        ])
        #expect(descriptor.selection(for: "shot_planning")?.knowledgePhase == "shotlist")
        #expect(descriptor.selection(for: "render_review")?.knowledgePhase == "review")
        #expect(descriptor.selection(for: "frames")?.libraryIDs.contains(
            "film-production-image-model-logic"
        ) == true)
        #expect(descriptor.selection(for: "render")?.libraryIDs.contains(
            "film-production-video-prompting"
        ) == true)
        #expect(descriptor.selection(for: "sanity")?.knowledgePhase == "review")
        #expect(descriptor.selection(for: "review") == nil)
        #expect(descriptor.budget.maximumUTF8Bytes == 16_384)
        #expect(descriptor.budget.maximumEstimatedTokens == 4_096)
    }

    @Test("musicvideo selections reach phase-relevant production knowledge")
    func productionKnowledgeSelectionsReachRelevantEntries() throws {
        let reg = PackRegistry()
        reg.load(MusicvideoPack())
        let registration = try #require(
            reg.engine.productionKnowledgeConsumers.first
        )
        let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog()
        let assembler = ProductionKnowledgeContextAssemblerV1(
            catalog: catalog,
            predicates: try ProductionMachinePredicateRegistryV1.standard()
        )

        func entries(
            phase: String,
            metadataTags: Set<String>
        ) throws -> Set<String> {
            let selection = try #require(
                registration.descriptor.selection(for: phase)
            )
            return Set(try assembler.assemble(
                ProductionKnowledgeAssemblyQueryV1(
                    packID: registration.descriptor.packID,
                    phase: selection.knowledgePhase,
                    intentTags: metadataTags.union(selection.intentTags),
                    activeProfileIDs: [
                        "generative_film", "narrative_storytelling",
                    ],
                    activeLibraryIDs: Set(selection.libraryIDs),
                    budget: registration.descriptor.budget
                ),
                preferredLibraryOrder: selection.libraryIDs
            ).libraryEntryIDs)
        }

        let productionDesign = try entries(
            phase: "production_design",
            metadataTags: ["live_action_realistic", "naturalism", "cinematography"]
        )
        #expect(productionDesign.isSuperset(of: [
            "film-craft-baseline/dominant-visual-device",
            "film-craft-baseline/motivated-light",
            "film-craft-baseline/color-as-arc",
            "production-sheet-templates/character-identity-sheet",
            "production-sheet-templates/location-and-prop-sheet",
            "production-sheet-templates/style-contract-sheet",
        ]))

        let treatment = try entries(
            phase: "treatment",
            metadataTags: ["narrative", "quiet", "poetic"]
        )
        #expect(treatment.isSuperset(of: [
            "film-craft-baseline/color-as-arc",
            "film-craft-baseline/pacing-through-duration",
            "story-containers/three-act-causal-arc",
            "story-containers/four-part-recontextualization",
            "story-containers/associative-mosaic",
            "story-containers/single-turn-short",
        ]))
        #expect(!productionDesign.contains { $0.hasPrefix("camera-recipes/") })
        #expect(!treatment.contains { $0.hasPrefix("genre-baselines/") })

        for (phase, metadataTags) in [
            ("project_init", Set<String>()),
            ("analysis", Set<String>()),
            ("brief", Set(["narrative", "quiet", "poetic"])),
            ("production_design", Set(["stylized-3d", "animation", "shape-language"])),
            ("treatment", Set(["narrative", "quiet", "poetic"])),
            ("script", Set(["narrative", "quiet", "poetic"])),
            ("shot_planning", Set(["stylized-3d", "animation", "shape-language"])),
            ("render_review", Set(["stylized-3d", "animation", "shape-language"])),
            ("storyboard", Set(["stylized-3d", "animation", "shape-language"])),
            ("bible", Set(["stylized-3d", "animation", "shape-language"])),
            ("shotlist", Set<String>()),
            ("sanity", Set(["stylized-3d", "animation", "shape-language"])),
            ("frames", Set(["stylized-3d", "animation", "shape-language"])),
            ("render", Set(["stylized-3d", "animation", "shape-language"])),
        ] {
            let selection = try #require(
                registration.descriptor.selection(for: phase)
            )
            for libraryID in selection.libraryIDs {
                let assembly = try assembler.assemble(
                    ProductionKnowledgeAssemblyQueryV1(
                        packID: registration.descriptor.packID,
                        phase: selection.knowledgePhase,
                        intentTags: metadataTags.union(selection.intentTags),
                        activeProfileIDs: [
                            "generative_film", "narrative_storytelling",
                        ],
                        activeLibraryIDs: [libraryID],
                        budget: registration.descriptor.budget
                    )
                )
                #expect((assembly.libraryEntryIDs + assembly.omittedLibraryEntryIDs).contains {
                    $0.hasPrefix("\(libraryID.rawValue)/")
                }, "Missing phase-relevant entries: \(phase) / \(libraryID.rawValue)")
            }
        }
    }

    @Test("music duration bands")
    func musicDurationBands() {
        let policy = MusicDurationPolicy()
        let band = policy.band(for: .section, context: [:])
        #expect((band.minS, band.maxS) == (6.0, 60.0))
    }

    @Test("all mode duration bands carried over exactly")
    func allModeDurationBandsExact() {
        let policy = MusicDurationPolicy()
        #expect((policy.band(for: .beat, context: [:]).minS, policy.band(for: .beat, context: [:]).maxS) == (4.0, 15.0))
        #expect(
            (policy.band(for: .phrase, context: [:]).minS, policy.band(for: .phrase, context: [:]).maxS) == (4.0, 15.0)
        )
        #expect(
            (policy.band(for: .section, context: [:]).minS, policy.band(for: .section, context: [:]).maxS)
                == (6.0, 60.0)
        )
        #expect(
            (policy.band(for: .multicam, context: [:]).minS, policy.band(for: .multicam, context: [:]).maxS)
                == (30.0, 600.0)
        )
    }

    @Test("pack satisfies the Pack contract")
    func packSatisfiesContract() {
        let pack: Pack = MusicvideoPack()
        #expect(pack.name == "musicvideo")
        #expect(pack.version == "0.7.4")
        #expect(pack.manifest.minAppVersion == "0.8.0")
    }

    @Test("pack exposes gallery manifest and a starter")
    func packExposesManifestAndStarters() throws {
        let pack: Pack = MusicvideoPack()
        // Mirrors plugins/musicvideo.json.
        #expect(pack.manifest.displayName == "Music Video")
        #expect(pack.manifest.tagline.isEmpty == false)
        // Badge ships inside the pack's own resource bundle (self-contained).
        let badge = try #require(pack.manifest.badgeURL)
        #expect(FileManager.default.fileExists(atPath: badge.path))
        #expect(pack.starters.isEmpty == false)
    }

    @Test("pack leaves project-specific production profiles to the host")
    func packDoesNotGuessProductionProfiles() throws {
        let document = try PackKnowledge.phaseDoc(name: "shotlist")
        #expect(!document.contains("Core production profile:"))
        #expect(!document.contains("Apply this profile only when `concept_type`"))
    }

    @Test("pack registers the analysis UI contract entry")
    func packRegistersUIContract() {
        let reg = PackRegistry()
        reg.load(MusicvideoPack())
        let entry = reg.engine.uiContracts["analysis"]
        #expect(entry?.surface == "choice")
        #expect(entry?.taskClass == "classification")
    }
}
