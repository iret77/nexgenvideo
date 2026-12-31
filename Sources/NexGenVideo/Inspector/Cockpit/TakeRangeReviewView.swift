import AVKit
import SwiftUI
import NexGenEngine

struct TakeRangeReviewView: View {
    @Environment(EditorViewModel.self) private var editor
    let snapshot: TakeReview.Snapshot
    let wholeTakePlayer: AVPlayer?
    let canWrite: Bool
    var fitsScrollViewport = true
    @State private var firstFrame = 0
    @State private var endFrame = 0
    @State private var player: AVPlayer?
    @State private var findings: [TakeReview.Finding] = []
    @State private var observation = ""
    @State private var verdict = TakeReview.Verdict.conforms
    @State private var reviewID: String?
    // One value: the rows of the closed saved section read most of it only once they are shown, and a part nobody read before would keep its first value there.
    @State private var saved = Saved()
    @State private var includeAudio = false
    @State private var busy = false
    @State private var message: String?

    struct Saved {
        var ranges: [ReviewedTakeRange.Stored] = []
        var selectedRangeID: String?
        var takeReview: TakeReview?
        var shotLength: ReviewedTakeRange.ShotLength?
        /// Why the planned length of the shot is unknown.
        var lengthProblem: String?
        /// The current take review and shot length have been read.
        var isChecked = false

        /// Why a saved range can no longer be used, judged by the current take review.
        func problem(with range: ReviewedTakeRange.Range) -> String? {
            isChecked ? range.requirementProblem(review: takeReview) : nil
        }

        /// Why a range cannot stand for its shot.
        func shotProblem(with range: ReviewedTakeRange.Range, timelineFPS: Int) -> String? {
            lengthProblem ?? range.useProblem(shotLength: shotLength, timelineFPS: timelineFPS)
        }

        func canStandForShot(_ range: ReviewedTakeRange.Range, timelineFPS: Int) -> Bool {
            isChecked && shotProblem(with: range, timelineFPS: timelineFPS) == nil
        }
    }

    private var range: ReviewedTakeRange.Range {
        .init(startFrame: firstFrame, endFrame: endFrame, fps: editor.timeline.fps)
    }
    private var validRange: Bool { (try? range.validate(sourceDuration: snapshot.durationSeconds)) != nil }

    /// Whether the plan asks for no results or the current take review has been read.
    private var resultsKnown: Bool { snapshot.requirements == nil || saved.isChecked }

    /// The required result this range would lose, while the range is still being chosen.
    private var requirementProblem: String? {
        snapshot.requirements != nil && validRange ? range.requirementProblem(review: saved.takeReview) : nil
    }

    var body: some View {
        DisclosureSection("Review a source range", probe: "take.range.open") {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Keep a usable part of this take with its own review. The original take's verdict remains separate.")
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                Text("Source frames at \(editor.timeline.fps) fps; end frame excluded.")
                HStack {
                    TextField("First frame", value: $firstFrame, format: .number)
                        .reviewAcceptanceProbe("take.range.start", text: String(firstFrame))
                    TextField("End frame", value: $endFrame, format: .number)
                        .reviewAcceptanceProbe("take.range.end", text: String(endFrame))
                }.disabled(busy)
                if let requirementProblem {
                    Text(requirementProblem).foregroundStyle(AppTheme.Text.secondaryColor)
                        .reviewAcceptanceProbe("take.range.requirement", text: requirementProblem)
                }
                Button("Play source range") { playRange() }
                    .buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("take.range.play")
                    .disabled(busy || !validRange)
                if player != nil {
                    Group {
                        // A content-sized sheet has no stable viewport height to fit against.
                        if fitsScrollViewport {
                            NativeVideoPlayer(player: player).scrollViewportFittedHeight(AppTheme.Layout.reviewPlayerMaxHeight)
                        } else {
                            NativeVideoPlayer(player: player).frame(height: AppTheme.Layout.reviewPlayerMaxHeight)
                        }
                    }
                    .reviewAcceptanceProbe("take.range.player")
                }
                if findings.count < TakeReview.Pass.allCases.count {
                    let pass = TakeReview.Pass.allCases[findings.count]
                    Text("Range review · \(findings.count + 1) of 6 · \(pass.label)")
                        .fontWeight(AppTheme.FontWeight.semibold)
                        .reviewAcceptanceProbe("take.range.pass", text: pass.rawValue)
                    Picker("Range finding", selection: $verdict) {
                        Text("Meets the approved plan").tag(TakeReview.Verdict.conforms)
                        if pass != .identity {
                            Text("Accept deviation — explain").tag(TakeReview.Verdict.acceptedDeviation)
                            Text("Not applicable — explain").tag(TakeReview.Verdict.notApplicable)
                        }
                    }.reviewAcceptanceProbe("take.range.verdict", text: verdict.rawValue)
                        .disabled(busy)
                    TextField("Describe what you observed throughout this range", text: $observation).reviewAcceptanceProbe("take.range.observation", text: observation)
                        .disabled(busy)
                    let canRecord = !busy && validRange && requirementProblem == nil && player != nil
                        && !observation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    Button("Accept range pass") {
                        findings.append(.init(pass: pass, verdict: verdict, observation: observation,
                            startSeconds: 0, endSeconds: range.durationSeconds))
                        observation = ""; verdict = .conforms
                    }.buttonStyle(InlineActionButtonStyle(variant: .approval))
                        .disabled(!canRecord)
                        .reviewAcceptanceProbe("take.range.record-pass", state: canRecord)
                } else if reviewID == nil {
                    Button("Save reviewed range") {
                        let selectedRange = range
                        let observations = findings
                        busy = true
                        Task {
                            do {
                                reviewID = try await ReviewedTakeRange.save(snapshot: snapshot, range: selectedRange, findings: observations, editor: editor)
                                message = "Range review saved. The complete take's verdict is unchanged."
                                await loadSaved()
                            } catch { message = error.localizedDescription }
                            busy = false
                        }
                    }.buttonStyle(InlineActionButtonStyle(variant: .approval)).reviewAcceptanceProbe("take.range.save")
                        .disabled(busy || !validRange || requirementProblem != nil || !canWrite)
                }
                if reviewID != nil || !saved.ranges.isEmpty {
                    Toggle("Include take audio", isOn: $includeAudio).disabled(busy)
                        .reviewAcceptanceProbe("take.range.audio", state: includeAudio)
                }
                if let reviewID {
                    useForShotButton(reviewID, range: range, resultsInside: resultsKnown && requirementProblem == nil)
                    Button("Add reviewed range at playhead") {
                        let withAudio = includeAudio
                        busy = true
                        Task {
                            do {
                                try await ReviewedTakeRange.addToTimeline(id: reviewID, home: snapshot.home, includeAudio: withAudio, editor: editor)
                                message = "Reviewed range added on a new track. Its original source remains intact."
                            } catch { message = error.localizedDescription }
                            busy = false
                        }
                    }.buttonStyle(InlineActionButtonStyle(variant: .approval)).reviewAcceptanceProbe("take.range.add")
                        .disabled(busy || !canWrite || !resultsKnown || requirementProblem != nil)
                }
                Button("Discard range review draft") { reset() }
                    .buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("take.range.discard")
                    .disabled(busy)
                if !saved.ranges.isEmpty {
                    DisclosureSection("Saved reviewed ranges", probe: "take.range.saved.open") {
                        ForEach(saved.ranges) { stored in
                            let resultProblem = snapshot.requirements == nil ? nil : saved.problem(with: stored.review.range)
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                                Text("Frames \(stored.review.range.startFrame)–\(stored.review.range.endFrame) at \(stored.review.range.fps) fps")
                                    .fontWeight(AppTheme.FontWeight.semibold)
                                ForEach(stored.review.findings, id: \.pass) { finding in
                                    Text("\(finding.pass.label): \(finding.observation)")
                                }
                                if let resultProblem {
                                    Text(resultProblem).foregroundStyle(AppTheme.Text.secondaryColor)
                                        .reviewAcceptanceProbe("take.range.result.\(stored.id)", text: resultProblem)
                                }
                                useForShotButton(stored.id, range: stored.review.range, resultsInside: resultsKnown && resultProblem == nil)
                                Button("Add this reviewed range at playhead") {
                                    let withAudio = includeAudio
                                    busy = true
                                    Task {
                                        do {
                                            try await ReviewedTakeRange.addToTimeline(id: stored.id, home: snapshot.home, includeAudio: withAudio, editor: editor)
                                            message = "Reviewed range added on a new track."
                                        } catch { message = error.localizedDescription }
                                        busy = false
                                    }
                                }.buttonStyle(InlineActionButtonStyle(variant: .approval))
                                    .disabled(busy || !canWrite || !resultsKnown || resultProblem != nil
                                        || stored.review.range.fps != editor.timeline.fps)
                            }
                        }
                    }
                }
                if let message {
                    Text(message).foregroundStyle(AppTheme.Text.secondaryColor)
                        .reviewAcceptanceProbe("take.range.message", text: message)
                }
            }.padding(.vertical, AppTheme.Spacing.sm)
        }
        .onChange(of: firstFrame) { _, _ in reset() }
        .onChange(of: endFrame) { _, _ in reset() }
        .onChange(of: editor.timeline.fps) { _, _ in reset() }
        .onDisappear { player?.pause() }
        .task(id: editor.engineStateRevision) { await loadSaved() }
    }

    private func reset() {
        player?.pause(); player = nil; findings = []; observation = ""; verdict = .conforms; reviewID = nil; message = nil
    }

    private func loadSaved() async {
        // The ranges appear together with the check that decides what they can be used for.
        var next = Saved()
        next.selectedRangeID = saved.selectedRangeID
        do {
            next.ranges = try await ReviewedTakeRange.saved(takeID: snapshot.take.id, home: snapshot.home)
            // A newer project state has started its own read.
            guard !Task.isCancelled else { return }
            guard editor.workingRoot == snapshot.home, let root = DataRootResolver.dataRoot(of: snapshot.home) else {
                saved = next
                return
            }
            let take = snapshot.take, shotID = snapshot.take.shotID, evidence = snapshot.requirements != nil
            let planned = editor.usesProductionPlanningV2
            let (selectedRangeID, takeReview, planLength) = try await Task.detached(priority: .utility) {
                () -> (String?, TakeReview?, (length: ReviewedTakeRange.ShotLength?, problem: String?)) in
                let selected = try? PipelineProductionRenderWriter.requireSelected(shotID: shotID, dataRoot: root)
                return (selected?.selection.nativeRange?.id, evidence ? try TakeReview.load(take: take, dataRoot: root) : nil,
                    planned ? ReviewedTakeRange.ShotLength.read(shotID: shotID, dataRoot: root) : (length: nil, problem: nil))
            }.value
            guard !Task.isCancelled, editor.workingRoot == snapshot.home else { return }
            next.selectedRangeID = selectedRangeID
            next.takeReview = takeReview
            next.shotLength = planLength.length
            next.lengthProblem = planLength.problem
            next.isChecked = true
            saved = next
        } catch {
            guard !Task.isCancelled else { return }
            if next.ranges.isEmpty { next.ranges = saved.ranges }
            saved = next
            message = error.localizedDescription
        }
    }

    @ViewBuilder
    private func useForShotButton(_ id: String, range: ReviewedTakeRange.Range, resultsInside: Bool) -> some View {
        let problem = saved.shotProblem(with: range, timelineFPS: editor.timeline.fps)
        let canUse = !busy && canWrite && resultsInside && saved.selectedRangeID != id
            && saved.canStandForShot(range, timelineFPS: editor.timeline.fps)
        if let problem {
            Text(problem).foregroundStyle(AppTheme.Text.secondaryColor)
                .reviewAcceptanceProbe("take.range.length.\(id)", text: problem)
        }
        Button(saved.selectedRangeID == id ? "Selected for shot" : "Use range for shot") {
            busy = true; message = nil
            Task {
                defer { busy = false }
                do {
                    try await PipelineProductionRenderWriter.selectRangeNative(reviewID: id, editor: editor)
                    saved.selectedRangeID = id
                    message = "Range selected for this shot. Rebuild the assembly to update the cut."
                } catch { message = error.localizedDescription }
            }
        }
        .buttonStyle(InlineActionButtonStyle(variant: .approval))
        .disabled(!canUse)
        .reviewAcceptanceProbe("take.range.use.\(id)", state: canUse)
    }

    private func playRange() {
        guard validRange else { return }
        wholeTakePlayer?.pause()
        player?.pause()
        let item = AVPlayerItem(url: snapshot.mediaURL)
        item.forwardPlaybackEndTime = CMTime(value: Int64(endFrame), timescale: Int32(range.fps))
        let value = AVPlayer(playerItem: item)
        player = value
        value.seek(to: CMTime(value: Int64(firstFrame), timescale: Int32(range.fps)), toleranceBefore: .zero, toleranceAfter: .zero)
        value.play()
    }
}
