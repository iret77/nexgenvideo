import SwiftUI

/// The results the approved plan requires of a shot, each decided on its own observation and range.
struct TakeRequirementsView: View {
    @Binding var results: [TakeReview.RequirementResult]
    let duration: Double

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Required in this shot").fontWeight(AppTheme.FontWeight.semibold)
            Text("Decide these before the six passes. A missing result rejects the take.")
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
                        let missing = result.verdict == .missing
                        LabeledTextField(title: String(localized: "Observation"),
                            prompt: missing ? String(localized: "Describe what happens instead") : String(localized: "Describe what shows it"),
                            text: $result.observation, probe: "take.requirement.observation.\(result.requirement.id)")
                        HStack {
                            LabeledContent(missing ? "Checked from (seconds)" : "Seen from (seconds)") {
                                TextField("Seconds", value: $result.startSeconds, format: .number)
                                    .reviewAcceptanceProbe("take.requirement.start.\(result.requirement.id)", text: String(result.startSeconds))
                            }
                            LabeledContent(missing ? "Checked to (seconds)" : "Seen to (seconds)") {
                                TextField("Seconds", value: $result.endSeconds, format: .number)
                                    .reviewAcceptanceProbe("take.requirement.end.\(result.requirement.id)", text: String(result.endSeconds))
                            }
                        }
                        if !missing, result.requirement.kind == .acceptance {
                            Toggle("Every frame of this part shows it, such as composition or light", isOn: $result.holdsThroughout)
                                .reviewAcceptanceProbe("take.requirement.throughout.\(result.requirement.id)", text: String(result.holdsThroughout))
                        }
                        Text(rangeHint(result)).foregroundStyle(AppTheme.Text.secondaryColor)
                        if !result.isRecordable(duration: duration) {
                            Text("Add an observation and a start and end inside the take.")
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                    }
                }
                .onChange(of: result.verdict) { _, verdict in
                    if verdict == .missing, result.endSeconds == 0 { result.endSeconds = duration }
                    if verdict != .seen { result.holdsThroughout = false }
                }
            }
        }
    }

    private func rangeHint(_ result: TakeReview.RequirementResult) -> LocalizedStringKey {
        if result.verdict == .missing { return "The part of the take you watched for it, usually the whole take." }
        if result.needsWholeRange {
            return "The part of the take that shows it, from its first to its last moment. A later trim has to keep it."
        }
        return "The part of the take that shows it. A later trim has to keep some of it."
    }
}
