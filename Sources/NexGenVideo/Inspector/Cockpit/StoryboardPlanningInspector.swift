import NexGenEngine
import SwiftUI

struct StoryboardPlanningSelection: Equatable {
    let home: URL
    let fingerprint: String
    let shot: StoryboardTimingV1.PlannedShot
    let number: Int
    let steps: [StoryboardV2.StoryStep]
    let timebase: RationalTimebaseV1
    var sketchProblems: [String: String] = [:]
    var sketchesDue = true
}

// Framing fields are free text; agents often write tokens such as "wide" or "three_quarter_left".
enum FramingDisplay {
    static func value(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct StoryboardPlanningInspector: View {
    let selection: StoryboardPlanningSelection

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Shot \(selection.number)").interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                ForEach(selection.steps, id: \.id) { step in Text(step.action).textSelection(.enabled) }
                field("Starts at", seconds(selection.shot.startTicks))
                field("Duration", seconds(selection.shot.durationTicks))
                field("Shot scale", FramingDisplay.value(selection.shot.framing.scale))
                field("Camera view", FramingDisplay.value(selection.shot.framing.cameraView))
                field("Composition", selection.shot.framing.composition)
                if let camera = selection.shot.cameraID { field("Camera", camera) }
                Text("Sketch moments").fontWeight(AppTheme.FontWeight.semibold)
                ForEach(Array(selection.shot.moments.enumerated()), id: \.element.id) { index, moment in
                    field("Moment \(index + 1) · \(seconds(moment.offsetTicks))", moment.intent)
                    if let problem = selection.sketchProblems[moment.id] {
                        Label(problem, systemImage: "photo.badge.exclamationmark").foregroundStyle(AppTheme.Status.warningColor)
                    } else if moment.asset == nil, !selection.sketchesDue {
                        Label("Sketch follows after References", systemImage: "photo").foregroundStyle(AppTheme.Text.secondaryColor)
                    } else if moment.asset == nil {
                        Label("Sketch missing", systemImage: "photo.badge.exclamationmark").foregroundStyle(AppTheme.Status.warningColor)
                    }
                }
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("storyboard.inspector", text: selection.shot.id)
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title).foregroundStyle(AppTheme.Text.secondaryColor)
            Text(value).textSelection(.enabled)
        }
        .reviewAcceptanceProbe(StoryboardShotInspector.fieldProbePrefix + title, text: value)
    }

    private func seconds(_ ticks: Int64) -> String { PackSurfaceFormat.position(selection.timebase.seconds(for: ticks)) }
}
