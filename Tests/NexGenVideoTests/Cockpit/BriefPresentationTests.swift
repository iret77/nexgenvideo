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
        #expect(BriefPresentation.missionDisplay(.listed("single_release")) == "Single release")
        #expect(BriefPresentation.editedMission("Single release", current: .listed("single_release")) == .listed("single_release"))
        #expect(BriefPresentation.missionEdits(.listed("single_release"), mission: "single_release", other: nil).isEmpty)
        #expect(BriefPresentation.missionEdits(.own("Social post"), mission: "other", other: "Social post").isEmpty)
        #expect(BriefPresentation.missionEdits(BriefPresentation.missionDraft("other", other: nil), mission: "other", other: nil).isEmpty)
        #expect(BriefPresentation.choice("section") == "Per song section")
        #expect(BriefPresentation.choices(["ironic", "other"], other: "Warm ending") == "Ironic, Warm ending")
    }

    @Test(arguments: ["McQueen's iPhone premiere", "generic", "other", "live_action_realistic cut", "demo"])
    func aCustomMissionKeepsItsTextWhileItIsTyped(_ text: String) {
        #expect(BriefPresentation.missionDisplay(BriefPresentation.editedMission(text, current: .listed("single_release"))) == text)
        #expect(BriefPresentation.missionDisplay(BriefPresentation.editedMission(text, current: .own("Gallery loop"))) == text)
    }

    @Test func aMissionEditNamesOnlyTheFieldItChanges() throws {
        func command(_ json: String, typing text: String) throws -> String? {
            let brief = try JSONDecoder().decode(BriefData.self, from: Data(json.utf8))
            let drafts = StoryPanelDrafts()
            drafts.isSeeded = true
            drafts.discard(brief: brief)
            #expect(drafts.unappliedCommand(against: brief) == nil)
            drafts.editedMission = BriefPresentation.editedMission(text, current: drafts.editedMission)
            return drafts.unappliedCommand(against: brief)
        }
        let own = try #require(try command(#"{"mission":"other","mission_other":"Gallery loop"}"#, typing: "Gallery Loop II"))
        #expect(own.contains(#"brief: mission_other → "Gallery Loop II"."#))
        let spelled = try #require(try command(#"{"mission":"other","mission_other":"Gallery loop"}"#, typing: "demo"))
        #expect(spelled.contains(#"brief: mission_other → "demo"."#))
        let listed = try #require(try command(#"{"mission":"other","mission_other":"Gallery loop"}"#, typing: "Social post"))
        #expect(listed.contains(#"brief: mission → "social_post"."#))
        let custom = try #require(try command(#"{"mission":"single_release"}"#, typing: "Gallery loop"))
        #expect(custom.contains(#"brief: mission → "other"; mission_other → "Gallery loop"."#))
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
