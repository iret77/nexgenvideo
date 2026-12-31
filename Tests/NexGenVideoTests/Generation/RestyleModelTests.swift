import Foundation
import Testing
@testable import NexGenVideo
import NexGenEngine

/// #223 — Aleph 2 on the source-video edit path, and the profile selecting itself from the model.
@Suite("restyle model wiring (#223)")
@MainActor
struct RestyleModelTests {

    @Test("Aleph is registered as a source-video edit model")
    func alephRequiresSourceVideo() throws {
        let model = try #require(RunwayModelRegistry.model(for: "runway/aleph2"))
        // aleph2, not gen4_aleph: the predecessor is sunset 2026-07-30. Verified against the live
        // account model list, which is also what now gates the entry.
        #expect(model.apiModel == "aleph2")
        // requiresSourceVideo is what routes it to the edit path AND selects the restyle prompt profile.
        #expect(RunwayModelRegistry.requiresSourceVideo(model))
        // The i2v models must NOT be treated as restyles.
        let gen45 = try #require(RunwayModelRegistry.model(for: "runway/gen4.5"))
        #expect(!RunwayModelRegistry.requiresSourceVideo(gen45))
    }

    @Test("Aleph advertises no durations — the output follows the source clip")
    func alephHasNoDurationKnob() throws {
        let model = try #require(RunwayModelRegistry.model(for: "runway/aleph2"))
        guard case .video(let caps) = model.entry.uiCapabilities else {
            Issue.record("expected video capabilities"); return
        }
        // A duration here would be a knob that does nothing.
        #expect(caps.durations.isEmpty)
        // The source clip is the input; it takes no reference images.
        #expect(caps.maxTotalReferences == 0)
        #expect(!caps.requiresReferenceImage)
    }

    @Test("Aleph offers no picture format and orders none — the output keeps the source's")
    func alephFollowsTheSourceFormat() throws {
        let model = try #require(RunwayModelRegistry.model(for: "runway/aleph2"))
        guard case .video(let caps) = model.entry.uiCapabilities else {
            Issue.record("expected video capabilities"); return
        }
        #expect(caps.aspectRatios.isEmpty)
        let offered = try #require(RunwayModelRegistry.entries.first { $0.id == "runway/aleph2" }?.offers?.first)
        #expect(offered.resolvedVideoCapabilities?.aspectRatios.isEmpty == true)
        let body = RunwayClient.videoToVideoBody(model: model.apiModel, videoUri: "runway://clip", promptText: "Warm light")
        #expect(Set(body.keys) == ["model", "videoUri", "promptText"])
    }

    @Test("a missing or unknown format is never ordered as landscape")
    func noSilentLandscape() {
        #expect(RunwayModelRegistry.videoRatio(for: "16:9") == "1280:720")
        #expect(RunwayModelRegistry.videoRatio(for: "9:16") == "720:1280")
        #expect(RunwayModelRegistry.videoRatio(for: "1:1") == "960:960")
        for format in ["", "auto", "4:3"] { #expect(RunwayModelRegistry.videoRatio(for: format) == nil, "\(format)") }
    }

    @Test("a source that is not in the film's format is refused with both formats named")
    func sourceMustHaveTheFilmFormat() throws {
        func brief(_ format: AspectRatio, other: String? = nil) throws -> Brief {
            var brief = try Brief(project: "demo", generated: "2026-12-31", mission: .demo, targetPlatform: "web",
                aspectRatio: .landscape16x9, projectMode: "beat", conceptType: .abstract, visualMedium: .liveActionRealistic,
                figures: .none, lyricsIntegration: .ignored)
            brief.aspectRatio = format
            brief.aspectRatioOther = other
            return brief
        }
        let accepted: [(Int, Int, AspectRatio, String?)] = [(1920, 1080, .landscape16x9, nil), (864, 486, .landscape16x9, nil),
            (1080, 1920, .vertical9x16, nil), (720, 720, .square1x1, nil), (1920, 804, .other, "239:100")]
        for (width, height, format, other) in accepted {
            try PipelineProductionInputMedia.requireFilmFormat(width: width, height: height, brief: brief(format, other: other))
        }
        for format in [AspectRatio.vertical9x16, .square1x1] {
            do {
                try PipelineProductionInputMedia.requireFilmFormat(width: 1920, height: 1080, brief: brief(format))
                Issue.record("A landscape source was accepted for \(format.rawValue).")
            } catch let error as GateBlocked {
                #expect(error.message.contains("1920 × 1080") && error.message.contains("the film is \(format.rawValue)"))
            }
        }
    }

    @Test("Aleph is a Runway model and resolves to the Runway provider")
    func alephRoutesToRunway() {
        #expect(RunwayModelRegistry.isRunwayModel("runway/aleph2"))
        #expect(ProviderManifest.nominalProvider(forModelId: "runway/aleph2") == .runway)
    }

    // MARK: - Discovery gate (the owner's #223 decision, honoured)

    @Test("No Runway model is launch-seeded without account entitlement")
    func runwayIsNotLaunchSeeded() {
        #expect(!ModelCatalog.launchEntries.contains { $0.id.hasPrefix("runway/") })
        #expect(RunwayModelRegistry.entries.contains { $0.id == "runway/gen4.5" })
        #expect(RunwayModelRegistry.entries.contains { $0.id == "runway/aleph2" })
    }

    @Test("an account carrying aleph2 gets the entry; one without it gets nothing")
    func alephAppearsOnlyWhenTheAccountHasIt() throws {
        let entries = RunwayModelRegistry.discoveredEntries(availableModelIds: ["aleph2", "gen4.5"])
        let entry = try #require(entries.first { $0.id == "runway/aleph2" })
        #expect(entry.offers?.first?.provider == .runway)

        // An account still on the sunset model gets no restyle entry rather than a dying one.
        #expect(RunwayModelRegistry.discoveredEntries(availableModelIds: ["gen4_aleph"]).isEmpty)
        #expect(RunwayModelRegistry.discoveredEntries(availableModelIds: []).isEmpty)
    }

    @Test("Runway account discovery exposes every supported entitled image model")
    func runwayImageCatalogUsesTheAccountInventory() {
        let entitled: Set<String> = [
            "gen4_image_turbo", "gen4_image", "gpt_image_2", "gemini_image3_pro",
            "gemini_image3.1_flash", "seedream5_pro", "seedream5_lite",
            "grok_imagine_image_2", "gemini_2.5_flash", "unimplemented_model",
        ]
        let entries = RunwayModelRegistry.discoveredEntries(availableModelIds: entitled)
        let imageModels = Set(entries.filter { $0.kind == .image }.map(\.id))

        #expect(imageModels == [
            "runway/gen4_image_turbo", "runway/gen4_image", "runway/gpt_image_2",
            "runway/gemini_image3_pro", "runway/gemini_image3.1_flash",
            "runway/seedream5_pro", "runway/seedream5_lite",
            "runway/grok_imagine_image_2", "runway/gemini_2.5_flash",
        ])
        #expect(entries.allSatisfy { $0.id != "runway/unimplemented_model" })
    }

    @Test("Four-reference requests keep only Runway models that accept all four")
    func runwayFourReferenceCompatibilityIsExact() {
        let compatible = Set(RunwayModelRegistry.models.compactMap { model -> String? in
            guard case .image(let caps) = model.entry.uiCapabilities else { return nil }
            let config = ImageModelConfig(entry: model.entry, caps: caps)
            return config.validate(
                aspectRatio: "9:16",
                resolution: nil,
                quality: nil,
                imageRefCount: 4,
                numImages: 1
            ) == nil ? model.apiModel : nil
        })

        #expect(compatible == [
            "gpt_image_2", "gemini_image3_pro", "gemini_image3.1_flash",
            "seedream5_pro", "seedream5_lite",
        ])
    }

    @Test("Runway text-to-image body preserves every reference and the selected model")
    func runwayRequestBodyPreservesReferences() throws {
        let model = try #require(RunwayModelRegistry.model(for: "runway/gpt_image_2"))
        let entry = try #require(RunwayModelRegistry.entries.first { $0.id == model.entry.id })
        #expect(entry.offers?.first?.productionQualityTargetIDs == ["low", "medium", "high"])
        let references = (1...4).map { "runway://reference-\($0)" }
        let body = try RunwayClient.textToImageBody(
            model: model,
            params: ImageGenerationParams(
                prompt: "compiled lighting anchor",
                aspectRatio: "9:16",
                resolution: nil,
                quality: "high",
                imageURLs: references,
                numImages: 1
            )
        )

        #expect(body["model"] as? String == "gpt_image_2")
        #expect(body["ratio"] as? String == "1088:1920")
        #expect(body["quality"] as? String == "high")
        #expect((body["referenceImages"] as? [[String: String]])?.map { $0["uri"] } == references)
    }

    @Test("Runway request encoding rejects reference overflow before submission")
    func runwayRequestBodyRejectsReferenceOverflow() throws {
        let model = try #require(RunwayModelRegistry.model(for: "runway/gen4_image"))
        let params = ImageGenerationParams(
            prompt: "compiled lighting anchor",
            aspectRatio: "16:9",
            resolution: nil,
            quality: nil,
            imageURLs: (1...4).map { "runway://reference-\($0)" },
            numImages: 1
        )

        #expect(throws: (any Error).self) {
            try RunwayClient.textToImageBody(model: model, params: params)
        }
    }

    @Test("discovery covers Runway alongside the image providers")
    func discoveryIncludesRunway() {
        #expect(DirectImageDiscovery.providers.contains(.runway))
    }

    @Test("it was the first model on the edit path — which is no longer a facade")
    func editPathNowHasAModel() {
        // generateVideoEdit and the submission's requiresSourceVideo branch existed with nothing
        // routing to them. If this ever returns empty again, the edit path is dead code once more.
        let editModels = RunwayModelRegistry.models.filter { RunwayModelRegistry.requiresSourceVideo($0) }
        #expect(!editModels.isEmpty)
    }
}
