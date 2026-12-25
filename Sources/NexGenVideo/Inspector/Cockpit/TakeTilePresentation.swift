import Foundation
import NexGenEngine

/// How recorded takes read as tiles: their number within the shot, their group and the range their still comes from.
enum TakeTilePresentation {
    struct Recording: Equatable, Sendable {
        let id: String
        let shotID: String
        let draft: Bool
        let recordedAt: String

        init(id: String, shotID: String, draft: Bool, recordedAt: String) {
            self.id = id; self.shotID = shotID; self.draft = draft; self.recordedAt = recordedAt
        }

        init(_ take: PipelineRenderTakeV1) {
            self.init(id: take.id, shotID: take.shotID, draft: take.phase == "preview", recordedAt: take.recordedAt)
        }
    }

    struct Group<Item: Sendable>: Identifiable, Sendable {
        let id: String
        let title: String
        let items: [Item]
    }

    /// Takes and drafts of a shot count separately in the order they were recorded; the index order settles equal times.
    static func titles(_ recordings: [Recording]) -> [String: String] {
        var counts: [String: Int] = [:], titles: [String: String] = [:]
        let ordered = recordings.enumerated().sorted {
            ($0.element.recordedAt, $0.offset) < ($1.element.recordedAt, $1.offset)
        }.map(\.element)
        for recording in ordered {
            let number = counts[(recording.draft ? "draft:" : "take:") + recording.shotID, default: 0] + 1
            counts[(recording.draft ? "draft:" : "take:") + recording.shotID] = number
            titles[recording.id] = recording.draft ? String(localized: "Draft \(number)") : String(localized: "Take \(number)")
        }
        return titles
    }

    /// Planned shots in film order, then shots the current plan no longer has; the newest take of each shot first.
    static func shotGroups<Item: Sendable>(_ items: [Item], recording: (Item) -> Recording, shotNumber: (Item) -> Int?,
                                           unplannedTitle: (String) -> String) -> [Group<Item>] {
        let shots: [String: [Item]] = Dictionary(grouping: items) { recording($0).shotID }
        let numbers: [String: Int] = shots.compactMapValues { $0.first.flatMap(shotNumber) }
        let ordered = shots.keys.sorted { left, right in
            switch (numbers[left], numbers[right]) {
            case (let first?, let second?): return first < second
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return left.localizedStandardCompare(right) == .orderedAscending
            }
        }
        let titles = numbered(ordered.map { id -> String in
            if let number = numbers[id] { return String(localized: "Shot \(number)") }
            return unplannedTitle(id)
        })
        return zip(ordered, titles).map { id, title in
            Group(id: id, title: title, items: newestFirst(shots[id] ?? [], recording: recording))
        }
    }

    static func newestFirst<Item>(_ items: [Item], recording: (Item) -> Recording) -> [Item] {
        items.enumerated().sorted {
            (recording($0.element).recordedAt, $0.offset) > (recording($1.element).recordedAt, $1.offset)
        }.map(\.element)
    }

    /// Equal names get a number from the second one on.
    static func numbered(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            let number = seen[name, default: 0] + 1
            seen[name] = number
            return number == 1 ? name : "\(name) (\(number))"
        }
    }

    /// Projects without a recorded film selection: the shot's current render is this take, and its review accepted it.
    static func isInFilm(output: String, accepted: Bool, entry: RenderEntry?) -> Bool {
        accepted && entry?.status == .rendered && entry?.output == output
    }

    /// The range chosen for the film; nil when the whole take was chosen. A choice that no longer fits the take throws.
    static func selectedRange(of take: PipelineRenderTakeV1, dataRoot: URL) throws -> ReviewedTakeRange.Range? {
        let path = PipelineProductionRenderWriter.selectionPath(take.shotID)
        guard take.phase == "final", FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
        let selection = try PlanningWriterIO.read(PipelineProductionRenderWriter.Selection.self, at: path, dataRoot: dataRoot)
        guard selection.shotID == take.shotID, selection.takeID == take.id else {
            throw ToolError("The film selection belongs to another take.")
        }
        guard let reference = selection.nativeRange else { return nil }
        let review = try ReviewedTakeRange.load(id: reference.id, dataRoot: dataRoot)
        guard review.takeID == take.id, review.source == take.output else {
            throw ToolError("The film selection belongs to another take.")
        }
        return review.range
    }

    static func still(of output: RenderPublishedArtifactV1, range: ReviewedTakeRange.Range?, home: URL) -> VideoStill.Request {
        VideoStill.Request(dataRoot: home, path: output.path, sha256: output.sha256,
            startValue: Int64(range?.startFrame ?? 0), startTimescale: Int32(range?.fps ?? 1))
    }

    static func date(_ recordedAt: String) -> String {
        guard let date = try? Date(recordedAt, strategy: .iso8601) else { return recordedAt }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func day(_ recordedAt: String) -> String {
        guard let date = try? Date(recordedAt, strategy: .iso8601) else { return recordedAt }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
}
