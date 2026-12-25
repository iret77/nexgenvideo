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
    /// The moment whose tile is selected on the Board; nil for a shot without moments.
    var momentID: String?
    /// Moments with an assigned sketch whose image could not be read.
    var unavailableMoments: Set<String> = []
    /// Projects without the sketch pass attach sketches before Storyboard approval.
    var sketchFollowsInStoryboard = false
}

/// What the inspector says about a moment's sketch. Not made yet is a neutral state; only a real failure is red.
struct StoryboardSketchStatus: Equatable {
    let symbol: String
    let text: String
    let isProblem: Bool

    var color: Color { isProblem ? AppTheme.Status.errorColor : AppTheme.Text.secondaryColor }

    static func resolve(_ moment: StoryboardTimingV1.Moment, in selection: StoryboardPlanningSelection) -> Self? {
        if let problem = selection.sketchProblems[moment.id] {
            return .init(symbol: StoryboardBoardPresentation.unavailableSymbol, text: problem, isProblem: true)
        }
        if moment.asset != nil {
            return selection.unavailableMoments.contains(moment.id)
                ? .init(symbol: StoryboardBoardPresentation.unavailableSymbol,
                        text: String(localized: "The sketch image cannot be read. Replace it before approval."), isProblem: true)
                : nil
        }
        guard selection.sketchesDue else {
            return .init(symbol: StoryboardBoardPresentation.placeholderSymbol,
                         text: String(localized: "Sketch follows after References"), isProblem: false)
        }
        return .init(symbol: StoryboardBoardPresentation.placeholderSymbol, text: selection.sketchFollowsInStoryboard
            ? String(localized: "No sketch yet. Add it before Storyboard approval.")
            : String(localized: "No sketch yet. Add it before Shot List approval."), isProblem: false)
    }
}

// Framing fields are free text; agents often write tokens such as "wide" or "three_quarter_left".
enum FramingDisplay {
    static func value(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "_", with: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

struct StoryboardPlanningInspector: View {
    static let fieldProbePrefix = "storyboard.inspector.field."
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
                Text("Sketch moments").foregroundStyle(AppTheme.Text.secondaryColor)
                if selection.shot.moments.isEmpty {
                    Label("Add a sketch moment before Storyboard approval.", systemImage: StoryboardBoardPresentation.placeholderSymbol)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
                ForEach(Array(selection.shot.moments.enumerated()), id: \.element.id) { index, moment in
                    field("Moment \(index + 1) · \(seconds(moment.offsetTicks))", moment.intent,
                          selected: moment.id == selection.momentID)
                    if let status = StoryboardSketchStatus.resolve(moment, in: selection) {
                        Label {
                            Text(status.text).foregroundStyle(AppTheme.Text.secondaryColor).fixedSize(horizontal: false, vertical: true)
                        } icon: {
                            Image(systemName: status.symbol).foregroundStyle(status.color)
                        }
                        .reviewAcceptanceProbe("storyboard.inspector.sketch.\(moment.id)", state: status.isProblem, text: status.text)
                    }
                }
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .reviewAcceptanceProbe("storyboard.inspector", text: selection.shot.id)
    }

    private func field(_ title: String, _ value: String, selected: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title).foregroundStyle(selected ? AppTheme.Text.primaryColor : AppTheme.Text.secondaryColor)
            Text(value).textSelection(.enabled)
        }
        .reviewAcceptanceProbe(Self.fieldProbePrefix + title, text: value)
    }

    private func seconds(_ ticks: Int64) -> String { PackSurfaceFormat.position(selection.timebase.seconds(for: ticks)) }
}
