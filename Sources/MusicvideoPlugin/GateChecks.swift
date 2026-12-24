import Foundation
import NexGenEngine

/// Deterministic hard-gate preconditions for the musicvideo pack. These run (non-LLM) before a gate
/// can be approved, so the agent can never advance a phase whose real artifact is missing — the port
/// of the predecessor's analysis→render `require()` chain.
enum MusicvideoGateChecks {
    private struct ExecutionPlanPublication: Codable {
        let schema: String
        let contextSHA256: String
        let planSHA256: String

        private enum CodingKeys: String, CodingKey {
            case schema
            case contextSHA256 = "context_sha256"
            case planSHA256 = "plan_sha256"
        }
    }

    private struct MeasuredSection {
        let index: Int
        let start: Double
        let end: Double
        let label: String
    }

    private struct StructuralCandidateBoundary {
        let time: Double
        let source: String
        let key: String
    }

    private struct StructuralEvidenceGroup {
        let time: Double
        let sources: Set<String>
        let candidateKeys: Set<String>
    }

    private struct PersistedAlignmentMarker {
        let marker: String
        let start: Double
        let reliable: Bool
    }

    private static func requireExecutionPlan(
        project: String,
        phase: String,
        dataRoot: URL
    ) throws -> ExecutionPlanV1 {
        do {
            let planURL = try ProjectLocalFile.resolve(
                PipelineLayout.executionPlanFile,
                dataRoot: dataRoot
            )
            let contextURL = try ProjectLocalFile.resolve(
                PipelineLayout.creativeContextFile,
                dataRoot: dataRoot
            )
            let publicationURL = try ProjectLocalFile.resolve(
                ExecutionPlanV1.publicationArtifactPath,
                dataRoot: dataRoot
            )
            let publicationBefore = try Data(contentsOf: publicationURL)
            let planData = try Data(contentsOf: planURL)
            let contextData = try Data(contentsOf: contextURL)
            guard publicationBefore == (try Data(contentsOf: publicationURL)) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let publication = try JSONDecoder().decode(
                ExecutionPlanPublication.self,
                from: publicationBefore
            )
            guard publication.schema == "execution-plan-publication/v1",
                  publication.planSHA256 == FileDigest.sha256(of: planData),
                  publication.contextSHA256 == FileDigest.sha256(of: contextData) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let plan = try ExecutionPlanCanonicalCodec.decodePlan(planData)
            let context = try ExecutionPlanCanonicalCodec.decodeContext(contextData)
            try ExecutionPlanValidator.validate(plan, against: context)
            for reference in context.extensions {
                _ = try ProjectLocalFile.requireHash(
                    reference.sha256,
                    at: reference.path,
                    dataRoot: dataRoot
                )
            }
            guard plan.projectID == project,
                  plan.completeness == .complete,
                  plan.incompleteReasons.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return plan
        } catch {
            throw GateBlocked(
                "Can't approve \"\(phase)\": the canonical execution plan is missing, stale, or invalid."
            )
        }
    }

    private static func requireCurrentStillDelivery(
        shot: Shot,
        entry: RenderEntry,
        proof: RenderProofEntry,
        frames: FramesManifest,
        dataRoot: URL
    ) throws {
        guard entry.costEur == 0,
              let output = entry.output,
              let frame = frames.shot(shot.id)?.frames.first(where: {
                $0.role == "start"
              }),
              frame.path == output,
              proof.output == output,
              proof.providerPrompt == frame.providerPrompt,
              proof.generationModel == frame.runwayModel,
              promptContains(
                proof.providerPrompt,
                requirements: shot.stillProductionPromptRequirements
              ),
              ProductionPromptPolicy.stillPromptViolations(
                proof.providerPrompt
              ).isEmpty,
              let imageURL = existingProjectFile(output, dataRoot: dataRoot),
              ProjectMediaExtensions.images.contains(
                imageURL.pathExtension.lowercased()
              ),
              sha256(imageURL) == proof.outputSha256,
              let audit = try loadFrameAudit(
                dataRoot: dataRoot,
                shotId: shot.id,
                role: "start"
              ),
              audit.renderPath == output,
              audit.renderSha256 == proof.outputSha256 else {
            throw GateBlocked(
                "The still delivery for \(shot.id) is not the exact accepted Frames image."
            )
        }
        if let style = try ProductionStyleStoreV1.load(dataRoot: dataRoot) {
            try FrameObservationStoreV1.requireStyleAudit(
                audit,
                style: style,
                dataRoot: dataRoot
            )
        }
        try FrameAuditAcceptanceStoreV1.requireResolved(
            audit: audit,
            dataRoot: dataRoot
        )
    }

    private static func persistedAlignmentMarkers(
        _ object: [String: Any]
    ) -> [PersistedAlignmentMarker] {
        (object["alignment"] as? [[String: Any]] ?? []).compactMap { line in
            guard let marker = line["section_marker"] as? String,
                  !marker.isEmpty,
                  let start = number(line["start"]),
                  start.isFinite,
                  start >= 0 else { return nil }
            let words = line["words"] as? [[String: Any]] ?? []
            let anchorStarts = words.compactMap { word -> Double? in
                guard number(word["score"]) != nil,
                      let anchorStart = number(word["start"]),
                      anchorStart.isFinite,
                      anchorStart >= 0 else { return nil }
                return anchorStart
            }
            let requiredAnchors = words.count == 1 ? 1 : 2
            let startsAtFirstAnchor = anchorStarts.min().map {
                abs($0 - start) <= 0.001
            } == true
            return PersistedAlignmentMarker(
                marker: marker,
                start: start,
                reliable: anchorStarts.count >= requiredAnchors && startsAtFirstAnchor
            )
        }.sorted { $0.start < $1.start }
    }

    private static func requireLyricMarkerLabels(
        sections: [[String: Any]],
        markers: [(time: Double, marker: String)]
    ) throws {
        var labelsByStart: [Double: String] = [:]
        for section in sections {
            guard let start = number(section["start"]),
                  let label = section["label"] as? String else { continue }
            let roundedStart = (start * 1000).rounded() / 1000
            guard labelsByStart[roundedStart] == nil else {
                throw GateBlocked(
                    "Can't approve \"analysis\": canonical sections contain a duplicate boundary."
                )
            }
            labelsByStart[roundedStart] = label
        }
        for evidence in markers {
            guard let actual = labelsByStart[evidence.time],
                  LyricsAlignment.normalizeMarker(actual)
                    == LyricsAlignment.normalizeMarker(evidence.marker) else {
                throw GateBlocked(
                    "Can't approve \"analysis\": section at \(evidence.time)s must be labelled exactly "
                        + "\"\(evidence.marker)\" (the measured lyric marker). Re-run "
                        + "write_analysis_interpretation with one label per measured section."
                )
            }
        }
    }

    private static func structuralEvidence(
        _ rawCandidates: [[String: Any]],
        downbeats: [Double],
        duration: Double
    ) -> (
        candidateCount: Int,
        detectorSources: Set<String>,
        groups: [Double: StructuralEvidenceGroup]
    ) {
        var detectorSources: Set<String> = []
        var seen: Set<String> = []
        var boundaries: [StructuralCandidateBoundary] = []
        for candidate in rawCandidates {
            guard let source = candidate["source"] as? String,
                  let sections = candidate["sections"] as? [[String: Any]],
                  !sections.isEmpty else { continue }
            detectorSources.insert(source)
            for section in sections {
                guard let start = number(section["start"]),
                      start > 0.01,
                      start < duration - 0.01 else { continue }
                let rounded = (start * 1000).rounded() / 1000
                let key = "\(source)\u{1f}\(rounded)"
                if seen.insert(key).inserted {
                    boundaries.append(
                        StructuralCandidateBoundary(time: rounded, source: source, key: key)
                    )
                }
            }
        }
        let sorted = boundaries.sorted {
            $0.time == $1.time ? $0.source < $1.source : $0.time < $1.time
        }
        var rawGroups: [[StructuralCandidateBoundary]] = []
        for boundary in sorted {
            if let first = rawGroups.last?.first,
               boundary.time - first.time <= Consolidator.toleranceS {
                rawGroups[rawGroups.count - 1].append(boundary)
            } else {
                rawGroups.append([boundary])
            }
        }
        var combined: [Double: StructuralEvidenceGroup] = [:]
        for group in rawGroups {
            guard !downbeats.isEmpty else { continue }
            let mean = group.reduce(0.0) { $0 + $1.time } / Double(group.count)
            guard let snapped = downbeats.min(by: {
                abs($0 - mean) < abs($1 - mean)
            }) else { continue }
            let time = (snapped * 1000).rounded() / 1000
            let sources = Set(group.map(\.source))
            let keys = Set(group.map(\.key))
            if let prior = combined[time] {
                combined[time] = StructuralEvidenceGroup(
                    time: time,
                    sources: prior.sources.union(sources),
                    candidateKeys: prior.candidateKeys.union(keys)
                )
            } else {
                combined[time] = StructuralEvidenceGroup(
                    time: time,
                    sources: sources,
                    candidateKeys: keys
                )
            }
        }
        return (seen.count, detectorSources, combined)
    }

    private static func structuralCandidateCount(
        _ rawCandidates: [[String: Any]],
        duration: Double
    ) -> Int {
        var seen: Set<String> = []
        for candidate in rawCandidates {
            guard let source = candidate["source"] as? String,
                  let sections = candidate["sections"] as? [[String: Any]],
                  !sections.isEmpty else { continue }
            for section in sections {
                guard let start = number(section["start"]),
                      start > 0.01,
                      start < duration - 0.01 else { continue }
                let rounded = (start * 1000).rounded() / 1000
                seen.insert("\(source)\u{1f}\(rounded)")
            }
        }
        return seen.count
    }

    private static func projectMeta(dataRoot: URL, phase: String) throws -> ProjectMeta {
        do {
            return try YAMLArtifactStore(dataRoot: dataRoot).load(
                ProjectMeta.self,
                at: PipelineLayout.projectFile
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"\(phase)\": project.yaml is missing or invalid (\(error))."
            )
        }
    }

    private static func requireProjectIdentity(
        _ artifactProject: String,
        phase: String,
        dataRoot: URL
    ) throws {
        let meta = try projectMeta(dataRoot: dataRoot, phase: phase)
        guard artifactProject == meta.project else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": its artifact belongs to project "
                    + "\"\(artifactProject)\", not \"\(meta.project)\"."
            )
        }
    }

    private static func promptContains(
        _ prompt: String,
        requirements: [String]
    ) -> Bool {
        ComplianceLinter.lintLockedDirectives(
            prompt,
            lockedDirectives: requirements
        ).isEmpty
    }

    private static func existingProjectFile(
        _ rawPath: String,
        dataRoot: URL
    ) -> URL? {
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty,
              !NSString(string: path).isAbsolutePath,
              !path.split(separator: "/").contains("..") else {
            return nil
        }
        let home = FrameInventory.projectHome(of: dataRoot)
            .standardizedFileURL
            .resolvingSymlinksInPath()
        for base in [dataRoot, FrameInventory.projectHome(of: dataRoot)] {
            let candidate = base.appendingPathComponent(path)
                .standardizedFileURL
                .resolvingSymlinksInPath()
            guard candidate.path == home.path
                    || candidate.path.hasPrefix(home.path + "/")
            else { continue }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(
                atPath: candidate.path,
                isDirectory: &isDirectory
            ), !isDirectory.boolValue {
                return candidate
            }
        }
        return nil
    }

    private static func requireProjectFiles(
        _ paths: [String],
        phase: String,
        label: String,
        dataRoot: URL
    ) throws {
        let invalid = paths.filter {
            existingProjectFile($0, dataRoot: dataRoot) == nil
        }
        guard invalid.isEmpty else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(invalid.count) \(label) path(s) are "
                    + "missing or outside the project (e.g. "
                    + "\(invalid.prefix(3).joined(separator: ", ")))."
            )
        }
    }

    private static func requireProjectImages(
        _ paths: [String],
        phase: String,
        label: String,
        dataRoot: URL
    ) throws {
        try requireProjectFiles(
            paths,
            phase: phase,
            label: label,
            dataRoot: dataRoot
        )
        let invalid = paths.filter {
            guard let url = existingProjectFile($0, dataRoot: dataRoot) else {
                return true
            }
            return !ProjectMediaExtensions.images.contains(
                url.pathExtension.lowercased()
            )
        }
        guard invalid.isEmpty else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(invalid.count) \(label) path(s) are "
                    + "not images (e.g. \(invalid.prefix(3).joined(separator: ", ")))."
            )
        }
    }

    private static func assetProof(
        scope: String,
        phase: String,
        dataRoot: URL
    ) throws -> PipelineAssetProof {
        let proof: PipelineAssetProof
        do {
            proof = try loadPipelineAssetProof(
                dataRoot: dataRoot,
                scope: scope
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(scope) generation provenance is invalid "
                    + "(\(error))."
            )
        }
        let meta = try projectMeta(dataRoot: dataRoot, phase: phase)
        guard proof.schema == pipelineAssetProofSchemaVersion,
              proof.project == meta.project,
              proof.scope == scope else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(scope) generation provenance has the "
                    + "wrong project, scope, or schema."
            )
        }
        return proof
    }

    private static func requireGeneratedProjectFiles(
        _ paths: [String],
        scope: String,
        phase: String,
        dataRoot: URL
    ) throws {
        let proof = try assetProof(
            scope: scope,
            phase: phase,
            dataRoot: dataRoot
        )
        let invalid = paths.filter { path in
            guard let entry = proof.entries[path],
                  entry.path == path,
                  !entry.providerPrompt.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  !entry.generationModel.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  !entry.sourceMediaId.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  let url = existingProjectFile(path, dataRoot: dataRoot)
            else { return true }
            return sha256(url) != entry.sha256
        }
        guard invalid.isEmpty else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(invalid.count) generated \(scope) "
                    + "asset(s) lack current host-recorded prompt/model provenance "
                    + "(e.g. \(invalid.prefix(3).joined(separator: ", ")))."
            )
        }
    }

    private static func requireBibleProjectFiles(
        _ requirements: [BibleViewProvenanceRequirementV1],
        phase: String,
        dataRoot: URL
    ) throws {
        let proof = try assetProof(
            scope: "bible",
            phase: phase,
            dataRoot: dataRoot
        )
        let invalid = try requirements.filter { requirement in
            let path = requirement.path
            if let entry = proof.entries[path],
               entry.path == path,
               !entry.providerPrompt.trimmingCharacters(
                in: .whitespacesAndNewlines
               ).isEmpty,
               !entry.generationModel.trimmingCharacters(
                in: .whitespacesAndNewlines
               ).isEmpty,
               !entry.sourceMediaId.trimmingCharacters(
                in: .whitespacesAndNewlines
               ).isEmpty,
               let url = existingProjectFile(path, dataRoot: dataRoot),
               sha256(url) == entry.sha256 {
                return false
            }
            guard let confirmedRole = requirement.confirmedRole,
                  let identityID = requirement.identityID,
                  let identityName = requirement.identityName else {
                return true
            }
            return try !ConfirmedIdentityAssetStoreV1.matchesCurrent(
                path,
                role: confirmedRole,
                identityID: identityID,
                identityName: identityName,
                dataRoot: dataRoot
            )
        }
        guard invalid.isEmpty else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(invalid.count) Bible view asset(s) "
                    + "lack current generated provenance or explicit host-recorded "
                    + "identity confirmation (e.g. "
                    + "\(invalid.prefix(3).map { $0.path }.joined(separator: ", ")))."
            )
        }
    }

    private static func analysisObject(dataRoot: URL, phase: String) throws -> [String: Any] {
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot),
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": the measured analysis artifact is missing or invalid."
            )
        }
        return object
    }

    private static func integer(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        if let string = value as? String { return Double(string) }
        return nil
    }

    private static func declaredAlignmentTimingEvidence(
        _ resolution: [String: Any],
        markerCount: Int
    ) throws -> LyricsAlignment.TimingEvidence? {
        guard let raw = resolution["alignment_timing_evidence"] as? String else {
            if markerCount > 0 {
                throw GateBlocked(
                    "Can't approve \"analysis\": lyric timing provenance is missing."
                )
            }
            return nil
        }
        guard let evidence = LyricsAlignment.TimingEvidence(rawValue: raw) else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric timing provenance is invalid."
            )
        }
        return evidence
    }

    private static func declaredAlignmentTimingMethod(
        _ resolution: [String: Any],
        evidence: LyricsAlignment.TimingEvidence?
    ) throws -> KnownTextAlignmentTimingMethod? {
        let method = (resolution["alignment_timing_method"] as? String).flatMap(
            KnownTextAlignmentTimingMethod.init(rawValue:)
        )
        switch evidence {
        case .knownTextAlignment:
            guard method == .attentionDTW else {
                throw GateBlocked(
                    "Can't approve \"analysis\": known-text timing has no verified measurement method."
                )
            }
        case .recognizedSpeech, nil:
            guard resolution["alignment_timing_method"] == nil else {
                throw GateBlocked(
                    "Can't approve \"analysis\": speech-recognition timing claims a privileged measurement method."
                )
            }
        }
        return method
    }

    private static func verifiedAlignmentTimingEvidence(
        _ resolution: [String: Any],
        object: [String: Any],
        dataRoot: URL,
        markerCount: Int
    ) throws -> LyricsAlignment.TimingEvidence? {
        let declared = try declaredAlignmentTimingEvidence(
            resolution,
            markerCount: markerCount
        )
        let declaredMethod = try declaredAlignmentTimingMethod(
            resolution,
            evidence: declared
        )
        let proof: AnalysisMeasurementProof
        do {
            proof = try AnalysisMeasurementProofStore.load(dataRoot: dataRoot)
        } catch {
            throw GateBlocked(
                "Can't approve \"analysis\": its host-recorded measurement proof is missing or unreadable. "
                    + "Re-run run_phase(\"analysis\")."
            )
        }
        guard proof.schema == AnalysisMeasurementProof.currentSchema,
              proof.project == object["project"] as? String,
              proof.songSHA256 == object["song_sha256"] as? String else {
            throw GateBlocked(
                "Can't approve \"analysis\": its measurement proof no longer matches the project track."
            )
        }
        let lyrics: String?
        do {
            lyrics = try MusicvideoAnalysisRunner.loadLyrics(dataRoot: dataRoot)
        } catch {
            throw GateBlocked(
                "Can't approve \"analysis\": the project lyrics are unreadable or ambiguous."
            )
        }
        do {
            try RecognizedLyrics.verify(object: object, proof: proof, dataRoot: dataRoot,
                hasProvidedLyrics: lyrics != nil)
        } catch {
            throw GateBlocked("Can't approve \"analysis\": recognized lyrics or their input assignment no longer match the measurement proof. Re-run run_phase(\"analysis\").")
        }
        let expectedMarkerCount = lyrics.map {
            LyricsAlignment.linesAndMarkers($0).filter { $0.marker != nil }.count
        } ?? 0
        guard let alignmentProof = proof.lyricsAlignment else {
            guard declared == nil, declaredMethod == nil, markerCount == 0 else {
                throw GateBlocked(
                    "Can't approve \"analysis\": lyric alignment is not backed by a runner measurement proof."
                )
            }
            return nil
        }
        guard let lyrics else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric alignment exists without project lyrics."
            )
        }
        guard let source = existingProjectFile(
            alignmentProof.sourcePath,
            dataRoot: dataRoot
        ) else {
            throw GateBlocked(
                "Can't approve \"analysis\": its measured alignment source is missing. "
                    + "Re-run run_phase(\"analysis\")."
            )
        }
        let alignmentLines = object["alignment"] as? [[String: Any]] ?? []
        let alignmentWords = alignmentLines.flatMap {
            $0["words"] as? [[String: Any]] ?? []
        }
        let lyricTokenCount = alignmentWords.count
        let matchedTokenCount = alignmentWords.filter { number($0["score"]) != nil }.count
        let knownTextQualityIsValid = declared != .knownTextAlignment
            || markerCount > 0
            || (lyricTokenCount > 0
                && Double(matchedTokenCount) / Double(lyricTokenCount) >= 0.7)
        guard alignmentProof.lyricsSHA256
                == AnalysisMeasurementProofStore.lyricsFingerprint(lyrics),
              alignmentProof.markerCount == expectedMarkerCount,
              markerCount == expectedMarkerCount,
              alignmentProof.timingEvidence == declared,
              alignmentProof.timingMethod == declaredMethod,
              alignmentProof.lyricTokenCount == lyricTokenCount,
              alignmentProof.matchedTokenCount == matchedTokenCount,
              knownTextQualityIsValid,
              (try? FileDigest.sha256(of: source)) == alignmentProof.sourceSHA256,
              (try? AnalysisMeasurementProofStore.alignmentFingerprint(object))
                == alignmentProof.alignmentSHA256 else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric timing no longer matches the host-recorded measurement proof."
            )
        }
        let diagnostics = (object["stage_diagnostics"] as? [[String: Any]] ?? [])
            .filter { $0["stage"] as? String == "lyrics_alignment" }
        guard diagnostics.count == 1,
              ["succeeded", "degraded"].contains(
                  diagnostics[0]["status"] as? String ?? ""
              ),
              diagnostics[0]["timing_evidence"] as? String == declared?.rawValue,
              diagnostics[0]["timing_method"] as? String == declaredMethod?.rawValue else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric timing diagnostics contradict the measurement proof."
            )
        }
        return declared
    }

    private static func measuredSections(dataRoot: URL, phase: String) throws -> [MeasuredSection] {
        let object = try analysisObject(dataRoot: dataRoot, phase: phase)
        return try measuredSections(object: object, phase: phase)
    }

    private static func measuredSections(object: [String: Any], phase: String) throws -> [MeasuredSection] {
        let sections = object["sections"] as? [[String: Any]] ?? []
        let labels = (object["interpretation"] as? [String: Any])?["section_labels"]
            as? [[String: Any]] ?? []
        var labelByIndex: [Int: String] = [:]
        for item in labels {
            guard let index = integer(item["index"]),
                  let label = item["label"] as? String,
                  labelByIndex[index] == nil else {
                throw GateBlocked(
                    "Can't approve \"\(phase)\": analysis interpretation contains "
                        + "a missing or duplicate section label index."
                )
            }
            labelByIndex[index] = label
        }
        let measured = sections.compactMap { section -> MeasuredSection? in
            guard let index = integer(section["index"]),
                  let start = number(section["start"]),
                  let end = number(section["end"]),
                  end > start,
                  let label = labelByIndex[index],
                  !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return MeasuredSection(index: index, start: start, end: end, label: label)
        }
        guard measured.count == sections.count,
              measured.count == labels.count,
              !measured.isEmpty else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": analysis sections and their persisted "
                    + "interpretation don't form one complete measured timeline."
            )
        }
        return measured.sorted { $0.index < $1.index }
    }

    private static func sha256(_ url: URL) -> String? {
        try? FileDigest.sha256(of: url)
    }

    private static func normalized(_ value: String?) -> String {
        (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sameProjectPath(
        _ lhs: String,
        _ rhs: String,
        dataRoot: URL
    ) -> Bool {
        guard let left = existingProjectFile(lhs, dataRoot: dataRoot),
              let right = existingProjectFile(rhs, dataRoot: dataRoot) else {
            return false
        }
        return left == right
    }

    private static func sameProjectPathOrBothEmpty(
        _ lhs: String,
        _ rhs: String,
        dataRoot: URL
    ) -> Bool {
        if normalized(lhs).isEmpty, normalized(rhs).isEmpty {
            return true
        }
        return sameProjectPath(lhs, rhs, dataRoot: dataRoot)
    }

    private static func currentVersionMatches(
        current: String,
        versioned: String,
        phase: String,
        dataRoot: URL
    ) throws {
        let currentURL = PipelineLayout.url(current, in: dataRoot)
        let versionURL = PipelineLayout.url(versioned, in: dataRoot)
        guard let currentData = try? Data(contentsOf: currentURL),
              let versionData = try? Data(contentsOf: versionURL),
              currentData == versionData else {
            throw GateBlocked(
                "Can't approve \"\(phase)\": \(current) is not the exact current "
                    + "copy of \(versioned). Rebuild the phase through its typed writer."
            )
        }
    }

    private static func renderInputIsCurrent(
        _ proof: RenderInputProof?,
        dataRoot: URL
    ) -> Bool {
        guard let proof,
              let url = existingProjectFile(
                proof.path,
                dataRoot: dataRoot
              ) else {
            return false
        }
        return sha256(url) == proof.sha256
    }

    private static func renderInputsAreCurrent(
        _ proof: RenderProofEntry,
        dataRoot: URL
    ) -> Bool {
        let optional = [
            proof.sourceVideo,
            proof.startFrame,
            proof.endFrame,
        ]
        let collections = proof.referenceImages
            + proof.referenceVideos
            + proof.referenceAudio
        return optional.compactMap { $0 }.allSatisfy {
            renderInputIsCurrent($0, dataRoot: dataRoot)
        } && collections.allSatisfy {
            renderInputIsCurrent($0, dataRoot: dataRoot)
        }
    }

    private static func exactRenderReferences(
        _ actual: [RenderInputProof],
        expected: [String],
        dataRoot: URL
    ) -> Bool {
        guard Set(actual.map(\.path)).count == actual.count,
              actual.count == expected.count else {
            return false
        }
        return expected.allSatisfy { expectedPath in
            actual.contains {
                sameProjectPath(
                    $0.path,
                    expectedPath,
                    dataRoot: dataRoot
                )
            }
        }
    }

    private static func renderConditioningMatches(
        shot: Shot,
        proof: RenderProofEntry,
        shotlist: Shotlist,
        manifest: RenderManifest,
        frames: FramesManifest?,
        dataRoot: URL
    ) -> Bool {
        guard renderInputsAreCurrent(proof, dataRoot: dataRoot),
              proof.referenceVideos.isEmpty,
              proof.referenceAudio.isEmpty else {
            return false
        }
        if shot.sourceMode == .aiEnhanced {
            guard let sourcePath = shot.sourcePath,
                  let source = proof.sourceVideo else {
                return false
            }
            return sameProjectPath(
                source.path,
                sourcePath,
                dataRoot: dataRoot
            )
                && proof.startFrame == nil
                && proof.endFrame == nil
                && proof.referenceImages.isEmpty
        }
        guard proof.sourceVideo == nil else { return false }
        if shot.seedanceInputMode == .reference {
            guard proof.startFrame == nil,
                  proof.endFrame == nil,
                  let plan = MusicvideoReferencePlanProvider()
                    .planReferences(
                        dataRoot: dataRoot,
                        shotId: shot.id
                    ) else {
                return false
            }
            return exactRenderReferences(
                proof.referenceImages,
                expected: plan.refs.map(\.path),
                dataRoot: dataRoot
            )
        }
        guard proof.referenceImages.isEmpty else { return false }
        let expectedStart: String?
        if shot.chainWithPreviousEnd {
            guard let predecessor = ChainContinuity.chainPredecessor(
                shotlist,
                shotId: shot.id
            ) else {
                return false
            }
            expectedStart = manifest.entries[predecessor]?.lastFramePath
        } else {
            expectedStart = frames?.shot(shot.id)?.frames.first {
                $0.role == "start"
            }?.path
        }
        let expectedEnd = frames?.shot(shot.id)?.frames.first {
            $0.role == "end"
        }?.path
        switch shot.keyframeStrategy {
        case .none:
            if shot.chainWithPreviousEnd {
                guard let expectedStart,
                      let actualStart = proof.startFrame else {
                    return false
                }
                return sameProjectPath(
                    actualStart.path,
                    expectedStart,
                    dataRoot: dataRoot
                ) && proof.endFrame == nil
            }
            return proof.startFrame == nil && proof.endFrame == nil
        case .start:
            guard let expectedStart,
                  let actualStart = proof.startFrame else {
                return false
            }
            return sameProjectPath(
                actualStart.path,
                expectedStart,
                dataRoot: dataRoot
            ) && proof.endFrame == nil
        case .startEnd:
            guard let expectedStart,
                  let expectedEnd,
                  let actualStart = proof.startFrame,
                  let actualEnd = proof.endFrame else {
                return false
            }
            return sameProjectPath(
                actualStart.path,
                expectedStart,
                dataRoot: dataRoot
            ) && sameProjectPath(
                actualEnd.path,
                expectedEnd,
                dataRoot: dataRoot
            )
        }
    }

    static func requireProjectTrack(dataRoot: URL) throws {
        do {
            _ = try MusicvideoAnalysisRunner.locateSong(dataRoot: dataRoot)
        } catch {
            throw GateBlocked(
                "Can't approve \"project_init\": attach exactly one decodable track first."
            )
        }
    }

    /// The `analysis` gate is approvable only when a real analysis artifact exists with genuine
    /// rhythm data — a non-empty `beats` AND `downbeats` list and a positive duration. This is what
    /// stops the agent from "hearing" a structure it never measured: no artifact, or an empty/degenerate
    /// one, blocks approval with an actionable message pointing at `run_phase("analysis")`.
    static func requireRealAnalysis(dataRoot: URL) throws {
        try requireAnalysis(dataRoot: dataRoot, requiresInterpretation: true)
    }

    static func requireMeasuredAnalysis(dataRoot: URL) throws {
        try requireAnalysis(dataRoot: dataRoot, requiresInterpretation: false, allowsUnresolvedMeasurement: true)
    }

    static func requireInterpretableAnalysis(dataRoot: URL) throws {
        try requireAnalysis(dataRoot: dataRoot, requiresInterpretation: false)
    }

    static func requireAnalysisCandidate(dataRoot: URL, data: Data) throws {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GateBlocked("The analysis interpretation must be a JSON object.")
        }
        try requireAnalysis(object: object, dataRoot: dataRoot, requiresInterpretation: true)
    }

    private static func requireAnalysis(
        dataRoot: URL,
        requiresInterpretation: Bool,
        allowsUnresolvedMeasurement: Bool = false
    ) throws {
        guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot) else {
            throw GateBlocked(
                "Can't approve \"analysis\": there isn't exactly one song in audio/ to analyse. "
                    + "Attach the track first, then run run_phase(\"analysis\").")
        }
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw GateBlocked(
                "Can't approve \"analysis\": no analysis artifact yet. Run run_phase(\"analysis\") — it "
                    + "decodes the song and writes real beats/downbeats. Never describe the song's "
                    + "structure from listening; it must be measured.")
        }
        try requireAnalysis(object: obj, dataRoot: dataRoot, requiresInterpretation: requiresInterpretation,
            allowsUnresolvedMeasurement: allowsUnresolvedMeasurement)
    }

    private static func requireAnalysis(
        object obj: [String: Any],
        dataRoot: URL,
        requiresInterpretation: Bool,
        allowsUnresolvedMeasurement: Bool = false
    ) throws {
        let beats = (obj["beats"] as? [Any])?.count ?? 0
        let downbeats = (obj["downbeats"] as? [Any])?.count ?? 0
        let duration = (obj["duration_s"] as? NSNumber)?.doubleValue ?? 0
        let bpm = number(obj["bpm"]) ?? 0
        let currentSong: URL
        do {
            currentSong = try MusicvideoAnalysisRunner.locateSong(dataRoot: dataRoot)
                .standardizedFileURL
                .resolvingSymlinksInPath()
        } catch {
            throw GateBlocked(
                "Can't approve \"analysis\": attach exactly one decodable track first."
            )
        }
        guard obj["schema"] as? String == analysisSchemaVersion else {
            throw GateBlocked(
                "Can't approve \"analysis\": the artifact uses an obsolete analysis schema. "
                    + "Re-run run_phase(\"analysis\") to write \(analysisSchemaVersion)."
            )
        }
        guard let project = obj["project"] as? String,
              let songPath = obj["song_path"] as? String,
              let artifactSong = existingProjectFile(
                songPath,
                dataRoot: dataRoot
              ),
              artifactSong == currentSong,
              let recordedSongHash = obj["song_sha256"] as? String,
              sha256(currentSong) == recordedSongHash,
              beats > 0,
              downbeats > 0,
              duration > 0,
              bpm > 0 else {
            throw GateBlocked(
                "Can't approve \"analysis\": the artifact has invalid identity, song, "
                    + "schema, or rhythm data (beats=\(beats), downbeats=\(downbeats), "
                    + "duration=\(duration)s, bpm=\(bpm)). Re-run "
                    + "run_phase(\"analysis\") on a decodable song.")
        }
        try requireProjectIdentity(project, phase: "analysis", dataRoot: dataRoot)
        for key in ["beats", "downbeats"] {
            guard let raw = obj[key] as? [Any] else {
                throw GateBlocked(
                    "Can't approve \"analysis\": \(key) isn't a measured numeric list."
                )
            }
            let values = raw.compactMap(number)
            guard values.count == raw.count,
                  values.allSatisfy({ $0 >= 0 && $0 <= duration }),
                  zip(values, values.dropFirst()).allSatisfy({
                      $0.0 < $0.1
                  }) else {
                throw GateBlocked(
                    "Can't approve \"analysis\": \(key) must be strictly increasing "
                        + "and stay within the measured song duration."
                )
            }
        }
        let beatValues = (obj["beats"] as? [Any] ?? []).compactMap(number)
        let downbeatValues = (obj["downbeats"] as? [Any] ?? []).compactMap(number)
        guard downbeatValues.allSatisfy({ downbeat in
            beatValues.contains { abs($0 - downbeat) <= 0.05 }
        }) else {
            throw GateBlocked(
                "Can't approve \"analysis\": the measured bar grid is inconsistent with the "
                    + "measured beat grid. Re-run run_phase(\"analysis\")."
            )
        }
        let beatIntervals = zip(beatValues, beatValues.dropFirst())
            .map { $0.1 - $0.0 }
            .filter { $0 > 0.01 }
            .sorted()
        let expectedBeatInterval = 60.0 / bpm
        guard !beatIntervals.isEmpty,
              abs(beatIntervals[beatIntervals.count / 2] - expectedBeatInterval)
                <= max(0.03, expectedBeatInterval * 0.2) else {
            throw GateBlocked(
                "Can't approve \"analysis\": measured beat intervals contradict the recorded BPM. "
                    + "Re-run run_phase(\"analysis\")."
            )
        }
        let resolutionObject = obj["structure_resolution"] as? [String: Any]
        let resolutionMethod = resolutionObject?["method"] as? String
        if resolutionObject?["status"] as? String == "needs_review",
           resolutionMethod == "unresolved" {
            if allowsUnresolvedMeasurement, !requiresInterpretation {
                try requireUnresolvedMeasurement(object: obj, dataRoot: dataRoot)
                return
            }
            let detail = resolutionObject?["detail"] as? String
                ?? "The measured bar grid or acoustic structure evidence is incomplete."
            throw GateBlocked(
                "Can't approve \"analysis\": native structure remains unresolved. \(detail) "
                    + "Inspect the recorded stage diagnostics and change the analysis input before retrying."
            )
        }
        if let resolutionMethod, [
            "per_boundary_evidence",
            "homogeneous_consensus",
            "phrase_filtered_acoustic",
        ].contains(resolutionMethod) {
            try requireEvidenceStructure(
                object: obj,
                duration: duration,
                downbeats: downbeatValues,
                dataRoot: dataRoot,
                requiresInterpretation: requiresInterpretation
            )
            if requiresInterpretation {
                try requireAnalysisInterpretation(
                    object: obj,
                    duration: duration,
                    dataRoot: dataRoot
                )
            }
            return
        }
        guard obj["downbeat_source"] as? String
                == Analysis.DownbeatSource.musicUnderstanding.rawValue else {
            throw GateBlocked(
                "Can't approve \"analysis\": Apple Music Understanding did not produce a "
                    + "consistent canonical beat/bar/BPM grid. Its measured structure was retained "
                    + "for diagnosis; re-run run_phase(\"analysis\")."
            )
        }
        let sections = obj["sections"] as? [[String: Any]] ?? []
        let systemDiagnostics = (obj["stage_diagnostics"] as? [[String: Any]] ?? [])
            .filter { $0["stage"] as? String == "music_understanding" }
        let systemStages = (obj["pipeline_stages"] as? [String] ?? [])
            .filter { $0 == "music_understanding" }
        let structureStages = (obj["pipeline_stages"] as? [String] ?? [])
            .filter { $0 == "structure" }
        guard let resolution = obj["structure_resolution"] as? [String: Any],
              resolution["version"] as? String == Consolidator.resolutionVersion,
              resolution["status"] as? String == "resolved",
              resolution["method"] as? String == "music_understanding_hierarchy",
              integer(resolution["minimum_section_bars"]) == 0,
              let acceptedBoundaryCount = integer(resolution["accepted_boundary_count"]),
              acceptedBoundaryCount == max(0, sections.count - 1),
              let recordedCandidateCount = integer(resolution["candidate_boundary_count"]),
              integer(resolution["consensus_boundary_count"]) == 0,
              integer(resolution["discarded_boundary_count"]) == recordedCandidateCount,
              Set(resolution["detector_sources"] as? [String] ?? []) == [Consolidator.systemSource],
              let boundaryRecords = resolution["boundary_evidence"] as? [[String: Any]],
              boundaryRecords.count == sections.count,
              let hierarchy = resolution["hierarchy"] as? [String: Any],
              hierarchy["source"] as? String == Consolidator.systemSource,
              systemStages.count == 1,
              structureStages.count == 1 else {
            throw GateBlocked(
                "Can't approve \"analysis\": the canonical section structure is unresolved or its "
                    + "system hierarchy record is invalid. Re-run run_phase(\"analysis\"); labels "
                    + "cannot repair uncertain timing."
            )
        }
        let rebuiltCandidateCount = structuralCandidateCount(
            obj["structure_candidates"] as? [[String: Any]] ?? [],
            duration: duration
        )
        guard rebuiltCandidateCount == recordedCandidateCount else {
            throw GateBlocked(
                "Can't approve \"analysis\": structure_resolution no longer matches the persisted "
                    + "detector candidates. Re-run run_phase(\"analysis\")."
            )
        }

        typealias Range = (start: Double, end: Double)
        func measuredRanges(
            _ value: Any?,
            requireFullCoverage: Bool,
            requireContiguous: Bool
        ) -> [Range]? {
            guard let rows = value as? [[String: Any]], !rows.isEmpty else { return nil }
            let ranges = rows.compactMap { row -> Range? in
                guard let start = number(row["start"]),
                      let end = number(row["end"]),
                      start >= 0,
                      end > start,
                      start < duration + 0.05,
                      end <= duration + 0.05 else { return nil }
                return (start, end)
            }
            guard ranges.count == rows.count else { return nil }
            for pair in zip(ranges, ranges.dropFirst()) {
                guard pair.1.start > pair.0.start,
                      pair.1.start >= pair.0.end - 0.001 else { return nil }
                if requireContiguous,
                   abs(pair.0.end - pair.1.start) > 0.001 {
                    return nil
                }
            }
            if requireFullCoverage {
                guard (ranges.first?.start ?? .infinity) <= 0.05,
                      (ranges.last?.end ?? -.infinity) >= duration - 0.05 else {
                    return nil
                }
            }
            return ranges
        }
        func nested(_ children: [Range], inside parents: [Range]) -> Bool {
            children.allSatisfy { child in
                parents.contains { parent in
                    child.start >= parent.start - 0.001
                        && child.end <= parent.end + 0.001
                }
            }
        }
        func everyParentHasChild(_ parents: [Range], children: [Range]) -> Bool {
            parents.allSatisfy { parent in
                children.contains { child in
                    child.start >= parent.start - 0.001
                        && child.end <= parent.end + 0.001
                }
            }
        }
        guard let hierarchySections = measuredRanges(
                hierarchy["sections"],
                requireFullCoverage: true,
                requireContiguous: true
              ),
              let hierarchySegments = measuredRanges(
                hierarchy["segments"],
                requireFullCoverage: false,
                requireContiguous: false
              ),
              let hierarchyPhrases = measuredRanges(
                hierarchy["phrases"],
                requireFullCoverage: false,
                requireContiguous: false
              ),
              nested(hierarchySegments, inside: hierarchySections),
              nested(hierarchyPhrases, inside: hierarchySegments),
              everyParentHasChild(hierarchySections, children: hierarchySegments),
              everyParentHasChild(hierarchySegments, children: hierarchyPhrases),
              hierarchySections.count == sections.count else {
            throw GateBlocked(
                "Can't approve \"analysis\": the persisted system hierarchy is incomplete or not nested."
            )
        }

        var sectionStarts: [Double] = []
        for (index, pair) in zip(sections, hierarchySections).enumerated() {
            guard integer(pair.0["index"]) == index,
                  let start = number(pair.0["start"]),
                  let end = number(pair.0["end"]),
                  pair.0["source"] as? String == "measured_system_hierarchy",
                  abs(start - pair.1.start) <= 0.001,
                  abs(end - pair.1.end) <= 0.001 else {
                throw GateBlocked(
                    "Can't approve \"analysis\": canonical sections no longer match the system hierarchy."
                )
            }
            sectionStarts.append((start * 1000).rounded() / 1000)
            if index > 0 {
                guard downbeatValues.contains(where: {
                    abs($0 - start) <= Consolidator.downbeatSnapS
                }) else {
                    throw GateBlocked(
                        "Can't approve \"analysis\": system section boundary \(start)s is not on its measured bar grid."
                    )
                }
            }
        }

        var evidenceTimes: Set<Double> = []
        for record in boundaryRecords {
            guard let rawTime = number(record["time"]),
                  record["kind"] as? String == "system_hierarchy",
                  Set(record["detector_sources"] as? [String] ?? []) == [Consolidator.systemSource] else {
                throw GateBlocked(
                    "Can't approve \"analysis\": a system boundary evidence record is invalid."
                )
            }
            evidenceTimes.insert((rawTime * 1000).rounded() / 1000)
        }
        guard evidenceTimes.count == boundaryRecords.count,
              evidenceTimes == Set(sectionStarts) else {
            throw GateBlocked(
                "Can't approve \"analysis\": canonical boundaries no longer match their system evidence."
            )
        }
        guard systemDiagnostics.count == 1,
              systemDiagnostics[0]["status"] as? String == "succeeded" else {
            throw GateBlocked(
                "Can't approve \"analysis\": Music Understanding did not complete both the canonical "
                    + "rhythm grid and verified structure hierarchy. Re-run run_phase(\"analysis\")."
            )
        }

        guard let markerCount = integer(resolution["alignment_marker_count"]),
              let resolvedMarkerCount = integer(resolution["resolved_alignment_marker_count"]),
              markerCount >= 0,
              resolvedMarkerCount >= 0,
              resolvedMarkerCount <= markerCount else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric alignment evidence counts are missing."
            )
        }
        _ = try verifiedAlignmentTimingEvidence(
            resolution,
            object: obj,
            dataRoot: dataRoot,
            markerCount: markerCount
        )
        let markerLines = persistedAlignmentMarkers(obj)
        let reliableAlignment = markerCount > 0
            && markerLines.count == markerCount
            && markerLines.allSatisfy { $0.reliable }
        let barSpans = zip(downbeatValues, downbeatValues.dropFirst())
            .map { $0.1 - $0.0 }
            .filter { $0 > 0.01 }
            .sorted()
        let medianBar = barSpans.isEmpty ? Consolidator.toleranceS : barSpans[barSpans.count / 2]
        let markerTolerance = max(Consolidator.toleranceS, medianBar)
        var expectedLyricEvidence: [Double: String] = [:]
        if reliableAlignment {
            for marker in markerLines {
                guard let closest = sectionStarts.min(by: {
                    abs($0 - marker.start) < abs($1 - marker.start)
                }),
                abs(closest - marker.start) <= markerTolerance,
                expectedLyricEvidence[closest] == nil else { continue }
                expectedLyricEvidence[closest] = marker.marker
            }
        }
        var recordedLyricEvidence: [Double: String] = [:]
        for record in boundaryRecords where record["lyric_marker"] != nil {
            guard let time = number(record["time"]),
                  let marker = record["lyric_marker"] as? String,
                  !marker.isEmpty else {
                throw GateBlocked(
                    "Can't approve \"analysis\": a lyric marker evidence record is invalid."
                )
            }
            recordedLyricEvidence[(time * 1000).rounded() / 1000] = marker
        }
        guard expectedLyricEvidence.count == resolvedMarkerCount,
              recordedLyricEvidence == expectedLyricEvidence else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric evidence no longer matches the persisted alignment. "
                    + "Re-run run_phase(\"analysis\")."
            )
        }
        if requiresInterpretation {
            try requireLyricMarkerLabels(
                sections: sections,
                markers: recordedLyricEvidence.map { ($0.key, $0.value) }
            )
            try requireAnalysisInterpretation(
                object: obj,
                duration: duration,
                dataRoot: dataRoot
            )
        }
    }

    private static func requireUnresolvedMeasurement(object: [String: Any], dataRoot: URL) throws {
        let bytes = try JSONSerialization.data(withJSONObject: object)
        let analysis = try JSONDecoder().decode(Analysis.self, from: bytes)
        guard let resolutionObject = object["structure_resolution"] as? [String: Any] else {
            throw GateBlocked("The unresolved measurement has no structural evidence.")
        }
        let recorded = try JSONDecoder().decode(Consolidator.StructureResolution.self,
            from: JSONSerialization.data(withJSONObject: resolutionObject))
        let candidates = analysis.structureCandidates.filter { $0.source != .alignment }
        let rebuilt = Consolidator.consolidateDetailed(candidateSeries: candidates.map {
            .init(source: $0.source.rawValue, sections: $0.sections)
        }, alignment: analysis.alignment, alignmentReport: nil,
            downbeats: analysis.downbeats, durationS: analysis.durationS)
        let stages = object["pipeline_stages"] as? [String] ?? []
        let diagnostics = object["stage_diagnostics"] as? [[String: Any]] ?? []
        guard recorded.version == Consolidator.resolutionVersion,
              recorded.status == .needsReview, recorded.method == "unresolved", recorded.hierarchy == nil,
              rebuilt.resolution.status == .needsReview,
              recorded.minimumSectionBars == rebuilt.resolution.minimumSectionBars,
              recorded.detectorSources == rebuilt.resolution.detectorSources,
              recorded.candidateBoundaryCount == rebuilt.resolution.candidateBoundaryCount,
              recorded.consensusBoundaryCount == rebuilt.resolution.consensusBoundaryCount,
              recorded.acceptedBoundaryCount == 0, recorded.boundaryEvidence.isEmpty,
              recorded.alignmentMarkerCount >= 0, recorded.resolvedAlignmentMarkerCount >= 0,
              recorded.resolvedAlignmentMarkerCount <= recorded.alignmentMarkerCount,
              recorded.discardedBoundaryCount == rebuilt.resolution.discardedBoundaryCount,
              !recorded.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              analysis.sections.count == rebuilt.sections.count,
              zip(analysis.sections, rebuilt.sections).allSatisfy({ pair in
                  pair.0.index == pair.1.index && pair.0.start == pair.1.start && pair.0.end == pair.1.end
                      && pair.0.cluster == pair.1.cluster && pair.0.source == pair.1.source && pair.0.confidence == pair.1.confidence
              }),
              Set(["load_audio", "rhythm", "features"]).isSubset(of: Set(stages)),
              !stages.contains("structure"), !stages.contains("music_understanding"),
              diagnostics.contains(where: { $0["stage"] as? String == "native_dsp" && $0["status"] as? String == "succeeded" }),
              analysis.sampleRate > 0, analysis.durationS.isFinite,
              analysis.energyCurve.allSatisfy({ $0.t.isFinite && $0.rms.isFinite && (0...analysis.durationS).contains($0.t) && (0...1).contains($0.rms) }),
              analysis.tempoCurve.allSatisfy({ $0.t.isFinite && $0.bpm.isFinite && (0...analysis.durationS).contains($0.t) && $0.bpm > 0 }) else {
            throw GateBlocked("The unresolved analysis does not match its canonical measured candidates, grid and DSP evidence. Re-run analysis.")
        }
        if analysis.downbeatSource == .beatTransformer {
            guard diagnostics.contains(where: { $0["stage"] as? String == "neural_beat_grid" && $0["status"] as? String == "succeeded" }) else {
                throw GateBlocked("The unresolved analysis has no measured beat-grid provenance.")
            }
        }
        _ = try verifiedAlignmentTimingEvidence(resolutionObject, object: object, dataRoot: dataRoot,
            markerCount: recorded.alignmentMarkerCount)
    }

    private static func requireEvidenceStructure(
        object: [String: Any],
        duration: Double,
        downbeats: [Double],
        dataRoot: URL,
        requiresInterpretation: Bool
    ) throws {
        guard let source = object["downbeat_source"] as? String,
              Analysis.DownbeatSource(rawValue: source) != nil else {
            throw GateBlocked(
                "Can't approve \"analysis\": the measured bar grid has no valid provenance."
            )
        }
        let diagnostics = object["stage_diagnostics"] as? [[String: Any]] ?? []
        guard diagnostics.contains(where: {
            $0["stage"] as? String == "native_dsp"
                && $0["status"] as? String == "succeeded"
        }) else {
            throw GateBlocked(
                "Can't approve \"analysis\": the native acoustic measurement record is missing."
            )
        }
        if source == Analysis.DownbeatSource.beatTransformer.rawValue {
            guard diagnostics.contains(where: {
                $0["stage"] as? String == "neural_beat_grid"
                    && $0["status"] as? String == "succeeded"
            }) else {
                throw GateBlocked(
                    "Can't approve \"analysis\": the neural beat-grid provenance is missing."
                )
            }
        }
        let sections = object["sections"] as? [[String: Any]] ?? []
        let structureStages = (object["pipeline_stages"] as? [String] ?? [])
            .filter { $0 == "structure" }
        let systemStages = (object["pipeline_stages"] as? [String] ?? [])
            .filter { $0 == "music_understanding" }
        guard let resolution = object["structure_resolution"] as? [String: Any],
              resolution["version"] as? String == Consolidator.resolutionVersion,
              let status = resolution["status"] as? String,
              ["resolved", "review_required"].contains(status),
              let method = resolution["method"] as? String,
              [
                "per_boundary_evidence",
                "homogeneous_consensus",
                "phrase_filtered_acoustic",
              ].contains(method),
              resolution["hierarchy"] == nil,
              integer(resolution["minimum_section_bars"])
                == Consolidator.minimumConsensusBars,
              let acceptedBoundaryCount = integer(resolution["accepted_boundary_count"]),
              acceptedBoundaryCount == max(0, sections.count - 1),
              let recordedCandidateCount = integer(resolution["candidate_boundary_count"]),
              let recordedConsensusCount = integer(resolution["consensus_boundary_count"]),
              let discardedBoundaryCount = integer(resolution["discarded_boundary_count"]),
              discardedBoundaryCount >= 0,
              let boundaryRecords = resolution["boundary_evidence"] as? [[String: Any]],
              boundaryRecords.count == acceptedBoundaryCount,
              structureStages.count == 1,
              systemStages.isEmpty else {
            throw GateBlocked(
                "Can't approve \"analysis\": the measured section structure is unresolved or its "
                    + "evidence record is invalid. Re-run run_phase(\"analysis\"); labels cannot "
                    + "repair uncertain timing."
            )
        }

        let barIntervals = zip(downbeats, downbeats.dropFirst())
            .map { $0.1 - $0.0 }
            .filter { $0 > 0.01 }
            .sorted()
        guard let medianBar = barIntervals.isEmpty
            ? nil
            : barIntervals[barIntervals.count / 2] else {
            throw GateBlocked(
                "Can't approve \"analysis\": the bar grid cannot establish a bar duration."
            )
        }
        let rebuilt = structuralEvidence(
            object["structure_candidates"] as? [[String: Any]] ?? [],
            downbeats: downbeats,
            duration: duration
        )
        let allowedDetectorSources: Set<String> = [
            StructureCandidate.Source.librosa.rawValue,
            StructureCandidate.Source.essentia.rawValue,
        ]
        let actualConsensusCount = rebuilt.groups.values
            .filter { $0.sources.count >= 2 }
            .count
        guard rebuilt.detectorSources.isSubset(of: allowedDetectorSources),
              rebuilt.candidateCount == recordedCandidateCount,
              rebuilt.detectorSources
                == Set(resolution["detector_sources"] as? [String] ?? []),
              actualConsensusCount == recordedConsensusCount else {
            throw GateBlocked(
                "Can't approve \"analysis\": structure_resolution no longer matches the persisted "
                    + "detector candidates. Re-run run_phase(\"analysis\")."
            )
        }

        guard let markerCount = integer(resolution["alignment_marker_count"]),
              let resolvedMarkerCount = integer(resolution["resolved_alignment_marker_count"]),
              markerCount >= 0,
              resolvedMarkerCount >= 0,
              resolvedMarkerCount <= markerCount else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric alignment evidence counts are missing."
            )
        }
        let timingEvidence = try verifiedAlignmentTimingEvidence(
            resolution,
            object: object,
            dataRoot: dataRoot,
            markerCount: markerCount
        )
        let permitsDirectAlignmentBoundary = timingEvidence == .knownTextAlignment

        var evidenceKinds: [Double: String] = [:]
        var evidenceRecords: [Double: [String: Any]] = [:]
        var consumedCandidateKeys: Set<String> = []
        for record in boundaryRecords {
            guard let rawTime = number(record["time"]),
                  let kind = record["kind"] as? String else {
                throw GateBlocked(
                    "Can't approve \"analysis\": a boundary evidence record is incomplete."
                )
            }
            let time = (rawTime * 1000).rounded() / 1000
            guard [
                "detector_consensus",
                "lyrics_supported_acoustic",
                "lyrics_known_text_alignment",
                "single_detector",
            ].contains(kind), evidenceKinds[time] == nil else {
                throw GateBlocked(
                    "Can't approve \"analysis\": a boundary evidence record no longer matches detector output."
                )
            }
            let sources = Set(record["detector_sources"] as? [String] ?? [])
            let lyricKinds = ["lyrics_supported_acoustic", "lyrics_known_text_alignment"]
            if lyricKinds.contains(kind) {
                guard let marker = record["lyric_marker"] as? String,
                      !marker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw GateBlocked(
                        "Can't approve \"analysis\": lyric-selected boundary evidence has no marker."
                    )
                }
            } else if record["lyric_marker"] != nil {
                throw GateBlocked(
                    "Can't approve \"analysis\": non-lyric boundary evidence carries a lyric marker."
                )
            }
            if kind == "lyrics_known_text_alignment" {
                guard sources == ["whisper_alignment"],
                      permitsDirectAlignmentBoundary else {
                    throw GateBlocked(
                        "Can't approve \"analysis\": a lyric-alignment boundary has invalid provenance."
                    )
                }
            } else {
                guard let group = rebuilt.groups[time],
                      sources == group.sources else {
                    throw GateBlocked(
                        "Can't approve \"analysis\": a boundary evidence record no longer matches detector output."
                    )
                }
                consumedCandidateKeys.formUnion(group.candidateKeys)
            }
            evidenceKinds[time] = kind
            evidenceRecords[time] = record
        }
        guard discardedBoundaryCount == rebuilt.candidateCount - consumedCandidateKeys.count else {
            throw GateBlocked(
                "Can't approve \"analysis\": accepted and discarded detector evidence is inconsistent."
            )
        }

        var internalStarts: [Double] = []
        for (index, section) in sections.enumerated() {
            guard integer(section["index"]) == index,
                  let start = number(section["start"]),
                  let end = number(section["end"]),
                  end > start,
                  let sectionSource = section["source"] as? String else {
                throw GateBlocked(
                    "Can't approve \"analysis\": a canonical section is invalid or unresolved."
                )
            }
            guard start <= 0.01 || downbeats.contains(where: {
                abs($0 - start) <= 0.001
            }) else {
                throw GateBlocked(
                    "Can't approve \"analysis\": section boundary \(start)s is not on the measured bar grid."
                )
            }
            if start <= 0.01 {
                guard sectionSource == "measured_track_extent" else {
                    throw GateBlocked(
                        "Can't approve \"analysis\": the opening section lacks track-extent provenance."
                    )
                }
                continue
            }
            let boundary = (start * 1000).rounded() / 1000
            internalStarts.append(boundary)
            guard let kind = evidenceKinds[boundary],
                  (kind == "detector_consensus" && sectionSource == "measured_consensus")
                    || (kind == "lyrics_supported_acoustic"
                        && sectionSource == "measured_alignment_fusion")
                    || (kind == "lyrics_known_text_alignment"
                        && sectionSource == "measured_known_text_alignment")
                    || (kind == "single_detector"
                        && sectionSource == "measured_phrase_filtered") else {
                throw GateBlocked(
                    "Can't approve \"analysis\": section boundary \(start)s does not match its provenance."
                )
            }
        }

        let markerLines = persistedAlignmentMarkers(object)
        let alignmentIsReliable = markerCount > 0
            && markerLines.count == markerCount
            && markerLines.allSatisfy { $0.reliable }
        let markerTolerance = max(Consolidator.toleranceS, medianBar)
        var reconstructedMarkers: [Double: String] = [:]
        var reconstructedKinds: [Double: String] = [:]
        var reconstructedResolvedCount = 0
        if alignmentIsReliable {
            for marker in markerLines {
                guard let target = downbeats.min(by: {
                    abs($0 - marker.start) < abs($1 - marker.start)
                }) else { continue }
                let roundedTarget = (target * 1000).rounded() / 1000
                if roundedTarget <= markerTolerance {
                    if reconstructedMarkers[0] == nil {
                        reconstructedMarkers[0] = marker.marker
                        reconstructedResolvedCount += 1
                    }
                    continue
                }
                let match = rebuilt.groups.values
                    .filter {
                        $0.time > 0.01
                            && $0.time < duration - 0.01
                            && abs($0.time - roundedTarget) <= markerTolerance
                    }
                    .sorted {
                        let leftDistance = abs($0.time - roundedTarget)
                        let rightDistance = abs($1.time - roundedTarget)
                        if leftDistance != rightDistance { return leftDistance < rightDistance }
                        if $0.sources.count != $1.sources.count {
                            return $0.sources.count > $1.sources.count
                        }
                        return $0.time < $1.time
                    }
                    .first
                guard match != nil || permitsDirectAlignmentBoundary else { continue }
                let boundaryTime = match?.time ?? roundedTarget
                if boundaryTime > 0.01,
                   boundaryTime < duration - 0.01,
                   reconstructedMarkers[boundaryTime] == nil {
                    reconstructedMarkers[boundaryTime] = marker.marker
                    reconstructedKinds[boundaryTime] = match == nil
                        ? "lyrics_known_text_alignment"
                        : "lyrics_supported_acoustic"
                    reconstructedResolvedCount += 1
                }
            }
        }
        let recordedLyricEvidence = evidenceRecords.compactMap {
            time, record -> (Double, String)? in
            guard let kind = record["kind"] as? String,
                  [
                    "lyrics_supported_acoustic",
                    "lyrics_known_text_alignment",
                  ].contains(kind),
                  let marker = record["lyric_marker"] as? String else { return nil }
            return (time, marker)
        }
        guard reconstructedResolvedCount == resolvedMarkerCount,
              recordedLyricEvidence.allSatisfy({
                  reconstructedMarkers[$0.0] == $0.1
              }),
              recordedLyricEvidence.count
                == reconstructedMarkers.keys.filter({ $0 > 0.01 }).count else {
            throw GateBlocked(
                "Can't approve \"analysis\": lyric-selected boundaries no longer match reliable alignment evidence."
            )
        }
        if requiresInterpretation {
            try requireLyricMarkerLabels(
                sections: sections,
                markers: reconstructedMarkers.map { ($0.key, $0.value) }
            )
        }

        let allMarkersResolved = alignmentIsReliable
            && markerCount == resolvedMarkerCount
        let homogeneousConsensus = rebuilt.candidateCount == 0
            && rebuilt.detectorSources.count >= 2
        var expectedKinds: [Double: String] = [:]
        for time in reconstructedMarkers.keys where time > 0.01 {
            expectedKinds[time] = reconstructedKinds[time]
        }
        let roundedDuration = (duration * 1000).rounded() / 1000
        let endpoints: Set<Double> = [0, roundedDuration]
        let minimumSpan = medianBar * Double(Consolidator.minimumConsensusBars)
        let minimumTerminalSpan = medianBar * Double(Consolidator.minimumTerminalBars)
        let consensusByStrength = rebuilt.groups.values
            .filter { $0.sources.count >= 2 }
            .sorted {
                if $0.sources.count != $1.sources.count {
                    return $0.sources.count > $1.sources.count
                }
                return $0.time < $1.time
            }
        if allMarkersResolved {
            let lastMarker = reconstructedMarkers.keys.max() ?? 0
            let terminalTime = Consolidator.preferredTerminalBoundary(
                rebuilt.groups.values
                    .filter { $0.sources.count >= 2 }
                    .map { (time: $0.time, sourceCount: $0.sources.count) },
                after: lastMarker,
                durationS: duration,
                minimumSpan: minimumSpan,
                minimumTerminalSpan: minimumTerminalSpan
            )
            if let terminalTime {
                expectedKinds[terminalTime] = "detector_consensus"
            }
        } else {
            for group in consensusByStrength {
                guard group.time > 0.01, group.time < duration - 0.01 else { continue }
                let occupied = endpoints.union(expectedKinds.keys)
                if occupied.allSatisfy({ abs($0 - group.time) >= minimumSpan }) {
                    expectedKinds[group.time] = "detector_consensus"
                }
            }
        }
        let hasAcceptedConsensus = expectedKinds.values.contains("detector_consensus")
        let expectedStatus: String
        if rebuilt.detectorSources.isEmpty {
            expectedStatus = "needs_review"
        } else if allMarkersResolved || hasAcceptedConsensus || homogeneousConsensus {
            expectedStatus = "resolved"
        } else {
            expectedStatus = "review_required"
            for group in rebuilt.groups.values.sorted(by: {
                if $0.sources.count != $1.sources.count {
                    return $0.sources.count > $1.sources.count
                }
                return $0.time < $1.time
            }) {
                guard group.time > 0.01,
                      group.time < duration - 0.01,
                      expectedKinds[group.time] == nil else { continue }
                let occupied = endpoints.union(expectedKinds.keys)
                if occupied.allSatisfy({ abs($0 - group.time) >= minimumSpan }) {
                    expectedKinds[group.time] = "single_detector"
                }
            }
        }
        let expectedMethod: String
        if expectedStatus == "needs_review" {
            expectedMethod = "unresolved"
        } else if homogeneousConsensus {
            expectedMethod = "homogeneous_consensus"
        } else if expectedStatus == "review_required" {
            expectedMethod = "phrase_filtered_acoustic"
        } else {
            expectedMethod = "per_boundary_evidence"
        }
        guard status == expectedStatus,
              method == expectedMethod,
              evidenceKinds == expectedKinds,
              Set(internalStarts) == Set(expectedKinds.keys) else {
            throw GateBlocked(
                "Can't approve \"analysis\": canonical boundary selection was not independently reproduced."
            )
        }
    }

    private static func requireAnalysisInterpretation(
        object: [String: Any],
        duration: Double,
        dataRoot: URL
    ) throws {
        let sections = object["sections"] as? [[String: Any]] ?? []
        let interpretation = object["interpretation"] as? [String: Any]
        let sectionLabels = interpretation?["section_labels"] as? [[String: Any]] ?? []
        let multiplier = (object["tempo_multiplier"] as? NSNumber)?.doubleValue ?? .nan
        guard [0.5, 1.0, 2.0].contains(where: {
            abs($0 - multiplier) < 0.000_001
        }) else {
            throw GateBlocked(
                "Can't approve \"analysis\" yet: tempo_multiplier must be explicitly set "
                    + "to 0.5, 1, or 2 with write_analysis_interpretation."
            )
        }
        guard !sections.isEmpty, sectionLabels.count == sections.count else {
            throw GateBlocked(
                "Can't approve \"analysis\" yet: the measured sections aren't interpreted. "
                    + "Set the tempo multiplier and call write_analysis_interpretation with "
                    + "one label per measured section."
            )
        }
        let measuredIndexes = Set(sections.compactMap { integer($0["index"]) })
        let labeledIndexes = Set(sectionLabels.compactMap { label -> Int? in
            guard let index = integer(label["index"]),
                  let name = label["label"] as? String,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let confidenceValue = label["confidence"],
                  let confidence = (confidenceValue as? NSNumber)?.doubleValue
                    ?? (confidenceValue as? String).flatMap(Double.init),
                  (0...1).contains(confidence) else { return nil }
            return index
        })
        guard measuredIndexes.count == sections.count,
              labeledIndexes == measuredIndexes else {
            throw GateBlocked(
                "Can't approve \"analysis\": section labels must cover every measured "
                    + "section index exactly once with a non-empty label and confidence."
            )
        }
        let overall = interpretation?["overall_character"] as? String ?? ""
        guard !overall.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GateBlocked(
                "Can't approve \"analysis\": overall_character is missing from the persisted interpretation."
            )
        }
        let timeline = try measuredSections(object: object, phase: "analysis")
        let tolerance = 0.5
        guard let first = timeline.first,
              let last = timeline.last,
              first.start <= tolerance,
              abs(last.end - duration) <= tolerance else {
            throw GateBlocked(
                "Can't approve \"analysis\": interpreted sections don't cover the complete measured song."
            )
        }
        for pair in zip(timeline, timeline.dropFirst()) {
            guard abs(pair.0.end - pair.1.start) <= tolerance else {
                throw GateBlocked(
                    "Can't approve \"analysis\": interpreted sections contain a gap or overlap "
                        + "around \(pair.0.end)s."
                )
            }
        }
    }

    // MARK: - Per-phase acceptance harness
    // Typed writers create the artifacts; these gates independently revalidate their persisted truth.

    /// `brief`: a schema-valid brief.yaml (decode enforces the whole Brief contract, incl. budget and
    /// visual-medium-notes rules) plus a concrete target platform.
    static func requireRealBrief(dataRoot: URL) throws {
        let brief: Brief
        do {
            brief = try YAMLArtifactStore(dataRoot: dataRoot).load(Brief.self, at: PipelineLayout.briefFile)
        } catch {
            throw GateBlocked("Can't approve \"brief\": no valid brief.yaml yet (\(error)). Write the brief "
                + "with its required fields before approving.")
        }
        guard !brief.targetPlatform.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GateBlocked("Can't approve \"brief\": target_platform is empty — set a concrete platform.")
        }
        try requireProjectIdentity(brief.project, phase: "brief", dataRoot: dataRoot)
        let meta = try projectMeta(dataRoot: dataRoot, phase: "brief")
        guard brief.projectMode == meta.mode.rawValue,
              abs(brief.budgetEur - meta.budgetEur) < 0.000_001 else {
            throw GateBlocked(
                "Can't approve \"brief\": its mode or budget is not synchronized "
                    + "with project.yaml."
            )
        }
    }

    /// `shotlist`: a schema-valid, non-empty shotlist whose shots COVER the measured song. For
    /// beat/section modes the shots must reach the song's end and the shotlist's song duration must
    /// match the measured analysis — so a shot list can't be authored against a hallucinated length.
    static func requireRealShotlist(dataRoot: URL) throws {
        guard let shotlist = try? loadShotlist(dataRoot: dataRoot), !shotlist.shots.isEmpty else {
            throw GateBlocked("Can't approve \"shotlist\": no valid, non-empty shot list yet (it must decode "
                + "against the engine schema).")
        }
        try requireProjectIdentity(shotlist.project, phase: "shotlist", dataRoot: dataRoot)
        let executionPlan = try requireExecutionPlan(
            project: shotlist.project,
            phase: "shotlist",
            dataRoot: dataRoot
        )
        try MusicvideoProductionGate.requireCurrent(
            executionPlan: executionPlan,
            shotlist: shotlist,
            dataRoot: dataRoot
        )
        guard executionPlan.shots.map(\.id) == shotlist.shots.map(\.id),
              zip(executionPlan.shots, shotlist.shots).allSatisfy({ pair in
                switch (pair.0.sourceMode, pair.1.sourceMode) {
                case (.generated, .generated), (.imported, .imported),
                     (.aiEnhanced, .aiEnhanced):
                    true
                default:
                    false
                }
              }),
              executionPlan.shots.allSatisfy({ executionShot in
                executionShot.sourceMode == .imported
                    || ShotDeliveryModeResolverV1.resolve(executionShot) != nil
              }) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its canonical execution plan does not define every shot's delivery mode."
            )
        }
        guard let brief = try? YAMLArtifactStore(dataRoot: dataRoot).load(
            Brief.self,
            at: PipelineLayout.briefFile
        ) else {
            throw GateBlocked("Can't approve \"shotlist\": the approved brief is missing or invalid.")
        }
        guard shotlist.mode.rawValue == brief.projectMode,
              abs(shotlist.budgetEur - brief.budgetEur) < 0.000_001 else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its mode or budget doesn't match the brief."
            )
        }
        let importedPlans = shotlist.shots.filter {
            $0.sourceMode == .imported && $0.productionPlan != nil
        }
        guard importedPlans.isEmpty else {
            throw GateBlocked(
                "Can't approve \"shotlist\": imported shots must omit production_plan "
                    + "(e.g. \(importedPlans.prefix(3).map(\.id).joined(separator: ", ")))."
            )
        }
        if Shotlist.requiresProductionPlan(forGenerator: shotlist.generator) {
            let missingPlans = shotlist.shots.filter {
                ProductionDiscipline.requiresProductionPlan($0)
                    && $0.productionPlan == nil
            }
            guard missingPlans.isEmpty else {
                throw GateBlocked(
                    "Can't approve \"shotlist\": canonical agent-written generated and "
                        + "AI-enhanced shots require production_plan (e.g. "
                        + "\(missingPlans.prefix(3).map(\.id).joined(separator: ", ")))."
                )
            }
        }
        let analysis = try analysisObject(dataRoot: dataRoot, phase: "shotlist")
        let measuredBPM = number(analysis["bpm"]) ?? 0
        let measuredMultiplier = number(analysis["tempo_multiplier"]) ?? 0
        guard abs(shotlist.song.bpm - measuredBPM) < 0.000_001,
              abs(shotlist.song.tempoMultiplier - measuredMultiplier) < 0.000_001 else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its BPM or tempo multiplier doesn't match "
                    + "the approved measured analysis."
            )
        }
        var songPaths = [shotlist.song.audioPath, shotlist.song.analysisPath]
        if let lyrics = shotlist.song.lyricsPath { songPaths.append(lyrics) }
        try requireProjectFiles(
            songPaths,
            phase: "shotlist",
            label: "song artifact",
            dataRoot: dataRoot
        )
        let currentSong: URL
        do {
            currentSong = try MusicvideoAnalysisRunner.locateSong(
                dataRoot: dataRoot
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"shotlist\": the current track is missing or ambiguous."
            )
        }
        guard let analysisURL = AudioProjectLayout.expectedAnalysisArtifactURL(
            dataRoot: dataRoot
        ),
        sameProjectPath(
            shotlist.song.audioPath,
            FrameInventory.relativePath(of: currentSong, to: dataRoot),
            dataRoot: dataRoot
        ),
        sameProjectPath(
            shotlist.song.analysisPath,
            FrameInventory.relativePath(of: analysisURL, to: dataRoot),
            dataRoot: dataRoot
        ) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its Song block doesn't point to the "
                    + "current track and measured analysis."
            )
        }
        let lyricsURL = dataRoot.appendingPathComponent("lyrics/lyrics.txt")
        let hasLyrics = FileManager.default.fileExists(atPath: lyricsURL.path)
        guard hasLyrics == (shotlist.song.lyricsPath != nil),
              !hasLyrics || sameProjectPath(
                  shotlist.song.lyricsPath ?? "",
                  "lyrics/lyrics.txt",
                  dataRoot: dataRoot
              ) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its Song block isn't synchronized "
                + "with the current optional lyrics."
            )
        }
        let explicitReferences = shotlist.shots.flatMap(\.referenceImageRefs)
        try requireProjectImages(
            explicitReferences,
            phase: "shotlist",
            label: "explicit image reference",
            dataRoot: dataRoot
        )
        let enhancedSources = shotlist.shots.compactMap {
            $0.sourceMode == .aiEnhanced ? $0.sourcePath : nil
        }
        try requireProjectFiles(
            enhancedSources,
            phase: "shotlist",
            label: "AI-enhanced source video",
            dataRoot: dataRoot
        )
        guard enhancedSources.allSatisfy({
            guard let url = existingProjectFile($0, dataRoot: dataRoot) else {
                return false
            }
            return ProjectMediaExtensions.videos.contains(
                url.pathExtension.lowercased()
            )
        }) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": every AI-enhanced source_path must "
                    + "point to a project-local video file."
            )
        }
        let invalidSourceModes = shotlist.shots.filter { shot in
            switch shot.sourceMode {
            case .generated:
                return shot.sourcePath != nil
            case .imported:
                return shot.keyframeStrategy != .none
                    || shot.chainWithPreviousEnd
            case .aiEnhanced:
                return normalized(shot.sourcePath ?? "").isEmpty
                    || shot.keyframeStrategy != .none
                    || shot.chainWithPreviousEnd
                    || shot.seedanceInputMode != .keyframe
                    || !shot.referenceImageRefs.isEmpty
            }
        }
        guard invalidSourceModes.isEmpty else {
            throw GateBlocked(
                "Can't approve \"shotlist\": generated shots cannot carry a source_path; "
                    + "imported and AI-enhanced shots cannot request generated keyframes or "
                    + "chaining; every AI-enhanced shot needs one project-local source_path "
                    + "and no undeclared provider references (e.g. "
                    + invalidSourceModes.prefix(3).map(\.id)
                        .joined(separator: ", ")
                    + ")."
            )
        }
        let invalidChains = shotlist.shots.filter {
            $0.chainWithPreviousEnd
                && (
                    $0.sourceMode != .generated
                        || $0.keyframeStrategy != .none
                        || $0.seedanceInputMode != .keyframe
                        || !$0.referenceImageRefs.isEmpty
                        || ChainContinuity.chainPredecessor(
                            shotlist,
                            shotId: $0.id
                        ) == nil
                )
        }
        guard invalidChains.isEmpty else {
            throw GateBlocked(
                "Can't approve \"shotlist\": chained shots must use their predecessor "
                    + "as the sole start-frame condition: source_mode=generated, "
                    + "keyframe_strategy=none, seedance_input_mode=keyframe, no "
                    + "reference images, and an earlier rendered predecessor (e.g. "
                    + invalidChains.prefix(3).map(\.id).joined(separator: ", ")
                    + ")."
            )
        }
        guard let storyboard = try? StoryboardStore.load(
            dataRoot: dataRoot,
            version: .current
        ) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": the approved storyboard is missing or invalid."
            )
        }
        let invalidReferenceMode = shotlist.shots.filter {
            $0.seedanceInputMode == .reference
                && (
                    $0.keyframeStrategy != .none
                        || $0.chainWithPreviousEnd
                )
        }
        guard invalidReferenceMode.isEmpty else {
            throw GateBlocked(
                "Can't approve \"shotlist\": reference-mode shot(s) must use "
                    + "keyframe_strategy=none and cannot chain from a previous "
                    + "end frame because that provider mode ignores keyframes (e.g. "
                    + invalidReferenceMode.prefix(3).map(\.id)
                        .joined(separator: ", ")
                    + ")."
            )
        }
        guard let measured = BeatAssembly.loadBeatGrid(dataRoot: dataRoot) else {
            throw GateBlocked("Can't approve \"shotlist\": the measured analysis is missing — approve "
                + "\"analysis\" first so shot timing can be checked against the real song.")
        }
        let tol = 0.5
        guard abs(shotlist.song.durationS - measured.durationS) <= tol else {
            throw GateBlocked("Can't approve \"shotlist\": its song duration (\(shotlist.song.durationS)s) "
                + "doesn't match the measured analysis (\(measured.durationS)s) — it was built against the "
                + "wrong length. Rebuild it from the measured song.")
        }
        let ordered = shotlist.shots.sorted {
            $0.timeStart == $1.timeStart
                ? $0.timeEnd < $1.timeEnd
                : $0.timeStart < $1.timeStart
        }
        guard let first = ordered.first,
              first.timeStart <= tol else {
            throw GateBlocked(
                "Can't approve \"shotlist\": the timeline is uncovered at the beginning."
            )
        }
        var coveredUntil = first.timeEnd
        for shot in ordered.dropFirst() {
            guard shot.timeStart <= coveredUntil + tol else {
                throw GateBlocked(
                    "Can't approve \"shotlist\": the timeline has an uncovered gap "
                        + "between \(coveredUntil)s and \(shot.timeStart)s."
                )
            }
            coveredUntil = max(coveredUntil, shot.timeEnd)
        }
        guard ordered.allSatisfy({
            $0.timeStart <= measured.durationS + tol
                && $0.timeEnd <= measured.durationS + tol
        }) else {
            throw GateBlocked(
                "Can't approve \"shotlist\": a shot extends beyond the measured song."
            )
        }
        guard coveredUntil >= measured.durationS - tol else {
            throw GateBlocked("Can't approve \"shotlist\": shots stop at \(coveredUntil)s but the song runs "
                + "\(measured.durationS)s — the tail is uncovered. Cover the whole track.")
        }
        let storyboardSections = Set(storyboard.sections.map(\.id))
        let shotSections = Set(shotlist.shots.compactMap(\.section))
        let sectionAssignmentsValid = shotlist.shots.allSatisfy { shot in
            guard let sectionID = shot.section else {
                return !["beat", "section"].contains(
                    shotlist.mode.rawValue
                )
            }
            guard let section = storyboard.sections.first(where: {
                $0.id == sectionID
            }) else { return false }
            return shot.timeStart >= section.timeStart - tol
                && shot.timeEnd <= section.timeEnd + tol
        }
        let requiresEverySection = ["beat", "section"].contains(
            shotlist.mode.rawValue
        )
        guard sectionAssignmentsValid,
              !requiresEverySection
                || shotSections == storyboardSections else {
            throw GateBlocked(
                "Can't approve \"shotlist\": its section assignments don't cover "
                    + "the approved storyboard within its measured intervals."
            )
        }
    }

    static func requireCurrentSanity(dataRoot: URL) throws {
        let artifact: SanityArtifact
        do {
            artifact = try SanityArtifactStore.load(dataRoot: dataRoot)
        } catch {
            throw GateBlocked(
                "Can't approve \"sanity\": no persisted sanity report exists. Run run_sanity first."
            )
        }
        try requireProjectIdentity(artifact.project, phase: "sanity", dataRoot: dataRoot)
        let current = SanityArtifactStore.inputFingerprint(dataRoot: dataRoot)
        guard artifact.inputFingerprint == current else {
            throw GateBlocked(
                "Can't approve \"sanity\": its report is stale because an audited artifact changed. "
                    + "Run run_sanity again."
            )
        }
        guard artifact.errors.isEmpty else {
            throw GateBlocked(
                "Can't approve \"sanity\": \(artifact.errors.count) blocking error(s) remain. "
                    + "Fix them and run run_sanity again."
            )
        }
    }

    /// `bible`: a schema-valid bible (decode enforces global-unique ids + the per-entity anchor rule),
    /// at least one character/ensemble/location, and every reference image / sheet it lists must
    /// ACTUALLY exist on disk — the agent can't record art it never generated.
    static func requireRealBible(dataRoot: URL) throws {
        guard let bible = try? loadBible(dataRoot: dataRoot) else {
            throw PhaseArtifactFailure(.document, diagnostic: "Can't approve \"bible\": no valid bible/bible.yaml yet (schema-valid, every "
                + "entity with at least one reference image or sheet).")
        }
        guard !bible.characters.isEmpty || !bible.ensembles.isEmpty || !bible.locations.isEmpty else {
            throw PhaseArtifactFailure(.entities, diagnostic: "Can't approve \"bible\": it defines no characters, ensembles, or locations.")
        }
        do {
            try requireProjectIdentity(bible.project, phase: "bible", dataRoot: dataRoot)
        } catch {
            throw PhaseArtifactFailure(.projectIdentity, diagnostic: error.localizedDescription)
        }
        guard let brief = try? YAMLArtifactStore(dataRoot: dataRoot).load(
            Brief.self,
            at: PipelineLayout.briefFile
        ),
        let design = try? YAMLArtifactStore(dataRoot: dataRoot).load(
            ProductionDesign.self,
            at: "production_design/production_design.yaml"
        ) else {
            throw PhaseArtifactFailure(.priorArtifacts, diagnostic:
                "Can't approve \"bible\": the approved Brief or Production Design is missing."
            )
        }
        if brief.visualMedium != .liveActionRealistic {
            guard normalized(bible.look.style)
                == normalized(design.visualMediumNotes),
                  !normalized(bible.look.style).isEmpty else {
                throw PhaseArtifactFailure(.style, diagnostic:
                    "Can't approve \"bible\": look.style must carry the approved "
                        + "Production Design style verbatim."
                )
            }
        }
        guard sameProjectPathOrBothEmpty(
            bible.look.lightingAnchor,
            design.lightingAnchor,
            dataRoot: dataRoot
        ) else {
            throw PhaseArtifactFailure(.lighting, diagnostic:
                "Can't approve \"bible\": look.lighting_anchor must match the "
                    + "approved Production Design lighting anchor."
            )
        }
        var claimed: [String] = []
        for c in bible.characters { claimed += c.referenceImages + Array(c.sheets.values) }
        for e in bible.ensembles { claimed += e.referenceImages + Array(e.sheets.values) }
        for p in bible.props { claimed += p.referenceImages + Array(p.sheets.values) }
        for l in bible.locations {
            claimed += l.referenceImages + Array(l.sheets.values)
            claimed += l.zones.flatMap(\.bibleAssets)
            if !l.floorplan.isEmpty { claimed.append(l.floorplan) }
            if !l.scene3d.panorama.isEmpty { claimed.append(l.scene3d.panorama) }
        }
        if !bible.look.lightingAnchor.isEmpty { claimed.append(bible.look.lightingAnchor) }
        do {
            try requireProjectImages(claimed, phase: "bible", label: "reference", dataRoot: dataRoot)
        } catch {
            throw PhaseArtifactFailure(.referenceImages, diagnostic: error.localizedDescription)
        }
        do {
            try requireBibleProjectFiles(
                BibleViewProvenanceRequirementsV1.make(bible: bible),
                phase: "bible",
                dataRoot: dataRoot
            )
        } catch {
            throw PhaseArtifactFailure(.imageProvenance, diagnostic: error.localizedDescription)
        }
        do {
            if let variants = try BibleIdentityVariantStoreV1.loadIfPresent(
                dataRoot: dataRoot
            ) {
                try BibleIdentityVariantStoreV1.validate(
                    variants,
                    bible: bible,
                    dataRoot: dataRoot
                )
            }
        } catch {
            throw PhaseArtifactFailure(.identityVariants, diagnostic:
                "Can't approve \"bible\": the identity-variant inheritance contract is invalid (\(error))."
            )
        }

        guard let storyboard = try? StoryboardStore.load(dataRoot: dataRoot, version: .current) else {
            throw PhaseArtifactFailure(.priorArtifacts, diagnostic: "Can't approve \"bible\": the approved storyboard is missing or invalid.")
        }
        let locationByID = Dictionary(uniqueKeysWithValues: bible.locations.map { ($0.id, $0) })
        for (locationID, views) in storyboard.locationViewDemand() {
            guard let location = locationByID[locationID] else {
                throw PhaseArtifactFailure(.locations, diagnostic:
                    "Can't approve \"bible\": storyboard location \"\(locationID)\" is missing."
                )
            }
            let missingViews = views.filter { location.sheets[$0] == nil }
            guard missingViews.isEmpty else {
                throw PhaseArtifactFailure(.locationViews, diagnostic:
                    "Can't approve \"bible\": location \"\(locationID)\" lacks storyboard-required "
                        + "view(s): \(missingViews.sorted().joined(separator: ", "))."
                )
            }
        }
        let characterByID = Dictionary(uniqueKeysWithValues: bible.characters.map { ($0.id, $0) })
        let propByID = Dictionary(uniqueKeysWithValues: bible.props.map { ($0.id, $0) })
        for step in storyboard.allSteps() {
            for (characterID, view) in step.characterViewRequest {
                guard let character = characterByID[characterID],
                      character.sheets[view] != nil else {
                    throw PhaseArtifactFailure(.characterViews, diagnostic:
                        "Can't approve \"bible\": step \(step.id) requires character "
                            + "\"\(characterID)\" view \"\(view)\", but that sheet is missing."
                    )
                }
            }
            for propID in step.propRequest {
                guard let prop = propByID[propID], prop.hasAnchor() else {
                    throw PhaseArtifactFailure(.props, diagnostic:
                        "Can't approve \"bible\": step \(step.id) requires anchored prop "
                            + "\"\(propID)\", but it is missing."
                    )
                }
            }
        }
    }

    /// `treatment`: schema-valid frontmatter (decode enforces version/origin/…), a real one-line
    /// summary, and a non-empty prose body.
    static func requireRealTreatment(dataRoot: URL) throws {
        _ = try StoryCausalityStoreV1.requireCurrent(dataRoot: dataRoot)
        let versions = TreatmentStore.versions(dataRoot: dataRoot)
        guard let latest = versions.last else {
            throw GateBlocked("Can't approve \"treatment\": no valid treatment yet.")
        }
        let treatment: Treatment
        do {
            treatment = try TreatmentStore.load(
                dataRoot: dataRoot,
                version: latest
            )
        }
        catch { throw GateBlocked("Can't approve \"treatment\": no valid treatment yet (\(error)).") }
        try currentVersionMatches(
            current: PipelineLayout.treatmentCurrentFile,
            versioned: PipelineLayout.treatmentVersionFile(latest),
            phase: "treatment",
            dataRoot: dataRoot
        )
        guard treatment.meta.version == latest else {
            throw GateBlocked(
                "Can't approve \"treatment\": its version metadata doesn't match v\(latest).md."
            )
        }
        guard !treatment.meta.summaryOneline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GateBlocked("Can't approve \"treatment\": its one-line summary is empty.")
        }
        guard !treatment.bodyMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw GateBlocked("Can't approve \"treatment\": the treatment body is empty — write it.")
        }
        try requireProjectIdentity(
            treatment.meta.project,
            phase: "treatment",
            dataRoot: dataRoot
        )
        guard let brief = try? YAMLArtifactStore(dataRoot: dataRoot).load(
            Brief.self,
            at: PipelineLayout.briefFile
        ) else {
            throw GateBlocked(
                "Can't approve \"treatment\": the approved brief is missing."
            )
        }
        let style = normalized(brief.visualMediumNotes)
        if !style.isEmpty {
            guard treatment.bodyMarkdown.localizedCaseInsensitiveContains(
                style
            ) else {
                throw GateBlocked(
                    "Can't approve \"treatment\": the body doesn't carry the "
                        + "approved visual_medium_notes verbatim."
                )
            }
        }
    }

    /// `storyboard`: schema-valid, real sections each with steps, matching the complete measured song.
    static func requireRealStoryboard(dataRoot: URL) throws {
        _ = try StoryboardCausalityV1.requireCurrent(dataRoot: dataRoot)
        guard let storyboard = try? StoryboardStore.load(dataRoot: dataRoot, version: .current),
              !storyboard.sections.isEmpty else {
            throw GateBlocked("Can't approve \"storyboard\": no valid, non-empty storyboard yet.")
        }
        guard storyboard.sections.allSatisfy({ !$0.steps.isEmpty }) else {
            throw GateBlocked("Can't approve \"storyboard\": a section has no steps — each needs at least one.")
        }
        guard !normalized(storyboard.meta.summaryOneline).isEmpty else {
            throw GateBlocked(
                "Can't approve \"storyboard\": its one-line summary is empty."
            )
        }
        let latestVersion = StoryboardStore.nextVersion(dataRoot: dataRoot) - 1
        guard latestVersion >= 1,
              storyboard.meta.version == latestVersion else {
            throw GateBlocked(
                "Can't approve \"storyboard\": current.yaml is not the newest version."
            )
        }
        try currentVersionMatches(
            current: PipelineLayout.storyboardCurrentFile,
            versioned: PipelineLayout.storyboardVersionFile(latestVersion),
            phase: "storyboard",
            dataRoot: dataRoot
        )
        try requireProjectIdentity(
            storyboard.meta.project,
            phase: "storyboard",
            dataRoot: dataRoot
        )
        let measured = try measuredSections(dataRoot: dataRoot, phase: "storyboard")
        guard storyboard.sections.count == measured.count else {
            throw GateBlocked(
                "Can't approve \"storyboard\": it has \(storyboard.sections.count) sections, "
                    + "but the approved analysis has \(measured.count)."
            )
        }
        let tolerance = 0.5
        var sectionIDs: Set<String> = []
        for (position, pair) in zip(storyboard.sections, measured).enumerated() {
            let section = pair.0
            let source = pair.1
            guard sectionIDs.insert(section.id).inserted else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": duplicate section id \"\(section.id)\"."
                )
            }
            guard section.timeEnd > section.timeStart,
                  abs(section.timeStart - source.start) <= tolerance,
                  abs(section.timeEnd - source.end) <= tolerance else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": section \(position + 1) doesn't match "
                        + "the measured interval \(source.start)–\(source.end)s."
                )
            }
            guard section.label.trimmingCharacters(in: .whitespacesAndNewlines)
                .localizedCaseInsensitiveCompare(
                    source.label.trimmingCharacters(in: .whitespacesAndNewlines)
                ) == .orderedSame else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": section \(section.id) doesn't carry "
                        + "the approved analysis label \"\(source.label)\"."
                )
            }
            guard section.steps.allSatisfy({
                $0.id.hasPrefix(section.id + ".")
            }) else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": every step in \(section.id) must use "
                        + "that section id as its prefix."
                )
            }
            guard (4...12).contains(section.steps.count) else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": section \(section.id) needs "
                        + "4–12 ordered steps, not \(section.steps.count)."
                )
            }
            let expectedStepIDs = (1...section.steps.count).map {
                "\(section.id).\(String(format: "%02d", $0))"
            }
            guard section.steps.map(\.id) == expectedStepIDs else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": section \(section.id) step ids "
                        + "must be gapless and ordered."
                )
            }
            let unanchoredSteps = section.steps.filter(
                ProductionDiscipline.hasUnanchoredCharacterBlocking
            )
            guard unanchoredSteps.isEmpty else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": generated character blocking must "
                        + "name a set_anchor from that step's prop_request or visible_zones and a non-empty "
                        + "relation_to_set (e.g. "
                        + "\(unanchoredSteps.prefix(3).map(\.id).joined(separator: ", ")))."
                )
            }
            guard ["low", "mid", "high", "drop"].contains(section.energy),
                  ["aufbau", "refrain", "kontrast", "aufloesung"]
                    .contains(section.function),
                  section.steps.allSatisfy({
                      !$0.framing.trimmingCharacters(
                          in: .whitespacesAndNewlines
                      ).isEmpty
                          && !$0.settingHint.trimmingCharacters(
                              in: .whitespacesAndNewlines
                          ).isEmpty
                          && !$0.locationViewRequest.trimmingCharacters(
                              in: .whitespacesAndNewlines
                          ).isEmpty
                          && !$0.cameraSetup.isEmpty
                  }) else {
                throw GateBlocked(
                    "Can't approve \"storyboard\": section \(section.id) has "
                        + "missing energy/function or incomplete step composition."
                )
            }
        }
    }

    private struct ProductionOutputNamespace: Decodable {
        let schema: String
        let id: String
    }

    /// The fixed anchor path, or one staged inside this production's output namespace.
    static func isProductionDesignLightingAnchorPath(_ path: String, dataRoot: URL) -> Bool {
        if path == "production_design/lighting_anchor.png" { return true }
        guard let url = try? ProjectLocalFile.resolve("production-output-namespace.v1.json", dataRoot: dataRoot),
              let data = try? Data(contentsOf: url),
              let namespace = try? JSONDecoder().decode(ProductionOutputNamespace.self, from: data),
              namespace.schema == "production-output-namespace/v1",
              UUID(uuidString: namespace.id)?.uuidString.lowercased() == namespace.id else {
            return false
        }
        let prefix = "production_design/lighting/" + namespace.id + "/"
        guard path.hasPrefix(prefix) else { return false }
        let leaf = path.dropFirst(prefix.count)
        return !leaf.isEmpty && !leaf.contains("\\")
            && leaf.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    /// `production_design`: schema-valid, names the same visual medium as the brief, and every claimed
    /// reference exists. Content judgement still belongs to the user; structural truth belongs here.
    static func requireRealProductionDesign(dataRoot: URL) throws {
        let design: ProductionDesign
        do {
            design = try YAMLArtifactStore(dataRoot: dataRoot).load(
                ProductionDesign.self,
                at: "production_design/production_design.yaml"
            )
        } catch {
            throw GateBlocked("Can't approve \"production_design\": no valid production_design.yaml yet.")
        }
        try requireProjectIdentity(
            design.project,
            phase: "production_design",
            dataRoot: dataRoot
        )
        let brief: Brief
        do {
            brief = try YAMLArtifactStore(dataRoot: dataRoot).load(
                Brief.self,
                at: PipelineLayout.briefFile
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"production_design\": the approved brief is missing or invalid."
            )
        }
        guard design.visualMedium == brief.visualMedium else {
            throw GateBlocked("Can't approve \"production_design\": visual_medium (\(design.visualMedium.rawValue)) "
                + "doesn't match the brief (\(brief.visualMedium.rawValue)).")
        }
        guard normalized(design.visualMediumNotes)
            == normalized(brief.visualMediumNotes) else {
            throw GateBlocked(
                "Can't approve \"production_design\": visual_medium_notes must "
                    + "match the synchronized Brief exactly."
            )
        }
        if !design.colorScript.isEmpty {
            let expected = Set(
                try measuredSections(
                    dataRoot: dataRoot,
                    phase: "production_design"
                ).map(\.label)
            )
            guard Set(design.colorScript.keys) == expected,
                  design.colorScript.values.allSatisfy({
                      !normalized($0).isEmpty
                  }) else {
                throw GateBlocked(
                    "Can't approve \"production_design\": a non-empty color script "
                        + "must cover every approved analysis section exactly once."
                )
            }
        }
        let paths = design.refs.map(\.path)
            + (design.lightingAnchor.isEmpty ? [] : [design.lightingAnchor])
        let refPaths = design.refs.map(\.path)
        guard Set(refPaths).count == refPaths.count,
              refPaths.allSatisfy({
                  $0.hasPrefix("production_design/refs/")
              }),
              design.lightingAnchor.isEmpty
                || isProductionDesignLightingAnchorPath(
                    design.lightingAnchor,
                    dataRoot: dataRoot
                ) else {
            throw GateBlocked(
                "Can't approve \"production_design\": refs and lighting anchor "
                    + "must use their canonical Production Design paths without duplicates."
            )
        }
        try requireProjectImages(
            paths,
            phase: "production_design",
            label: "reference",
            dataRoot: dataRoot
        )
    }

    /// `frames`: every required role exists, came through the compiled prompt path, and has a
    /// schema-valid vision audit bound to the exact current file hash.
    static func requireRealFrames(dataRoot: URL) throws {
        guard let shotlist = try? loadShotlist(dataRoot: dataRoot) else {
            throw GateBlocked("Can't approve \"frames\": no shotlist to render keyframes for.")
        }
        let manifest: FramesManifest
        do {
            manifest = try loadFramesManifest(dataRoot: dataRoot)
        } catch {
            throw GateBlocked(
                "Can't approve \"frames\": frames/manifest.json is missing or invalid (\(error))."
            )
        }
        try requireProjectIdentity(manifest.project, phase: "frames", dataRoot: dataRoot)
        guard manifest.schema == framesSchemaVersion else {
            throw GateBlocked(
                "Can't approve \"frames\": unsupported manifest schema \"\(manifest.schema)\"."
            )
        }
        let shotIDs = manifest.shots.map(\.shotId)
        guard Set(shotIDs).count == shotIDs.count else {
            throw GateBlocked("Can't approve \"frames\": the manifest contains duplicate shot entries.")
        }
        let expectedShotIDs = Set(shotlist.shots.compactMap {
            $0.sourceMode == .generated && $0.keyframeStrategy != .none ? $0.id : nil
        })
        guard Set(shotIDs) == expectedShotIDs else {
            throw GateBlocked(
                "Can't approve \"frames\": the manifest doesn't match the current shot list."
            )
        }
        for shot in shotlist.shots where shot.sourceMode == .generated {
            let roles: [String]
            switch shot.keyframeStrategy {
            case .none: continue
            case .start: roles = ["start"]
            case .startEnd: roles = ["start", "end"]
            }
            guard let recorded = manifest.shot(shot.id),
                  recorded.keyframeStrategy == shot.keyframeStrategy.rawValue else {
                throw GateBlocked(
                    "Can't approve \"frames\": \(shot.id) has no manifest entry matching "
                        + "keyframe strategy \(shot.keyframeStrategy.rawValue)."
                )
            }
            let recordedRoles = recorded.frames.map(\.role)
            guard Set(recordedRoles).count == recordedRoles.count,
                  Set(recordedRoles) == Set(roles) else {
                throw GateBlocked(
                    "Can't approve \"frames\": \(shot.id)'s frame roles don't match "
                        + "keyframe strategy \(shot.keyframeStrategy.rawValue)."
                )
            }
            for role in roles {
                guard let frame = recorded.frames.first(where: { $0.role == role }) else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) is missing."
                    )
                }
                guard !frame.providerPrompt
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) has no compiled provider prompt."
                    )
                }
                guard promptContains(
                    frame.providerPrompt,
                    requirements: shot.stillProductionPromptRequirements
                ) else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role)'s provider prompt "
                            + "doesn't contain its current production-plan directives."
                    )
                }
                guard ProductionPromptPolicy.stillPromptViolations(
                    frame.providerPrompt
                ).isEmpty else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role)'s provider prompt "
                            + "contains camera motion."
                    )
                }
                guard !frame.runwayModel
                    .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) has no "
                        + "recorded generation model."
                    )
                }
                do {
                    try FrameReferenceUsageStoreV1.requireCurrent(
                        shotID: shot.id,
                        role: role,
                        framePath: frame.path,
                        modelID: frame.runwayModel,
                        provider: MusicvideoReferencePlanProvider(),
                        dataRoot: dataRoot
                    )
                } catch let blocked as GateBlocked {
                    throw blocked
                } catch {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role)'s semantic reference proof is missing or stale (\(error))."
                    )
                }
                guard let frameURL = existingProjectFile(frame.path, dataRoot: dataRoot) else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) isn't a real project image."
                    )
                }
                guard ProjectMediaExtensions.images.contains(
                    frameURL.pathExtension.lowercased()
                ) else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) isn't an image file."
                    )
                }
                let audit: FrameAudit
                do {
                    guard let loaded = try loadFrameAudit(
                        dataRoot: dataRoot,
                        shotId: shot.id,
                        role: role
                    ) else {
                        throw GateBlocked(
                            "Can't approve \"frames\": \(shot.id)-\(role) has no vision audit."
                        )
                    }
                    audit = loaded
                } catch let blocked as GateBlocked {
                    throw blocked
                } catch {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role) has an invalid vision audit "
                            + "(\(error))."
                    )
                }
                guard audit.shotId == shot.id,
                      audit.role == role,
                      Set(standardAuditCheckKeys).isSubset(of: Set(audit.checks.keys)),
                      let auditedURL = existingProjectFile(audit.renderPath, dataRoot: dataRoot),
                      auditedURL == frameURL,
                      sha256(frameURL) == audit.renderSha256 else {
                    throw GateBlocked(
                        "Can't approve \"frames\": \(shot.id)-\(role)'s audit is incomplete "
                            + "or stale for the current image."
                    )
                }
                if let style = try ProductionStyleStoreV1.load(dataRoot: dataRoot) {
                    try FrameObservationStoreV1.requireStyleAudit(audit, style: style, dataRoot: dataRoot)
                }
                try FrameAuditAcceptanceStoreV1.requireResolved(audit: audit, dataRoot: dataRoot)
            }
        }
    }

    /// `render`: terminal gate — every generated shot is bound to its exact executable delivery.
    static func requireRealRender(dataRoot: URL) throws {
        let knowledgeRevision = try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot)
        guard let shotlist = try? loadShotlist(dataRoot: dataRoot) else {
            throw GateBlocked("Can't approve \"render\": no shotlist to render against.")
        }
        let executionPlan = try requireExecutionPlan(
            project: shotlist.project,
            phase: "render",
            dataRoot: dataRoot
        )
        let creativeContext: ProjectCreativeContextV1
        do {
            let contextData = try Data(contentsOf: ProjectLocalFile.resolve(
                PipelineLayout.creativeContextFile,
                dataRoot: dataRoot
            ))
            creativeContext = try ExecutionPlanCanonicalCodec.decodeContext(
                contextData
            )
            try ExecutionPlanValidator.validate(
                executionPlan,
                against: creativeContext
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"render\": the canonical creative context is missing, stale, or invalid."
            )
        }
        guard executionPlan.shots.map(\.id) == shotlist.shots.map(\.id) else {
            throw GateBlocked(
                "Can't approve \"render\": the execution plan does not match the current Shot List."
            )
        }
        let deliveryModes = Dictionary(uniqueKeysWithValues: try executionPlan.shots.compactMap {
            executionShot -> (String, ShotDeliveryModeV1)? in
            guard executionShot.sourceMode != .imported else { return nil }
            guard let mode = ShotDeliveryModeResolverV1.resolve(executionShot) else {
                throw GateBlocked(
                    "Can't approve \"render\": shot \(executionShot.id) has no executable delivery mode."
                )
            }
            return (executionShot.id, mode)
        })
        let stillShotIDs = Set(deliveryModes.compactMap {
            $0.value == .timelineAnimatedStill ? $0.key : nil
        })
        let required = shotlist.shots.filter { $0.sourceMode != .imported }.map(\.id)
        let requiredSet = Set(required)
        let manifest: RenderManifest
        do {
            manifest = try loadRenderManifest(dataRoot: dataRoot, phase: "final")
        } catch {
            throw GateBlocked(
                "Can't approve \"render\": the final render manifest is invalid (\(error))."
            )
        }
        try requireProjectIdentity(manifest.project, phase: "render", dataRoot: dataRoot)
        guard manifest.schema_ == renderManifestSchemaVersion,
              manifest.phase == "final" else {
            throw GateBlocked("Can't approve \"render\": the final render manifest has the wrong identity.")
        }
        let proof: RenderProofManifest
        do {
            proof = try loadRenderProofManifest(
                dataRoot: dataRoot,
                phase: "final"
            )
        } catch {
            throw GateBlocked(
                "Can't approve \"render\": the final render provenance is invalid (\(error))."
            )
        }
        guard proof.schema == renderProofSchemaVersion,
              proof.project == manifest.project,
              proof.phase == "final" else {
            throw GateBlocked(
                "Can't approve \"render\": the final render provenance has the wrong identity."
            )
        }
        guard Set(manifest.entries.keys) == requiredSet,
              Set(proof.entries.keys) == requiredSet else {
            throw GateBlocked(
                "Can't approve \"render\": the final manifest or provenance "
                    + "doesn't match the current provider-rendered shot set."
            )
        }
        let frames = try? loadFramesManifest(dataRoot: dataRoot)
        var missing: [String] = []
        for shotID in required {
            let e = manifest.entries[shotID]
            let p = proof.entries[shotID]
            guard let entry = e,
                  entry.status == .rendered,
                  entry.shotId == shotID,
                  entry.phase == "final",
                  entry.costEur.isFinite,
                  entry.costEur >= 0,
                  let output = e?.output,
                  !output.isEmpty,
                  p?.shotId == shotID,
                  p?.output == output,
                  let proofEntry = p,
                  let shot = shotlist.shots.first(where: {
                      $0.id == proofEntry.shotId
                  }),
                  let providerPrompt = p?.providerPrompt,
                  !providerPrompt.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  let generationModel = p?.generationModel,
                  !generationModel.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  let outputSha256 = p?.outputSha256 else {
                missing.append(shotID)
                continue
            }
            guard let url = existingProjectFile(output, dataRoot: dataRoot) else {
                missing.append(shotID)
                continue
            }
            switch deliveryModes[shotID] {
            case .providerVideo:
                guard promptContains(
                    providerPrompt,
                    requirements: shot.requiredVideoPromptDirectives(
                        revision: knowledgeRevision,
                        cameraDuty: VideoPromptCameraDutyV1.requiresCameraLine(modelID: generationModel)
                    )
                ),
                      ProductionPromptPolicy.videoPromptViolations(
                        providerPrompt,
                        expectedMovement: shot.productionPlan?.cameraMovement,
                        expectedMovementDetail: shot.productionPlan?.cameraMovementDetail,
                        revision: knowledgeRevision,
                        projectsCamera: VideoPromptCameraDutyV1.requiresCameraLine(modelID: generationModel) ? true : nil
                      ).isEmpty,
                      renderConditioningMatches(
                        shot: shot,
                        proof: proofEntry,
                        shotlist: shotlist,
                        manifest: manifest,
                        frames: frames,
                        dataRoot: dataRoot
                      ),
                      ProjectMediaExtensions.videos.contains(
                        url.pathExtension.lowercased()
                      ),
                      sha256(url) == outputSha256 else {
                    missing.append(shotID)
                    continue
                }
            case .timelineAnimatedStill:
                guard let frames else {
                    missing.append(shotID)
                    continue
                }
                do {
                    try requireCurrentStillDelivery(
                        shot: shot,
                        entry: entry,
                        proof: proofEntry,
                        frames: frames,
                        dataRoot: dataRoot
                    )
                } catch {
                    missing.append(shotID)
                    continue
                }
            case nil:
                missing.append(shotID)
                continue
            }
        }
        guard missing.isEmpty else {
            throw GateBlocked(
                "Can't approve \"render\": \(missing.count) shot(s) lack a current "
                    + "current executable final delivery with compiled-prompt provenance "
                    + "(e.g. \(missing.prefix(3).joined(separator: ", ")))."
            )
        }
        let assemblyURL = dataRoot.appendingPathComponent("assembly.json")
        let assembly: TimelineAssemblyProofV1
        do {
            assembly = try JSONDecoder().decode(
                TimelineAssemblyProofV1.self,
                from: Data(contentsOf: assemblyURL)
            )
            try TimelineAssemblyProofValidatorV1.validate(assembly)
        } catch {
            throw GateBlocked(
                "Can't approve \"render\": assemble the current final outputs on the timeline first."
            )
        }
        let allShotSet = Set(shotlist.shots.map(\.id))
        guard assembly.project == shotlist.project,
              assembly.phase == "final",
              Set(assembly.placements.map(\.shotID)) == allShotSet else {
            throw GateBlocked(
                "Can't approve \"render\": the timeline assembly does not cover every current Shot List source."
            )
        }
        let executionShotsByID = Dictionary(uniqueKeysWithValues:
            executionPlan.shots.map { ($0.id, $0) }
        )
        let shotsByID = Dictionary(uniqueKeysWithValues:
            shotlist.shots.map { ($0.id, $0) }
        )
        let mediaByID = Dictionary(uniqueKeysWithValues:
            creativeContext.media.map { ($0.id, $0) }
        )
        for placement in assembly.placements {
            if let executionShot = executionShotsByID[placement.shotID],
               executionShot.sourceMode == .imported {
                guard let sourceAssetID = executionShot.sourceAssetID,
                      let source = mediaByID[sourceAssetID],
                      source.role == "core.project-media",
                      shotsByID[placement.shotID]?.sourcePath == source.path,
                      placement.sourcePath == source.path,
                      placement.sourceSHA256 == source.sha256,
                      placement.sourceKind == .video,
                      placement.motion == nil,
                      (try? ProjectLocalFile.requireHash(
                        source.sha256,
                        at: source.path,
                        dataRoot: dataRoot
                      )) != nil else {
                    throw GateBlocked(
                        "Can't approve \"render\": the timeline assembly uses a stale imported source for \(placement.shotID)."
                    )
                }
                continue
            }
            guard let entry = manifest.entries[placement.shotID],
                  let output = entry.output,
                  let outputSHA256 = proof.entries[placement.shotID]?.outputSha256,
                  placement.sourcePath == output,
                  placement.sourceSHA256 == outputSHA256,
                  (try? ProjectLocalFile.requireHash(
                    outputSHA256,
                    at: output,
                    dataRoot: dataRoot
                  )) != nil else {
                throw GateBlocked(
                    "Can't approve \"render\": the timeline assembly uses stale media for \(placement.shotID)."
                )
            }
            let isStill = stillShotIDs.contains(placement.shotID)
            guard isStill == (placement.sourceKind == .stillImage),
                  !isStill || placement.motion?.kind == .kenBurnsZoom else {
                throw GateBlocked(
                    "Can't approve \"render\": still shot \(placement.shotID) has no proved timeline motion."
                )
            }
        }
        try MusicvideoAssemblyGate.requireCurrent(
            assembly: assembly,
            dataRoot: dataRoot
        )
    }

}
