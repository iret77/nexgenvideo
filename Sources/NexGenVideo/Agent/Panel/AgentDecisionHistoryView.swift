import SwiftUI
import NexGenEngine

struct AgentDecisionHistoryView: View {
    let messages: [AgentMessage]
    var inline = false
    var phaseOrder: [String] = []
    var approvedPhases: Set<String> = []
    var phaseGlyphs: [String: PhaseStatusGlyph.State] = [:]
    var currentPhase: String? = nil
    var onShowPhase: ((String) -> Void)? = nil
    var onShowModelSettings: (() -> Void)? = nil
    @Environment(EditorViewModel.self) private var editor
    @State private var techniques: [ProductionTechniqueDecisionV1] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.interfaceScale) private var scale
    @Environment(\.projectPalette) private var palette
    @State private var width: CGFloat = 0
    @State private var expandedPhases: Set<String> = []
    @State private var initialized = false

    static func records(in messages: [AgentMessage]) -> [AgentMessage] {
        messages.filter { $0.userPresentation?.workflowRecord != nil || $0.userPresentation?.choiceRecord != nil
            || $0.userPresentation?.hostStateRecord != nil || !$0.hostStateRecords.isEmpty }
    }

    var body: some View {
        Group {
            if inline { list }
            else {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    HStack {
                        Text("Decision History").interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                        Spacer(minLength: AppTheme.Spacing.sm)
                        Button("Done") { dismiss() }.buttonStyle(.inlineAction())
                            .modifier(GenerationBatchRuntimeProbe(identifier: "agent.decisions.done", enabled: WorkspaceUIAcceptance.isRequested))
                    }
                    list
                }
                .padding(AppTheme.Spacing.lg)
                .frame(width: AppTheme.Layout.chatColumnMax, height: AppTheme.ComponentSize.agentAssetPickerHeight)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: editor.engineStateRevision) {
            guard let home = editor.workingRoot else { techniques = []; return }
            let decisions = await Task.detached {
                guard let root = DataRootResolver.dataRoot(of: home) else { return [ProductionTechniqueDecisionV1]() }
                return (try? ProductionTechniqueStoreV1.load(dataRoot: root)?.decisions) ?? []
            }.value
            guard !Task.isCancelled, editor.workingRoot == home else { return }
            techniques = decisions
        }
        .onAppear {
            if !initialized { if let currentPhase { expandedPhases.insert(currentPhase) }; initialized = true }
        }
    }

    private var list: some View {
        let projection = DecisionHistoryProjection(messages: messages, techniques: techniques)
        let phases = phaseOrder + projection.answers.compactMap(\.phase).filter { !phaseOrder.contains($0) }
        let ordered = phases.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let others = ordered.filter { phase in
            phase != currentPhase && (approvedPhases.contains(phase) || projection.answers.contains { $0.phase == phase })
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                if projection.answers.isEmpty {
                    Text("No recorded decisions in this session.").foregroundStyle(AppTheme.Text.secondaryColor)
                }
                if let currentPhase, ordered.contains(currentPhase) {
                    phaseGroup(currentPhase, answers: projection.answers.filter { $0.phase == currentPhase })
                }
                if others.contains(where: approvedPhases.contains) { InspectorSectionLabel(title: String(localized: "Approved")) }
                ForEach(others, id: \.self) { phase in
                    phaseGroup(phase, answers: projection.answers.filter { $0.phase == phase })
                }
                let legacy = projection.answers.filter { $0.phase == nil }
                if !legacy.isEmpty {
                    InspectorSectionLabel(title: String(localized: "Earlier in this session"))
                    let columns = factColumns(legacy)
                    answerList(legacy, columns: columns)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(AppTheme.ActivityPanel.cardInset)
        }
        .reviewAcceptanceProbe("agent.decisions.list", text: "\(projection.answers.count)")
    }

    private func phaseGroup(_ phase: String, answers: [DecisionHistoryProjection.Answer]) -> some View {
        let state = phaseGlyphs[phase] ?? (approvedPhases.contains(phase) ? .done : .notStarted)
        let version = approvedPhases.contains(phase)
            ? answers.last { $0.value.hasPrefix("Approved v") }.map { String($0.value.dropFirst("Approved ".count)) } : nil
        let count = answers.count == 1 ? String(localized: "1 decision") : String(localized: "\(answers.count) decisions")
        let title = [PhaseDisplay.label(phase), version, count].compactMap { $0 }.joined(separator: " · ")
        return AgentActivityRow(probe: "agent.decisions.phase.\(phase)", titleProbe: "agent.decisions.phase.title", title: title,
            glyph: state.rowGlyph(accent: palette.accent), accessibilityTitle: title,
            isExpanded: Binding(get: { expandedPhases.contains(phase) }, set: {
                if $0 { expandedPhases.insert(phase) } else { expandedPhases.remove(phase) }
            })) {
            answerList(answers, columns: factColumns(answers))
        }
    }

    private func answerList(_ answers: [DecisionHistoryProjection.Answer], columns: AgentResultFactColumns) -> some View {
        ForEach(answers) { answer in
            if answer.id != answers.first?.id { AgentCardHairline() }
            answerView(answer, columns: columns)
        }
    }

    private func fact(_ answer: DecisionHistoryProjection.Answer) -> AgentResultSummary.Fact {
        .init(kind: .note, label: answer.label, value: answer.value, state: .info,
            note: answer.scope == "oneOff" ? String(localized: "For this generation only") : answer.reason)
    }

    private func factColumns(_ answers: [DecisionHistoryProjection.Answer]) -> AgentResultFactColumns {
        .init(facts: answers.filter { !$0.values.isEmpty || $0.userText != nil }.map(fact), scale: scale)
    }

    @ViewBuilder private func answerView(_ answer: DecisionHistoryProjection.Answer,
                                         columns: AgentResultFactColumns) -> some View {
        if !answer.values.isEmpty || answer.userText != nil {
            AgentResultFactRow(fact: fact(answer), columns: columns, stacked: columns.stacks(width: width),
                probe: "agent.decision.answer.\(answer.id)")
            if let text = answer.userText, !text.isEmpty {
                DisclosureSection("“\(String(text.prefix(100)))”", probe: "agent.decision.words.\(answer.id)") {
                    Text(text).textSelection(.enabled)
                        .reviewAcceptanceProbe("agent.decision.words.\(answer.id).text", text: text)
                }
            }
            if !answer.history.isEmpty {
                DisclosureSection("Changed \(answer.history.count + 1)× · show history") {
                    ForEach(Array(answer.history.enumerated()), id: \.offset) { _, text in Text(text) }
                }
            }
            if answer.canEdit, let phase = answer.phase, let onShowPhase {
                Button("Edit \(answer.label)") {
                    if answer.editsProjectModel { onShowModelSettings?() } else { onShowPhase(phase) }
                }.buttonStyle(.inlineAction())
            }
            ForEach(Array(answer.userNotes.enumerated()), id: \.offset) { _, text in
                DisclosureSection("“\(String(text.prefix(100)))”") { Text(text).textSelection(.enabled) }
            }
        }
        if !answer.materials.isEmpty {
            DisclosureSection("Materials · \(answer.materials.count) items") {
                ForEach(Array(answer.materials.enumerated()), id: \.offset) { _, item in
                    Text(DecisionHistoryProjection.line(item)).textSelection(.enabled)
                        .help(item.attachmentNames.joined(separator: ", "))
                }
            }
        }
    }
}

private extension PhaseStatusGlyph.State {
    /// The state as the glyph of an activity row; nil while the phase runs.
    func rowGlyph(accent: Color) -> AgentResultGlyph? {
        self == .running ? nil : AgentResultGlyph(symbol: symbol ?? "circle", color: tint(accent: accent), label: accessibilityLabel)
    }
}
