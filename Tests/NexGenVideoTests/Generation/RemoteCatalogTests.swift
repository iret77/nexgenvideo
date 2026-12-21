import Foundation
import Testing

@testable import NexGenVideo

@Suite("Remote model catalog authority")
struct RemoteCatalogTests {
    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    @Test func checkedInCatalogCarriesAllSeedance25Endpoints() throws {
        let data = try Data(contentsOf: repositoryRoot.appendingPathComponent("catalog/models.json"))
        let entries = try JSONDecoder().decode([CatalogEntry].self, from: data)
        let seedance: Set<String> = [
            "bytedance/seedance-2.5/text-to-video",
            "bytedance/seedance-2.5/image-to-video",
            "bytedance/seedance-2.5/reference-to-video",
        ]
        let seedance26 = Set(seedance.map { $0.replacingOccurrences(of: "2.5", with: "2.6") })
        let gptImage25: Set<String> = [
            "fal-ai/gpt-image-2.5/flare/text-to-image",
            "fal-ai/gpt-image-2.5/flare/edit",
            "fal-ai/gpt-image-2.5/sunburst/text-to-image",
            "fal-ai/gpt-image-2.5/sunburst/edit",
        ]
        #expect(Set(entries.map(\.id)) == seedance.union(seedance26).union(gptImage25))
        for entry in entries where gptImage25.contains(entry.id) {
            guard case .image = entry.uiCapabilities else {
                Issue.record("expected image entry for \(entry.id)")
                continue
            }
        }
        for entry in entries where seedance.union(seedance26).contains(entry.id) {
            guard case .video(let caps) = entry.uiCapabilities else {
                Issue.record("expected video entry for \(entry.id)")
                continue
            }
            #expect(caps.duration.range == .init(min: 4, max: 30))
            #expect(caps.duration.supportsAuto)
            #expect(caps.resolutions == (seedance26.contains(entry.id) ? ["720p", "1080p", "4k"] : ["480p", "720p"]))
            #expect(Set((entry.creditsPerSecond ?? [:]).keys) == Set(caps.resolutions ?? []))
            if seedance26.contains(entry.id) {
                #expect(entry.offers?.first?.resolvedVideoCapabilities
                    == FalModelRegistry.model(for: entry.id)?.entry.offers?.first?.resolvedVideoCapabilities)
            }
            #expect(entry.offers?.first?.provider == .fal)
            #expect(entry.offers?.first?.productionInputPolicy != nil)
            #expect(entry.offers?.first?.resolvedVideoCapabilities?.schemaVersion == 1)
            #expect(entry.offers?.first?.resolvedVideoCapabilities?.contractViolation == nil)
            #expect(entry.offers?.first?.resolvedVideoCapabilities?.supportsNativeAudio == true)
            #expect(
                entry.offers?.first?.resolvedVideoCapabilities?.inputPolicy
                    == entry.offers?.first?.productionInputPolicy
            )
        }
    }

    @Test func remoteEntryWinsWithoutDroppingSeedRouting() throws {
        let seed = try #require(FalModelRegistry.entries.first {
            $0.id == "bytedance/seedance-2.5/text-to-video"
        })
        let json = #"""
        [{
          "id":"bytedance/seedance-2.5/text-to-video",
          "kind":"video",
          "displayName":"Remote Seedance 2.5",
          "allowedEndpoints":[],
          "responseShape":"video",
          "uiCapabilities":{
            "duration":{"discrete":[],"range":{"min":4,"max":30},"supportsAuto":true},
            "resolutions":["480p","720p"],"aspectRatios":["16:9"],
            "supportsFirstFrame":false,"supportsLastFrame":false,
            "maxReferenceImages":0,"maxReferenceVideos":0,"maxReferenceAudios":0,
            "framesAndReferencesExclusive":false,"referenceTagNoun":"reference",
            "requiresSourceVideo":false,"requiresReferenceImage":false
          }
        }]
        """#
        let remote = try JSONDecoder().decode([CatalogEntry].self, from: Data(json.utf8))
        let result = RemoteCatalog.overlay(remote, on: [seed])
        let entry = try #require(result.first)
        #expect(entry.displayName == "Remote Seedance 2.5")
        #expect(entry.allowedEndpoints == seed.allowedEndpoints)
        #expect(entry.offers == seed.offers)
        #expect(FalModelRegistry.model(for: entry.id)?.videoDuration == .secondsOrAuto)
    }

    @Test func legacyUpscaleCapabilitiesDecodeWithoutTargetConstraints() throws {
        let json = #"""
        [{
          "id":"legacy/upscale",
          "kind":"upscale",
          "displayName":"Legacy Upscale",
          "allowedEndpoints":["legacy/upscale"],
          "responseShape":"video",
          "uiCapabilities":{
            "speed":"Fast",
            "p75DurationSeconds":30,
            "supportedTypes":["video"]
          }
        }]
        """#

        let entry = try #require(
            JSONDecoder().decode([CatalogEntry].self, from: Data(json.utf8)).first
        )
        guard case .upscale(let caps) = entry.uiCapabilities else {
            Issue.record("expected an upscale entry")
            return
        }
        #expect(caps.targets.isEmpty)
        #expect(caps.maxDurationSecondsExclusive == nil)
        #expect(caps.maxInputLongEdgeExclusive == nil)
        #expect(caps.maxInputShortEdgeExclusive == nil)
    }
}
