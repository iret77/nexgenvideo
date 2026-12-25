import Foundation
import NexGenEngine

/// The place in the film a generated item was made for.
struct ShotResult: Hashable, Sendable {
    let shotID: String
    let type: ClipType
    /// Production frames only: "start" or "end".
    var frameRole: String? = nil

    /// Another available result, or a recorded frame, already fills this place.
    func isReplaced(by available: Set<ShotResult>, dataRoot: URL?) -> Bool {
        available.contains { other in
            guard other.shotID == shotID else { return false }
            // A clip made for a shot also stands for the stills it needed.
            if type == .image, other.type == .video { return true }
            return other.type == type && (frameRole == nil || other.frameRole == frameRole)
        } || dataRoot.map(isRecorded) == true
    }

    private func isRecorded(dataRoot: URL) -> Bool {
        guard type == .image, let frameRole,
              let frame = (try? loadFramesManifest(dataRoot: dataRoot))?.shot(shotID)?.frames.first(where: { $0.role == frameRole })
        else { return false }
        return (try? ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot)) != nil
    }
}

extension ShotResult {
    init?(_ input: GenerationInput?, type: ClipType) {
        guard let id = input?.productionRouting?.shotID ?? input?.promptShotId, !id.isEmpty, id != "none" else { return nil }
        self.init(shotID: id, type: type, frameRole: input?.frameRole)
    }
}

extension EditorViewModel {
    /// Finished items whose file the project can still use.
    var availableMedia: [MediaAsset] {
        mediaAssets.filter { $0.generationStatus == .none && !isMediaOffline($0.id) }
    }

    func availableShotResults(without asset: MediaAsset? = nil) -> Set<ShotResult> {
        Set(availableMedia.filter { $0.id != asset?.id }.compactMap { ShotResult($0.generationInput, type: $0.type) })
    }
}
