import SwiftUI

/// The results the approved plan requires of a shot, each decided on its own observation and range.
struct TakeRequirementsView: View {
    @Binding var results: [TakeReview.RequirementResult]
    let duration: Double

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Required in this shot").fontWeight(AppTheme.FontWeight.semibold)
            Text("Decide these before the six passes. Enter only the part of the take that shows the result: a later trim has to keep it.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            ForEach($results, id: \.requirement.id) { $result in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text(result.requirement.requirement).textSelection(.enabled)
                    LabeledContent("Result") {
                        Picker("Result", selection: $result.verdict) {
                            Text("Not decided yet").tag(TakeReview.RequirementVerdict.open)
                            Text("Seen").tag(TakeReview.RequirementVerdict.seen)
                            Text("Missing").tag(TakeReview.RequirementVerdict.missing)
                        }.labelsHidden()
                            .reviewAcceptanceProbe("take.requirement.\(result.requirement.id)", text: result.verdict.rawValue)
                    }
                    if result.verdict != .open {
                        TextField("Describe what you observed in this take", text: $result.observation)
                            .reviewAcceptanceProbe("take.requirement.observation.\(result.requirement.id)", text: result.observation)
                        HStack {
                            TextField("Start seconds", value: $result.startSeconds, format: .number)
                                .reviewAcceptanceProbe("take.requirement.start.\(result.requirement.id)", text: String(result.startSeconds))
                            TextField("End seconds", value: $result.endSeconds, format: .number)
                                .reviewAcceptanceProbe("take.requirement.end.\(result.requirement.id)", text: String(result.endSeconds))
                        }
                        if !result.isRecordable(duration: duration) {
                            Text("Add an observation and a start and end inside the take.")
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                    }
                }
                // A missing result covers everything that was watched, so the whole take is the usual range.
                .onChange(of: result.verdict) { _, verdict in
                    if verdict == .missing, result.endSeconds == 0 { result.endSeconds = duration }
                }
            }
        }
    }
}
