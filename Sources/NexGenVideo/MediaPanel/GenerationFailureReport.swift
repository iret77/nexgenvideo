import Foundation

/// Outputs of the user's own requests that were not generated, until the user looks at them or dismisses them.
struct GenerationFailureReport: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let assetID: String
        let name: String
        let type: ClipType
        var loss: MediaInspectorLoss? = nil
    }

    let projectGeneration: UUID?
    var items: [Item]

    var message: String {
        guard let first = items.first else { return "" }
        guard items.count > 1 else { return first.loss?.sentence(first.name) ?? "\(first.name) was not generated." }
        let noun = switch Set(items.map(\.type)) {
        case [.image]: "images"
        case [.video]: "videos"
        case [.audio]: "audio files"
        default: "items"
        }
        return "\(items.count) \(noun) were not generated."
    }

    /// Red names a loss for the video; a failure without one stays neutral.
    var hasLoss: Bool { items.count == 1 && items.first?.loss != nil }

    /// Items that were deleted, replaced or finished since; nil when none is left or the project changed.
    func current(projectGeneration: UUID?, failedIDs: Set<String>) -> Self? {
        guard projectGeneration == self.projectGeneration else { return nil }
        let remaining = items.filter { failedIDs.contains($0.assetID) }
        return remaining.isEmpty ? nil : .init(projectGeneration: self.projectGeneration, items: remaining)
    }
}

extension EditorViewModel {
    func reportGenerationFailures(_ outputs: [MediaAsset]) async {
        let project = openWorkingCopyGeneration
        var items: [GenerationFailureReport.Item] = []
        for asset in outputs {
            guard asset.generationStatus.isFailed else { continue }
            items.append(.init(assetID: asset.id, name: asset.libraryDisplayName, type: asset.type,
                loss: await mediaLoss(without: asset)))
        }
        guard !items.isEmpty, openWorkingCopyGeneration == project else { return }
        let known = currentGenerationFailure?.items ?? []
        generationFailure = GenerationFailureReport(projectGeneration: project,
            items: known.filter { old in !items.contains { $0.assetID == old.assetID } } + items)
    }

    /// The report without items that no longer fail; nil hides the banner.
    var currentGenerationFailure: GenerationFailureReport? {
        guard var report = generationFailure?.current(projectGeneration: openWorkingCopyGeneration,
            failedIDs: Set(mediaAssets.filter { $0.generationStatus.isFailed }.map(\.id))) else { return nil }
        guard report.items.contains(where: { $0.loss != nil }) else { return report }
        // A result that arrived since then may stand for the shot.
        let available = availableShotResults()
        for index in report.items.indices {
            if let place = report.items[index].loss?.place, available.contains(place) { report.items[index].loss = nil }
        }
        return report
    }

    /// A frame recorded since then fills the place without a new item in the library.
    func recheckGenerationFailure() async {
        for item in generationFailure?.items ?? [] where item.loss != nil {
            guard let asset = mediaAssets.first(where: { $0.id == item.assetID }), await mediaLoss(without: asset) == nil,
                  !Task.isCancelled, let index = generationFailure?.items.firstIndex(of: item) else { continue }
            generationFailure?.items[index].loss = nil
        }
    }

    /// Opens Details of the first failed item; the banner stays for the items after it.
    func showGenerationFailure() {
        guard let report = currentGenerationFailure, let item = report.items.first,
              let asset = mediaAssets.first(where: { $0.id == item.assetID }) else {
            generationFailure = nil
            return
        }
        generationFailure = GenerationFailureReport(projectGeneration: report.projectGeneration, items: Array(report.items.dropFirst()))
            .current(projectGeneration: openWorkingCopyGeneration, failedIDs: Set(report.items.map(\.assetID)))
        productionImagePresentation = nil
        revealAssetInMedia(asset)
        requestedMediaDetailsID = asset.id
        revealInspector()
    }
}
