import NexGenEngine
import SwiftUI

struct TimelineStyleReviewView: View {
    private enum ReviewChoice: String, CaseIterable {
        case pass
        case fail
        case acceptedDeviation = "accepted_deviation"
        case notApplicable = "not_applicable"
        case notObserved = "not_observed"

        var label: String {
            switch self {
            case .pass: "Meets criterion"
            case .fail: "Does not meet criterion"
            case .acceptedDeviation: "Accept observed deviation"
            case .notApplicable: "Not applicable"
            case .notObserved: "Not observed"
            }
        }

        var result: TimelineStyleFinding.Result {
            switch self {
            case .pass: .pass
            case .fail, .acceptedDeviation: .fail
            case .notApplicable: .notApplicable
            case .notObserved: .notObserved
            }
        }

        var acceptsDeviation: Bool { self == .acceptedDeviation }
    }

    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: TimelineStyleReview.Snapshot?
    @State private var choices: [String: ReviewChoice] = [:]
    @State private var observations: [String: String] = [:]
    @State private var detailed: Set<String> = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Timeline style review").fontWeight(AppTheme.FontWeight.semibold)
            Button("Review current timeline") {
                busy = true
                Task {
                    let home = editor.workingRoot
                    let timeline = editor.timeline
                    do {
                        let value = try await TimelineStyleReview.capture(timeline: timeline, resolver: editor.mediaResolver.snapshot())
                        guard home == editor.workingRoot, timeline == editor.timeline else {
                            busy = false; message = "The project or cut changed. Start the review again."; return
                        }
                        snapshot = value
                        choices = Dictionary(uniqueKeysWithValues:
                            (value?.style.criteria ?? []).compactMap { criterion in
                                guard value?.targetsByCriterion[criterion.auditKey]?.isEmpty
                                    == true else { return nil }
                                return (criterion.auditKey, ReviewChoice.notObserved)
                            }
                        )
                        observations = [:]
                        message = value == nil ? "Choose and approve Production Design before starting a style review." : nil
                    } catch { if home == editor.workingRoot { message = error.localizedDescription } }
                    busy = false
                }
            }
            .buttonStyle(InlineActionButtonStyle(variant: .approval))
            .reviewAcceptanceProbe("style.begin", state: !busy)
            .disabled(busy)
            if let snapshot, snapshot.home == editor.workingRoot {
                ForEach(snapshot.style.criteria, id: \.auditKey) { criterion in
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        check(criterion)
                        if detailed.contains(criterion.auditKey) { notes(criterion, snapshot: snapshot) }
                        LabeledContent("Finding") {
                            Picker("Finding", selection: Binding<String>(
                                get: { choices[criterion.auditKey]?.rawValue ?? "unreviewed" },
                                set: { choices[criterion.auditKey] = ReviewChoice(rawValue: $0) }
                            )) {
                                Text("Not reviewed").tag("unreviewed")
                                ForEach(ReviewChoice.allCases, id: \.rawValue) { choice in
                                    Text(choice.label).tag(choice.rawValue)
                                }
                            }.labelsHidden()
                            .reviewAcceptanceProbe("style.choice.\(criterion.auditKey)", text: choices[criterion.auditKey]?.rawValue ?? "unreviewed")
                        }.disabled(busy || snapshot.targetsByCriterion[criterion.auditKey]?.isEmpty == true)
                        TextField("Observation and time range, or reason for accepting the deviation", text: Binding(
                            get: { observations[criterion.auditKey] ?? "" }, set: { observations[criterion.auditKey] = $0 }), axis: .vertical)
                            .reviewAcceptanceProbe("style.observation.\(criterion.auditKey)", text: observations[criterion.auditKey] ?? "")
                            .disabled(busy)
                    }
                }
                let incomplete = snapshot.style.criteria.contains {
                    choices[$0.auditKey] == nil || (observations[$0.auditKey] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
                Button("Record this timeline review") {
                    let findings = snapshot.style.criteria.compactMap { criterion -> TimelineStyleFinding? in
                        guard let choice = choices[criterion.auditKey] else { return nil }
                        return TimelineStyleReview.makeFinding(
                            criterion: criterion,
                            result: choice.result,
                            acceptedDeviation: choice.acceptsDeviation,
                            observation: observations[criterion.auditKey] ?? "",
                            snapshot: snapshot
                        )
                    }
                    busy = true
                    Task {
                        do {
                            try await TimelineStyleReview.save(snapshot: snapshot, findings: findings, editor: editor)
                            let unresolved = findings.contains {
                                $0.result == .notObserved
                                    || ($0.result == .fail && !$0.acceptedDeviation)
                            }
                            message = unresolved
                                ? "Review recorded. Export remains blocked until every unobserved or failed criterion is resolved."
                                : "Review recorded for this exact cut. Any change to the cut, source media or style requires another review."
                            self.snapshot = nil
                        } catch { if snapshot.home == editor.workingRoot { message = error.localizedDescription } }
                        busy = false
                    }
                }
                .buttonStyle(InlineActionButtonStyle(variant: .approval))
                .reviewAcceptanceProbe("style.record", state: !busy && !incomplete)
                .disabled(busy || incomplete)
            }
            DisclosureSection("About this review") {
                Text("Review the actual cut in the Timeline player. Image, motion, editing and sound criteria remain unreviewed until you record an observation or explicitly accept a deviation.")
                Text("A failed check is off-recipe. You decide: keep it as a deliberate deviation (logged with your reason) or replace the media.")
            }
            .foregroundStyle(AppTheme.Text.secondaryColor)
            if let message {
                Text(message).foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("style.message", text: message)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .onChange(of: editor.workingRoot) { _, _ in snapshot = nil; choices = [:]; observations = [:]; detailed = []; message = nil }
    }

    /// One check on one line; the full text and what it is reviewed on are its notes.
    private func check(_ criterion: ResolvedProductionStyleCriterionV1) -> some View {
        let key = criterion.auditKey
        return HStack(spacing: AppTheme.Spacing.sm) {
            Text(criterion.source.dimension.title).foregroundStyle(AppTheme.Text.tertiaryColor).fixedSize()
            Text(criterion.expected.replacingOccurrences(of: "\n", with: " "))
                .truncationMode(.tail).help(criterion.expected)
            Spacer(minLength: AppTheme.Spacing.none)
            DisclosureSection(isExpanded: Binding(get: { detailed.contains(key) }, set: { shown in
                if shown { detailed.insert(key) } else { detailed.remove(key) }
            }), accessibilityTitle: Text("Details of \(criterion.expected)")) { EmptyView() } label: {
                Text("Details")
            }
            .fixedSize()
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private func notes(_ criterion: ResolvedProductionStyleCriterionV1, snapshot: TimelineStyleReview.Snapshot) -> some View {
        Text(criterion.expected)
        Text("Evidence: \(criterion.scope.rawValue) · \(criterion.evidenceKind.rawValue)")
            .foregroundStyle(AppTheme.Text.secondaryColor)
        if snapshot.assemblyOnlyKeys.contains(criterion.auditKey) {
            Text("Assembly check: reviewed on the cut, never a reason to re-render a take.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
    }
}
