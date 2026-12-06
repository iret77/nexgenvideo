import AVFoundation
import Foundation
import Observation

/// Plays the verified analyzed track for the Audio Analysis surface and owns its playhead.
@MainActor @Observable
final class AnalysisListeningTransport {
    private(set) var position = 0.0
    private(set) var isPlaying = false
    private(set) var isPreparing = false
    private(set) var failure: String?
    /// Where Play starts again after the track ended.
    var restartPosition = 0.0
    @ObservationIgnored private(set) var analysis: AnalysisSurfaceData?
    @ObservationIgnored private(set) var sourceURL: URL?
    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var pendingSeeks = 0

    var duration: Double? {
        guard let seconds = analysis?.durationS, seconds.isFinite, seconds > 0 else { return nil }
        return seconds
    }

    var canPlay: Bool { sourceURL != nil && duration != nil }

    /// Binds the loaded analysis; a different track or source stops listening and rewinds.
    func configure(analysis: AnalysisSurfaceData?, sourceURL: URL?) {
        if analysis?.songSHA256 != self.analysis?.songSHA256 || sourceURL != self.sourceURL { reset() }
        self.analysis = analysis
        self.sourceURL = sourceURL
    }

    func toggle(editor: EditorViewModel) {
        if isPlaying {
            pause()
        } else if !isPreparing {
            Task { await play(editor: editor) }
        }
    }

    func play(editor: EditorViewModel) async {
        guard !isPlaying, !isPreparing, let analysis, let duration, let expectedURL = sourceURL,
              let home = editor.workingRoot, let root = NativeCockpitReader.dataRoot(of: home) else { return }
        isPreparing = true
        failure = nil
        let token = UUID()
        request = token
        defer { if request == token { isPreparing = false } }
        let verifiedURL = await Task.detached { analysis.verifiedSourceURL(dataRoot: root) }.value
        guard request == token, editor.workingRoot == home else { return }
        guard verifiedURL == expectedURL else {
            stopPlayer()
            failure = "The analyzed track has changed. Reload the analysis."
            return
        }
        if editor.isPlaying { editor.togglePlayback() }
        if player == nil { player = AVPlayer(url: expectedURL) }
        if position >= duration { position = min(max(restartPosition, 0), duration) }
        guard let player else { return }
        let positioned = await player.seek(to: CMTime(seconds: position, preferredTimescale: 600),
            toleranceBefore: .zero, toleranceAfter: .zero)
        guard positioned, !Task.isCancelled, request == token, self.player === player,
              editor.workingRoot == home, !editor.isPlaying else { return }
        player.play()
        isPlaying = true
        startTicker(player)
    }

    func pause() {
        request = UUID()
        isPreparing = false
        ticker?.cancel()
        ticker = nil
        guard let player else {
            isPlaying = false
            return
        }
        player.pause()
        if isPlaying, pendingSeeks == 0 {
            let time = player.currentTime().seconds
            if time.isFinite, time >= 0 { position = time }
        }
        isPlaying = false
    }

    /// Moves the playhead and the playback position together, also while playing.
    func seek(to seconds: Double) {
        guard seconds.isFinite else { return }
        let target = duration.map { min(max(seconds, 0), $0) } ?? max(seconds, 0)
        position = target
        guard let player else { return }
        pendingSeeks += 1
        Task { [weak self] in
            _ = await player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                toleranceBefore: .zero, toleranceAfter: .zero)
            guard let self, self.player === player else { return }
            self.pendingSeeks -= 1
        }
    }

    func didPlayToEnd(_ item: AVPlayerItem) {
        guard item === player?.currentItem else { return }
        ticker?.cancel()
        ticker = nil
        isPlaying = false
        let time = item.currentTime().seconds
        if time.isFinite { position = time }
    }

    func reset() {
        stopPlayer()
        position = 0
        failure = nil
    }

    private func stopPlayer() {
        request = UUID()
        ticker?.cancel()
        ticker = nil
        player?.pause()
        player = nil
        pendingSeeks = 0
        isPlaying = false
        isPreparing = false
    }

    private func startTicker(_ player: AVPlayer) {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.player === player, self.isPlaying else { return }
                self.sample(player)
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    private func sample(_ player: AVPlayer) {
        let time = player.currentTime().seconds
        if pendingSeeks == 0, time.isFinite, time >= 0 { position = time }
        if player.currentItem?.status == .failed {
            failure = "The analyzed track could not be played."
            player.pause()
            isPlaying = false
        } else if let end = player.currentItem?.duration.seconds, end.isFinite, end > 0, time >= end {
            isPlaying = false
        }
    }
}
