import Foundation

enum PlanPictureChecksV1 {
    private static let establishing: Set<Framing> = [.wide, .full, .aerial]
    private static let detail: Set<Framing> = [.cu, .ecu, .mcu, .insert, .ots, .ms]
    private static let special: Set<Framing> = [.ots, .pov, .insert, .aerial]

    // MARK: - Variation

    static func variation(_ shots: [PlannedShotV1], mode: Mode) -> [Finding] {
        guard mode != .multicam else { return [] }
        var out: [Finding] = []
        for part in shots.parts {
            for (index, shot) in part.shots.enumerated() {
                guard let size = shot.size, establishing.contains(size) else { continue }
                let next = part.shots[(index + 1)...].prefix(2)
                // An unknown size may well be the closer one.
                guard !next.isEmpty, next.allSatisfy({ $0.size.map { !detail.contains($0) } ?? false }) else { continue }
                out.append(Finding(.postEstablishingNoVariation, shotId: shot.id, message:
                    "The \(size.rawValue) shot in \(part.id) has no closer shot (ms, mcu, cu, ecu, ots or insert) among the next two. "
                    + "Add a detail after it."))
            }
        }
        for part in shots.parts where part.shots.count >= 3 {
            let sizes = part.shots.compactMap(\.size)
            guard sizes.count == part.shots.count else { continue }
            let hasEstablishing = sizes.contains(where: establishing.contains), hasDetail = sizes.contains(where: detail.contains)
            let related = part.shots.dropFirst().map(\.id)
            if hasEstablishing && !hasDetail {
                out.append(Finding(.sectionNoArc, shotId: part.shots[0].id, relatedShotIds: related, message:
                    "\(part.id) has only establishing shots and no detail. Add at least one closer shot."))
            } else if hasDetail && !hasEstablishing && part.shots.count >= 4 {
                out.append(Finding(.sectionNoArc, shotId: part.shots[0].id, relatedShotIds: related, message:
                    "\(part.id) has only details and no establishing shot (wide, full or aerial), so the place stays unclear."))
            }
        }
        return out
    }

    // MARK: - Redundancy

    private static let stopwords: Set<String> = ["a", "an", "the", "and", "or", "but", "of",
        "in", "on", "at", "to", "from", "with", "by", "for", "as", "is", "are", "was", "were", "be",
        "been", "being", "has", "have", "had", "do", "does", "did", "this", "that", "these", "those",
        "his", "her", "their", "its", "it", "he", "she", "they", "we", "you", "i", "me", "him", "them",
        "us", "shot", "scene", "frame", "image", "camera", "static", "der", "die", "das", "ein", "eine",
        "und", "oder", "aber", "im", "auf", "zu", "von", "mit", "fuer", "ist", "sind", "war", "waren",
        "sein", "haben", "hatte", "diese", "dieser", "sich", "er", "sie", "es", "wir", "ihr"]

    private static func contentWords(_ shot: PlannedShotV1) -> Set<String> {
        let texts = [shot.execution.startState.summary, shot.execution.primaryAction, shot.framing.composition, shot.framing.cameraView]
            + shot.execution.blocking.flatMap { [$0.relation, $0.performance ?? ""] }
        return Set(texts.joined(separator: " ").lowercased().split { !$0.isLetter }.map(String.init))
            .filter { $0.count >= 3 && !stopwords.contains($0) }
    }

    private static func sameSize(_ first: PlannedShotV1, _ second: PlannedShotV1) -> Bool {
        if let size = first.size, let other = second.size { return size == other }
        let scale = ProductionIdentifierNormalizerV1.canonical(first.framing.scale)
        return !scale.isEmpty && scale == ProductionIdentifierNormalizerV1.canonical(second.framing.scale)
    }

    static func redundancy(_ shots: [PlannedShotV1], mode: Mode) -> [Finding] {
        guard mode != .multicam else { return [] }
        let words = Dictionary(shots.map { ($0.id, contentWords($0)) }, uniquingKeysWith: { first, _ in first })
        return shots.cuts.compactMap { before, after in
            guard after.isAtSamePlace(as: before), sameSize(before, after),
                  let first = words[before.id], let second = words[after.id], !first.isEmpty, !second.isEmpty else { return nil }
            let common = first.intersection(second)
            let similarity = Double(common.count) / Double(first.union(second).count)
            guard similarity >= 0.55 else { return nil }
            return Finding(.visualRedundancy, shotId: after.id, relatedShotIds: [before.id], message:
                "\(Int(similarity * 100))% of the described picture repeats \(before.id) at the same place and size "
                + "(\(common.sorted().prefix(8).joined(separator: ", "))). Change one of the two shots or drop it.")
        }
    }

    // MARK: - Composition and cuts

    static func composition(_ shots: [PlannedShotV1], mode: Mode) -> [Finding] {
        guard mode != .multicam else { return [] }
        var out: [Finding] = []
        for part in shots.parts {
            // A continued take is one picture, however many shots it is made of.
            let takes = part.shots.enumerated().filter { $0.offset == 0 || !$0.element.continuesPrevious }.map(\.element)
            out += monotony(takes, part: part.id)
        }
        for (before, after) in shots.cuts {
            let samePart = after.part != nil && after.part == before.part
            if samePart, after.isAtSamePlace(as: before), let size = after.size, size == before.size {
                if establishing.contains(size) {
                    out.append(Finding(.consecutiveSameLocationWide, shotId: after.id, relatedShotIds: [before.id], message:
                        "Same place and same \(size.rawValue) size as \(before.id) right before it. Go closer, change the place or drop one shot."))
                }
                let samePeople = !Set((before.people ?? []).map(\.entityID)).isDisjoint(with: (after.people ?? []).map(\.entityID))
                let angle = ProductionIdentifierNormalizerV1.canonical(after.framing.cameraView)
                if samePeople, !special.contains(size), !angle.isEmpty,
                   angle == ProductionIdentifierNormalizerV1.canonical(before.framing.cameraView) {
                    out.append(Finding(.jumpCutSameFraming, shotId: after.id, relatedShotIds: [before.id], message:
                        "Same place, people, \(size.rawValue) size and camera angle as \(before.id). Change the size or the angle."))
                }
            }
            if let part = after.part, part != before.part, let place = after.places, let earlier = before.places,
               place.isDisjoint(with: earlier), let size = after.size, !establishing.contains(size), !special.contains(size) {
                out.append(Finding(.noEstablishingAtSectionStart, shotId: after.id, message:
                    "\(part) opens at a new place with a \(size.rawValue) shot instead of a wide, full or aerial one."))
            }
        }
        return out
    }

    private static func monotony(_ takes: [PlannedShotV1], part: String) -> [Finding] {
        guard takes.compactMap(\.size).count >= 3 else { return [] }
        var out: [Finding] = []
        var run: [PlannedShotV1] = []
        for take in takes {
            run = take.size != nil && take.size == run.last?.size ? run + [take] : [take]
            guard run.count == 3, let size = take.size else { continue }
            out.append(Finding(.framingMonokultur, shotId: take.id, relatedShotIds: run.dropLast().map(\.id), message:
                "\(part) has three or more \(size.rawValue) shots in a row. Vary the shot sizes."))
            break
        }
        for size in Framing.allCases {
            let same = takes.filter { $0.size == size }
            guard same.count >= 3, Double(same.count) / Double(takes.count) >= 0.6 else { continue }
            out.append(Finding(.framingMonokultur, shotId: same[0].id, relatedShotIds: same.dropFirst().map(\.id), message:
                "\(same.count) of \(takes.count) shots in \(part) have the size \(size.rawValue). Plan more variety."))
        }
        return out
    }

    // MARK: - Director pattern

    static func patternDrift(_ shots: [PlannedShotV1], mode: Mode, facts: ProductionPlanFactsV1) -> [Finding] {
        guard mode != .multicam, let pattern = facts.pattern, shots.count >= 6,
              facts.brief?.notes?.lowercased().contains("pattern_override:") != true else { return [] }
        let sizes = shots.compactMap(\.size)
        var lines: [String] = []
        if sizes.count >= 6 {
            var drifts: [(size: Framing, target: Int, actual: Int)] = []
            for (size, target) in pattern.framing_mix.percentages {
                let share = Double(sizes.filter { $0 == size }.count) / Double(sizes.count)
                let actual = Int((share * 100).rounded())
                if abs(actual - target) > 25 { drifts.append((size, target, actual)) }
            }
            drifts.sort { abs($0.actual - $0.target) > abs($1.actual - $1.target) }
            lines = drifts.prefix(3).map { "\($0.size.rawValue) \($0.actual)% instead of \($0.target)%" }
        }
        let average = shots.map(\.durationSeconds).reduce(0, +) / Double(shots.count)
        if average < pattern.asl_range.min_s || average > pattern.asl_range.max_s {
            lines.append(String(format: "average shot length %.2f s instead of %.2f to %.2f s",
                                average, pattern.asl_range.min_s, pattern.asl_range.max_s))
        }
        guard !lines.isEmpty else { return [] }
        return [Finding(.patternDrift, message: "The plan differs from the director pattern \(pattern.name): "
            + lines.joined(separator: "; ") + ". Revise sizes or lengths, or write `pattern_override: <reason>` into the notes of the Brief.")]
    }
}
