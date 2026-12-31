import Foundation

/// The state symbol of a batch in the AI activity, first match wins.
enum GenerationBatchRowState {
    case needsAttention, working, done, notFinished

    init(_ journal: GenerationBatchJournal, hasNotice: Bool, isActive: Bool) {
        let kept = journal.executions.filter { $0.state != .canceled }
        if hasNotice {
            self = .needsAttention
        } else if isActive {
            self = .working
        } else {
            self = !kept.isEmpty && kept.allSatisfy { $0.state == .complete } ? .done : .notFinished
        }
    }

    /// nil while the batch is being worked on, which shows the working indicator.
    var glyph: AgentResultGlyph? {
        switch self {
        case .needsAttention: AgentResultSummary.FactState.attention.glyph
        case .working: nil
        case .done: AgentResultSummary.Outcome.done.glyph
        case .notFinished: AgentResultState.notFinished
        }
    }

    var label: String { glyph?.label ?? String(localized: "In progress") }
}

/// Everything the batch view says, from the stored batch and what the project knows about it.
@MainActor
struct GenerationBatchPresentation {
    enum Picture: Equatable {
        case waiting, working, paused, canceled
        case problem(required: Bool)
        case output
        case notInLibrary
    }

    struct Tile: Identifiable, Equatable {
        let id: String
        let name: String
        let modality: String
        let state: GenerationBatchJournal.State
        let picture: Picture
        let stateLabel: String
        let route: String
        let purpose: String
        let place: String?
        let detail: String?
        /// Outputs the media library still holds, in recorded order.
        let outputs: [String]

        var caption: String { outputs.count > 1 ? "\(outputs.count) × \(name)" : name }
        /// "Palette · 2" for one of several outputs.
        func outputName(_ index: Int) -> String { outputs.count > 1 ? "\(name) · \(index + 1)" : name }
        var help: String {
            ([picture == .notInLibrary ? GenerationBatchPresentation.notInLibrary : nil, place, purpose, route, stateLabel] as [String?])
                .compactMap { $0 }.joined(separator: "\n")
        }
        var accessibilityLabel: String {
            ([outputs.count > 1 ? String(localized: "\(name), \(outputs.count) results") : name, stateLabel,
              picture == .notInLibrary ? GenerationBatchPresentation.notInLibrary : nil, route, place, purpose] as [String?])
                .compactMap { $0 }.joined(separator: ", ")
        }
    }

    struct Problem: Equatable {
        let text: String
        /// A shot lacks this result; otherwise the project only has one picture less.
        let required: Bool
        /// A result exists and only has to be downloaded again.
        var retriesDownload = false
        /// The same request would be refused again.
        var refused = false

        var fix: String? {
            if retriesDownload { return String(localized: "Retry the download.") }
            if refused { return required ? String(localized: "Ask the agent for another staging, reference or route.") : nil }
            return required ? String(localized: "Ask the agent to generate it again.") : nil
        }
    }

    enum Download: Equatable { case failed, running }

    nonisolated static let notInLibrary = String(localized: "Not in the library")

    let tiles: [Tile]
    let completed: Int
    /// "4 of 11 images"
    let progress: String
    /// "GPT Image · fal.ai · price unknown"
    let route: String
    let routesDiffer: Bool
    let problem: Problem?
    /// Recorded provider jobs whose result is still open.
    let waiting: String?
    /// Outputs whose download can be retried, by asset ID.
    let failedDownloads: [String]

    /// `downloads` names the outputs in the library that exist at the provider but are not downloaded.
    init(snapshot: GenerationBatchStore.Snapshot, facts: GenerationBatchFacts?, progresses: Bool, library: Set<String>,
         downloads: [String: Download] = [:],
         modelName: (String) -> String = { ModelRegistry.displayName(for: $0) }) {
        let items = snapshot.batch.payload.items
        let executions = Dictionary(snapshot.journal.executions.map { ($0.itemID, $0) }, uniquingKeysWith: { first, _ in first })
        let subjectNames = Dictionary(grouping: items.compactMap(\.sheetSubject), by: \.name)
        let routeLabels = GenerationBatchReviewProjection.routeLabels(items.map(\.package.payload.target)) {
            modelName($0.modelId) + " · " + $0.provider.displayName
        }
        var tiles: [Tile] = [], failedDownloads: [String] = [], undelivered: Set<String> = [], refused: Set<String> = []
        for (index, item) in items.enumerated() {
            guard let execution = executions[item.id] else { continue }
            let outputs = execution.outputAssetIDs.filter(library.contains)
            let required = facts?.missing[item.id] != nil
            let failed = execution.state == .blocked ? execution.placeholders.map(\.id).filter { downloads[$0] == .failed } : []
            let retrying = execution.state == .blocked && execution.placeholders.contains { downloads[$0.id] == .running }
            failedDownloads += failed
            let picture: Picture = switch execution.state {
            case .queued: .waiting
            case .submitting, .running: progresses ? .working : .paused
            case .complete: outputs.isEmpty ? .notInLibrary : .output
            case .canceled: .canceled
            case .blocked where retrying: .working
            case .blocked where !failed.isEmpty: .problem(required: required)
            case .failed, .blocked: execution.isLost ? .problem(required: required) : .paused
            }
            let label: String = if retrying { String(localized: "Downloading") }
                else if !failed.isEmpty { String(localized: "Download failed") }
                else if execution.undeliveredCount > 0 {
                    String(localized: "\(execution.outputAssetIDs.count) of \(execution.placeholders.count) results delivered")
                } else { picture == .paused ? String(localized: "Paused") : Self.label(execution) }
            if !failed.isEmpty, !retrying { undelivered.insert(item.id) }
            if execution.refusal != nil { refused.insert(item.id) }
            let place = facts?.places[item.id]
            tiles.append(Tile(id: item.id,
                name: Self.name(item, index: index, repeated: item.sheetSubject.map { (subjectNames[$0.name]?.count ?? 0) > 1 } ?? false, place: place),
                modality: item.package.payload.modality, state: execution.state, picture: picture,
                stateLabel: label,
                route: routeLabels[GenerationBatchReviewProjection.routeID(item.package.payload.target)] ?? "", purpose: item.purpose,
                place: place.flatMap { place in place.moment.map { String(localized: "Shot \(place.shot), moment \($0)") } },
                detail: execution.detail, outputs: outputs))
        }
        self.tiles = tiles
        self.failedDownloads = failedDownloads

        completed = tiles.count(where: { $0.state == .complete })
        let shown = Self.counted(snapshot)
        progress = snapshot.journal.executions.allSatisfy { $0.state == .canceled } ? String(localized: "All requests canceled")
            : String(localized: "\(completed) of \(Self.size(shown))")

        let targets = shown.map(\.package.payload.target)
        let models = Set(targets.map(\.modelId)), providers = Set(targets.map(\.provider.displayName))
        let routes = Set(targets.map { GenerationBatchReviewProjection.routeID($0) })
        routesDiffer = routes.count > 1
        let model = targets.first.map { modelName($0.modelId) } ?? ""
        let shared: String = if models.count > 1 { String(localized: "\(models.count) models") }
            else if providers.count > 1 { model + " · " + String(localized: "\(providers.count) providers") }
            else if routes.count > 1 { model + " · " + String(localized: "\(routes.count) routes") }
            else { model + " · " + (providers.first ?? "") }
        let unpriced = shown.count(where: { $0.package.payload.estimate == nil })
        let price: String? = if unpriced == 0 { nil }
            else if unpriced == shown.count { String(localized: "price unknown") }
            else { unpriced == 1 ? String(localized: "1 price unknown") : String(localized: "\(unpriced) prices unknown") }
        route = [shared, price].compactMap { $0 }.joined(separator: " · ")

        problem = Self.problem(tiles, items: items, missing: facts?.missing ?? [:], undelivered: undelivered, refused: refused)
        let open = tiles.count(where: { $0.picture == .paused })
        waiting = open == 0 ? nil : open == 1 ? String(localized: "1 request is waiting for its result.")
            : String(localized: "\(open) requests are waiting for their results.")
    }

    /// "References · 11 images"
    static func title(of snapshot: GenerationBatchStore.Snapshot) -> String {
        let amount = size(counted(snapshot))
        return snapshot.batch.resultSurfacePhase.map { PhaseDisplay.label($0) + " · " + amount } ?? amount
    }

    /// The requests that were not canceled; all of them when none is left.
    private static func counted(_ snapshot: GenerationBatchStore.Snapshot) -> [GenerationBatch.Item] {
        let canceled = Set(snapshot.journal.executions.filter { $0.state == .canceled }.map(\.itemID))
        let kept = snapshot.batch.payload.items.filter { !canceled.contains($0.id) }
        return kept.isEmpty ? snapshot.batch.payload.items : kept
    }

    private static func size(_ items: [GenerationBatch.Item]) -> String {
        let kind = items.allSatisfy { $0.package.payload.outputCount == 1 } ? uniform(items.map(\.package.payload.modality)) : nil
        return count(items.count, kind: kind)
    }

    private static func name(_ item: GenerationBatch.Item, index: Int, repeated: Bool, place: GenerationBatchFacts.Place?) -> String {
        if let subject = item.sheetSubject { return repeated ? subject.name + " · " + subject.view : subject.name }
        if let place {
            return place.moment.map { String(localized: "Shot \(place.shot) · \($0)") } ?? String(localized: "Shot \(place.shot)")
        }
        if let title = item.title { return title }
        return switch item.package.payload.modality {
        case "video": String(localized: "Video \(index + 1)")
        case "audio": String(localized: "Audio \(index + 1)")
        default: String(localized: "Image \(index + 1)")
        }
    }

    private static func problem(_ tiles: [Tile], items: [GenerationBatch.Item], missing: [String: [Int]],
                                undelivered: Set<String>, refused: Set<String>) -> Problem? {
        let lost = tiles.filter { if case .problem = $0.picture { true } else { false } }
        guard let first = lost.first else { return nil }
        let required = lost.filter { missing[$0.id] != nil }
        guard !required.isEmpty else {
            let size = count(lost.count, kind: uniform(lost.map(\.modality)))
            let downloads = lost.count(where: { undelivered.contains($0.id) })
            let text = if downloads == lost.count {
                lost.count == 1 ? String(localized: "\(first.name) was not downloaded.") : String(localized: "\(size) were not downloaded.")
            } else if downloads > 0 {
                String(localized: "\(size) are missing.")
            } else {
                lost.count == 1 ? String(localized: "\(first.name) was not generated.") : String(localized: "\(size) were not generated.")
            }
            return .init(text: text, required: false, retriesDownload: downloads > 0)
        }
        let requiredIDs = Set(required.map(\.id))
        let affected = items.filter { requiredIDs.contains($0.id) }
        let retries = !requiredIDs.isDisjoint(with: undelivered), wasRefused = !requiredIDs.isDisjoint(with: refused)
        let shots = Set(affected.flatMap { missing[$0.id] ?? [] }).sorted()
        let place = shots.count == 1 ? String(localized: "Shot \(shots[0])")
            : shots.count > 3 ? String(localized: "\(shots.count) shots")
            : String(localized: "Shots \(list(shots.map(String.init)))")
        var names: [String] = []
        for name in affected.compactMap(\.sheetSubject?.name) where !names.contains(name) { names.append(name) }
        if affected.allSatisfy({ $0.sheetSubject != nil }), names.count <= 2 {
            return .init(text: names.count == 1 ? String(localized: "\(names[0]) is missing in \(place).")
                : String(localized: "\(list(names)) are missing in \(place)."), required: true, retriesDownload: retries, refused: wasRefused)
        }
        let kind = uniform(affected.map(\.package.payload.modality))
        if affected.count == 1 {
            return .init(text: kind == "video" ? String(localized: "The video is missing in \(place).")
                : String(localized: "The image is missing in \(place)."), required: true, retriesDownload: retries, refused: wasRefused)
        }
        return .init(text: String(localized: "\(count(affected.count, kind: kind)) are missing in \(place)."), required: true, retriesDownload: retries, refused: wasRefused)
    }

    private static func uniform(_ values: [String]) -> String? { Set(values).count == 1 ? values.first : nil }

    private static func list(_ values: [String]) -> String {
        guard let last = values.last, values.count > 1 else { return values.first ?? "" }
        return String(localized: "\(values.dropLast().joined(separator: ", ")) and \(last)")
    }

    /// "11 images"; `kind` is nil when the requests are mixed or return several results.
    private static func count(_ count: Int, kind: String?) -> String {
        switch kind {
        case "image": count == 1 ? String(localized: "1 image") : String(localized: "\(count) images")
        case "video": count == 1 ? String(localized: "1 video") : String(localized: "\(count) videos")
        case "audio": count == 1 ? String(localized: "1 audio file") : String(localized: "\(count) audio files")
        default: count == 1 ? String(localized: "1 request") : String(localized: "\(count) requests")
        }
    }

    private static func label(_ execution: GenerationBatchJournal.Execution) -> String {
        switch execution.refusal {
        case .refused?: return String(localized: "Refused by the provider's content check")
        case .held?: return String(localized: "On hold, not sent")
        case nil: break
        }
        return switch execution.state {
        case .queued: String(localized: "Queued")
        case .submitting: String(localized: "Submitting")
        case .running: String(localized: "Running")
        case .complete: String(localized: "Complete")
        case .failed: String(localized: "Failed")
        case .canceled: String(localized: "Canceled")
        case .blocked: String(localized: "Blocked")
        }
    }
}
