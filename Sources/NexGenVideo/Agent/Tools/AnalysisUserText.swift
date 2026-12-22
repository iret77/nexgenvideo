import Foundation

/// The user-facing sentence for an internal analysis status, handed to the agent beside the raw fields
/// so a result card never has to be worded from a status name.
enum AnalysisUserText {
    static func structure(status: String?) -> String {
        switch status {
        case "resolved": "The song sections are measured"
        case "review_required": "Some section starts are estimates; please check them"
        default: "The song sections could not be measured"
        }
    }

    /// Nil when there is nothing to report: the app measures sections itself, so a missing
    /// system analyzer is the normal case and no finding.
    static func stage(_ stage: String?, status: String?, wordsRecognized: Bool = false) -> String? {
        switch stage {
        case "music_understanding":
            status == "unavailable" ? nil : "The additional check of the song sections did not finish"
        case "neural_beat_grid": "The beats are measured less precisely than usual"
        case "stem_separation": "Vocals and instruments could not be separated"
        case "chord_recognition": "The chords could not be recognized"
        case "lyrics_input": "The lyrics could not be read"
        case "lyrics_alignment": "The lyrics could not be matched to the song reliably"
        case "lyrics_recognition":
            // Degraded is a completed recognition with partial uncertainty, not a failure.
            status != "degraded" ? "The sung words could not be recognized"
                : wordsRecognized ? "The sung words were recognized; some may be inaccurate" : "No sung words were recognized"
        default: "One part of the audio analysis did not finish"
        }
    }
}
