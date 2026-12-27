import Foundation
import NexGenEngine

/// The readable names Shot references and the Shot List use instead of internal IDs and stored files.
struct ProductionReferenceNames: Equatable, Sendable {
    /// Bible ID to name. An entity state is a Bible entity with its own name.
    var subjects: [String: String] = [:]
    /// Sheet path to the view it shows.
    var views: [String: String] = [:]
    /// The name a stored media file arrived with, by asset path.
    var files: [String: String] = [:]

    struct LibraryItem: Sendable {
        let url: URL
        let name: String
    }

    func subject(_ value: String) -> String {
        let name = subjects[value] ?? subjects.first { ProductionIdentifierNormalizerV1.matches($0.key, value) }?.value
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? Self.words(value)
    }

    /// A text with the readable names in place of these internal IDs.
    func text(_ value: String, ids: [String]) -> String {
        Set(ids).filter(StoryNameMatcher.isIdentifier).sorted { $0.count > $1.count }.reduce(value) { text, id in
            text.replacingOccurrences(of: "\\b" + NSRegularExpression.escapedPattern(for: id) + "\\b",
                with: NSRegularExpression.escapedTemplate(for: subject(id)), options: [.regularExpression, .caseInsensitive])
        }
    }

    /// The view an asset shows, else what the requirement uses it for.
    func title(_ asset: AssetGraphNodeV1, kind: ShotPlanningDraftV1.Obligation.Kind) -> String {
        [asset.viewID, views[asset.path]].compactMap { $0 }.first { !$0.isEmpty }.map(Self.words) ?? Self.role(kind)
    }

    static func role(_ kind: ShotPlanningDraftV1.Obligation.Kind) -> String {
        switch kind {
        case .characterIdentity: String(localized: "Character")
        case .locationAppearance: String(localized: "Location")
        case .prop: String(localized: "Prop")
        case .look: String(localized: "Look")
        case .geometry: String(localized: "Location geometry")
        case .sourceFootage: String(localized: "Original footage")
        case .stateVariant: String(localized: "State")
        }
    }

    /// An ID without a name reads as words; text that already has spaces keeps its hyphens.
    private static func words(_ value: String) -> String {
        FramingDisplay.value(value.contains(" ") ? value : value.replacingOccurrences(of: "-", with: " "))
    }

    /// The names the Bible gives its entities and their views.
    static func bible(dataRoot: URL) throws -> Self {
        var names = Self()
        guard let bible = try loadBible(dataRoot: dataRoot) else { return names }
        for item in bible.characters { names.add(item.id, name: item.name, sheets: item.sheets) }
        for item in bible.ensembles { names.add(item.id, name: item.name, sheets: item.sheets) }
        for item in bible.props { names.add(item.id, name: item.name, sheets: item.sheets) }
        for item in bible.locations { names.add(item.id, name: item.name, sheets: item.sheets) }
        return names
    }

    static func read(_ assets: [AssetGraphNodeV1], library: [LibraryItem], dataRoot: URL) throws -> Self {
        var names = try bible(dataRoot: dataRoot)
        for asset in assets { names.files[asset.path] = originalFile(asset, library: library, dataRoot: dataRoot) }
        return names
    }

    private mutating func add(_ id: String, name: String, sheets: [String: String]) {
        subjects[id] = name
        for sheet in sheets { views[sheet.value] = sheet.key }
    }

    /// Nil when no original name is recorded for the stored file.
    private static func originalFile(_ asset: AssetGraphNodeV1, library: [LibraryItem], dataRoot: URL) -> String? {
        struct Selection: Decodable { let originalFilename: String }
        let folder = (asset.path as NSString).deletingLastPathComponent
        if folder.hasPrefix("storyboard/source-media/"),
           let url = try? ProjectLocalFile.resolve(folder + "/selection.v1.json", dataRoot: dataRoot),
           let selection = try? JSONDecoder().decode(Selection.self, from: Data(contentsOf: url)) {
            return MediaFilename.normalized(selection.originalFilename)
        }
        guard MediaFilename.isContentAddressed((asset.path as NSString).lastPathComponent) else { return nil }
        // The media library stores its files under their hash and keeps the name they arrived with.
        return library.first { $0.url.deletingPathExtension().lastPathComponent.lowercased() == asset.sha256 }?.name
    }
}

/// One prepared asset that satisfies a shot's requirement.
struct ProductionReferenceCandidate: Identifiable, Equatable, Sendable {
    let asset: AssetGraphNodeV1
    let name: String
    /// What help and VoiceOver add to the name: who or what it shows and its original file.
    let details: [String]

    var id: String { asset.id }
    var reference: CanonicalArtifactReferenceV1 {
        .init(id: asset.id, role: "core.production-asset", path: asset.path, sha256: asset.sha256)
    }

    /// The still of a video starts where the shown range starts; geometry has a symbol instead of a picture.
    func picture(root: URL, range: ProductionInputRange?) -> ProductionPictureContent {
        switch asset.modality {
        case .image: .picture(.init(root: root, path: asset.path, sha256: asset.sha256))
        case .video: .picture(.init(root: root, path: asset.path, sha256: asset.sha256, range: range))
        case .audio, .geometry: .missing
        }
    }
}

/// What the user picked for a requirement, or what is recorded for it.
enum ProductionReferenceChoice: Equatable, Sendable {
    case open
    /// `range` is nil for anything but source footage, and for footage while its range is not valid.
    case asset(id: String, range: SourceFootageRangeV1?)
    case alternative(reason: String)

    static func recorded(_ resolutions: [ShotPlanningPromotionV1.Resolution], ranges: [String: SourceFootageRangeV1],
                         shotID: String, obligation: ShotPlanningDraftV1.Obligation) -> Self {
        guard let resolution = resolutions.first(where: { $0.shotID == shotID && $0.obligationID == obligation.id }) else { return .open }
        switch resolution.outcome {
        case .asset(let id, _): return .asset(id: id, range: obligation.kind == .sourceFootage ? ranges[shotID] : nil)
        case .skipped(let reason): return .alternative(reason: reason)
        }
    }
}

/// The part of a source video a shot uses, as the user types it.
struct ProductionReferenceFootage: Equatable, Sendable {
    var start = "0"
    var end = ""

    init(start: String = "0", end: String = "") { self.start = start; self.end = end }

    init(_ range: SourceFootageRangeV1) {
        start = ProductionTimeEntry.seconds(range.startTicks, timebase: range.timebase)
        let last = range.startTicks.addingReportingOverflow(range.durationTicks)
        end = last.overflow ? "" : ProductionTimeEntry.seconds(last.partialValue, timebase: range.timebase)
    }

    /// What a newly selected video starts with: its recorded range, else the shot's length or the whole video.
    init(for asset: AssetGraphNodeV1, recorded: SourceFootageRangeV1?, shotID: String, sourceMode: SourceMode, timing: StoryboardTimingV1) {
        if let recorded, Self.uses(recorded, asset) { self.init(recorded); return }
        self.init()
        if sourceMode == .imported, let shot = timing.shots.first(where: { $0.id == shotID }) {
            end = ProductionTimeEntry.seconds(shot.durationTicks, timebase: timing.timebase)
        } else if let duration = asset.durationSeconds, let ticks = try? ProductionTimeEntry.containedEndTicks(duration, timebase: timing.timebase) {
            end = ProductionTimeEntry.seconds(ticks, timebase: timing.timebase)
        }
    }

    static func uses(_ range: SourceFootageRangeV1, _ asset: AssetGraphNodeV1) -> Bool {
        range.source.path == asset.path && range.source.sha256 == asset.sha256
    }

    func range(in asset: AssetGraphNodeV1, shotID: String, sourceMode: SourceMode, timing: StoryboardTimingV1) throws -> SourceFootageRangeV1 {
        let timebase = timing.timebase
        let first = try ProductionTimeEntry.ticks(start, timebase: timebase), last = try ProductionTimeEntry.ticks(end, timebase: timebase)
        guard last > first, let duration = asset.durationSeconds, timebase.seconds(for: last) <= duration else {
            throw ToolError("Choose a start and end inside this source video.")
        }
        if sourceMode == .imported, let shot = timing.shots.first(where: { $0.id == shotID }), last - first != shot.durationTicks {
            throw ToolError("Choose exactly \(ProductionTimeEntry.seconds(shot.durationTicks, timebase: timebase)) seconds to match this shot.")
        }
        let value = SourceFootageRangeV1(source: .init(id: asset.id, role: "core.production-asset", path: asset.path, sha256: asset.sha256),
            timebase: timebase, startTicks: first, durationTicks: last - first)
        try value.validate()
        return value
    }
}

enum ProductionReferencePresentation {
    static func title(shot number: Int, obligation: ShotPlanningDraftV1.Obligation, names: ProductionReferenceNames) -> String {
        "Shot \(number) · \(names.subject(obligation.subject))"
    }

    /// Candidates in their prepared order. Equal names are numbered so each tile can be told apart.
    static func candidates(_ assets: [AssetGraphNodeV1], kind: ShotPlanningDraftV1.Obligation.Kind,
                           names: ProductionReferenceNames) -> [ProductionReferenceCandidate] {
        let titles = assets.map { names.title($0, kind: kind) }
        let count = Dictionary(titles.map { ($0.lowercased(), 1) }, uniquingKeysWith: +)
        var used: [String: Int] = [:]
        return zip(assets, titles).map { asset, title in
            let key = title.lowercased()
            used[key, default: 0] += 1
            let name = count[key] == 1 ? title : "\(title) \(used[key] ?? 1)"
            let shown = (asset.stateID ?? asset.entityID).map(names.subject)
            return .init(asset: asset, name: name, details: [shown, names.files[asset.path]].compactMap { $0 }.filter { $0 != title })
        }
    }

    /// "2 of 3 confirmed": recorded choices, confirmed alternatives included. Nil without any requirement.
    static func confirmed(_ draft: ShotPlanningDraftV1, resolutions: [ShotPlanningPromotionV1.Resolution]) -> String? {
        let needs = draft.shots.flatMap { shot in shot.obligations.map { (shot.shotID, $0.id) } }
        guard !needs.isEmpty else { return nil }
        let done = needs.filter { need in resolutions.contains { $0.shotID == need.0 && $0.obligationID == need.1 } }.count
        return "\(done) of \(needs.count) confirmed"
    }
}
