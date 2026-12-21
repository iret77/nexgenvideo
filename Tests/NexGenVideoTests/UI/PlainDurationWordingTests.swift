import NexGenEngine
import Testing
@testable import NexGenVideo

@Suite("Plain durations and budget wording")
@MainActor
struct PlainDurationWordingTests {
    @Test func theSavedSongRangeReadsAsClockTimes() {
        #expect(PlaybackRangeView.savedRange(.fullSong, start: 0, end: 183.42) == "Saved: full song · 3:03")
        #expect(PlaybackRangeView.savedRange(.excerpt, start: 12, end: 75) == "Saved: excerpt · 0:12–1:15")
        #expect(PlaybackRangeView.savedRange(.excerpt, start: 12.5, end: 75.25) == "Saved: excerpt · 0:12.50–1:15.25")
    }

    @Test func theBudgetLabelSaysTheAmountIsSpent() {
        #expect(WorkbenchStatusBar.budgetLabel(spent: 0, complete: true) == "Budget · €0.00 spent")
        #expect(WorkbenchStatusBar.budgetLabel(spent: 4.5, complete: false) == "Budget · at least €4.50 spent")
    }
}
