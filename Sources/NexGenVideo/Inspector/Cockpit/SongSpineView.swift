import SwiftUI

/// The song as a timeline: time ruler, section band and, when present, the waveform.
struct SongSpineView: View {
    let analysis: AnalysisSurfaceData
    var waveform: [Float]? = nil
    let probe: String
    @Environment(\.interfaceScale) private var interfaceScale

    static func shows(_ analysis: AnalysisSurfaceData?) -> Bool {
        guard let analysis else { return false }
        return analysis.durationS.isFinite && analysis.durationS > 0
    }

    var body: some View {
        let rulerHeight = AppTheme.Layout.rulerHeight * interfaceScale
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            GeometryReader { geometry in
                AnalysisTimeRuler(scale: AnalysisTimelineScale(duration: analysis.durationS,
                    viewportWidth: geometry.size.width, zoom: 1), height: rulerHeight)
            }
            .frame(height: rulerHeight)
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                BeatTimeline(duration: analysis.durationS, beats: [], downbeats: [], sections: analysis.sections,
                             showsBeats: false)
                if let waveform, !waveform.isEmpty, waveform.allSatisfy({ $0.isFinite && (0...1).contains($0) }) {
                    AnalysisWaveformTimeline(samples: waveform, showsCaption: false)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .reviewAcceptanceProbe(probe, text: analysis.sections.compactMap(\.label).joined(separator: "\n"))
    }
}
