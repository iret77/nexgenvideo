import Foundation
import Testing
@testable import NexGenVideo

@Suite("Brief display names")
struct BriefPresentationTests {
    @Test(arguments: ["concept_type", "visual_medium", "tone", "figures", "lyrics_integration", "mission", "aspect_ratio",
                      "frame_image_model", "bible_image_model"])
    func ownDetailReplacesEveryOtherChoice(_ key: String) throws {
        let object: [String: Any] = [key: key == "tone" ? ["other"] : "other", key + "_other": "My chosen value"]
        let brief = try JSONDecoder().decode(BriefData.self, from: JSONSerialization.data(withJSONObject: object))
        let pair: (String?, String?)
        switch key {
        case "concept_type": pair = (brief.conceptType, brief.conceptTypeOther)
        case "visual_medium": pair = (brief.visualMedium, brief.visualMediumOther)
        case "tone": pair = (brief.tone.first, brief.toneOther)
        case "figures": pair = (brief.figures, brief.figuresOther)
        case "lyrics_integration": pair = (brief.lyricsIntegration, brief.lyricsIntegrationOther)
        case "mission": pair = (brief.mission, brief.missionOther)
        case "aspect_ratio": pair = (brief.aspectRatio, brief.aspectRatioOther)
        case "bible_image_model": pair = (brief.bibleImageModel, brief.bibleImageModelOther)
        default: pair = (brief.frameImageModel, brief.frameImageModelOther)
        }
        #expect(BriefPresentation.choice(pair.0, other: pair.1) == "My chosen value")
        #expect(BriefPresentation.choice(pair.0, other: "  ") == "Not specified")
        #expect(pair.0 == "other")
    }

    @Test func readableEditingDoesNotCreateAnUnappliedChange() {
        #expect(BriefPresentation.editingDisplay("single_release") == "Single release")
        #expect(BriefPresentation.editedValue("Single release", original: "single_release") == "single_release")
        #expect(BriefPresentation.editedValue("Festival premiere", original: "single_release") == "Festival premiere")
        #expect(BriefPresentation.editedValue("My premiere", original: "other", other: "My premiere") == "other")
        #expect(BriefPresentation.choice("section") == "Per song section")
        #expect(BriefPresentation.choices(["ironic", "other"], other: "Warm ending") == "Ironic, Warm ending")
    }

    @Test("extra footage choices say where footage is added; back to back still adds it at fades")
    func extraFootageChoicesMatchTheRenderedHandles() throws {
        #expect(BriefPresentation.choice("with_overlap") == "Before and after every shot")
        #expect(BriefPresentation.choice("back_to_back") == "Only at fades")
        let field = try #require(BriefWriteContract.fields.first { $0.key == "cut_handles_mode" })
        #expect(!field.description.contains("adds none"))
        #expect(field.description.contains("fade"))
    }
}
