import SwiftUI
import NexGenEngine

struct PatternRecommendationsView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: PatternRecommendationsStore.Snapshot?
    @State private var mode = "balanced"
    @State private var excluded: Set<String> = []
    @State private var expanded = false
    @State private var optionsShown = false
    @State private var detailed: Set<String> = []
    @State private var choosing: String?
    @State private var reason = ""
    @State private var acknowledged = false
    @FocusState private var reasonFocused: Bool
    @State private var loading = false
    @State private var writing = false
    @State private var failure: String?
    @State private var loadTask: Task<Void, Never>?
    @State private var token = UUID()
    @State private var writeToken: UUID?
    @Environment(\.interfaceScale) private var scale
    @Environment(\.projectPalette) private var palette

    private var canChange: Bool {
        guard let snapshot, isCurrent(snapshot), let root = DataRootResolver.dataRoot(of: snapshot.home) else { return false }
        return snapshot.canEdit && !loading && !writing && !editor.agentService.isStreaming
            && !editor.agentService.isComposerBlocked && !PatternRecommendationsStore.isBusy(editor: editor)
            && editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            header
            if expanded {
                if loading, snapshot == nil {
                    Text("Comparing patterns…").foregroundStyle(AppTheme.Text.secondaryColor)
                }
                if let failure {
                    Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                        .reviewAcceptanceProbe("production.pattern.error", text: failure)
                }
                if let value = snapshot {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.md) { content(value) }
                        .reviewAcceptanceProbe("production.pattern.response", text: PatternRecommendationsStore.responseBindingText(value))
                }
                options
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: editor.openWorkingCopyGeneration) {
            cancelLoad(); snapshot = nil; choosing = nil; reason = ""; acknowledged = false; failure = nil
            writeToken = nil; writing = false
            mode = "balanced"; excluded = []; detailed = []; optionsShown = false
            if expanded { reload() }
        }
        .onChange(of: expanded) { _, open in if open { reload() } else { cancelLoad() } }
        .onChange(of: mode) { _, _ in if expanded { reload() } }
        .onChange(of: editor.engineStateRevision) { _, _ in if expanded && !writing { reload(preservingChoice: true) } }
        .onDisappear { cancelLoad(); writeToken = nil; writing = false }
    }

    private var header: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            DisclosureSection(probe: "production.pattern.open", isExpanded: $expanded) { EmptyView() } label: {
                Text("Director patterns").fontWeight(AppTheme.FontWeight.semibold)
            }
            if expanded {
                let selectable = canChange && snapshot?.selectedID != nil
                if loading { ProgressView().controlSize(.small).accessibilityLabel("Comparing patterns") }
                Button("Use no pattern") { select(nil, reason: "Continue without a director pattern.", acknowledged: true) }
                    .buttonStyle(InlineActionButtonStyle())
                    .disabled(!selectable)
                    .reviewAcceptanceProbe("production.pattern.none", state: selectable)
                    .fixedSize()
            }
        }
        .frame(minHeight: AppTheme.Control.compactHeight * scale)
    }

    private var options: some View {
        DisclosureSection("Comparison options", probe: "production.pattern.options", isExpanded: $optionsShown) {
            Picker("Conflict appetite", selection: $mode) {
                Text("Conservative").tag("conservative")
                Text("Balanced").tag("balanced")
                Text("Experimental").tag("experimental")
            }
            .reviewAcceptanceProbe("production.pattern.mode", text: mode)
            .disabled(loading || writing)
            Button("Refresh") { reload() }.buttonStyle(InlineActionButtonStyle()).disabled(loading || writing)
                .reviewAcceptanceProbe("production.pattern.refresh", state: !loading && !writing)
            Text("Patterns are optional. The index compares compatibility; it does not predict creative success.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if let value = snapshot { comparison(value) }
        }
    }

    /// What the comparison is based on.
    @ViewBuilder
    private func comparison(_ value: PatternRecommendationsStore.Snapshot) -> some View {
        if let coverage = value.envelope.libraryCoverage {
            Text("Compared \(coverage.scored.count) of \(coverage.total) patterns · \(coverage.unscored.count) unauthored · \(coverage.invalid.count) invalid")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("production.pattern.library", text: "\(coverage.scored.count)/\(coverage.total)")
        }
        if let affect = value.affect {
            Text(affect).foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("production.pattern.affect", text: affect)
        }
        if let invalid = value.envelope.invalidProfiles {
            ForEach(invalid.keys.sorted(), id: \.self) { id in
                Text("Invalid profile \(id): \((invalid[id] ?? []).joined(separator: "; "))")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        if let set = value.envelope.recommendations, !set.questionsRequiredBeforeRanking { questions(set) }
    }

    private func questions(_ set: PatternRecommendationsModel.Recommendations) -> some View {
        ForEach(set.missingHighImpactInputs, id: \.axis) { item in
            Button(item.question) {
                editor.agentService.stageTask(.init(title: "Clarify Pattern Fit", systemImage: "questionmark.circle",
                    prompt: "Clarify this pattern-fit input for the current project: \(item.question). Ask a structured question. Preserve missing values until the user answers; never infer a production fact or claim a measurement."))
            }
            .buttonStyle(InlineActionButtonStyle())
            .lineLimit(1)
            .help(item.question)
            .disabled(editor.agentService.isStreaming || editor.agentService.isComposerBlocked || loading || writing)
        }
    }

    @ViewBuilder
    private func content(_ value: PatternRecommendationsStore.Snapshot) -> some View {
        if !value.envelope.available {
            Text(value.envelope.reason ?? "No pattern recommendation is available. Continue without a pattern.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        if !value.canEdit {
            Text("Reopen Brief to change its pattern. These recommendations are read-only.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
        if let set = value.envelope.recommendations {
            if set.questionsRequiredBeforeRanking {
                Text("Provisional comparison. Missing inputs are not guessed; no winner is ranked.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .reviewAcceptanceProbe("production.pattern.provisional", text: "unranked")
                questions(set)
            }
            if set.results.isEmpty {
                Text("No authored patterns can be compared with these inputs. A pattern is not required.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
            ForEach(set.results) { result in card(result, set: set, snapshot: value) }
        }
        if let decision = value.decision {
            let result = value.envelope.recommendations?.results.first { $0.id == decision.patternID }
            let name = decision.patternID.map { result?.patternName ?? $0 } ?? String(localized: "No pattern")
            DisclosureSection("Saved choice: \(name)") {
                if !decision.reason.isEmpty { Text(decision.reason) }
                ForEach(Array(decision.warnings.enumerated()), id: \.offset) { _, warning in
                    Text(PatternFitPresentation.readable(warning, in: result)).foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            .reviewAcceptanceProbe("production.pattern.saved", text: decision.patternID ?? "none")
        }
    }

    private func card(_ result: PatternRecommendationsModel.Recommendation,
                      set: PatternRecommendationsModel.Recommendations,
                      snapshot: PatternRecommendationsStore.Snapshot) -> some View {
        let reason = PatternFitPresentation.strongestReason(result, ranked: !set.questionsRequiredBeforeRanking)
        let chosen = result.id == snapshot.selectedID
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.smMd) {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(result.patternName).fontWeight(AppTheme.FontWeight.semibold)
                    .lineLimit(1).truncationMode(.tail).help(result.patternName)
                Spacer(minLength: AppTheme.Spacing.sm)
                chooseControl(result, chosen: chosen)
            }
            .frame(minHeight: AppTheme.Control.compactHeight * scale)
            if let score = result.fitScore {
                ProgressView(value: score, total: 100).tint(palette.accent).accessibilityLabel("Compatibility Index")
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(reason).foregroundStyle(AppTheme.Text.secondaryColor).lineLimit(1).truncationMode(.tail).help(reason)
                Spacer(minLength: AppTheme.Spacing.sm)
                DisclosureSection(probe: "production.pattern.details." + result.id, isExpanded: detailsShown(result.id),
                                  accessibilityTitle: Text("Details of \(result.patternName)")) { EmptyView() } label: {
                    Text("Details")
                }
                .fixedSize()
            }
            if choosing == result.id { deliberateChoice(result, chosen: chosen) }
            if detailed.contains(result.id) { details(result, set: set, snapshot: snapshot) }
        }
        .padding(AppTheme.Spacing.mdLg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.Background.raisedColor, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func detailsShown(_ id: String) -> Binding<Bool> {
        Binding(get: { detailed.contains(id) }, set: { shown in
            if shown { detailed.insert(id) } else { detailed.remove(id) }
        })
    }

    @ViewBuilder
    private func chooseControl(_ result: PatternRecommendationsModel.Recommendation, chosen: Bool) -> some View {
        if chosen {
            Image(systemName: FilmTileView.Mark.chosen.symbol)
                .foregroundStyle(FilmTileView.Mark.chosen.color)
                .help("Chosen pattern")
                .accessibilityLabel("Chosen pattern")
                .reviewAcceptanceProbe("production.pattern.choose." + result.id, state: false)
        } else {
            Button("Choose pattern") {
                if result.requiresDeliberateChoice { choosing = result.id; reason = ""; acknowledged = false }
                else { select(result.id, reason: "Selected from the current Pattern-fit comparison.", acknowledged: true) }
            }
            .buttonStyle(.capsule(.secondary))
            .disabled(!canChange || result.excluded)
            .reviewAcceptanceProbe("production.pattern.choose." + result.id, state: canChange && !result.excluded)
            .fixedSize()
        }
    }

    @ViewBuilder
    private func deliberateChoice(_ result: PatternRecommendationsModel.Recommendation, chosen: Bool) -> some View {
        let confirmable = canChange && !result.excluded && !chosen && acknowledged
            && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        Text("This is a deliberate preference, not a qualified recommendation. The warnings remain with the choice.")
        warnings(result)
        LabeledTextField(title: "Reason for this choice", prompt: "Why this pattern fits despite its warnings",
            text: $reason, probe: "production.pattern.reason", focus: $reasonFocused)
        Toggle("Keep these warnings with my choice", isOn: $acknowledged)
            .toggleStyle(.checkbox)
            .reviewAcceptanceProbe("production.pattern.acknowledge", text: acknowledged ? "on" : "off")
        Button("Confirm deliberate choice") { select(result.id, reason: reason, acknowledged: acknowledged) }
            .buttonStyle(.capsule(.prominent))
            .disabled(!confirmable)
            .reviewAcceptanceProbe("production.pattern.confirm", state: confirmable)
    }

    private func warnings(_ result: PatternRecommendationsModel.Recommendation) -> some View {
        ForEach(Array(result.warnings.enumerated()), id: \.offset) { index, warning in
            let shown = PatternFitPresentation.readable(warning, in: result)
            Label(shown, systemImage: "exclamationmark.triangle")
                .foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("production.pattern.warning.\(result.id).\(index)", text: shown)
        }
    }

    @ViewBuilder
    private func details(_ result: PatternRecommendationsModel.Recommendation,
                         set: PatternRecommendationsModel.Recommendations,
                         snapshot: PatternRecommendationsStore.Snapshot) -> some View {
        if let score = result.fitScore {
            Text("Compatibility Index \(Int(score.rounded())) · \(PatternRecommendationsModel.label(result.fitBand))")
                .reviewAcceptanceProbe("production.pattern.index." + result.id, text: String(Int(score.rounded())))
        }
        Text("Confidence \(Int((result.confidence * 100).rounded()))% · Input coverage \(Int((result.inputCoverage * 100).rounded()))%")
            .foregroundStyle(AppTheme.Text.secondaryColor)
            .reviewAcceptanceProbe("production.pattern.confidence." + result.id,
                text: "\(result.confidence)|\(result.inputCoverage)")
        if set.slots.bestOverallPatternId == result.id { Text("Best overall") }
        if set.slots.productionEfficientPatternId == result.id { Text("Production efficient") }
        if set.slots.creativeStretchPatternId == result.id { Text("Creative stretch") }
        ForEach(Array(result.strengths.enumerated()), id: \.offset) { _, strength in
            Label(PatternFitPresentation.readable(strength, in: result), systemImage: "checkmark")
        }
        if choosing != result.id { warnings(result) }
        ForEach(result.adaptations, id: \.adaptationId) { adaptation in
            Text("Adaptation · index cap \(Int(adaptation.fitCap.rounded()))").foregroundStyle(AppTheme.Text.secondaryColor)
            ForEach(Array(adaptation.actions.enumerated()), id: \.offset) { _, action in
                Text("\(PatternRecommendationsModel.label(action.lever)): \(action.directive)")
            }
        }
        if let detail = snapshot.details[result.id] {
            Text(detail.description)
            ForEach(detail.evidence) { field in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("\(field.title) · \(PatternRecommendationsModel.label(field.basis))")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                    Text(field.value)
                    ForEach(Array(field.sources.enumerated()), id: \.offset) { _, source in sourceLink(source, title: source) }
                    if let video = field.referenceURL { sourceLink(video, title: field.referenceTitle ?? "Reference video") }
                }
                .reviewAcceptanceProbe("production.pattern.evidence.\(result.id).\(field.id)", text: field.basis)
            }
        }
        ForEach(result.dimensions, id: \.dimension) { dimension in
            ForEach(dimension.axes, id: \.axis) { axis in
                Text("\(PatternRecommendationsModel.label(axis.axis)) · \(PatternRecommendationsModel.label(axis.resolution)): \(axis.explanation)")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }
        Text(result.why).foregroundStyle(AppTheme.Text.secondaryColor)
        Button(excluded.contains(result.id) ? "Include again" : "Exclude") {
            if excluded.contains(result.id) { excluded.remove(result.id) } else { excluded.insert(result.id) }
            reload()
        }
        .buttonStyle(InlineActionButtonStyle())
        .reviewAcceptanceProbe("production.pattern.exclude." + result.id, text: excluded.contains(result.id) ? "excluded" : "included")
        .disabled(loading || writing)
    }

    @ViewBuilder
    private func sourceLink(_ value: String, title: String) -> some View {
        if let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            Link(title, destination: url).interfaceFont(size: AppTheme.Typography.metadata)
        } else { Text(title).interfaceFont(size: AppTheme.Typography.metadata).textSelection(.enabled) }
    }

    private func cancelLoad() {
        loadTask?.cancel(); token = UUID(); loading = false
    }

    private func reload(preservingChoice: Bool = false) {
        loadTask?.cancel(); token = UUID()
        let expected = token, chosenMode = mode, omitted = excluded.sorted()
        let previousFingerprint = snapshot?.fingerprint
        loading = true; failure = nil
        if !preservingChoice { choosing = nil }
        loadTask = Task {
            do {
                let captured = try await PatternRecommendationsStore.capture(editor: editor, mode: chosenMode, excluded: omitted)
                guard !Task.isCancelled, expected == token else { return }
                snapshot = captured; loading = false
                if preservingChoice, choosing != nil, previousFingerprint != captured.fingerprint {
                    acknowledged = false
                    failure = "The comparison changed. Review the warnings before confirming your choice."
                }
            } catch {
                guard !Task.isCancelled, expected == token else { return }
                snapshot = nil; loading = false; failure = error.localizedDescription
            }
        }
    }

    private func select(_ id: String?, reason: String, acknowledged: Bool) {
        guard let snapshot, canChange else { return }
        let expected = UUID()
        writeToken = expected
        writing = true; failure = nil
        Task {
            defer { if writeToken == expected { writing = false; writeToken = nil } }
            do {
                try await PatternRecommendationsStore.select(id, expected: snapshot, reason: reason,
                    acknowledged: acknowledged, editor: editor)
                guard writeToken == expected, isCurrent(snapshot) else { return }
                reasonFocused = false; choosing = nil; reload()
            } catch {
                guard writeToken == expected, isCurrent(snapshot) else { return }
                failure = error.localizedDescription
            }
        }
    }

    private func isCurrent(_ snapshot: PatternRecommendationsStore.Snapshot) -> Bool {
        snapshot.home == editor.workingRoot && snapshot.key == editor.openWorkingCopyKey
            && snapshot.generation == editor.openWorkingCopyGeneration
            && snapshot.declaration == .init(packName: editor.declaredPluginName,
                binding: editor.declaredPluginBinding, productionContract: editor.declaredProductionContract)
    }
}
