import Foundation
import Testing
@testable import NexGenVideo

@Suite("Export card")
struct ExportJobPresentationTests {
    typealias Presentation = ExportJobPresentation

    @Test("a card offers the one action its state allows")
    func oneAction() {
        #expect(Presentation.action(canCancel: true, canRetry: false, canReveal: false) == .cancel)
        #expect(Presentation.action(canCancel: false, canRetry: false, canReveal: true) == .reveal)
        #expect(Presentation.action(canCancel: false, canRetry: true, canReveal: false) == .retry)
        #expect(Presentation.action(canCancel: false, canRetry: false, canReveal: false) == nil)
    }

    @Test("only a failure or files that fail their check are marked as a problem")
    func marks() {
        #expect(Presentation.mark(.completed, filesFailedCheck: false) == .chosen)
        #expect(Presentation.mark(.completed, filesFailedCheck: true) == .problem)
        #expect(Presentation.mark(.failed, filesFailedCheck: false) == .problem)
        #expect(Presentation.mark(.interrupted, filesFailedCheck: false) == .problem)
        #expect(Presentation.mark(.cancelled, filesFailedCheck: false) == .rejected)
        #expect(Presentation.mark(.exporting, filesFailedCheck: false) == nil)
    }

    @Test("the facts line names format and length, or the first sentence of the cause")
    func meta() {
        let date = Date(timeIntervalSince1970: 1_790_208_000)
        let day = date.formatted(.dateTime.day().month(.abbreviated))
        func line(_ status: ExportJobStatus, cause: String? = nil) -> String {
            Presentation.meta(status: status, format: "1080 × 1920", seconds: 192, cause: cause, date: date)
        }
        #expect(line(.completed) == "1080 × 1920 · 3:12 · \(day)")
        #expect(line(.failed, cause: "The disk is full. Render cleanup remains pending at /tmp/film.mp4: busy") == "The disk is full. · \(day)")
        #expect(line(.failed) == "The export did not finish. · \(day)")
        #expect(line(.cancelled) == "Cancelled · \(day)")
        #expect(Presentation.sentence("Export source is offline: Take 2.mov") == "Export source is offline: Take 2.mov")
    }
}
