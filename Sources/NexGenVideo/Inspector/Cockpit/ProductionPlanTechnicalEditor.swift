import NexGenEngine
import SwiftUI

struct ProductionPlanTechnicalEditor: View {
    let shotID: String
    let number: Int
    let home: URL
    @Environment(EditorViewModel.self) private var editor
    @Environment(\.dismiss) private var dismiss
    @State private var snapshot: PipelineProductionPlanWriter.CandidateSnapshot?
    @State private var delivery = ShotDeliveryModeV1.providerVideo
    @State private var candidateID: String?
    @State private var modeID: String?
    @State private var conditioning = PipelineProductionPlanWriter.Conditioning.none
    @State private var nativeDuration = ""
    @State private var sourceIn = "0"
    @State private var resolution: String?
    @State private var endCount = ""
    @State private var endPositions = ""
    @State private var endGaze = ""
    @State private var endZones = ""
    @State private var zonesFocused = false
    @State private var endFraming = ""
    @State private var endAngle = ""
    @State private var endHeight = ""
    @State private var loading = false
    @State private var applying = false
    @State private var stale = false
    @State private var failure: String?
    @State private var generation = UUID()
    @State private var modelScope = ProjectModelChoicePlan.Scope.thisTime

    private var candidate: PipelineProductionPlanWriter.Candidate? { snapshot?.candidates.first { $0.id == candidateID } }
    private var intent: ShotPlanningDraftV1.ShotIntent? { snapshot?.draft.shots.first { $0.shotID == shotID } }
    private var editable: Bool {
        guard editor.workingRoot == home, editor.projectState?.nextPhaseName == "shotlist",
              !loading, !applying, !stale, !editor.agentService.isStreaming, !editor.agentService.isComposerBlocked,
              let root = DataRootResolver.dataRoot(of: home) else { return false }
        _ = editor.pipelinePhaseExecution.snapshot
        return editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: root) == nil
    }
    private var conditioningChoices: [PipelineProductionPlanWriter.Conditioning] {
        if intent?.chainKind == .frameContinuation { return [.predecessorFrame] }
        if intent?.chainKind == .nativeExtension { return [.nativeExtension] }
        if intent?.sourceMode == .aiEnhanced { return [.sourceVideo] }
        return [.none, .start, .end, .startEnd]
    }
    private var endBoundary: ProductionFrameBoundaryV1? {
        guard delivery == .providerVideo, [.end, .startEnd].contains(conditioning) else { return snapshot?.currentChange.endFrameBoundary }
        guard let count = Int(endCount.trimmingCharacters(in: .whitespacesAndNewlines)), count >= 0 else { return nil }
        func optional(_ value: String) -> String? {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return .init(characterCount: count, characterPositions: endPositions, gaze: endGaze,
            visibleZones: endZones.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            framing: optional(endFraming), cameraAngle: optional(endAngle), cameraHeight: optional(endHeight))
    }
    private var change: PipelineProductionPlanWriter.TechnicalChange? {
        guard let snapshot else { return nil }
        if delivery == .timelineAnimatedStill {
            return .init(delivery: delivery, candidateID: nil, modeID: nil, conditioning: .none,
                nativeDurationTicks: nil, sourceInTicks: 0, resolution: resolution, endFrameBoundary: endBoundary)
        }
        guard let duration = try? ProductionTimeEntry.ticks(nativeDuration, timebase: snapshot.projection.timebase),
              let start = try? ProductionTimeEntry.ticks(sourceIn, timebase: snapshot.projection.timebase) else { return nil }
        if [.end, .startEnd].contains(conditioning), endBoundary == nil { return nil }
        return .init(delivery: delivery, candidateID: candidateID, modeID: modeID, conditioning: conditioning,
            nativeDurationTicks: duration, sourceInTicks: start, resolution: resolution, endFrameBoundary: endBoundary)
    }
    private var evaluation: PipelineProductionPlanWriter.Evaluation? {
        guard let snapshot, let change else { return nil }
        return PipelineProductionPlanWriter.evaluateNative(change, snapshot: snapshot)
    }
    private var canApply: Bool {
        editable && evaluation?.canApply == true && (change != snapshot?.currentChange || remembersModel)
    }
    /// The shot's use case the chosen model serves.
    private var preferenceTask: GenerationTask? {
        guard delivery == .providerVideo, let candidate else { return nil }
        let listing = ModelPreferences.shared.state.index.listing(candidate.modelID)
        return GenerationTaskInference.shot(conditioning).first { listing?.tasks.contains($0) == true }
    }
    private var offersProjectScope: Bool {
        guard let candidate, let task = preferenceTask else { return false }
        return ProjectModelRouting.canPrefer(
            candidate.modelID, for: task, preferences: editor.projectModelPreferences,
            state: ModelPreferences.shared.state
        )
    }
    private var remembersModel: Bool { modelScope == .always && offersProjectScope }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text("Production settings · Shot \(number)")
                .interfaceFont(size: AppTheme.Typography.title, weight: AppTheme.FontWeight.semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
                    if loading { ProgressView("Loading current models and references…") }
                    if let snapshot {
                        Text(snapshot.shot.primaryAction).textSelection(.enabled)
                        if let timing = snapshot.projection.timing(for: shotID) {
                            Text("Planned duration: \(PackSurfaceFormat.position(snapshot.projection.timebase.seconds(for: timing.durationTicks)))")
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        LabeledContent("Output") {
                            Picker("Output", selection: $delivery) {
                                Text("Generated video").tag(ShotDeliveryModeV1.providerVideo)
                                if intent?.sourceMode == .generated && intent?.chainKind == ShotPlanningDraftV1.ShotIntent.ChainKind.none {
                                    Text("Animated still").tag(ShotDeliveryModeV1.timelineAnimatedStill)
                                }
                            }.labelsHidden().reviewAcceptanceProbe("production.technical.delivery", state: editable, text: delivery.rawValue)
                        }.disabled(!editable)
                        if delivery == .providerVideo { videoFields(snapshot) }
                        else {
                            Text("Frames supplies the approved image. The timeline animates it across the complete planned shot.")
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        if let evaluation {
                            ForEach(evaluation.deficits, id: \.self) { reason in
                                Label(reason, systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(AppTheme.Status.warningColor).textSelection(.enabled)
                            }
                            .reviewAcceptanceProbe("production.technical.validation", text: evaluation.deficits.joined(separator: "\n"))
                        } else {
                            Text("Enter valid times and, when required, a nonnegative end-frame character count.").foregroundStyle(AppTheme.Status.warningColor)
                                .reviewAcceptanceProbe("production.technical.validation", text: "Enter valid times and, when required, a nonnegative end-frame character count.")
                        }
                    }
                    if let failure { Text(failure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled).reviewAcceptanceProbe("production.technical.error", text: failure) }
                    if stale { Text("The Shot List, references or model capabilities changed. Reload before applying this edit.").foregroundStyle(AppTheme.Status.warningColor).reviewAcceptanceProbe("production.technical.stale") }
                    if stale || failure != nil {
                        Button(snapshot == nil ? "Reload settings" : "Discard edits and reload") { Task { await load() } }
                            .buttonStyle(InlineActionButtonStyle()).disabled(loading || applying)
                            .reviewAcceptanceProbe("production.technical.reload", state: !loading && !applying)
                    }
                }.textFieldStyle(.roundedBorder)
            }.disabled(loading || applying)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(applying)
                    .reviewAcceptanceProbe("production.technical.cancel", state: !applying)
                Spacer(minLength: AppTheme.Spacing.sm)
                if applying { ProgressView().controlSize(.small) }
                Button("Apply production settings") { apply() }
                    .buttonStyle(.capsule(.prominent, size: .regular)).keyboardShortcut(zonesFocused ? nil : .defaultAction)
                    .disabled(!canApply).reviewAcceptanceProbe("production.technical.apply", state: canApply)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui).padding(AppTheme.Spacing.lg)
        .frame(width: AppTheme.Layout.productionDecisionReviewWidth, height: AppTheme.Layout.productionDecisionReviewHeight)
        .task { await load() }
        .onChange(of: editor.engineStateRevision) { _, _ in if !applying { Task { await checkCurrent() } } }
        .onChange(of: editor.workingRoot) { _, value in if value != home { stale = true } }
        .onChange(of: candidateID) { _, _ in
            if let candidate, !candidate.modeIDs.contains(modeID ?? "") { modeID = candidate.modeIDs.first }
        }
    }

    private func videoFields(_ snapshot: PipelineProductionPlanWriter.CandidateSnapshot) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            LabeledContent("Model") {
                Picker("Model", selection: $candidateID) {
                    Text(snapshot.currentChange.candidateID == nil ? "Choose an available model" : "Choose model").tag(String?.none)
                    ForEach(snapshot.candidates) { candidate in
                        Text("\(candidate.displayName) · \(ProductionPlanPresentation.provider(candidate.offering.providerID))").tag(Optional(candidate.id))
                    }
                }.labelsHidden().reviewAcceptanceProbe("production.technical.model", state: editable, text: candidateID ?? "")
            }
            if offersProjectScope {
                LabeledContent("Use") {
                    Picker("Use", selection: $modelScope) {
                        ForEach(ProjectModelChoicePlan.Scope.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().reviewAcceptanceProbe("production.technical.modelScope", state: editable, text: modelScope.rawValue)
                }
            }
            if snapshot.candidates.isEmpty {
                Text("No connected provider currently offers a verified video model. Connect a provider and refresh its models in Settings.")
                    .foregroundStyle(AppTheme.Status.warningColor)
            }
            if let candidate {
                LabeledContent("Provider mode") {
                    Picker("Provider mode", selection: $modeID) {
                        Text("Choose mode").tag(String?.none)
                        ForEach(candidate.modeIDs, id: \.self) {
                            Text($0.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").capitalized).tag(Optional($0))
                        }
                    }.labelsHidden().reviewAcceptanceProbe("production.technical.mode", state: editable, text: modeID ?? "")
                }
                LabeledContent("Resolution") {
                    Picker("Resolution", selection: $resolution) {
                        Text(candidate.resolutions.isEmpty ? "Provider default" : "Same as Brief").tag(String?.none)
                        if let resolution, !candidate.resolutions.contains(resolution) {
                            Text("Unavailable: \(resolution)").tag(Optional(resolution)).disabled(true)
                        }
                        ForEach(candidate.resolutions, id: \.self) { Text($0).tag(Optional($0)) }
                    }.labelsHidden().reviewAcceptanceProbe("production.technical.resolution", state: editable, text: resolution ?? "")
                }
                if !candidate.durationValues.isEmpty {
                    Text("Available durations: \(candidate.durationValues.map { "\($0) s" }.joined(separator: ", "))")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                } else if let minimum = candidate.durationMinimum, let maximum = candidate.durationMaximum {
                    Text("Available duration: \(minimum)–\(maximum) s").foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            LabeledContent("Conditioning") {
                Picker("Conditioning", selection: $conditioning) {
                    ForEach(conditioningChoices, id: \.self) { Text(conditioningLabel($0)).tag($0) }
                }.labelsHidden().reviewAcceptanceProbe("production.technical.conditioning", state: editable, text: conditioning.rawValue)
            }
            if [.end, .startEnd].contains(conditioning) { endBoundaryFields }
            LabeledTextField(title: "Generated duration", prompt: "Seconds", text: $nativeDuration,
                probe: "production.technical.duration", axis: .horizontal)
            LabeledTextField(title: "Use generated video from", prompt: "Seconds", text: $sourceIn,
                probe: "production.technical.trim", axis: .horizontal)
            if let change, let timing = snapshot.projection.timing(for: shotID) {
                let end = change.sourceInTicks.addingReportingOverflow(timing.durationTicks)
                if !end.overflow {
                    Text("Selected output: \(PackSurfaceFormat.position(snapshot.projection.timebase.seconds(for: change.sourceInTicks)))–\(PackSurfaceFormat.position(snapshot.projection.timebase.seconds(for: end.partialValue)))")
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            if intent?.sourceMode == .aiEnhanced {
                Text("The source video's selected input range stays bound to Shot Planning. These times select the new provider output.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
            }
        }.disabled(!editable)
    }

    private func conditioningLabel(_ value: PipelineProductionPlanWriter.Conditioning) -> String {
        switch value {
        case .none: "Text and references"
        case .start: "Start frame"
        case .end: "End frame"
        case .startEnd: "Start and end frames"
        case .predecessorFrame: "Previous shot's last frame"
        case .nativeExtension: "Extend previous shot's video"
        case .sourceVideo: "Selected source video"
        }
    }

    private var endBoundaryFields: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("End frame").fontWeight(AppTheme.FontWeight.semibold)
            Text("Describe the shot's declared final composition. Moving cameras require end framing, angle and height.")
                .foregroundStyle(AppTheme.Text.secondaryColor)
            LabeledTextField(title: "Visible characters at the end", prompt: "Number of characters", text: $endCount,
                probe: "production.technical.end.count", axis: .horizontal)
            LabeledTextField(title: "Character positions at the end", prompt: "Where each character stands", text: $endPositions,
                probe: "production.technical.end.positions", axis: .horizontal)
            LabeledTextField(title: "Gaze at the end", prompt: "Where the characters look", text: $endGaze,
                probe: "production.technical.end.gaze", axis: .horizontal)
            LabeledLineListEditor(title: "Visible zones at the end", prompt: "One zone per line", text: $endZones,
                probe: "production.technical.end.zones", focused: $zonesFocused)
            LabeledTextField(title: "End framing", prompt: "Shot size and composition", text: $endFraming,
                probe: "production.technical.end.framing", axis: .horizontal)
            LabeledTextField(title: "End camera angle", prompt: "Camera angle", text: $endAngle,
                probe: "production.technical.end.angle", axis: .horizontal)
            LabeledTextField(title: "End camera height", prompt: "Camera height", text: $endHeight,
                probe: "production.technical.end.height", axis: .horizontal)
        }
    }

    private func load() async {
        let token = UUID(); generation = token
        loading = true; failure = nil
        defer { if generation == token { loading = false } }
        guard editor.workingRoot == home else { stale = true; return }
        do {
            let value = try await PipelineProductionPlanWriter.readCandidateSnapshot(shotID: shotID, editor: editor)
            guard !Task.isCancelled, generation == token, editor.workingRoot == home else { return }
            snapshot = value; stale = false
            let current = value.currentChange
            delivery = current.delivery; modeID = current.modeID
            candidateID = current.candidateID
                ?? (current.delivery == .providerVideo ? preferredCandidateID(value, conditioning: current.conditioning) : nil)
            conditioning = current.conditioning; resolution = current.resolution
            nativeDuration = current.nativeDurationTicks.map {
                ProductionTimeEntry.seconds($0, timebase: value.projection.timebase)
            } ?? ""
            sourceIn = ProductionTimeEntry.seconds(current.sourceInTicks, timebase: value.projection.timebase)
            let boundary = current.endFrameBoundary
            endCount = boundary.map { String($0.characterCount) } ?? ""
            endPositions = boundary?.characterPositions ?? ""; endGaze = boundary?.gaze ?? ""
            endZones = boundary?.visibleZones.joined(separator: "\n") ?? ""
            endFraming = boundary?.framing ?? ""; endAngle = boundary?.cameraAngle ?? ""; endHeight = boundary?.cameraHeight ?? ""
        } catch {
            guard generation == token, editor.workingRoot == home else { return }
            failure = error.localizedDescription; stale = true
        }
    }

    private func checkCurrent() async {
        guard !loading, !applying, !stale, let snapshot, editor.workingRoot == home else { return }
        let token = generation
        do {
            let current = try await PipelineProductionPlanWriter.readCandidateSnapshot(shotID: shotID, editor: editor)
            guard generation == token, !applying else { return }
            if current.fingerprint != snapshot.fingerprint { stale = true }
        } catch { if generation == token && !applying { stale = true } }
    }

    /// The offered candidate of the project's preferred model for the shot's use case.
    private func preferredCandidateID(
        _ snapshot: PipelineProductionPlanWriter.CandidateSnapshot,
        conditioning: PipelineProductionPlanWriter.Conditioning
    ) -> String? {
        let preferences = ModelPreferences.shared
        for task in GenerationTaskInference.shot(conditioning) {
            let route = ProjectModelRouting.route(
                for: task, preferences: editor.projectModelPreferences, state: preferences.state,
                isEnabled: { preferences.isEnabled($0, in: editor) }
            )
            guard route.source == .project, let preferredID = route.preferredID else { continue }
            if let match = snapshot.candidates.first(where: { $0.modelID == preferredID }) { return match.id }
        }
        return nil
    }

    private func apply() {
        guard canApply, let snapshot, let change else { return }
        let remembered = remembersModel ? candidate.flatMap { item in preferenceTask.map { (item.modelID, $0) } } : nil
        applying = true; failure = nil
        Task {
            defer { applying = false }
            do {
                if change != snapshot.currentChange {
                    _ = try await PipelineProductionPlanWriter.applyNative(change, snapshot: snapshot, editor: editor)
                }
                if let remembered, editor.workingRoot == home { editor.setPreferredModel(remembered.0, for: remembered.1) }
                if editor.workingRoot == home { dismiss() }
            } catch {
                guard editor.workingRoot == home else { return }
                failure = error.localizedDescription
                applying = false
                await checkCurrent()
            }
        }
    }
}
