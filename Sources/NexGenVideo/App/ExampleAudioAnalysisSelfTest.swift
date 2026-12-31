import AppKit
import CryptoKit
import Foundation
import NexGenEngine

/// CI-only real app and external-pack analysis against a private content-addressed fixture.
@MainActor
enum ExampleAudioAnalysisSelfTest {
    private static let manifestSchema = "nexgenvideo.example-fixtures/v2"
    private static let reportSchema = "nexgenvideo.example-analysis-report/v6"

    private struct Configuration {
        let packURL: URL
        let fixtureRoot: URL
        let manifestURL: URL
        let fixtureReference: String
        let datasetID: String
        let reportDirectory: URL
        let commit: String
        let runID: String
        let runAttempt: String

        static func reportDirectory(environment: [String: String]) -> URL? {
            guard let value = environment["NGV_EXAMPLE_REPORT_DIR"], !value.isEmpty else {
                return nil
            }
            return URL(fileURLWithPath: value, isDirectory: true)
        }

        init?(environment: [String: String]) throws {
            guard let pack = environment["NGV_EXAMPLE_ANALYSIS_PACK"], !pack.isEmpty else {
                return nil
            }
            func required(_ key: String) throws -> String {
                guard let value = environment[key], !value.isEmpty else {
                    throw Failure("missing required environment value: \(key)")
                }
                return value
            }
            let reference = try required("NGV_EXAMPLE_REGISTRY_REFERENCE")
            guard Self.isImmutableRegistryReference(reference) else {
                throw Failure("NGV_EXAMPLE_REGISTRY_REFERENCE must contain an exact sha256 digest")
            }
            packURL = URL(fileURLWithPath: pack)
            fixtureRoot = URL(fileURLWithPath: try required("NGV_EXAMPLE_FIXTURE_ROOT"), isDirectory: true)
            manifestURL = URL(fileURLWithPath: try required("NGV_EXAMPLE_FIXTURE_MANIFEST"))
            fixtureReference = reference
            datasetID = try required("NGV_EXAMPLE_DATASET")
            reportDirectory = URL(
                fileURLWithPath: try required("NGV_EXAMPLE_REPORT_DIR"),
                isDirectory: true
            )
            commit = try required("NGV_GIT_COMMIT")
            runID = environment["GITHUB_RUN_ID"] ?? "local"
            runAttempt = environment["GITHUB_RUN_ATTEMPT"] ?? "1"
        }

        private static func isImmutableRegistryReference(_ reference: String) -> Bool {
            let parts = reference.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  parts[0].hasPrefix("ghcr.io/"),
                  parts[1].hasPrefix("sha256:") else { return false }
            let digest = parts[1].dropFirst("sha256:".count)
            return digest.count == 64 && digest.allSatisfy { "0123456789abcdef".contains($0) }
        }
    }

    private struct FixtureManifest: Decodable {
        let schema: String
        let treeSHA256: String
        let datasets: [FixtureDataset]

        enum CodingKeys: String, CodingKey {
            case schema, datasets
            case treeSHA256 = "tree_sha256"
        }
    }

    private struct FixtureDataset: Decodable {
        let id: String
        let files: [FixtureFile]
        let expectations: FixtureExpectations?
    }

    private struct FixtureFile: Codable {
        let kind: String
        let path: String
        let sha256: String
        let size: Int
    }

    private struct FixtureExpectations: Codable {
        let audio: AudioExpectation
    }

    private struct AudioExpectation: Codable {
        let path: String
        let durationS: Double
        let durationToleranceS: Double
        let bpm: Double
        let bpmTolerance: Double
        let expectBoundaryReduction: Bool
        let sectionBoundariesS: [Double]
        let sectionLabels: [String?]
        let sectionBoundaryToleranceS: Double

        enum CodingKeys: String, CodingKey {
            case path, bpm
            case durationS = "duration_s"
            case durationToleranceS = "duration_tolerance_s"
            case bpmTolerance = "bpm_tolerance"
            case expectBoundaryReduction = "expect_boundary_reduction"
            case sectionBoundariesS = "section_boundaries_s"
            case sectionLabels = "section_labels"
            case sectionBoundaryToleranceS = "section_boundary_tolerance_s"
        }
    }

    private struct AnalysisSummary: Encodable {
        let artifact: String
        let sha256: String
        let durationS: Double
        let bpm: Double
        let beatCount: Int
        let downbeatCount: Int
        let sectionCount: Int
        let structureStatus: String
        let structureMethod: String
        let segmentCount: Int
        let phraseCount: Int
        let candidateBoundaryCount: Int
        let acceptedBoundaryCount: Int
        let alignmentTimingEvidence: String?
        let alignmentTimingMethod: String?
        let boundaryEvidenceKinds: [String]
        let sectionBoundaryTimesS: [Double]

        enum CodingKeys: String, CodingKey {
            case artifact, sha256, bpm
            case durationS = "duration_s"
            case beatCount = "beat_count"
            case downbeatCount = "downbeat_count"
            case sectionCount = "section_count"
            case structureStatus = "structure_status"
            case structureMethod = "structure_method"
            case segmentCount = "segment_count"
            case phraseCount = "phrase_count"
            case candidateBoundaryCount = "candidate_boundary_count"
            case acceptedBoundaryCount = "accepted_boundary_count"
            case alignmentTimingEvidence = "alignment_timing_evidence"
            case alignmentTimingMethod = "alignment_timing_method"
            case boundaryEvidenceKinds = "boundary_evidence_kinds"
            case sectionBoundaryTimesS = "section_boundary_times_s"
        }
    }

    private struct Verification: Encodable {
        let fixtureIntegrity: String
        let artifactWriteGate: String
        let immutableFixtureReference: String
        let optionalAudioML: OptionalAudioML
        let systemStructure: String

        enum CodingKeys: String, CodingKey {
            case fixtureIntegrity = "fixture_integrity"
            case artifactWriteGate = "artifact_write_gate"
            case immutableFixtureReference = "immutable_fixture_reference"
            case optionalAudioML = "optional_audio_ml"
            case systemStructure = "system_structure"
        }
    }

    private struct OptionalAudioML: Encodable {
        let transcription: String
        let stemSeparation: String
        let beatGrid: String
        let chordRecognition: String

        enum CodingKeys: String, CodingKey {
            case transcription
            case stemSeparation = "stem_separation"
            case beatGrid = "beat_grid"
            case chordRecognition = "chord_recognition"
        }
    }

    private struct Report: Encodable {
        let schema: String
        let fixtureReference: String
        let fixtureTreeSHA256: String?
        let dataset: String
        let sourceFiles: [FixtureFile]?
        let expectations: FixtureExpectations?
        let packVersion: String?
        let packTreeSHA256: String?
        let commit: String
        let runID: String
        let runAttempt: String
        let analysis: AnalysisSummary?
        let verification: Verification
        let acceptance: Acceptance

        enum CodingKeys: String, CodingKey {
            case schema, dataset, expectations, commit, analysis, verification, acceptance
            case fixtureReference = "fixture_reference"
            case fixtureTreeSHA256 = "fixture_tree_sha256"
            case sourceFiles = "source_files"
            case packVersion = "pack_version"
            case packTreeSHA256 = "pack_tree_sha256"
            case runID = "run_id"
            case runAttempt = "run_attempt"
        }
    }

    private struct Acceptance: Encodable {
        let status: String
        let failures: [String]
    }

    private struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    static func runIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["NGV_EXAMPLE_ANALYSIS_PACK"] != nil else { return }
        NativeAcceptanceStallGuard.ownProcess()
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        BundledFonts.register()
        app.mainMenu = MainMenuBuilder.buildMenu()
        Task { @MainActor in
            await runRequested(environment: environment)
        }
        NativeDocumentAcceptanceDelegate.run(app)
    }

    private static func runRequested(environment: [String: String]) async {
        let reportDirectory = Configuration.reportDirectory(environment: environment)
        var configuration: Configuration?
        do {
            guard let requested = try Configuration(
                environment: environment
            ) else { throw Failure("The requested analysis pack path is empty") }
            configuration = requested
            _ = try await run(requested)
            let message = "SELFTEST_EXAMPLE_ANALYSIS_OK report=private\n"
            FileHandle.standardOutput.write(Data(message.utf8))
            exit(0)
        } catch {
            if let configuration {
                try? writeFailureReportIfNeeded(
                    configuration: configuration,
                    error: error
                )
            } else if let reportDirectory {
                try? writeInitializationFailureReport(
                    reportDirectory: reportDirectory,
                    environment: environment,
                    error: error
                )
            }
            let destination = reportDirectory == nil
                ? "configuration_failed_before_report_destination"
                : "inspect_private_report"
            FileHandle.standardError.write(
                Data("SELFTEST_EXAMPLE_ANALYSIS_FAIL \(destination)\n".utf8)
            )
            exit(1)
        }
    }

    private static func run(_ configuration: Configuration) async throws -> AnalysisSummary {
        UserDefaults.standard.set(AppTheme.Typography.standardScale, forKey: AppTheme.Typography.scaleKey)
        let manifest = try JSONDecoder().decode(
            FixtureManifest.self,
            from: Data(contentsOf: configuration.manifestURL)
        )
        guard manifest.schema == manifestSchema,
              manifest.treeSHA256.count == 64,
              manifest.treeSHA256.allSatisfy({ $0.isHexDigit }) else {
            throw Failure("fixture manifest identity is invalid")
        }
        guard let dataset = manifest.datasets.first(where: { $0.id == configuration.datasetID }) else {
            throw Failure("fixture dataset not found: \(configuration.datasetID)")
        }
        guard manifest.datasets.filter({ $0.id == configuration.datasetID }).count == 1 else {
            throw Failure("fixture dataset is duplicated: \(configuration.datasetID)")
        }
        let verifiedFiles = try verifyFiles(
            dataset.files,
            datasetID: dataset.id,
            root: configuration.fixtureRoot
        )
        let audioFiles = verifiedFiles.filter { $0.entry.kind == "audio" }
        let lyricsFiles = verifiedFiles.filter { $0.entry.kind == "lyrics" }
        guard audioFiles.count == 1, lyricsFiles.count <= 1 else {
            throw Failure("dataset must contain exactly one audio file and at most one lyrics file")
        }
        guard let expectations = dataset.expectations else {
            throw Failure("dataset has no independent audio expectations")
        }
        guard expectations.audio.path == audioFiles[0].entry.path else {
            throw Failure("audio expectations refer to a different fixture file")
        }

        let record = PluginLoader.load(at: configuration.packURL)
        guard record.state == .loaded, record.id == "musicvideo" else {
            throw Failure(record.incompatibility?.reason ?? "musicvideo pack did not load")
        }
        let packTreeSHA256 = try directoryTreeSHA256(configuration.packURL)
        let registry = PackCatalog.registry(activePack: record.id)
        AudioAnalysisRuntime.configure(registry)
        let usesSystemAnalyzer = registry.musicUnderstandingAnalyzer != nil
        guard registry.phases["analysis"] != nil,
              let artifactGate = registry.artifactWriteRequirements["analysis"],
              registry.artifactCandidateRequirements["analysis"] != nil,
              registry.phaseLineageProviders["analysis"] != nil,
              let binding = PluginLoader.liveBinding(id: "musicvideo") else {
            throw Failure("loaded musicvideo pack has no complete analysis contract")
        }

        let flow = try await MusicvideoHostFlowAcceptance.start(track: audioFiles[0].url,
            lyrics: lyricsFiles.first?.url, binding: binding, evidenceURL: configuration.reportDirectory)
        defer { flow.close() }
        let projectHome = flow.editor.workingRoot!
        let dataRoot = flow.dataRoot
        do {
            try await flow.runAnalysis()
        } catch {
            try? preserveAnalysisArtifact(
                dataRoot: dataRoot,
                reportDirectory: configuration.reportDirectory
            )
            throw error
        }
        let artifactGateFailure: String?
        do {
            try artifactGate(dataRoot)
            artifactGateFailure = nil
        } catch let blocked as GateBlocked {
            artifactGateFailure = blocked.message
        } catch {
            artifactGateFailure = error.localizedDescription
        }
        try FileManager.default.createDirectory(
            at: configuration.reportDirectory,
            withIntermediateDirectories: true
        )
        try preserveMeasurementProof(
            dataRoot: dataRoot,
            reportDirectory: configuration.reportDirectory
        )

        guard let artifactURL = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot),
              FileManager.default.fileExists(atPath: artifactURL.path) else {
            throw Failure("analysis runner did not write its canonical artifact")
        }
        let artifactData = try Data(contentsOf: artifactURL)
        try artifactData.write(
            to: configuration.reportDirectory.appendingPathComponent("analysis.json"),
            options: .atomic
        )
        guard let object = try JSONSerialization.jsonObject(with: artifactData) as? [String: Any],
              let duration = number(object["duration_s"]),
              let bpm = number(object["bpm"]),
              let beats = object["beats"] as? [Any],
              let downbeats = object["downbeats"] as? [Any],
              let sections = object["sections"] as? [[String: Any]],
              let diagnostics = object["stage_diagnostics"] as? [[String: Any]],
              let resolution = object["structure_resolution"] as? [String: Any],
              let status = resolution["status"] as? String,
              let method = resolution["method"] as? String,
              let candidateCount = integer(resolution["candidate_boundary_count"]),
              let acceptedCount = integer(resolution["accepted_boundary_count"]) else {
            throw Failure("canonical analysis is missing its measured summary or resolution record")
        }
        var acceptanceFailures = artifactGateFailure.map {
            ["artifact write gate failed: \($0)"]
        } ?? []
        if status != "resolved" {
            acceptanceFailures.append("canonical structure status is \(status), expected resolved")
        }
        let expectedMethod = usesSystemAnalyzer ? "music_understanding_hierarchy" : "per_boundary_evidence"
        if method != expectedMethod {
            acceptanceFailures.append(
                "canonical structure method is \(method), expected \(expectedMethod)"
            )
        }
        if (resolution["hierarchy"] != nil) != usesSystemAnalyzer {
            acceptanceFailures.append("the persisted system hierarchy does not match the registered analyzer")
        }
        let downbeatSource = object["downbeat_source"] as? String ?? "missing"
        let expectedDownbeatSource = usesSystemAnalyzer ? "music-understanding" : "beat-transformer"
        if downbeatSource != expectedDownbeatSource {
            acceptanceFailures.append(
                "downbeat source is \(downbeatSource), expected \(expectedDownbeatSource)"
            )
        }
        if sections.count != acceptedCount + 1 {
            acceptanceFailures.append(
                "canonical section count does not match accepted boundary evidence"
            )
        }
        if !diagnostic(diagnostics, stage: "native_dsp", status: "succeeded")
            || !diagnostic(diagnostics, stage: "music_understanding",
                           status: usesSystemAnalyzer ? "succeeded" : "unavailable")
            || !diagnostic(diagnostics, stage: "stem_separation", status: "succeeded")
            || !diagnostic(diagnostics, stage: "neural_beat_grid",
                           status: usesSystemAnalyzer ? "not_applicable" : "succeeded")
            || !diagnostic(diagnostics, stage: "chord_recognition", status: "succeeded") {
            acceptanceFailures.append(
                "analysis did not exercise the complete production stack of this system"
            )
        }
        if !lyricsFiles.isEmpty {
            if !diagnostic(diagnostics, stage: "lyrics_input", status: "succeeded")
                || !diagnostic(diagnostics, stage: "lyrics_alignment", status: "succeeded") {
                let detail = diagnosticDetail(diagnostics, stage: "lyrics_alignment")
                acceptanceFailures.append(
                    "the production lyric alignment did not resolve the fixture: \(detail)"
                )
            }
            if resolution["alignment_timing_evidence"] as? String
                != "known_text_alignment" {
                acceptanceFailures.append(
                    "the production run did not retain measured known-text lyric timing"
                )
            }
            if resolution["alignment_timing_method"] as? String != "attention_dtw" {
                acceptanceFailures.append(
                    "the production run did not retain attention-DTW timing provenance"
                )
            }
        }
        func verifiedStatus(_ stage: String) -> String {
            diagnostic(diagnostics, stage: stage, status: "succeeded")
                ? "succeeded" : "failed"
        }
        let optionalAudioML = OptionalAudioML(
            transcription: lyricsFiles.isEmpty
                ? "not_applicable"
                : verifiedStatus("lyrics_alignment"),
            stemSeparation: verifiedStatus("stem_separation"),
            beatGrid: usesSystemAnalyzer ? "not_applicable" : verifiedStatus("neural_beat_grid"),
            chordRecognition: verifiedStatus("chord_recognition")
        )
        let systemStructure = diagnostics.first { $0["stage"] as? String == "music_understanding" }?["status"] as? String ?? "missing"
        if abs(duration - expectations.audio.durationS) > expectations.audio.durationToleranceS {
            acceptanceFailures.append(
                "duration \(duration)s is outside the fixture expectation "
                    + "\(expectations.audio.durationS)±\(expectations.audio.durationToleranceS)s"
            )
        }
        if abs(bpm - expectations.audio.bpm) > expectations.audio.bpmTolerance {
            acceptanceFailures.append(
                "tempo \(bpm) BPM is outside the fixture expectation "
                    + "\(expectations.audio.bpm)±\(expectations.audio.bpmTolerance) BPM"
            )
        }
        if expectations.audio.expectBoundaryReduction {
            if acceptedCount <= 0 || candidateCount <= acceptedCount {
                acceptanceFailures.append(
                    "fixture expected non-empty raw boundary reduction, but candidates="
                        + "\(candidateCount) accepted=\(acceptedCount)"
                )
            }
        }
        if object["song_path"] as? String != "audio/\(audioFiles[0].url.lastPathComponent)" {
            acceptanceFailures.append("analysis does not preserve the original source filename project-locally")
        }
        let sectionBoundaryTimes = sections.dropFirst().compactMap {
            number($0["start"])
        }
        if sectionBoundaryTimes.count != acceptedCount {
            acceptanceFailures.append("canonical boundary summary is incomplete")
        }
        if sectionBoundaryTimes.count != expectations.audio.sectionBoundariesS.count {
            acceptanceFailures.append(
                "canonical boundary count \(sectionBoundaryTimes.count) does not match the independent "
                    + "expectation \(expectations.audio.sectionBoundariesS.count)"
            )
        }
        for (actual, expected) in zip(sectionBoundaryTimes, expectations.audio.sectionBoundariesS) {
            if abs(actual - expected) > expectations.audio.sectionBoundaryToleranceS {
                acceptanceFailures.append(
                    "section boundary \(actual)s is outside the independent expectation "
                        + "\(expected)±\(expectations.audio.sectionBoundaryToleranceS)s"
                )
            }
        }
        let sectionLabels = sections.map { $0["label"] as? String }
        if sectionLabels != expectations.audio.sectionLabels {
            acceptanceFailures.append("canonical section labels do not match the independent expectation")
        }
        let artifactText = String(decoding: artifactData, as: UTF8.self)
        if [configuration.fixtureRoot.path, projectHome.path].contains(where: {
            artifactText.contains($0)
        }) {
            acceptanceFailures.append("analysis artifact leaked a runner-local path")
        }
        let hierarchy = resolution["hierarchy"] as? [String: Any]
        let segmentCount = (hierarchy?["segments"] as? [[String: Any]])?.count ?? 0
        let phraseCount = (hierarchy?["phrases"] as? [[String: Any]])?.count ?? 0
        let boundaryEvidenceKinds = (resolution["boundary_evidence"] as? [[String: Any]] ?? [])
            .compactMap { $0["kind"] as? String }

        let summary = AnalysisSummary(
            artifact: "analysis.json",
            sha256: try FileDigest.sha256(of: artifactURL),
            durationS: duration,
            bpm: bpm,
            beatCount: beats.count,
            downbeatCount: downbeats.count,
            sectionCount: sections.count,
            structureStatus: status,
            structureMethod: method,
            segmentCount: segmentCount,
            phraseCount: phraseCount,
            candidateBoundaryCount: candidateCount,
            acceptedBoundaryCount: acceptedCount,
            alignmentTimingEvidence: resolution["alignment_timing_evidence"] as? String,
            alignmentTimingMethod: resolution["alignment_timing_method"] as? String,
            boundaryEvidenceKinds: boundaryEvidenceKinds,
            sectionBoundaryTimesS: sectionBoundaryTimes
        )
        if acceptanceFailures.isEmpty {
            do {
                let suppliedLabels = expectations.audio.sectionLabels.enumerated().map {
                    $0.element ?? "Section \($0.offset + 1)"
                }
                try await flow.finishPlanningIntake(sectionLabels: suppliedLabels, finalResolution: .res720p, conceptType: .abstract)
                guard let approvedAnalysisURL = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: flow.dataRoot) else {
                    throw Failure("The approved analysis is missing after interpretation.")
                }
                let approvedAnalysis = try Data(contentsOf: approvedAnalysisURL)
                let approvedAnalysisSHA256 = FileDigest.sha256(of: approvedAnalysis)
                try approvedAnalysis.write(to: configuration.reportDirectory.appendingPathComponent("approved-analysis.json"), options: .atomic)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(flow.report()).write(to: configuration.reportDirectory.appendingPathComponent("hostflow.json"))
                let originalSongSHA256 = audioFiles[0].entry.sha256
                let owner = try await ProductionV2OwnerAcceptance.run(output: configuration.reportDirectory, continuing: flow,
                    privateSongSHA256: originalSongSHA256)
                try encoder.encode(flow.report()).write(to: configuration.reportDirectory.appendingPathComponent("hostflow.json"))
                let reopened = owner["reopened"] as? [String: Any]
                let approvedPhases = reopened?["approvedPhases"] as? [String], phases = owner["phases"] as? [String]
                let binding = owner["privateSongBinding"] as? [String: String]
                let complete = owner["executionFixture"] as? String == "private_song_imported"
                    && reopened?["complete"] as? Bool == true && phases?.isEmpty == false && approvedPhases == phases
                    && binding?["songSHA256"] == originalSongSHA256 && binding?["analysisSHA256"] == approvedAnalysisSHA256
                guard complete else {
                    throw Failure("The V2 film did not preserve the actual private song and approved analysis.")
                }
                let fullflow: [String: Any] = ["complete": complete,
                    "source": "private exact-file analysis through the same native V2 document",
                    "analysisLineage": ["measured": ["path": "analysis.json", "sha256": summary.sha256],
                        "approved": ["path": "approved-analysis.json", "sha256": approvedAnalysisSHA256]],
                    "owner": owner]
                try JSONSerialization.data(withJSONObject: fullflow, options: [.prettyPrinted, .sortedKeys])
                    .write(to: configuration.reportDirectory.appendingPathComponent("fullflow.json"), options: .atomic)
            } catch {
                acceptanceFailures.append("Host workflow failed: \(error.localizedDescription)")
            }
        }
        try writeReport(
            configuration: configuration,
            manifest: manifest,
            dataset: dataset,
            expectations: expectations,
            packVersion: record.version,
            packTreeSHA256: packTreeSHA256,
            optionalAudioML: optionalAudioML,
            systemStructure: systemStructure,
            artifactWriteGate: artifactGateFailure == nil ? "passed" : "failed",
            artifactData: artifactData,
            summary: summary,
            acceptanceFailures: acceptanceFailures
        )
        if !acceptanceFailures.isEmpty {
            throw Failure("private fixture acceptance failed; inspect the private analysis report")
        }
        return summary
    }

    private static func verifyFiles(
        _ files: [FixtureFile],
        datasetID: String,
        root: URL
    ) throws -> [(entry: FixtureFile, url: URL)] {
        let resolvedRoot = root.standardizedFileURL.resolvingSymlinksInPath()
        var paths = Set<String>()
        return try files.enumerated().map { index, entry in
            let reference = "dataset=\(datasetID) entry=\(index) digest=\(entry.sha256.prefix(8))"
            guard paths.insert(entry.path).inserted,
                  isSafeRelativePath(entry.path),
                  entry.sha256.count == 64,
                  entry.sha256.allSatisfy({ $0.isHexDigit }),
                  entry.size >= 0 else {
                throw Failure("invalid or duplicate fixture manifest entry: \(reference)")
            }
            let url = root.appendingPathComponent(entry.path)
            let values = try url.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
            )
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard resolved.path.hasPrefix(resolvedRoot.path + "/"),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true,
                  values.fileSize == entry.size,
                  try FileDigest.sha256(of: url) == entry.sha256 else {
                throw Failure("fixture integrity check failed: \(reference)")
            }
            return (entry, url)
        }
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        let components = NSString(string: path).pathComponents
        return !path.isEmpty
            && !NSString(string: path).isAbsolutePath
            && !components.contains("..")
            && !components.contains(".")
    }

    private static func directoryTreeSHA256(_ root: URL) throws -> String {
        let manager = FileManager.default
        let canonicalRoot = root.standardizedFileURL
        guard let enumerator = manager.enumerator(
            at: canonicalRoot,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        ) else {
            throw Failure("pack bundle cannot be enumerated")
        }
        var records: [String] = []
        for case let url as URL in enumerator {
            let values = try url.resourceValues(
                forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
            )
            let prefix = canonicalRoot.path + "/"
            guard url.path.hasPrefix(prefix) else {
                throw Failure("pack bundle enumeration escaped its root")
            }
            let relativePath = String(url.path.dropFirst(prefix.count))
            if values.isSymbolicLink == true {
                let destination = try manager.destinationOfSymbolicLink(atPath: url.path)
                records.append("\(relativePath)\0symlink\0\(destination)\n")
            } else if values.isRegularFile == true {
                guard let size = values.fileSize else {
                    throw Failure("pack bundle file size is unavailable: \(relativePath)")
                }
                records.append(
                    "\(relativePath)\0file\0\(size)\0\(try FileDigest.sha256(of: url))\n"
                )
            }
        }
        let digest = SHA256.hash(data: Data(records.sorted().joined().utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        return value as? Double
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber else { return value as? Int }
        let double = number.doubleValue
        guard double.rounded() == double else { return nil }
        return number.intValue
    }

    private static func diagnostic(
        _ diagnostics: [[String: Any]],
        stage: String,
        status: String
    ) -> Bool {
        diagnostics.contains {
            $0["stage"] as? String == stage && $0["status"] as? String == status
        }
    }

    private static func diagnosticDetail(
        _ diagnostics: [[String: Any]],
        stage: String
    ) -> String {
        guard let diagnostic = diagnostics.first(where: { $0["stage"] as? String == stage }) else {
            return "stage diagnostic missing"
        }
        let status = diagnostic["status"] as? String ?? "unknown"
        let detail = diagnostic["detail"] as? String ?? "detail missing"
        return "status=\(status); \(detail)"
    }

    private static func preserveAnalysisArtifact(
        dataRoot: URL,
        reportDirectory: URL
    ) throws {
        try FileManager.default.createDirectory(
            at: reportDirectory,
            withIntermediateDirectories: true
        )
        if let artifactURL = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot),
           FileManager.default.fileExists(atPath: artifactURL.path) {
            try Data(contentsOf: artifactURL).write(
                to: reportDirectory.appendingPathComponent("analysis.json"),
                options: .atomic
            )
        }
        try preserveMeasurementProof(
            dataRoot: dataRoot,
            reportDirectory: reportDirectory
        )
    }

    private static func preserveMeasurementProof(
        dataRoot: URL,
        reportDirectory: URL
    ) throws {
        guard let artifactURL = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot)
        else { return }
        let proofURL = artifactURL.deletingPathExtension()
            .appendingPathExtension("measurement-proof.json")
        guard FileManager.default.fileExists(atPath: proofURL.path) else { return }
        try Data(contentsOf: proofURL).write(
            to: reportDirectory.appendingPathComponent("measurement-proof.json"),
            options: .atomic
        )
    }

    private static func writeFailureReportIfNeeded(
        configuration: Configuration,
        error: any Error
    ) throws {
        let destination = configuration.reportDirectory
            .appendingPathComponent("provenance.json")
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        try FileManager.default.createDirectory(
            at: configuration.reportDirectory,
            withIntermediateDirectories: true
        )
        let detail = (error as? Failure)?.message
            ?? (error as? LocalizedError)?.errorDescription
            ?? String(reflecting: error)
        let report = Report(
            schema: reportSchema,
            fixtureReference: configuration.fixtureReference,
            fixtureTreeSHA256: nil,
            dataset: configuration.datasetID,
            sourceFiles: nil,
            expectations: nil,
            packVersion: nil,
            packTreeSHA256: nil,
            commit: configuration.commit,
            runID: configuration.runID,
            runAttempt: configuration.runAttempt,
            analysis: nil,
            verification: Verification(
                fixtureIntegrity: "not_completed",
                artifactWriteGate: "not_completed",
                immutableFixtureReference: "passed",
                optionalAudioML: OptionalAudioML(
                    transcription: "unknown",
                    stemSeparation: "unknown",
                    beatGrid: "unknown",
                    chordRecognition: "unknown"
                ),
                systemStructure: "unknown"
            ),
            acceptance: Acceptance(status: "failed", failures: [detail])
        )
        try writeProvenance(report, to: destination)
    }

    private static func writeInitializationFailureReport(
        reportDirectory: URL,
        environment: [String: String],
        error: any Error
    ) throws {
        let destination = reportDirectory.appendingPathComponent("provenance.json")
        guard !FileManager.default.fileExists(atPath: destination.path) else { return }
        try FileManager.default.createDirectory(
            at: reportDirectory,
            withIntermediateDirectories: true
        )
        let detail = (error as? LocalizedError)?.errorDescription
            ?? String(reflecting: error)
        let report = Report(
            schema: reportSchema,
            fixtureReference: environment["NGV_EXAMPLE_REGISTRY_REFERENCE"] ?? "unavailable",
            fixtureTreeSHA256: nil,
            dataset: environment["NGV_EXAMPLE_DATASET"] ?? "unavailable",
            sourceFiles: nil,
            expectations: nil,
            packVersion: nil,
            packTreeSHA256: nil,
            commit: environment["NGV_GIT_COMMIT"] ?? "unavailable",
            runID: environment["GITHUB_RUN_ID"] ?? "local",
            runAttempt: environment["GITHUB_RUN_ATTEMPT"] ?? "1",
            analysis: nil,
            verification: Verification(
                fixtureIntegrity: "not_completed",
                artifactWriteGate: "not_completed",
                immutableFixtureReference: "not_completed",
                optionalAudioML: OptionalAudioML(
                    transcription: "unknown",
                    stemSeparation: "unknown",
                    beatGrid: "unknown",
                    chordRecognition: "unknown"
                ),
                systemStructure: "unknown"
            ),
            acceptance: Acceptance(status: "failed", failures: [detail])
        )
        try writeProvenance(report, to: destination)
    }

    private static func writeProvenance(_ report: Report, to destination: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(report)
        data.append(0x0A)
        try data.write(to: destination, options: .atomic)
    }

    private static func writeReport(
        configuration: Configuration,
        manifest: FixtureManifest,
        dataset: FixtureDataset,
        expectations: FixtureExpectations,
        packVersion: String,
        packTreeSHA256: String,
        optionalAudioML: OptionalAudioML,
        systemStructure: String,
        artifactWriteGate: String,
        artifactData: Data,
        summary: AnalysisSummary,
        acceptanceFailures: [String]
    ) throws {
        try FileManager.default.createDirectory(
            at: configuration.reportDirectory,
            withIntermediateDirectories: true
        )
        try artifactData.write(
            to: configuration.reportDirectory.appendingPathComponent("analysis.json"),
            options: .atomic
        )
        let report = Report(
            schema: reportSchema,
            fixtureReference: configuration.fixtureReference,
            fixtureTreeSHA256: manifest.treeSHA256,
            dataset: dataset.id,
            sourceFiles: dataset.files,
            expectations: expectations,
            packVersion: packVersion,
            packTreeSHA256: packTreeSHA256,
            commit: configuration.commit,
            runID: configuration.runID,
            runAttempt: configuration.runAttempt,
            analysis: summary,
            verification: Verification(
                fixtureIntegrity: "passed",
                artifactWriteGate: artifactWriteGate,
                immutableFixtureReference: "passed",
                optionalAudioML: optionalAudioML,
                systemStructure: systemStructure
            ),
            acceptance: Acceptance(
                status: acceptanceFailures.isEmpty ? "passed" : "failed",
                failures: acceptanceFailures
            )
        )
        try writeProvenance(
            report,
            to: configuration.reportDirectory.appendingPathComponent("provenance.json")
        )
    }
}
