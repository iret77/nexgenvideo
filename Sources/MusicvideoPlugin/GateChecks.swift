import Foundation
import NexGenEngine

private extension Error {
    /// The error's own sentence; a plain Swift error keeps its case and values, which name the wrong field.
    var agentMessage: String { (self as? any LocalizedError)?.errorDescription ?? "\(self)" }
}

/// Deterministic hard-gate preconditions for the musicvideo pack. These run (non-LLM) before a gate
/// can be approved, so the agent can never advance a phase whose real artifact is missing — the port
/// of the predecessor's analysis→render `require()` chain.
enum MusicvideoGateChecks {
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
                "Can't approve \"\(phase)\": project.yaml is missing or invalid (\(error.agentMessage))."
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
            throw GateBlocked("Can't approve \"brief\": no valid brief.yaml yet (\(error.agentMessage)). Write the brief "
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
        // The lookup also accepts the project folder, where no staged image ever lands.
        if !design.lightingAnchor.isEmpty,
           (try? ProjectLocalFile.resolve(design.lightingAnchor, dataRoot: dataRoot))?.path
            != dataRoot.appendingPathComponent(design.lightingAnchor).standardizedFileURL.path {
            throw GateBlocked(
                "Can't approve \"production_design\": the lighting anchor \(design.lightingAnchor) is not a regular "
                    + "file in this production's output folder. Stage it again and bind the staged path."
            )
        }
        try requireProjectImages(
            paths,
            phase: "production_design",
            label: "reference",
            dataRoot: dataRoot
        )
    }
}
