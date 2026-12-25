import Testing
@testable import NexGenVideo

@MainActor
@Suite("Prompt and Treatment variant prose presentation")
struct ProsePresentationTests {
    private let variant = TreatmentVariants.Variant(id: "gifts", title: "Gifts",
        logline: "A courier delivers parcels nobody ordered.",
        approach: "Performance-led, one continuous night route.",
        songUse: "The chorus lands on each doorstep.",
        keyImages: ["A lit doorway", "", "Rain on glass"])

    @Test func promptShowsThreeLinesUntilShowAll() {
        #expect(PromptTextBlock.lineLimit(expanded: false) == 3)
        #expect(PromptTextBlock.lineLimit(expanded: true) == nil)
        #expect(PromptTextBlock.toggleTitle(expanded: false) == "Show all")
        #expect(PromptTextBlock.toggleTitle(expanded: true) == "Show less")
        #expect(PromptTextBlock.toggleProbeText(expanded: false) == "collapsed")
        #expect(PromptTextBlock.toggleProbeText(expanded: true) == "expanded")
    }

    @Test func collapsedCardLeadsWithLoglineAndHidesSongUse() {
        #expect(TreatmentVariantCardLayout.fields(variant, expanded: false) == [
            .logline("A courier delivers parcels nobody ordered."),
            .keyImages(["A lit doorway", "Rain on glass"]),
            .approach("Performance-led, one continuous night route.", lineLimit: 3),
        ])
        #expect(TreatmentVariantCardLayout.hasMore(variant))
    }

    @Test func expandedCardShowsFullApproachThenSongUse() {
        #expect(TreatmentVariantCardLayout.fields(variant, expanded: true) == [
            .logline("A courier delivers parcels nobody ordered."),
            .keyImages(["A lit doorway", "Rain on glass"]),
            .approach("Performance-led, one continuous night route.", lineLimit: nil),
            .songUse("The chorus lands on each doorstep."),
        ])
    }

    @Test func cardWithoutProseHasNoShowAll() {
        let bare = TreatmentVariants.Variant(id: "bare", title: "Bare", logline: "One line.", approach: "",
            songUse: nil, keyImages: [])
        #expect(TreatmentVariantCardLayout.fields(bare, expanded: true) == [.logline("One line.")])
        #expect(!TreatmentVariantCardLayout.hasMore(bare))
    }
}
