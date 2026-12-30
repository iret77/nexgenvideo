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

    private struct Saved {
        var ranges: [ReviewedTakeRange.Stored] = []
        var selectedRangeID: String?
        var takeReview: TakeReview?
        var shotLength: ReviewedTakeRange.ShotLength?
    }

    private var range: ReviewedTakeRange.Range {
        .init(startFrame: firstFrame, endFrame: endFrame, fps: editor.timeline.fps)
    }
    private var validRange: Bool { (try? range.validate(sourceDuration: snapshot.durationSeconds)) != nil }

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
                    useForShotButton(reviewID, range: range)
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
                        .disabled(busy || !canWrite)
                }
                Button("Discard range review draft") { reset() }
                    .buttonStyle(InlineActionButtonStyle()).reviewAcceptanceProbe("take.range.discard")
                    .disabled(busy)
                if !saved.ranges.isEmpty {
                    DisclosureSection("Saved reviewed ranges", probe: "take.range.saved.open") {
                        ForEach(saved.ranges) { stored in
                            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                                Text("Frames \(stored.review.range.startFrame)–\(stored.review.range.endFrame) at \(stored.review.range.fps) fps")
                                    .fontWeight(AppTheme.FontWeight.semibold)
                                ForEach(stored.review.findings, id: \.pass) { finding in
                                    Text("\(finding.pass.label): \(finding.observation)")
                                }
                                useForShotButton(stored.id, range: stored.review.range)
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
                                    .disabled(busy || !canWrite || stored.review.range.fps != editor.timeline.fps)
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
        do {
            let ranges = try await ReviewedTakeRange.saved(takeID: snapshot.take.id, home: snapshot.home)
            // A newer project state has started its own read.
            guard !Task.isCancelled else { return }
            saved.ranges = ranges
            guard editor.workingRoot == snapshot.home, let root = DataRootResolver.dataRoot(of: snapshot.home) else { return }
            let take = snapshot.take, shotID = snapshot.take.shotID, evidence = snapshot.requirements != nil
            let planned = editor.usesProductionPlanningV2
            let (selectedRangeID, takeReview, shotLength) = try await Task.detached(priority: .utility) {
                () -> (String?, TakeReview?, ReviewedTakeRange.ShotLength?) in
                let selected = try? PipelineProductionRenderWriter.requireSelected(shotID: shotID, dataRoot: root)
                return (selected?.selection.nativeRange?.id, evidence ? try TakeReview.load(take: take, dataRoot: root) : nil,
                    planned ? (try? ReviewedTakeRange.ShotLength(shotID: shotID, projection: ProductionPlanningLineageV2.projection(dataRoot: root))) : nil)
            }.value
            guard !Task.isCancelled, editor.workingRoot == snapshot.home else { return }
            saved.selectedRangeID = selectedRangeID
            saved.takeReview = takeReview
            saved.shotLength = shotLength
        } catch { if !Task.isCancelled { message = error.localizedDescription } }
    }

    @ViewBuilder
    private func useForShotButton(_ id: String, range: ReviewedTakeRange.Range) -> some View {
        let problem = saved.shotLength?.problem(with: range)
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
        .disabled(busy || !canWrite || saved.selectedRangeID == id || problem != nil)
        .reviewAcceptanceProbe("take.range.use.\(id)", state: !busy && canWrite && saved.selectedRangeID != id && problem == nil)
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
