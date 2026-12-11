import Foundation

/// The skill's new-project loading map as the phase knowledge of the knowledge phases `init` and `brief`.
public enum ProductionKnowledgeLoadingMapV1 {
    public static let knowledgePhases: Set<String> = ["init", "brief"]

    /// Activation metadata value through which a pack names the genre its format makes evident.
    public static let genreValueKey = "genre"

    /// The pack's evident genre plus the moods, style references and video model the Brief names.
    public static func conditions(
        brief: Brief?,
        metadata: ProductionKnowledgeActivationMetadataV1
    ) -> ProductionKnowledgeArchiveV1.LoadingConditions {
        let genre = metadata.values[genreValueKey]
        guard let brief else { return .init(genre: genre) }
        var moods = brief.tone.filter { $0 != .other }.map(\.rawValue)
        if let other = brief.toneOther { moods.append(other) }
        let videoModel: String?
        switch brief.modelPreference {
        case .perShot: videoModel = nil
        case .other: videoModel = brief.modelPreferenceOther
        default: videoModel = brief.modelPreference.rawValue
        }
        return .init(genre: genre, namedStyles: brief.styleReferences, moods: moods, videoModel: videoModel)
    }

    /// The project's Brief, nil when none exists; an unreadable Brief throws.
    public static func brief(dataRoot: URL) throws -> Brief? {
        let url = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
    }

    public static func prompt(_ plan: ProductionKnowledgeArchiveV1.PlanRead) -> String {
        var lines = [
            "# New-project loading map (production knowledge \(plan.sourceVersion), SKILL loading map)",
            "Before the director's first answer, read only the records below. Read anything else with get_production_knowledge when a task needs it.",
        ]
        let waiting = plan.steps.filter { !$0.applied }.map {
            "- \(description($0.condition)): \($0.recordIDs.joined(separator: ", "))"
        }
        if !waiting.isEmpty {
            lines.append("Not loaded yet; read them with get_production_knowledge operation=read_plan plan=new_project once their condition holds:\n"
                + waiting.joined(separator: "\n"))
        }
        for read in plan.reads {
            lines.append("## \(read.record.title) (\(read.record.id), sha256 \(read.record.sha256))\n\(read.record.text)")
        }
        return lines.joined(separator: "\n\n")
    }

    static func description(_ condition: ProductionKnowledgeArchiveV1.ReadPlan.Condition) -> String {
        switch condition {
        case .always: return "Always"
        case .genreNamed: return "When a genre is named or evident"
        case .styleNamed: return "When a director, DoP or mood is named"
        case .noVideoModel: return "While no video model is named"
        }
    }
}
