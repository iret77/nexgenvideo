import Foundation
import Testing

@testable import NexGenVideo

private enum OverviewFixture {
    static func store() throws -> ModelKnowledgeStore {
        ModelKnowledgeStore(knowledge: try ModelKnowledge.bundled())
    }

    static func video(
        _ id: String,
        name: String = "Video Model",
        firstFrame: Bool = false,
        lastFrame: Bool = false,
        images: Int = 0,
        videos: Int = 0,
        audios: Int = 0,
        requiresImage: Bool = false,
        sourceVideo: VideoSourceOperationV1? = nil,
        durations: [Int] = [5],
        range: VideoDurationCapabilities.Range? = nil,
        resolutions: [String]? = nil,
        price: [String: Double]? = nil
    ) -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .video, displayName: name, allowedEndpoints: [id], responseShape: .video,
            uiCapabilities: .video(VideoCaps(
                durations: durations, durationRange: range, resolutions: resolutions, aspectRatios: ["16:9"],
                supportsFirstFrame: firstFrame, supportsLastFrame: lastFrame,
                maxReferenceImages: images, maxReferenceVideos: videos, maxReferenceAudios: audios,
                maxTotalReferences: nil, maxCombinedVideoRefSeconds: nil, maxCombinedAudioRefSeconds: nil,
                framesAndReferencesExclusive: false, referenceTagNoun: "image",
                requiresSourceVideo: sourceVideo != nil, requiresReferenceImage: requiresImage,
                sourceVideoOperation: sourceVideo
            )),
            creditsPerSecond: price
        )
    }

    static func image(
        _ id: String,
        name: String = "Image Model",
        references: Int = 0,
        requiresReference: Bool = false,
        mask: Bool = false,
        resolutions: [String]? = nil,
        backgrounds: [String]? = nil,
        price: [String: Double]? = nil
    ) -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .image, displayName: name, allowedEndpoints: [id], responseShape: .images,
            uiCapabilities: .image(ImageCaps(
                resolutions: resolutions, aspectRatios: ["1:1"], qualities: nil,
                supportsImageReference: references > 0, requiresImageReference: requiresReference,
                maxReferenceImages: references, maxImages: 1, backgrounds: backgrounds, supportsMask: mask
            )),
            creditsPerImage: price
        )
    }

    static func audio(_ id: String, category: String, name: String = "Audio Model") -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .audio, displayName: name, allowedEndpoints: [id], responseShape: .audio,
            uiCapabilities: .audio(AudioCaps(
                category: category, voices: nil, defaultVoice: nil,
                supportsLyrics: false, supportsInstrumental: false, supportsStyleInstructions: false,
                durations: nil, minPromptLength: 1, inputs: ["text"],
                promptLabel: nil, minSeconds: nil, maxSeconds: nil
            ))
        )
    }

    static func upscale(_ id: String, types: [String], price: Double? = nil) -> CatalogEntry {
        CatalogEntry(
            id: id, kind: .upscale, displayName: "Upscaler", allowedEndpoints: [id], responseShape: .upscaledImage,
            uiCapabilities: .upscale(UpscaleCaps(speed: "Fast", p75DurationSeconds: 10, supportedTypes: types)),
            creditsPerSecondUpscale: price
        )
    }

    static func listing(_ input: ModelListingInput) throws -> ModelListing {
        try #require(ModelOverview.build([input], store: try store()).listings.first)
    }

    static func tags(
        _ inputs: [ModelListingInput],
        providers: [String: [GenerationProvider]] = [:],
        now: Date = Date()
    ) throws -> [String: ModelTags] {
        let overview = ModelOverview.build(inputs, store: try store())
        return ModelCatalogIndex(
            overview: overview,
            runnableIDs: Set(overview.listings.map(\.id)),
            providers: providers,
            now: now
        ).tags
    }

    static func snakeCase(_ camel: String) -> String {
        camel.reduce(into: "") { result, character in
            if character.isUppercase {
                result += "_" + character.lowercased()
            } else {
                result.append(character)
            }
        }
    }
}

@Suite("Model overview: tasks, visibility and tags")
struct ModelOverviewTests {
    @Test("video capabilities classify into production tasks")
    func videoTasks() {
        let tasks = { (entry: CatalogEntry) in ModelTaskClassifier.tasks(for: entry) }
        #expect(tasks(OverviewFixture.video("a/legacy-i2v", images: 1, requiresImage: true)) == [.videoFromStartFrame])
        #expect(tasks(OverviewFixture.video("a/i2v", firstFrame: true, lastFrame: true, requiresImage: true))
            == [.videoFromStartFrame, .videoFromFirstLastFrame])
        #expect(tasks(OverviewFixture.video("a/t2v")) == [.videoFromText])
        #expect(tasks(OverviewFixture.video("a/frames", firstFrame: true, lastFrame: true))
            == [.videoFromText, .videoFromStartFrame, .videoFromFirstLastFrame])
        #expect(tasks(OverviewFixture.video("a/refs", images: 9, videos: 3, audios: 3)) == [.videoFromReferences])
        #expect(tasks(OverviewFixture.video("a/omni", firstFrame: true, images: 4))
            == [.videoFromText, .videoFromStartFrame, .videoFromReferences])
        #expect(tasks(OverviewFixture.video("a/edit", sourceVideo: .transform)) == [.videoEdit])
        #expect(tasks(OverviewFixture.video("a/extend", sourceVideo: .extendForward)) == [.videoExtend])
    }

    @Test("a legacy start image counts as a start frame, not as a reference")
    func legacyStartImageCoverage() {
        let coverage = ModelCoverageMapper.coverage(for: OverviewFixture.video("a/legacy", images: 1, requiresImage: true))
        #expect(coverage.supportsStartFrame)
        #expect(coverage.maxReferenceImages == 0)
        let references = ModelCoverageMapper.coverage(for: OverviewFixture.video("a/refs", images: 9))
        #expect(!references.supportsStartFrame)
        #expect(references.maxReferenceImages == 9)
    }

    @Test("image, audio and upscale capabilities classify into production tasks")
    func otherTasks() {
        let tasks = { (entry: CatalogEntry) in ModelTaskClassifier.tasks(for: entry) }
        #expect(tasks(OverviewFixture.image("a/t2i")) == [.imageConcept])
        #expect(tasks(OverviewFixture.image("a/t2i-refs", references: 2)) == [.imageConcept, .imageEdit])
        #expect(tasks(OverviewFixture.image("a/edit", references: 16, requiresReference: true, mask: true))
            == [.imageEdit, .imageInpaint])
        #expect(tasks(OverviewFixture.audio("a/tts", category: "tts")) == [.speech])
        #expect(tasks(OverviewFixture.audio("a/v3", category: "tts", name: "Eleven v3 Dialogue")) == [.dialogue])
        #expect(tasks(OverviewFixture.audio("a/song", category: "music")) == [.music])
        #expect(tasks(OverviewFixture.audio("a/foley", category: "sfx")) == [.soundEffect])
        #expect(tasks(OverviewFixture.audio("a/listen", category: "stt")).isEmpty)
        #expect(tasks(OverviewFixture.upscale("a/up", types: ["image", "video"])) == [.imageUpscale, .videoUpscale])
    }

    @Test("every fal schema task maps to the generation task of the same name")
    func schemaTaskMapping() {
        for task in FalSchemaTask.allCases {
            #expect(GenerationTask(task).rawValue == OverviewFixture.snakeCase(task.rawValue), "\(task)")
        }
        #expect(Set(FalSchemaTask.allCases.map { GenerationTask($0) }) == Set(GenerationTask.allCases))
    }

    @Test("training, text, speech-to-text and 3D endpoints are hidden; generation endpoints are not")
    func visibility() {
        for id in ["fal-ai/flux-lora-fast-training", "fal-ai/whisper", "fal-ai/hunyuan3d/v2", "fal-ai/trellis/image-to-3d",
                   "fal-ai/any-llm", "fal-ai/qwen-image-trainer"] {
            #expect(ModelVisibility.isHidden(id: id, category: nil), "\(id)")
        }
        #expect(ModelVisibility.isHidden(id: "acme/assistant", category: "llm"))
        #expect(ModelVisibility.isHidden(id: "acme/captions", category: "speech-to-text"))
        for id in ["fal-ai/flux/dev", "fal-ai/kling-video/v3/standard/text-to-video", "fal-ai/elevenlabs/tts/eleven-v3",
                   "fal-ai/minimax/speech-02-hd", "fal-ai/stable-audio-25/text-to-audio", "bytedance/seedance-2.5/text-to-video"] {
            #expect(!ModelVisibility.isHidden(id: id, category: nil), "\(id)")
        }
    }

    @Test("hidden and task-less endpoints never enter the overview; world models do")
    func hiddenEntriesAreNotListed() throws {
        let world = try #require(MarbleModelRegistry.entries.first)
        let overview = ModelOverview.build([
            ModelListingInput(entry: OverviewFixture.image("fal-ai/flux/dev", name: "FLUX.1 [dev]")),
            ModelListingInput(entry: OverviewFixture.image("fal-ai/flux-lora-fast-training")),
            ModelListingInput(entry: OverviewFixture.audio("fal-ai/whisper", category: "tts")),
            ModelListingInput(entry: OverviewFixture.image("acme/assistant"), metadata: ModelEndpointMetadata(category: "llm")),
            ModelListingInput(entry: OverviewFixture.audio("acme/transcriber", category: "stt")),
            ModelListingInput(entry: world, isWorldModel: true),
        ], store: try OverviewFixture.store())
        #expect(overview.listings.map(\.id) == ["fal-ai/flux/dev", world.id])
        #expect(overview.hiddenIDs == ["fal-ai/flux-lora-fast-training", "fal-ai/whisper", "acme/assistant", "acme/transcriber"])
        let worldListing = try #require(overview.listings.last)
        #expect(worldListing.isWorldModel)
        #expect(worldListing.tasks.isEmpty)
        let tags = try OverviewFixture.tags([ModelListingInput(entry: world, isWorldModel: true)])
        #expect(tags[world.id]?.status == .newest)
        #expect(tags[world.id]?.kind == .model)
    }

    @Test("a schema task outranks capability classification")
    func schemaTaskWins() throws {
        let overview = ModelOverview.build(
            [ModelListingInput(entry: OverviewFixture.video("acme/lipsync"), schemaTask: .videoLipSync)],
            store: try OverviewFixture.store()
        )
        #expect(overview.listings.first?.tasks == [.videoLipSync])
    }

    @Test("a prompt-less endpoint in a generative use case is a tool; transform use cases stay models")
    func kindRule() throws {
        let kind = { (input: ModelListingInput) in ModelTagDeriver.kind(of: try OverviewFixture.listing(input)) }
        #expect(try kind(ModelListingInput(entry: OverviewFixture.image("fal-ai/flux/dev", name: "FLUX.1 [dev]"),
            promptInput: true)) == .model)
        #expect(try kind(ModelListingInput(entry: OverviewFixture.image("fal-ai/flux/dev", name: "FLUX.1 [dev]"),
            promptInput: false)) == .tool)
        #expect(try kind(ModelListingInput(entry: OverviewFixture.upscale("acme/upscaler", types: ["image"]),
            promptInput: false)) == .model)
        #expect(try kind(ModelListingInput(entry: OverviewFixture.video("acme/lipsync"), schemaTask: .videoLipSync,
            promptInput: false)) == .model)
        #expect(try kind(ModelListingInput(entry: OverviewFixture.image("fal-ai/birefnet/v2", references: 1,
            requiresReference: true))) == .tool, "an unknown family named like a utility is a tool")
        #expect(try kind(ModelListingInput(entry: OverviewFixture.image("acme/studio-2", references: 1,
            requiresReference: true))) == .model, "an unknown family is a model unless named like a utility")
        let utility = try OverviewFixture.listing(ModelListingInput(entry: OverviewFixture.image("fal-ai/birefnet/v2",
            references: 1, requiresReference: true)))
        #expect(!utility.isRecognizedFamily)
    }

    @Test("status: deprecated and retired endpoints are deprecated, then newest or older per family and use case")
    func statusTags() throws {
        let now = Date()
        let tags = try OverviewFixture.tags([
            ModelListingInput(entry: OverviewFixture.video("bytedance/seedance-2.5/text-to-video", name: "Seedance 2.5")),
            ModelListingInput(entry: OverviewFixture.video("bytedance/seedance-2.0/text-to-video", name: "Seedance 2.0")),
            ModelListingInput(entry: OverviewFixture.video("bytedance/seedance-3.0/text-to-video", name: "Seedance 3.0"),
                metadata: ModelEndpointMetadata(status: .deprecated)),
            ModelListingInput(entry: OverviewFixture.video("fal-ai/veo3", name: "Veo 3"),
                metadata: ModelEndpointMetadata(retiresAt: now.addingTimeInterval(-60))),
            ModelListingInput(entry: OverviewFixture.video("fal-ai/veo3.1", name: "Veo 3.1"),
                metadata: ModelEndpointMetadata(retiresAt: now.addingTimeInterval(86_400))),
        ], now: now)
        #expect(tags["bytedance/seedance-2.5/text-to-video"]?.status == .newest)
        #expect(tags["bytedance/seedance-2.0/text-to-video"]?.status == .older)
        #expect(tags["bytedance/seedance-3.0/text-to-video"]?.status == .deprecated)
        #expect(tags["fal-ai/veo3"]?.status == .deprecated)
        #expect(tags["fal-ai/veo3.1"]?.status == .newest)
    }

    @Test("capabilities, longest duration and highest resolution come from the schema coverage")
    func capabilityTags() throws {
        let tags = try OverviewFixture.tags([
            ModelListingInput(entry: OverviewFixture.video("acme/omni", firstFrame: true, lastFrame: true, images: 4,
                durations: [5, 10], resolutions: ["480p", "1080p"]), generatesAudio: true),
            ModelListingInput(entry: OverviewFixture.video("acme/long", durations: [],
                range: VideoDurationCapabilities.Range(min: 4, max: 30), resolutions: ["480p"])),
            ModelListingInput(entry: OverviewFixture.image("acme/cutout", references: 2, mask: true,
                resolutions: ["1K", "2K", "4K"], backgrounds: ["opaque", "transparent"])),
        ])
        let omni = try #require(tags["acme/omni"])
        #expect(omni.capabilities == [.nativeAudio, .startFrame, .endFrame, .references])
        #expect(omni.maxDurationSeconds == 10)
        #expect(omni.maxResolution == .fullHD)
        let long = try #require(tags["acme/long"])
        #expect(long.capabilities.isEmpty)
        #expect(long.maxDurationSeconds == 30)
        #expect(long.maxResolution == nil)
        let cutout = try #require(tags["acme/cutout"])
        #expect(cutout.capabilities == [.references, .mask, .transparency])
        #expect(cutout.maxResolution == .uhd)
        #expect(cutout.useCases == [.imageConcept, .imageEdit, .imageInpaint])
    }

    @Test("resolution tokens map to 720p, 1080p and 4K classes")
    func resolutionTokens() {
        let cases: [(String, ModelTags.Resolution?)] = [
            ("720p", .hd), ("1080P", .fullHD), ("1920x1080", .fullHD), ("1080x1920", .fullHD), ("3840x2160", .uhd),
            ("1K", .hd), ("2k", .fullHD), ("4K", .uhd), ("480p", nil), ("auto", nil), ("640x480", nil),
        ]
        for (token, expected) in cases {
            #expect(ModelTags.Resolution(token: token) == expected, "\(token)")
        }
        #expect(ModelTags.Resolution.hd < .fullHD && ModelTags.Resolution.fullHD < .uhd)
    }

    @Test("the unit price is the lowest valid catalog price; audio has none")
    func unitPrice() {
        #expect(ModelTagDeriver.unitPrice(entry: OverviewFixture.video("a/v", price: ["720p": 0.5, "480p": 0.3])) == 0.3)
        #expect(ModelTagDeriver.unitPrice(entry: OverviewFixture.image("a/i", price: ["1K": 4, "2K": -1])) == 4)
        #expect(ModelTagDeriver.unitPrice(entry: OverviewFixture.upscale("a/u", types: ["video"], price: 2)) == 2)
        #expect(ModelTagDeriver.unitPrice(entry: OverviewFixture.audio("a/a", category: "tts")) == nil)
        #expect(ModelTagDeriver.unitPrice(entry: OverviewFixture.video("a/free")) == nil)
    }

    @Test("tag filters: facets combine with AND, values with OR, capabilities must all be present")
    func tagFilter() {
        let tags = ModelTags(
            useCases: [.videoFromText], providers: [.fal], tier: .premium, capabilities: [.nativeAudio, .startFrame],
            maxDurationSeconds: 15, maxResolution: .fullHD, status: .newest, kind: .model, knowledge: .verified,
            searchText: "seedance 2.5 seedance bytedance/seedance-2.5/text-to-video fal cinematic"
        )
        func matches(_ change: (inout ModelTagFilter) -> Void) -> Bool {
            var filter = ModelTagFilter()
            change(&filter)
            return filter.matches(tags)
        }
        #expect(ModelTagFilter().isEmpty)
        #expect(ModelTagFilter().matches(tags))
        #expect(matches { $0.providers = [.fal, .runway] })
        #expect(!matches { $0.providers = [.runway] })
        #expect(matches { $0.tiers = [.draft, .premium] })
        #expect(!matches { $0.tiers = [.production] })
        #expect(matches { $0.capabilities = [.nativeAudio] })
        #expect(!matches { $0.capabilities = [.nativeAudio, .endFrame] })
        #expect(matches { $0.minDurationSeconds = 15 })
        #expect(!matches { $0.minDurationSeconds = 16 })
        #expect(matches { $0.minResolution = .fullHD })
        #expect(!matches { $0.minResolution = .uhd })
        #expect(!matches { $0.statuses = [.older, .deprecated] })
        #expect(!matches { $0.kinds = [.tool] })
        #expect(!matches { $0.knowledge = [.unrated] })
        #expect(matches { $0.text = "Seedance  cinematic" })
        #expect(!matches { $0.text = "seedance kling" })
        #expect(!matches {
            $0.tiers = [.premium]
            $0.kinds = [.tool]
        })
    }

    @Test("provider tags and providers feed text search only")
    func providerTagsFeedSearch() throws {
        let entry = OverviewFixture.video("bytedance/seedance-2.5/text-to-video", name: "Seedance 2.5")
        let tags = try #require(try OverviewFixture.tags(
            [ModelListingInput(entry: entry, metadata: ModelEndpointMetadata(providerTags: ["Cinematic"]))],
            providers: [entry.id: [.fal, .runway]]
        )[entry.id])
        #expect(tags.providers == [.fal, .runway])
        #expect(tags.searchText.contains("cinematic"))
        #expect(tags.searchText.contains(GenerationProvider.runway.displayName.lowercased()))
        var filter = ModelTagFilter()
        filter.text = "cinematic"
        #expect(filter.matches(tags))
    }
}
