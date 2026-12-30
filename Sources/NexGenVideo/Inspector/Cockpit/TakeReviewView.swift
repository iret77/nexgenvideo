import AVKit
import SwiftUI
import NexGenEngine

struct TakeReviewView: View {
    private let onOpen: (() -> Void)?
    @Environment(EditorViewModel.self) private var editor
    @State private var presented = false
    @State private var imagePresentation: ProductionImagePresentation?
    @State private var takes: [TakeChoice] = []
    @State private var selectedID = ""
    @State private var snapshot: TakeReview.Snapshot?
    @State private var player: AVPlayer?
    @State private var findings: [TakeReview.Finding] = []
    @State private var requirements: [TakeReview.RequirementResult] = []
    @State private var saved: TakeReview?
    /// The review on file, also while it is done again.
    @State private var recorded: TakeReview?
    @State private var verdict = TakeReview.Verdict.conforms
    @State private var observation = ""
    @State private var start = 0.0
    @State private var end = 0.0
    @State private var message: String?
    @State private var busy = false
    @State private var canWrite = false
    @State private var queue: TakeReviewQueue?
    @State private var queueHome: URL?
    @State private var queueGeneration: UUID?
    @State private var queueRevision = 0
    @State private var loadToken = UUID()

    private struct TakeChoice: Identifiable, Sendable {
        let take: PipelineRenderTakeV1
        let title: String
        let shotNumber: Int?
        /// The heading of its tiles.
        var shotLabel = ""
        var id: String { take.id }
    }

    init(initialTakeID: String = "", onOpen: (() -> Void)? = nil) {
        _selectedID = State(initialValue: initialTakeID)
        self.onOpen = onOpen
    }

    var body: some View {
        Button("Review video takes") { onOpen?(); presented = true }
            .buttonStyle(InlineActionButtonStyle())
            .reviewAcceptanceProbe("take.open")
            .sheet(isPresented: $presented) { reviewSheet }
    }

    private var reviewSheet: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            HStack {
                Text("Video takes").fontWeight(AppTheme.FontWeight.semibold)
                Spacer()
                Button("Close") { presented = false }.buttonStyle(InlineActionButtonStyle())
                    .reviewAcceptanceProbe("take.close")
            }
            if takes.isEmpty { Text("No recorded video takes. Record a completed render to begin review.") }
            else {
                LabeledContent("Take") {
                    Picker("Take", selection: $selectedID) {
                        Text("Choose a take").tag("")
                        ForEach(takes) { choice in
                            Text("\(choice.shotLabel) · \(choice.title) · \(TakeTilePresentation.date(choice.take.recordedAt))").tag(choice.id)
                        }
                    }.labelsHidden()
                        .reviewAcceptanceProbe("take.picker", text: selectedID)
                }.disabled(busy)
                if let snapshot {
                    NativeVideoPlayer(player: player).frame(minHeight: AppTheme.Layout.previewMinHeight)
                        .reviewAcceptanceProbe("take.preview.player")
                    if snapshot.requirements != nil {
                        TakeRequirementsView(results: $requirements, duration: snapshot.durationSeconds).disabled(busy)
                    }
                    TakeRangeReviewView(snapshot: snapshot, wholeTakePlayer: player, canWrite: canWrite, fitsScrollViewport: false).id(snapshot.take.id)
                    TakeRepairView(snapshot: snapshot, canWrite: canWrite).id(snapshot.take.id)
                    // Scrolls with the sheet: a capped nested region is shorter than one tile at 150 %.
                    DisclosureSection("Submitted direction and image references", probe: "take.references") {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                            PromptTextBlock(text: snapshot.take.generationInput.prompt, subject: snapshot.take.id)
                            let images = ProductionImage.takeReferences(snapshot)
                            ForEach(images.indices, id: \.self) { index in
                                ProductionImageThumbnail(image: images[index], images: images, backLabel: "Take review",
                                    tileHeight: AppTheme.ComponentSize.toolImagePreviewMaxHeight,
                                    probe: "take.reference.open.\(index)")
                            }
                        }
                    }
                    Button("Use reviewed take") {
                        busy = true
                        Task {
                            do {
                                try await TakeReview.select(take: snapshot.take, home: snapshot.home, editor: editor)
                                message = "Take selected. Its source and conditioning were revalidated."
                            } catch { message = error.localizedDescription }
                            busy = false
                        }
                    }.buttonStyle(InlineActionButtonStyle(variant: .approval))
                        .reviewAcceptanceProbe("take.use", state: !busy && canSelect && canWrite)
                        .disabled(busy || !canSelect || !canWrite)
                    if let useProblem {
                        Text(useProblem).foregroundStyle(AppTheme.Text.secondaryColor)
                            .reviewAcceptanceProbe("take.use.reason", text: useProblem)
                    }
                    nextShotView(snapshot)
                    if passesOpen {
                        let pass = TakeReview.Pass.allCases[findings.count]
                        Text("\(findings.count + 1) of 6 · \(pass.label)").fontWeight(AppTheme.FontWeight.semibold)
                            .reviewAcceptanceProbe("take.pass", text: pass.rawValue)
                        if pass == .identity {
                            Text("Check subject and scene identity, including objects when no person is present.")
                                .foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        LabeledContent("Finding") {
                            Picker("Finding", selection: $verdict) {
                                Text(verdictLabel(.conforms)).tag(TakeReview.Verdict.conforms)
                                Text("Reject").tag(TakeReview.Verdict.rejected)
                                if pass != .identity { Text("Accept deviation — explain").tag(TakeReview.Verdict.acceptedDeviation) }
                                if pass != .identity { Text("Not applicable — explain").tag(TakeReview.Verdict.notApplicable) }
                            }.labelsHidden()
                            .reviewAcceptanceProbe("take.verdict", text: verdict.rawValue)
                        }
                        TextField("Describe what you observed in this take", text: $observation)
                            .reviewAcceptanceProbe("take.observation", text: observation)
                        HStack {
                            TextField("Start seconds", value: $start, format: .number)
                                .reviewAcceptanceProbe("take.start", text: String(start))
                            TextField("End seconds", value: $end, format: .number)
                                .reviewAcceptanceProbe("take.end", text: String(end))
                        }
                        let canRecord = !busy && !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            && start.isFinite && end.isFinite && start >= 0 && end > start && end <= snapshot.durationSeconds
                        Button("Record pass") {
                            findings.append(.init(pass: pass, verdict: verdict, observation: observation, startSeconds: start, endSeconds: end))
                            observation = ""; verdict = .conforms; start = 0; end = snapshot.durationSeconds
                        }
                        .buttonStyle(InlineActionButtonStyle(variant: .approval))
                        .reviewAcceptanceProbe("take.record-pass", state: canRecord, text: String(findings.count))
                        .disabled(!canRecord)
                    } else {
                        ForEach(findings, id: \.pass) { finding in
                            if finding.pass != findings.first?.pass { AppDivider() }
                            findingRow(finding, snapshot: snapshot)
                        }
                        if let passHint { Text(passHint).foregroundStyle(AppTheme.Text.secondaryColor) }
                    }
                    if snapshot.requirements != nil || !passesOpen {
                        let canSave = !busy && canWrite && hasRecordableReview(snapshot)
                        Button("Save take review") {
                            busy = true
                            Task {
                                do {
                                    try await TakeReview.save(snapshot: snapshot,
                                        requirements: snapshot.requirements == nil ? nil : requirements, findings: findings, editor: editor)
                                    await editor.refreshEngineState()
                                    message = "Review saved for this exact take. Rejected takes cannot pass Render approval."
                                    let review = try await savedReview(snapshot)
                                    if selectedID == snapshot.take.id, editor.workingRoot == snapshot.home { show(review, of: snapshot) }
                                } catch { message = error.localizedDescription }
                                busy = false
                            }
                        }.buttonStyle(InlineActionButtonStyle(variant: .approval))
                            .reviewAcceptanceProbe("take.save", state: canSave, text: String(findings.count))
                            .disabled(!canSave)
                        Button("Review again") { observation = ""; verdict = .conforms; start = 0; end = snapshot.durationSeconds; show(nil, of: snapshot, restarting: true) }
                            .reviewAcceptanceProbe("take.review-again", state: !busy)
                            .buttonStyle(InlineActionButtonStyle()).disabled(busy)
                    }
                }
            }
            if let message { Text(message).foregroundStyle(AppTheme.Text.secondaryColor).reviewAcceptanceProbe("take.message", text: message) }
            if !canWrite { Text("Save reviews and select takes during Render. Rewind Render before changing an approved selection.").foregroundStyle(AppTheme.Text.secondaryColor) }
        }
        .padding(AppTheme.Spacing.lg)
        }
        .modifier(ProductionImageViewerHost(presentation: $imagePresentation))
        .frame(minWidth: AppTheme.Layout.takeReviewWidth)
        .frame(maxHeight: AppTheme.Layout.takeReviewMaxHeight)
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: editor.engineStateRevision) { await load() }
        .task(id: selectedID) { await select() }
        .onDisappear { player?.pause() }
        .onChange(of: editor.workingRoot) { _, _ in presented = false; snapshot = nil; player?.pause(); player = nil }
    }

    /// The six passes follow the required results: a missing one already rejects the take.
    private var passesOpen: Bool {
        findings.count < TakeReview.Pass.allCases.count && findings.last?.verdict != .rejected
            && requirements.allSatisfy { $0.verdict == .seen && $0.isRecordable(duration: snapshot?.durationSeconds ?? 0) }
    }

    private var passHint: String? {
        if requirements.contains(where: { $0.verdict == .missing }) {
            return String(localized: "A required result is missing, so this take is rejected. Save the review.")
        }
        return requirements.contains(where: { $0.verdict == .open })
            ? String(localized: "The six passes follow once every required result is decided.") : nil
    }

    private var canSelect: Bool { saved?.accepted == true && useProblem == nil }

    /// Why a take with required results cannot be used yet.
    private var useProblem: String? {
        guard let snapshot, snapshot.requirements != nil else { return nil }
        switch saved?.state {
        case .accepted?:
            guard saved?.requirements == requirements, saved?.findings == findings else {
                return String(localized: "Save the changed review before using this take.")
            }
            return saved.flatMap { snapshot.filmRange?.problem(for: $0) }
        case .rejected?: return String(localized: "This take is rejected. Its reason is in the saved review.")
        case .planChanged?: return String(localized: "The plan changed after this review. Check the required results again and save the review.")
        case .open?, nil: return String(localized: "Decide every required result, finish the six passes and save the review before using this take.")
        }
    }

    private func hasRecordableReview(_ snapshot: TakeReview.Snapshot) -> Bool {
        guard snapshot.requirements != nil else { return true }
        return TakeReview.canSave(requirements, findings: findings, duration: snapshot.durationSeconds, over: recorded)
    }

    private func savedReview(_ snapshot: TakeReview.Snapshot) async throws -> TakeReview? {
        try await Task.detached(priority: .userInitiated) {
            guard let root = DataRootResolver.dataRoot(of: snapshot.home) else { return nil }
            return try TakeReview.load(take: snapshot.take, dataRoot: root)
        }.value
    }

    /// Passes judged against another plan start again; results of unchanged requirements stay.
    private func show(_ review: TakeReview?, of snapshot: TakeReview.Snapshot, restarting: Bool = false) {
        saved = review
        if !restarting { recorded = review }
        findings = review?.planChanged == true ? [] : review?.findings ?? []
        requirements = (snapshot.requirements ?? []).map { wanted in
            review?.requirements?.first { $0.requirement == wanted } ?? TakeReview.RequirementResult(requirement: wanted)
        }
    }

    private func load() async {
        let token = UUID(); loadToken = token
        let generation = editor.openWorkingCopyGeneration
        let revision = editor.engineStateRevision
        canWrite = false
        queue = nil
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home) else { return }
        canWrite = (try? PipelinePhaseAccess.requireCurrentPhaseAndIntake("render", dataRoot: root,
            declaredBinding: editor.declaredPluginBinding,
            declaredProductionContract: editor.declaredProductionContract)) != nil
        do {
            let productionV2 = editor.usesProductionPlanningV2
            let values = try await Task.detached(priority: .userInitiated) {
                let project = try YAMLArtifactStore(dataRoot: root).load(ProjectMeta.self, at: PipelineLayout.projectFile).project
                let projection = productionV2 ? try ProductionPlanningLineageV2.projection(dataRoot: root) : nil
                let choices = try ["preview", "final"].flatMap { phase -> [TakeChoice] in
                    let takes = try PipelineRenderTakeStore.load(dataRoot: root, project: project, phase: phase).takeIDs.map {
                        try PipelineRenderTakeStore.take(id: $0, dataRoot: root)
                    }
                    let titles = TakeTilePresentation.titles(takes.map { .init($0) })
                    return takes.map { take -> TakeChoice in
                        let number = projection?.shots.firstIndex { $0.id == take.shotID }
                        return TakeChoice(take: take, title: titles[take.id] ?? take.id, shotNumber: number.map { $0 + 1 })
                    }
                }
                return choices
            }.value
            guard !Task.isCancelled, loadToken == token, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            takes = TakeTilePresentation.listed(TakeTilePresentation.shotGroups(values, recording: { .init($0.take) }, shotNumber: \.shotNumber,
                unplannedTitle: { productionV2 ? String(localized: "Previous plan shot") : $0 })).map { choice, shot in
                var labeled = choice
                labeled.shotLabel = shot
                return labeled
            }
            guard productionV2 else { return }
            let loadedQueue = try await TakeReviewQueue.load(takes: values.map(\.take), dataRoot: root)
            guard !Task.isCancelled, loadToken == token, editor.workingRoot == home,
                  editor.openWorkingCopyGeneration == generation, editor.engineStateRevision == revision else { return }
            queue = loadedQueue; queueHome = home; queueGeneration = generation; queueRevision = revision
        } catch {
            if !Task.isCancelled, loadToken == token, editor.workingRoot == home,
               editor.openWorkingCopyGeneration == generation { message = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func nextShotView(_ snapshot: TakeReview.Snapshot) -> some View {
        if snapshot.take.phase == "final", queueHome == editor.workingRoot,
           queueGeneration == editor.openWorkingCopyGeneration, queueRevision == editor.engineStateRevision,
           let queue {
            TakeReviewNextShotView(queue: queue, shotID: snapshot.take.shotID, enabled: !busy) { takeID in
                player?.pause(); selectedID = takeID
            }
        }
    }

    private func select() async {
        player?.pause(); player = nil; snapshot = nil; findings = []; requirements = []; saved = nil; observation = ""; message = nil
        guard !selectedID.isEmpty, let home = editor.workingRoot else { return }
        let id = selectedID
        busy = true
        defer { busy = false }
        do {
            let value = try await TakeReview.capture(takeID: id, home: home, editor: editor)
            var review: TakeReview?, problem: String?
            do { review = try await savedReview(value) } catch { problem = error.localizedDescription }
            guard selectedID == id, editor.workingRoot == home else { return }
            snapshot = value; start = 0; end = value.durationSeconds; verdict = .conforms
            player = AVPlayer(url: value.mediaURL)
            show(review, of: value); message = problem
        } catch { if selectedID == id, editor.workingRoot == home { message = error.localizedDescription } }
    }

    private func findingRow(_ finding: TakeReview.Finding, snapshot: TakeReview.Snapshot) -> some View {
        let verdict = verdictLabel(finding.verdict)
        return ReviewFindingRow(line: finding.observation,
            place: SequenceFindingPresentation.second(finding.startSeconds) + " · " + finding.pass.label,
            weight: finding.verdict == .rejected ? .blocking : finding.verdict == .conforms ? .accepted : .note,
            meaning: verdict, detailsProbe: "take.finding.details." + finding.pass.rawValue) {
            ReviewFindingPicture(content: .picture(snapshot.still(finding)), probe: "take.finding.picture." + finding.pass.rawValue)
        } action: {
            EmptyView()
        } details: {
            Text("\(finding.pass.label) · \(verdict)")
            Text(PackSurfaceFormat.position(finding.startSeconds) + "–" + PackSurfaceFormat.position(finding.endSeconds)).monospacedDigit()
        }
    }

    private func verdictLabel(_ value: TakeReview.Verdict) -> String {
        switch value {
        case .conforms: String(localized: "Meets the approved plan")
        case .rejected: String(localized: "Rejected")
        case .acceptedDeviation: String(localized: "Accepted deviation")
        case .notApplicable: String(localized: "Not applicable")
        }
    }
}

extension TakeReview.Snapshot {
    /// The still of the take where a finding begins.
    func still(_ finding: TakeReview.Finding) -> ProductionPicture {
        let ticks = Int64(durationTimescale)
        let start = min(Int64((finding.startSeconds * Double(ticks)).rounded()), durationValue - 1)
        return .init(root: home, path: take.output.path, sha256: take.output.sha256,
            range: .init(timebase: .init(ticksPerSecond: ticks, fpsNumerator: ticks), startTicks: start, durationTicks: 1))
    }
}
