import Foundation

/// Markdown formatters for project artifacts, rendered directly into chat before
/// an approval gate. Port of `nexgen_engine/show/formatters.py`.
enum ShowFormatters {

    static func shorten(_ text: String, _ length: Int = 80) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count <= length ? t : String(t.prefix(length - 1)) + "…"
    }

    static func mmSS(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        let s = Int(seconds.truncatingRemainder(dividingBy: 60))
        return "\(m):" + String(format: "%02d", s)
    }

    /// Port of Python's `f"{x:g}"`.
    private static func g(_ value: Double) -> String { String(format: "%g", value) }

    /// `paths.display_name`: the `project` field from `project.yaml`, else the
    /// project home's folder name.
    private static func displayName(_ dataRoot: URL) -> String {
        FrameInventory.projectName(of: dataRoot) ?? FrameInventory.projectHome(of: dataRoot).lastPathComponent
    }

    // MARK: - Brief

    static func showBrief(_ dataRoot: URL) throws -> String {
        let b = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        var lines: [String] = []
        lines.append("## Brief · \(b.project)")
        lines.append("")
        lines.append("| Field | Value |")
        lines.append("|---|---|")
        let missionOther = b.missionOther.map { " · \($0)" } ?? ""
        lines.append("| Mission | `\(b.mission.rawValue)`\(missionOther) → \(b.targetPlatform) |")
        if let audience = b.targetAudience, !audience.isEmpty {
            lines.append("| Target audience | \(audience) |")
        }
        lines.append("| Format | \(b.aspectRatio.rawValue) · \(b.lengthMode) |")
        lines.append("| Mode | `\(b.projectMode)` |")
        let model = b.modelPreference.rawValue + (b.modelPreferenceOther.map { " · \($0)" } ?? "")
        lines.append("| Runway model | \(model) |")
        let frameOther = b.frameImageModelOther.map { " · \($0)" } ?? ""
        lines.append("| Frame image model | `\(b.frameImageModel.rawValue)`\(frameOther) |")
        lines.append("| Stems-Provider | `\(b.stemsProvider.rawValue)` |")
        lines.append("| Chord analysis | \(b.enableChordAnalysis ? "on" : "off") |")
        lines.append("| Budget | \(String(format: "%.2f", b.budgetEur)) € |")
        let conceptOther = b.conceptTypeOther.map { " · \($0)" } ?? ""
        lines.append("| Concept type | `\(b.conceptType.rawValue)`\(conceptOther) |")
        var medium = "`\(b.visualMedium.rawValue)`"
        if let other = b.visualMediumOther, !other.isEmpty { medium += " · \(other)" }
        if let notes = b.visualMediumNotes, !notes.isEmpty { medium += " — \(notes)" }
        lines.append("| Medium | \(medium) |")
        let tone = b.tone.isEmpty ? "—" : b.tone.map(\.rawValue).joined(separator: ", ")
        let toneOther = b.toneOther.map { " · \($0)" } ?? ""
        lines.append("| Tone | \(tone)\(toneOther) |")
        if !b.styleReferences.isEmpty {
            lines.append("| Style references | \(b.styleReferences.joined(separator: " · ")) |")
        }
        var figures = b.figures.rawValue + (b.figuresOther.map { " · \($0)" } ?? "")
        if let hint = b.figureCountHint, !hint.isEmpty { figures += " (\(hint))" }
        lines.append("| Figures | \(figures) |")
        var lyrics = b.lyricsIntegration.rawValue
        if let other = b.lyricsIntegrationOther, !other.isEmpty { lyrics += " · \(other)" }
        lines.append("| Lyrics-Integration | \(lyrics) |")
        let handleMode = b.cutHandlesMode == .withOverlap
            ? "with_overlap (handles forced on every shot)"
            : "back_to_back (handles only at planned fades)"
        lines.append("| Cut-Handles | `\(handleMode)` |")
        let patternId = (b.directorPattern ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !patternId.isEmpty {
            lines.append("| Director-Pattern | `\(patternId)` |")
        }
        if let notes = b.notes, !notes.isEmpty {
            lines.append("")
            lines.append("**Notes:**")
            lines.append(notes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Treatment

    static func showTreatment(_ dataRoot: URL, version: Int? = nil) throws -> String {
        let t = try TreatmentStore.load(dataRoot: dataRoot, version: version)
        var lines: [String] = []
        lines.append("## Treatment · \(t.meta.project) · v\(t.meta.version)")
        if let title = t.meta.title, !title.isEmpty {
            lines.append("### \(title)")
        }
        lines.append("")
        lines.append("**Origin:** `\(t.meta.origin.rawValue)` · **Generator:** \(t.meta.generator) · **Generated:** \(t.meta.generated)")
        lines.append("")
        lines.append("> \(t.meta.summaryOneline)")
        lines.append("")
        lines.append("---")
        lines.append("")
        lines.append(t.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines))
        do {
            if let plan = try StoryCausalityStoreV1.history(dataRoot: dataRoot, through: t.meta.version) {
                lines += ["", plan.reviewMarkdown]
            }
        } catch { lines += ["", "Story causality unavailable: \(error.localizedDescription)"] }
        if let notes = t.meta.notes, !notes.isEmpty {
            lines.append("")
            lines.append("---")
            lines.append("")
            lines.append("_Notes: \(notes)_")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Bible

    static func showBible(_ dataRoot: URL) -> String {
        guard let bible = (try? loadBible(dataRoot: dataRoot)) ?? nil else {
            return "_No bible.yaml exists._"
        }
        var lines: [String] = []
        lines.append("## Bible · \(bible.project)")
        lines.append("")
        let look = bible.look
        let anyLook = [look.style, look.palette, look.lighting, look.lens,
                       look.filmStock, look.grain, look.motionStyle, look.additional].contains { !$0.isEmpty }
        if anyLook {
            lines.append("### Look-Guide")
            lines.append("")
            lines.append("| Field | Value |")
            lines.append("|---|---|")
            if !look.style.isEmpty { lines.append("| **Style** | \(look.style) |") }
            if !look.palette.isEmpty { lines.append("| Palette | \(look.palette) |") }
            if !look.lighting.isEmpty { lines.append("| Lighting | \(look.lighting) |") }
            if !look.lens.isEmpty { lines.append("| Lens | \(look.lens) |") }
            if !look.filmStock.isEmpty { lines.append("| Film-Stock | \(look.filmStock) |") }
            if !look.grain.isEmpty { lines.append("| Grain | \(look.grain) |") }
            if !look.motionStyle.isEmpty { lines.append("| Motion-Style | \(look.motionStyle) |") }
            if !look.additional.isEmpty { lines.append("| Additional | \(look.additional) |") }
            lines.append("")
        }

        func coverageCell(referenceImages: [String], sheets: [String: String]) -> String {
            var parts: [String] = []
            if !referenceImages.isEmpty { parts.append("\(referenceImages.count) ref") }
            if !sheets.isEmpty { parts.append("sheets: \(sheets.keys.sorted().joined(separator: ", "))") }
            return parts.isEmpty ? "⚠️ NONE" : parts.joined(separator: " · ")
        }

        func attributesCell(_ attributes: [String: String]) -> String {
            attributes.isEmpty ? "—" : attributes.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
        }

        if !bible.characters.isEmpty {
            lines.append("### Characters")
            lines.append("")
            lines.append("| id | name | prompt (shortened) | attributes | Coverage |")
            lines.append("|---|---|---|---|---|")
            for it in bible.characters {
                let cov = coverageCell(referenceImages: it.referenceImages, sheets: it.sheets)
                lines.append("| `\(it.id)` | \(it.name) | \(shorten(it.visualPrompt, 60)) | \(attributesCell(it.attributes)) | \(cov) |")
            }
            lines.append("")
        }
        if !bible.ensembles.isEmpty {
            lines.append("### Ensembles")
            lines.append("")
            lines.append("| id | name | n | prompt (shortened) | attributes | Coverage |")
            lines.append("|---|---|---:|---|---|---|")
            for it in bible.ensembles {
                let cov = coverageCell(referenceImages: it.referenceImages, sheets: it.sheets)
                lines.append("| `\(it.id)` | \(it.name) | \(it.memberCount) | \(shorten(it.visualPrompt, 60)) | \(attributesCell(it.attributes)) | \(cov) |")
            }
            lines.append("")
        }
        if !bible.props.isEmpty {
            lines.append("### Props")
            lines.append("")
            lines.append("| id | name | prompt (shortened) | attributes | Coverage |")
            lines.append("|---|---|---|---|---|")
            for it in bible.props {
                let cov = coverageCell(referenceImages: it.referenceImages, sheets: it.sheets)
                lines.append("| `\(it.id)` | \(it.name) | \(shorten(it.visualPrompt, 60)) | \(attributesCell(it.attributes)) | \(cov) |")
            }
            lines.append("")
        }
        if !bible.locations.isEmpty {
            lines.append("### Locations")
            lines.append("")
            lines.append("| id | name | prompt (shortened) | attributes | Coverage |")
            lines.append("|---|---|---|---|---|")
            for it in bible.locations {
                let cov = coverageCell(referenceImages: it.referenceImages, sheets: it.sheets)
                lines.append("| `\(it.id)` | \(it.name) | \(shorten(it.visualPrompt, 60)) | \(attributesCell(it.attributes)) | \(cov) |")
            }
            lines.append("")
        }
        if let notes = bible.notes, !notes.isEmpty {
            lines.append("**Notes:**")
            lines.append(notes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Analysis (raw JSON, no typed model)

    static func showAnalysis(_ dataRoot: URL) -> String {
        let anaDir = dataRoot.appendingPathComponent("analysis")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: anaDir.path, isDirectory: &isDir), isDir.boolValue else {
            return "_No analysis/ directory exists — analysis has not run._"
        }
        let entries = (try? FileManager.default.contentsOfDirectory(at: anaDir, includingPropertiesForKeys: nil)) ?? []
        let candidates = entries
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix("_") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let first = candidates.first else {
            return "_No analysis/<song>.json exists — run audio analysis._"
        }
        guard let raw = try? Data(contentsOf: first),
              let parsed = try? JSONSerialization.jsonObject(with: raw),
              let data = parsed as? [String: Any] else {
            return "_No analysis/<song>.json exists — run audio analysis._"
        }

        var lines: [String] = []
        let project = (data["project"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? displayName(dataRoot)
        lines.append("## Analysis · \(project)")
        lines.append("")

        lines.append("| Field | Value |")
        lines.append("|---|---|")
        if let bpm = asDouble(data["bpm"]) {
            lines.append("| BPM | \(String(format: "%.1f", bpm)) |")
        }
        if let key = data["key"] as? String, !key.isEmpty {
            lines.append("| Key | \(key) |")
        }
        if let duration = asDouble(data["duration_s"]) {
            lines.append("| Duration | \(mmSS(duration)) (\(String(format: "%.1f", duration))s) |")
        }
        let downbeats = data["downbeats"] as? [Any] ?? []
        let dbSource = data["downbeat_source"] as? String
        if !downbeats.isEmpty {
            let src = dbSource.map { " (\($0))" } ?? ""
            lines.append("| Downbeats | \(downbeats.count)\(src) |")
        } else if let dbSource, !dbSource.isEmpty {
            lines.append("| Downbeat source | `\(dbSource)` |")
        }
        if let stems = data["stems"] as? [String: Any], !stems.isEmpty {
            let present = ["vocals", "drums", "bass", "other"].filter { stems[$0] != nil }
            if !present.isEmpty {
                lines.append("| Stems | \(present.joined(separator: ", ")) |")
            } else if let provider = stems["provider"] as? String {
                lines.append("| Stems | `\(provider)` |")
            }
        }
        let alignment = data["alignment"] as? [Any] ?? []
        if !alignment.isEmpty {
            lines.append("| Alignment lines | \(alignment.count) |")
        }
        lines.append("")

        let sections = data["sections"] as? [[String: Any]] ?? []
        let interpretation = data["interpretation"] as? [String: Any] ?? [:]
        let sectionLabels = interpretation["section_labels"] as? [[String: Any]] ?? []

        if let firstSection = sections.first, firstSection["start"] != nil {
            lines.append("### Sections")
            lines.append("")
            lines.append("| # | Label | Start | Duration |")
            lines.append("|---|---|---|---|")
            for s in sections {
                let idx = scalarString(s["index"])
                let label = (s["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "—"
                let start = asDouble(s["start"]) ?? 0.0
                let end = asDouble(s["end"]) ?? start
                let dur = max(0.0, end - start)
                lines.append("| \(idx) | \(label) | \(mmSS(start)) | \(String(format: "%.0f", dur))s |")
            }
            lines.append("")
        } else if !sectionLabels.isEmpty {
            lines.append("### Sections")
            lines.append("")
            lines.append("| # | Label | Confidence |")
            lines.append("|---|---|---|")
            for s in sectionLabels {
                let idx = scalarString(s["index"])
                let label = (s["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "—"
                let confS = asDouble(s["confidence"]).map { String(format: "%.2f", $0) } ?? "—"
                lines.append("| \(idx) | \(label) | \(confS) |")
            }
            lines.append("")
        }

        let anomalies = interpretation["anomalies"] as? [Any] ?? []
        if !anomalies.isEmpty {
            let kinds = mostCommon(anomalies.compactMap { anomaly -> String? in
                guard let dict = anomaly as? [String: Any] else { return nil }
                return (dict["kind"] as? String) ?? "unknown"
            })
            lines.append("### Anomalies (\(anomalies.count))")
            lines.append("")
            for entry in kinds {
                let samples = anomalies
                    .compactMap { $0 as? [String: Any] }
                    .filter { ($0["kind"] as? String) == entry.key }
                    .prefix(2)
                    .compactMap { $0["note"] as? String }
                let sampleS = samples.filter { !$0.isEmpty }.map { shorten($0, 90) }.joined(separator: " · ")
                if sampleS.isEmpty {
                    lines.append("- **\(entry.count)× \(entry.key)**")
                } else {
                    lines.append("- **\(entry.count)× \(entry.key)** — \(sampleS)")
                }
            }
            lines.append("")
        }

        if let overall = interpretation["overall_character"] {
            let overallS = scalarString(overall)
            lines.append("### Character")
            lines.append("")
            lines.append(overallS.count > 400 ? shorten(overallS, 400) : overallS)
            lines.append("")
        }

        let structureCands = data["structure_candidates"] as? [Any] ?? []
        if !structureCands.isEmpty {
            lines.append("_Structure detector candidates: \(structureCands.count)_")
            lines.append("")
        }

        return lines.joined(separator: "\n")
    }

    // MARK: - Production Design (raw YAML, no typed model)

    static func showProductionDesign(_ dataRoot: URL) -> String {
        let pdURL = dataRoot.appendingPathComponent("production_design").appendingPathComponent("production_design.yaml")
        guard FileManager.default.fileExists(atPath: pdURL.path) else {
            return "_No production_design.yaml exists — Production Design has not run._"
        }
        let data: [String: YAMLValue]
        if let text = try? String(contentsOf: pdURL, encoding: .utf8),
           case .mapping(let mapping)? = try? YAMLCoding.canonical(text) {
            data = mapping
        } else {
            data = [:]
        }
        var lines: [String] = []
        let project = mappingString(data["project"]).flatMap { $0.isEmpty ? nil : $0 } ?? displayName(dataRoot)
        lines.append("## Production Design · \(project)")
        lines.append("")
        lines.append("| Field | Value |")
        lines.append("|---|---|")
        if let vm = mappingString(data["visual_medium"]), !vm.isEmpty {
            lines.append("| Visual Medium | `\(vm)` |")
        }
        if let notes = mappingString(data["visual_medium_notes"]), !notes.isEmpty {
            lines.append("| Notes | \(shorten(notes, 200)) |")
        }
        if let gen = mappingString(data["generator"]), !gen.isEmpty {
            lines.append("| Generator | \(gen) |")
        }
        lines.append("")

        if case .sequence(let refs)? = data["refs"], !refs.isEmpty {
            lines.append("### Style-Refs")
            lines.append("")
            lines.append("| # | Path | Note |")
            lines.append("|---:|---|---|")
            for (i, ref) in refs.enumerated() {
                let path: String
                let note: String
                if case .mapping(let refMap) = ref {
                    path = mappingString(refMap["path"]) ?? ""
                    note = mappingString(refMap["note"]) ?? ""
                } else {
                    path = valueString(ref)
                    note = ""
                }
                lines.append("| \(i + 1) | `\(path)` | \(note) |")
            }
            lines.append("")
        }

        if case .mapping(let colorScript)? = data["color_script"], !colorScript.isEmpty {
            lines.append("### Color Script")
            lines.append("")
            lines.append("| Section | Mood |")
            lines.append("|---|---|")
            for (section, mood) in colorScript {
                lines.append("| \(section) | \(valueString(mood)) |")
            }
            lines.append("")
        }

        if let notes = mappingString(data["notes"]), !notes.isEmpty {
            lines.append("**Notes:**")
            lines.append("")
            lines.append(notes.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Planning

    static func showScript(_ dataRoot: URL) throws -> String {
        let script: ScriptV1 = try current(ScriptV1.currentPath, dataRoot)
        var lines = ["## Script · \(script.header.projectID) · v\(script.header.revision)", "", "> \(script.summary)"]
        for scene in script.scenes {
            lines += ["", "### \(scene.title)", ""]
            if !scene.adaptation.isEmpty { lines += [scene.adaptation, ""] }
            for event in scene.events {
                lines.append("- \(event.action)")
                if let dialogue = event.dialogue { lines.append("  > “\(dialogue)”") }
            }
        }
        return lines.joined(separator: "\n")
    }

    static func showStoryboard(_ dataRoot: URL) throws -> String {
        let board = try YAMLArtifactStore(dataRoot: dataRoot).load(StoryboardV2.self, at: StoryboardV2.currentPath)
        let timing: StoryboardTimingV1 = try current(StoryboardTimingV1.currentPath, dataRoot)
        let actions = Dictionary(board.steps.map { ($0.id, $0.action) }, uniquingKeysWith: { first, _ in first })
        var lines = ["## Storyboard · \(board.header.projectID) · v\(board.header.revision)", "", "> \(board.summary)", "",
            "**\(timing.shots.count) Shots · \(mmSS(timing.timebase.seconds(for: timing.rangeDurationTicks)))**", ""]
        for shot in timing.shots {
            lines.append(shotLine(shot.id, start: shot.startTicks, duration: shot.durationTicks, timebase: timing.timebase,
                details: [shot.framing.scale, shot.framing.cameraView, shot.framing.composition]))
            lines += shot.stepIDs.compactMap { actions[$0] }.map { "  > \($0)" }
            lines += shot.moments.map { "  - \($0.asset == nil ? "planned" : "sketched"): \($0.intent)" }
        }
        return lines.joined(separator: "\n")
    }

    static func showShotPlanning(_ dataRoot: URL) throws -> String {
        let draft: ShotPlanningDraftV1 = try current(ShotPlanningDraftV1.currentPath, dataRoot)
        var lines = ["## Shot Planning · \(draft.header.projectID) · v\(draft.header.revision)", "", "**\(draft.shots.count) Shots**", ""]
        for shot in draft.shots {
            let camera = [shot.camera.framing.scale, shot.camera.movement.rawValue, shot.camera.movementDetail ?? ""]
            lines.append(joined(["- **`\(shot.shotID)`**", shot.sourceMode.rawValue] + camera))
            if let predecessor = shot.predecessorShotID, shot.chainKind != .none { lines.append("  - continues `\(predecessor)`") }
            lines += shot.obligations.map { "  - \($0.subject): \($0.requirement)" + ($0.required ? "" : " (optional)") }
        }
        return lines.joined(separator: "\n")
    }

    static func showShotlist(_ dataRoot: URL) throws -> String {
        guard try ProductionPlanningLineageV2.latestProjectionRevision(dataRoot: dataRoot) != nil else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        let plan = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        var lines = ["## Shot List · \(plan.header.projectID) · v\(plan.header.revision) · mode=\(plan.mode.rawValue)", "",
            "**\(plan.shots.count) Shots**", ""]
        let predecessors = Dictionary(plan.chains.map { ($0.shotID, $0.predecessorShotID) }, uniquingKeysWith: { first, _ in first })
        for shot in plan.shots {
            guard let timing = plan.timing(for: shot.id) else { continue }
            lines.append(shotLine(shot.id, start: timing.startTicks, duration: timing.durationTicks, timebase: plan.timebase,
                details: [shot.sourceMode.rawValue, shot.camera.framingID ?? "", shot.camera.movementID,
                          "renderability: \(shot.renderability.rawValue)"]))
            lines.append("  > \(shot.primaryAction)")
            if let predecessor = predecessors[shot.id] { lines.append("  - continues `\(predecessor)`") }
            if !shot.continuityLocks.isEmpty { lines.append("  - continuity: " + shot.continuityLocks.joined(separator: "; ")) }
            if !shot.risks.isEmpty { lines.append("  - risks: " + shot.risks.joined(separator: ", ")) }
            if let rescue = shot.rescue { lines.append("  - rescue: \(rescue)") }
        }
        return lines.joined(separator: "\n")
    }

    static func showRenders(_ dataRoot: URL) throws -> String {
        let manifest = try loadRenderManifest(dataRoot: dataRoot, phase: "final")
        guard !manifest.entries.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        let entries = manifest.entries.values.sorted { $0.shotId < $1.shotId }
        let total = entries.reduce(0) { $0 + $1.costEur }
        var lines = ["## Renders · \(manifest.project)", "", "| Shot | Status | EUR | Output |", "|---|---|---|---|"]
        for entry in entries {
            let cost = String(format: "%.2f", entry.costEur), output = entry.output.map { "`\($0)`" } ?? "—"
            lines.append("| `\(entry.shotId)` | \(entry.status.rawValue) | \(cost) | \(output) |")
        }
        lines += ["", "**Total:** " + String(format: "%.2f", total) + " EUR · \(entries.count) Shots"]
        return lines.joined(separator: "\n")
    }

    private static func shotLine(_ id: String, start: Int64, duration: Int64, timebase: RationalTimebaseV1, details: [String]) -> String {
        let length = String(format: "%.1fs", timebase.seconds(for: duration))
        return joined(["- **`\(id)`**", mmSS(timebase.seconds(for: start)), length] + details)
    }

    private static func joined(_ parts: [String]) -> String {
        parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func current<T: Decodable>(_ path: String, _ dataRoot: URL) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(contentsOf: PipelineLayout.url(path, in: dataRoot)))
    }

    // MARK: - Helpers

    /// Port of `collections.Counter.most_common()`: descending by count, ties in
    /// first-seen order.
    private static func mostCommon(_ items: [String]) -> [(key: String, count: Int)] {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for item in items {
            if counts[item] == nil { order.append(item) }
            counts[item, default: 0] += 1
        }
        return order.map { (key: $0, count: counts[$0]!) }
            .enumerated()
            .sorted { $0.element.count != $1.element.count ? $0.element.count > $1.element.count : $0.offset < $1.offset }
            .map { $0.element }
    }

    private static func asDouble(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let i as Int: return Double(i)
        case let n as NSNumber: return n.doubleValue
        case let s as String: return Double(s)
        default: return nil
        }
    }

    /// Python `str(x)` for a JSON scalar the way the analysis formatter prints
    /// `index`/`overall_character`.
    private static func scalarString(_ value: Any?) -> String {
        switch value {
        case nil: return ""
        case let s as String: return s
        case let b as Bool: return b ? "True" : "False"
        case let i as Int: return String(i)
        case let d as Double: return d == d.rounded() ? String(Int(d)) : String(d)
        case let n as NSNumber: return n.stringValue
        default: return String(describing: value!)
        }
    }

    private static func mappingString(_ value: YAMLValue?) -> String? {
        if case .string(let s)? = value { return s }
        return nil
    }

    private static func valueString(_ value: YAMLValue) -> String {
        switch value {
        case .null: return ""
        case .bool(let b): return b ? "True" : "False"
        case .number(let n): return n == n.rounded() ? String(Int(n)) : String(n)
        case .string(let s): return s
        case .sequence, .mapping: return ""
        }
    }
}
