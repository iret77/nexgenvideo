import Foundation
import NexGenEngine

/// What the media inspector shows in place of the picture for one item.
enum MediaInspectorState: Equatable, Sendable {
    case ready
    case working(String)
    case paused
    case canceled
    case notGenerated(reason: String)
    case downloadFailed(reason: String)
    case notRendered(reason: String)
    case offline
    case unreadable(reason: String)

    struct Facts: Equatable, Sendable {
        var status: MediaAsset.GenerationStatus = .none
        var workingLabel = "Generating..."
        /// A generation request made the item; every other item with a status is a local render.
        var isRequest = false
        var canRetryDownload = false
        var fileMissing = false
        var unreadableReason: String? = nil
        /// The batch journal's record of the request that owns the item.
        var execution: Execution? = nil
    }

    struct Execution: Equatable, Sendable {
        let state: GenerationBatchJournal.State
        let detail: String?
        let hasVerifiedOutput: Bool
        /// This Mac works on the request or will send it in its turn.
        var isAttended = true

        /// Nil while the request is being worked on or has delivered.
        var stopped: MediaInspectorState? {
            switch state {
            case .canceled: .canceled
            case .failed, .blocked: .notGenerated(reason: detail ?? "The provider returned no result.")
            case .complete where !hasVerifiedOutput: .notGenerated(reason: detail ?? "The provider returned no result.")
            case .queued, .submitting, .running: isAttended ? nil : .paused
            case .complete: nil
            }
        }
    }

    static func resolve(_ facts: Facts) -> Self {
        switch facts.status {
        case .generating:
            // A reopened request that stopped before it could resume keeps this status.
            if let stopped = facts.execution?.stopped { return stopped }
            return .working(facts.workingLabel)
        case .downloading, .rendering:
            return .working(facts.workingLabel)
        case .failed(let message):
            if facts.status.isCanceled || facts.execution?.state == .canceled { return .canceled }
            if facts.canRetryDownload { return .downloadFailed(reason: message) }
            return facts.isRequest ? .notGenerated(reason: message) : .notRendered(reason: message)
        case .none:
            break
        }
        // A stored file alone does not prove the request delivered it.
        if let execution = facts.execution, !execution.hasVerifiedOutput {
            return execution.stopped ?? .working(facts.workingLabel)
        }
        if facts.fileMissing { return .offline }
        if let reason = facts.unreadableReason { return .unreadable(reason: reason) }
        return .ready
    }

    var isReady: Bool { self == .ready }
    var isWorking: Bool { if case .working = self { true } else { false } }

    /// The state's own line. A known loss for the video replaces it on a problem.
    func line(loss: MediaInspectorLoss?) -> String? {
        if isProblem, let loss { return loss.line }
        switch self {
        case .ready: return nil
        case .working(let label): return label
        case .paused: return "Paused"
        case .canceled: return "Canceled"
        case .notGenerated: return "Not generated"
        case .downloadFailed: return "Download failed"
        case .notRendered: return "Not rendered"
        case .offline: return "File not found"
        case .unreadable: return "Cannot be displayed"
        }
    }

    var isProblem: Bool {
        switch self {
        case .notGenerated, .downloadFailed, .notRendered, .unreadable: true
        case .ready, .working, .paused, .canceled, .offline: false
        }
    }

    var reason: String? {
        switch self {
        case .notGenerated(let reason), .downloadFailed(let reason), .notRendered(let reason), .unreadable(let reason): reason
        case .ready, .working, .paused, .canceled, .offline: nil
        }
    }

    enum Action: Equatable, Sendable { case reveal, revise, relink, retryDownload }

    /// Only what applies to the state, in display order.
    var actions: [Action] {
        switch self {
        case .ready: [.reveal, .revise]
        case .unreadable: [.reveal]
        case .downloadFailed: [.retryDownload]
        case .offline: [.relink]
        case .working, .paused, .canceled, .notGenerated, .notRendered: []
        }
    }

    /// Size and duration of an unfinished request are only what was asked for.
    var hasMeasuredFile: Bool {
        switch self {
        case .ready, .offline, .unreadable: true
        case .working, .paused, .canceled, .notGenerated, .downloadFailed, .notRendered: false
        }
    }
}

/// The shot that has no result because this request failed.
struct MediaInspectorLoss: Equatable, Sendable {
    let shotNumber: Int
    /// What has to exist under the current plan to end the loss.
    let place: ShotResult
    var line: String { "Missing in Shot \(shotNumber)." }
    func sentence(_ name: String) -> String { "\(name) is missing in Shot \(shotNumber)." }
}

extension MediaAsset.GenerationStatus {
    static let generationCanceledMessage = "Generation cancelled."
    static let renderCanceledMessage = "Saving media was cancelled."

    var isCanceled: Bool {
        guard case .failed(let message) = self else { return false }
        return message == Self.generationCanceledMessage || message == Self.renderCanceledMessage
    }

    var isFailed: Bool {
        if case .failed = self { return !isCanceled }
        return false
    }
}

extension EditorViewModel {
    func mediaInspectorFacts(_ asset: MediaAsset) -> MediaInspectorState.Facts {
        let unprocessable = isMediaUnprocessable(asset.id)
        return .init(status: asset.generationStatus, workingLabel: asset.generatingLabel, isRequest: asset.isGenerated,
            canRetryDownload: asset.hasFailedDownload,
            fileMissing: isMediaOffline(asset.id) && !unprocessable,
            unreadableReason: unprocessable ? "The file may be corrupt or in an unsupported format." : nil,
            execution: generationBatchExecution(asset.id))
    }

    private func generationBatchExecution(_ assetID: String) -> MediaInspectorState.Execution? {
        for snapshot in generationBatchCoordinator.snapshots {
            if let execution = snapshot.journal.executions.first(where: { $0.placeholders.contains { $0.id == assetID } }) {
                return .init(state: execution.state, detail: execution.detail,
                    hasVerifiedOutput: snapshot.hasVerifiedOutput(assetID, of: execution),
                    isAttended: generationBatchCoordinator.attends(to: execution.state, in: snapshot))
            }
        }
        return nil
    }

    /// Nil unless the current plan needs this result and nothing current in the project fills its place.
    func mediaLoss(without asset: MediaAsset) async -> MediaInspectorLoss? {
        guard let lost = ShotResult(asset.generationInput, type: asset.type), let home = workingRoot,
              usesProductionPlanningV2 else { return nil }
        let available = availableShotResults(without: asset)
        let loss = await Task.detached(priority: .utility) { () -> MediaInspectorLoss? in
            guard let plan = DataRootResolver.dataRoot(of: home).flatMap(ShotPlan.init(dataRoot:)),
                  let place = plan.missing(lost, available: available),
                  let index = plan.projection.shots.firstIndex(where: { $0.id == place.shotID }) else { return nil }
            return .init(shotNumber: index + 1, place: place)
        }.value
        guard let loss, workingRoot == home, !availableShotResults(without: asset).contains(loss.place) else { return nil }
        return loss
    }
}

/// Where the model, prompt and inputs of an item come from.
enum MediaInspectorOrigin: Equatable, Sendable {
    case loading
    case imported
    case unavailable
    case generated(modelID: String, verified: Bool)
}

struct MediaInspectorChip: Equatable, Identifiable, Sendable {
    let label: String
    let value: String
    let systemImage: String
    var id: String { label }

    static func chips(type: ClipType, width: Int?, height: Int?, duration: Double, state: MediaInspectorState,
                      origin: MediaInspectorOrigin?, modelName: (String) -> String) -> [Self] {
        var chips: [Self] = []
        // Extracted audio passes no origin: its line below the player names the source.
        if state.hasMeasuredFile {
            if type == .image || type == .lottie, let width, let height {
                chips.append(.init(label: "Size", value: "\(width) × \(height)", systemImage: "aspectratio"))
            } else if type == .video || type == .audio, duration > 0 {
                chips.append(.init(label: "Duration", value: durationText(duration), systemImage: "clock"))
            }
        }
        switch origin {
        case .generated(let id, let verified):
            chips.append(.init(label: "Model", value: Self.modelName(id, lookup: modelName), systemImage: "sparkles"))
            if !verified { chips.append(.init(label: "Origin", value: "Origin unavailable", systemImage: "questionmark.circle")) }
        case .unavailable:
            chips.append(.init(label: "Origin", value: "Origin unavailable", systemImage: "questionmark.circle"))
        case .loading:
            chips.append(.init(label: "Origin", value: "Reading origin…", systemImage: "ellipsis"))
        case .imported:
            chips.append(.init(label: "Origin", value: "Imported", systemImage: "square.and.arrow.down"))
        case nil:
            break
        }
        return chips
    }

    /// The registry answers an unknown model with its ID, which belongs in Technical details.
    static func modelName(_ id: String, lookup: (String) -> String) -> String {
        let name = lookup(id)
        return name.isEmpty || name == id ? "Unknown model" : name
    }

    static func durationText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total % 3600 / 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// What Technical details say about the file and the request, without anything the open inspector already shows.
@MainActor
enum MediaInspectorFacts {
    static func rows(_ asset: MediaAsset, input: GenerationInput?) -> [(String, String)] {
        var rows: [(String, String)] = [("Type", asset.type.trackLabel), ("File name", asset.userFacingFilename)]
        let attributes = try? FileManager.default.attributesOfItem(atPath: asset.url.path)
        if let size = attributes?[.size] as? NSNumber {
            rows.append(("File size", ByteCountFormatter.string(fromByteCount: size.int64Value, countStyle: .file)))
        }
        if let created = input?.createdAt ?? attributes?[.creationDate] as? Date {
            rows.append(("Created", created.formatted(date: .abbreviated, time: .shortened)))
        }
        if asset.type == .video, let width = asset.sourceWidth, let height = asset.sourceHeight {
            rows.append(("Size in pixels", "\(width) × \(height)"))
        }
        if let input {
            if !input.aspectRatio.isEmpty { rows.append(("Aspect ratio", input.aspectRatio)) }
            if let resolution = input.resolution { rows.append(("Resolution", resolution)) }
            if input.duration > 0 { rows.append(("Requested duration", MediaInspectorChip.durationText(Double(input.duration)))) }
        }
        return rows
    }
}
