import SwiftUI
import NexGenEngine

struct TakeRepairView: View {
    @Environment(EditorViewModel.self) private var editor
    let snapshot: TakeReview.Snapshot
    let canWrite: Bool
    @State private var operation = Draft.initial.operation
    @State private var reason = Draft.initial.reason
    @State private var note = Draft.initial.note
    @State private var policy = Draft.initial.policy
    @State private var assessment: TakeIterationAssessmentV1?
    @State private var loadFailure: String?
    /// A click's own result; a reload clears it only when it replaces the reviewed take state.
    @State private var outcome: String?
    @State private var busy = false
    @State private var persisted: TakeRepairPlan?
    @State private var reviewSHA256: String?
    @State private var loadedIdentity: LoadIdentity?
    @State private var synced = Draft.initial
    @State private var loadToken = UUID()

    private struct Draft: Equatable {
        var operation: TakeRepairPlan.Operation
        var reason: String
        var note: TakeRepairPlan.RevisionNote
        var policy: TakeIterationPolicyV1
        static var initial: Draft { .init(operation: .revisePrompt, reason: "", note: .init(), policy: TakeIterationPolicyV1()) }
    }

    private var draft: Draft { .init(operation: operation, reason: reason, note: note, policy: policy) }

    private struct LoadIdentity: Equatable {
        let home: URL?
        let generation: UUID?
        let revision: Int
        let takeID: String

        /// The engine revision only triggers a reload; the controls keep the loaded state until the reload replaces it.
        func sameScope(_ other: Self) -> Bool { home == other.home && generation == other.generation && takeID == other.takeID }
    }

    private var loadIdentity: LoadIdentity {
        .init(home: editor.workingRoot, generation: editor.openWorkingCopyGeneration,
              revision: editor.engineStateRevision, takeID: snapshot.take.id)
    }

    private var saved: Bool {
        guard (persisted?.note ?? TakeRepairPlan.RevisionNote()) == note else { return false }
        return reviewSHA256 != nil && persisted?.reviewSHA256 == reviewSHA256
            && loadedIdentity?.sameScope(loadIdentity) == true && loadedIdentity?.generation != nil
            && persisted?.takeID == snapshot.take.id && persisted?.operation == operation
            && persisted?.reason == reason && persisted?.policy == policy
    }

    private var prerequisite: String {
        String(localized: "Complete and save the take review before recording an iteration decision.")
    }

    private var hasCurrentReview: Bool {
        reviewSHA256 != nil && loadedIdentity?.sameScope(loadIdentity) == true && loadedIdentity?.generation != nil
    }

    private var canSave: Bool {
        !busy && canWrite && hasCurrentReview && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (try? policy.validate()) != nil
    }

    private var canContinue: Bool {
        !busy && saved && canWrite && !editor.agentService.isStreaming
            && !editor.agentService.isComposerBlocked && editor.agentService.canStream
    }

    var body: some View {
        DisclosureSection("Iteration decision", probe: "take.repair.open") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let assessment {
                    Text(guidance(assessment)).foregroundStyle(AppTheme.Text.secondaryColor)
                    Text("\(assessment.iterations.count) recorded prompt revisions · \(assessment.completedFailedIterations) failed iterations on the current axis")
                }
                Text("A failed iteration needs a complete reviewed batch failing on the same axis. Provider errors and unreviewed outputs do not prove a model limit. No recommendation requires another paid run.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                LabeledContent("Next action") {
                    Picker("Next action", selection: $operation) {
                        ForEach(TakeRepairPlan.Operation.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden()
                        .reviewAcceptanceProbe("take.repair.operation", state: !busy, text: operation.rawValue)
                }.disabled(busy)
                LabeledContent("Reason") {
                    TextField("Explain the single change, clean rewrite or stop", text: $reason).disabled(busy)
                        .reviewAcceptanceProbe("take.repair.reason", state: !busy, text: reason)
                }
                if snapshot.requirements != nil { noteFields.disabled(busy) }
                DisclosureSection("Iteration limits", probe: "take.repair.limits") {
                    LabeledContent("Rolls per prompt revision") {
                        TextField("Rolls per prompt revision", value: $policy.rollsPerPrompt, format: .number)
                            .reviewAcceptanceProbe("take.repair.rolls", text: String(policy.rollsPerPrompt))
                    }
                    LabeledContent("Failed iterations before clean rewrite") {
                        TextField("Failed iterations before clean rewrite", value: $policy.failuresBeforeRewrite, format: .number)
                            .reviewAcceptanceProbe("take.repair.failures", text: String(policy.failuresBeforeRewrite))
                    }
                    LabeledContent("Clean failures before model-limit review") {
                        TextField("Clean failures before model-limit review", value: $policy.cleanFailuresBeforeModelLimit, format: .number)
                            .reviewAcceptanceProbe("take.repair.clean-failures", text: String(policy.cleanFailuresBeforeModelLimit))
                    }
                    LabeledContent("Control channels before model-limit review") {
                        TextField("Control channels before model-limit review", value: $policy.channelsBeforeModelLimit, format: .number)
                            .reviewAcceptanceProbe("take.repair.channels", text: String(policy.channelsBeforeModelLimit))
                    }
                    LabeledContent("Iterations before simplifying the shot") {
                        TextField("Iterations before simplifying the shot", value: $policy.iterationsBeforeSimplification, format: .number)
                            .reviewAcceptanceProbe("take.repair.simplify-after", text: String(policy.iterationsBeforeSimplification))
                    }
                }.disabled(busy)
                Button("Save iteration decision") {
                    let choice = operation, explanation = reason, kept = note, limits = policy
                    guard let reviewed = reviewSHA256 else { return }
                    busy = true
                    outcome = nil
                    Task {
                        do {
                            let result = try await TakeRepairPlan.save(snapshot: snapshot, operation: choice, reason: explanation,
                                note: kept, policy: limits, reviewSHA256: reviewed, editor: editor)
                            synced = .init(operation: choice, reason: explanation, note: kept, policy: limits)
                            persisted = result.plan
                            outcome = "Decision saved. The host checks the actual request against it before generation."
                            // Supersedes a reload that started before this write and would restore the previous decision.
                            await load()
                        } catch { outcome = error.localizedDescription }
                        busy = false
                    }
                }.buttonStyle(InlineActionButtonStyle(variant: .approval))
                    .disabled(!canSave).reviewAcceptanceProbe("take.repair.save", state: canSave)
                if !hasCurrentReview {
                    // The reason Save is unavailable belongs beside the disabled button.
                    Text(prerequisite)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .reviewAcceptanceProbe("take.repair.prerequisite", text: prerequisite)
                }
                Button("Continue with agent") {
                    guard canContinue else { return }
                    let sent = editor.agentService.send(controlTurn: AgentControlTurn(
                        command: "Read get_render_manifest for \(snapshot.take.phase) and the recorded iteration decision for shot \(snapshot.take.shotID). Apply that decision through the canonical workflow. A stop or rescue decision must not start a generation. Changes to approved shot truth require explicit rewind. Any generation still needs the existing spend approval. " + GenerationRetake.instruction,
                        selections: [.shot(snapshot.shotNumber), .init(label: "Decision", values: [operation.label])],
                        typedText: reason))
                    outcome = sent ? nil : "The agent could not continue. Check its current status and try again."
                }.buttonStyle(InlineActionButtonStyle()).disabled(!canContinue)
                    .reviewAcceptanceProbe("take.repair.continue", state: canContinue, text: reviewSHA256 ?? "")
                    .agentWorkOrderControl()
                if loadedIdentity?.sameScope(loadIdentity) == true, let persisted, persisted.reviewSHA256 != reviewSHA256 {
                    Text("Take review changed. Save the decision again before continuing.").foregroundStyle(AppTheme.Text.secondaryColor)
                }
                if let message = loadFailure ?? outcome {
                    Text(message).foregroundStyle(AppTheme.Text.secondaryColor).reviewAcceptanceProbe("take.repair.message", text: message)
                }
            }.padding(.vertical, AppTheme.Spacing.sm)
        }
        .task(id: loadIdentity) { await load() }
        .onChange(of: draft) { outcome = nil }
    }

    @ViewBuilder
    private var noteFields: some View {
        LabeledTextField(title: String(localized: "What went wrong"), prompt: String(localized: "Describe what you saw in this take"),
            text: $note.observedFault, probe: "take.repair.fault")
        LabeledTextField(title: String(localized: "Possible cause"), prompt: String(localized: "Only if you suspect one"),
            text: $note.suspectedCause, probe: "take.repair.cause")
        LabeledTextField(title: String(localized: "Check in the new take"), prompt: String(localized: "What must be better, and what must stay as it is"),
            text: $note.check, probe: "take.repair.check")
        DisclosureSection("Keep what worked", probe: "take.repair.keep") {
            Text("Mark the sentences behind what worked. A new prompt that changes one of them is not sent. Mark nothing if nothing worked yet.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            ForEach(TakeRepairPlan.sentences(of: snapshot.take.generationInput.prompt), id: \.self) { sentence in
                Toggle(sentence, isOn: Binding(get: { note.protectedPassages.contains(sentence) }, set: { keep in
                    note.protectedPassages.removeAll { $0 == sentence }
                    if keep { note.protectedPassages.append(sentence) }
                }))
            }
            LabeledTextField(title: String(localized: "Reason for a longer prompt"),
                prompt: String(localized: "Leave empty to keep the new prompt within the length of this one"),
                text: $note.longerPromptNeed, probe: "take.repair.longer")
        }
    }

    private func load() async {
        let home = snapshot.home, take = snapshot.take, input = snapshot.take.generationInput
        let identity = loadIdentity, token = UUID()
        loadToken = token
        do {
            let value = try await Task.detached(priority: .utility) {
                guard let root = DataRootResolver.dataRoot(of: home), let shotID = input.promptShotId else { throw ToolError("The iteration project is unavailable.") }
                let current = try TakeRepairPlan.current(shotID: shotID, dataRoot: root)
                let review = try TakeReview.load(take: take, dataRoot: root).flatMap { $0.isDecided ? $0 : nil }
                let bytes = review == nil ? nil : try Data(contentsOf: ProjectLocalFile.resolve(TakeReview.path(takeID: take.id), dataRoot: root))
                if let bytes, try JSONDecoder().decode(TakeReview.self, from: bytes) != review {
                    throw ToolError("The take review changed while loading the iteration decision.")
                }
                return (try TakeRepairPlan.assessment(input: input, dataRoot: root, policy: current?.plan.policy ?? TakeIterationPolicyV1()),
                    current?.plan, bytes.map { FileDigest.sha256(of: $0) })
            }.value
            guard !Task.isCancelled, loadToken == token, editor.workingRoot == home, loadIdentity == identity else { return }
            if loadedIdentity?.sameScope(identity) != true || reviewSHA256 != value.2 { outcome = nil }
            assessment = value.0
            reviewSHA256 = value.2; loadedIdentity = identity
            persisted = value.1
            loadFailure = nil
            // Only an untouched draft follows the saved decision; an edited draft stays the user's.
            if draft == synced, let plan = value.1, plan.takeID == snapshot.take.id {
                operation = plan.operation; reason = plan.reason; note = plan.note ?? .init(); policy = plan.policy
                synced = draft
            }
        } catch {
            guard !Task.isCancelled, loadToken == token, editor.workingRoot == home, loadIdentity == identity else { return }
            reviewSHA256 = nil; loadedIdentity = nil; assessment = nil; persisted = nil
            outcome = nil; loadFailure = error.localizedDescription
        }
    }

    private func guidance(_ value: TakeIterationAssessmentV1) -> String {
        switch value.recommendation {
        case .reviewPending: String(localized: "Review the recorded candidates before diagnosing the failure.")
        case .chooseCandidate: String(localized: "An accepted candidate exists. Choose it or explain why another attempt is needed.")
        case .rerollAvailable: String(localized: "The prompt revision has rolls remaining within the configured limit.")
        case .reviseOneVariable: String(localized: "This revision's batch is complete. Change one variable before another batch.")
        case .cleanRewriteAndChannelChange: String(localized: "Rewrite the prompt from scratch and change the control channel.")
        case .modelLimitEligible: String(localized: "The failure persisted across multiple control channels. Review whether the current route limits the shot, or simplify it, rescue existing coverage or stop.")
        case .simplifyShot: String(localized: "Review the shot's complexity. Simplify the action or framing through an explicit rewind, rescue existing coverage, or stop.")
        }
    }
}
