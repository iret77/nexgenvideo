import AVFoundation
import Darwin
import Foundation
import ImageIO
import NexGenEngine

@MainActor
enum PipelineProductionSequenceReviewStore {
    struct SourceFileFence: Sendable {
        struct Entry: Sendable, Equatable {
            let url: URL
            let resolved: URL
            let stamp: [Int64]
        }
        let entries: [Entry]

        static func capture(_ urls: [URL]) throws -> SourceFileFence {
            let entries = try urls.map { original -> Entry in
                let resolved = original.standardizedFileURL.resolvingSymlinksInPath()
                var info = stat()
                guard lstat(resolved.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw changed() }
                return Entry(url: original, resolved: resolved, stamp: [Int64(info.st_dev), Int64(bitPattern: info.st_ino),
                    info.st_size, Int64(info.st_mode), Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
                    Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)])
            }
            return SourceFileFence(entries: entries)
        }
        func requireUnchanged() throws {
            guard try Self.capture(entries.map(\.url)).entries == entries else { throw changed() }
        }
    }

    struct Snapshot: Sendable {
        let home: URL
        let dataRoot: URL
        let key: String
        let input: Inputs
        let timeline: CanonicalArtifactReferenceV1
        let edl: CanonicalArtifactReferenceV1
        let reel: CanonicalArtifactReferenceV1
        let reelByteCount: Int64
        let cuts: [ProductionCutChecksV1.Cut]
        let mirrors: [ProductionCutChecksV1.Mirror]
        var durationFrames: Int { input.durationFrames }
        var cutFrames: [Int] { input.edl.cutFrames }
        var shotIDs: [String] { input.shotIDs }
    }

    struct SourceSnapshot: Codable, Sendable, Equatable {
        let schema: String
        let projectID: String
        let mediaID: String
        let originalFilename: String
        let originIdentity: String
        let frozen: CanonicalArtifactReferenceV1
        var receipt: CanonicalArtifactReferenceV1 {
            get throws {
                let bytes = try PlanningWriterIO.json(self)
                return PlanningWriterIO.reference("reviews/sequence/sources/receipts/" + FileDigest.sha256(of: bytes) + ".v2.json",
                    id: "film-source-receipt-" + FileDigest.sha256(of: Data(mediaID.utf8)), role: "host.sequence-source-snapshot", bytes: bytes)
            }
        }
    }

    struct Inputs: Sendable, Equatable {
        let projectID: String
        let fingerprint: String
        let assembly: CanonicalArtifactReferenceV1
        let projection: CanonicalArtifactReferenceV1
        let references: [CanonicalArtifactReferenceV1]
        let sources: [SourceSnapshot]
        let edl: ProductionSequenceEDLV2
        let shotIDs: [String]
        let durationFrames: Int
        let soundtrackEndTicks: Int64?
        let musicRequirements: [ProductionMusicCoverageRequirementV2]
        let visibleShotFrames: [String: [Range<Int>]]
        let picture: ProductionVisiblePicture
        /// Nil for a project whose production knowledge has no cut checks.
        let cutScope: ProductionCutScope?
    }

    private struct InputReviewHead: Codable, Sendable {
        let projectID: String
        let inputFingerprint: String
        let review: CanonicalArtifactReferenceV1
        /// The cut checks recorded with this review; absent for a project without cut checks.
        var cutChecks: CanonicalArtifactReferenceV1? = nil
    }

    struct ReelAuthorization: Sendable {
        fileprivate let home: URL
        fileprivate let expected: Inputs
        fileprivate let output: URL
        fileprivate let originalResolver: MediaResolver
        fileprivate init(home: URL, expected: Inputs, output: URL, originalResolver: MediaResolver) {
            self.home = home; self.expected = expected; self.output = output; self.originalResolver = originalResolver
        }

        @MainActor
        func requireCurrent(timeline: Timeline, resolver: MediaResolver, outputURL: URL) async throws {
            guard outputURL.standardizedFileURL == output.standardizedFileURL,
                  resolver.projectHome == home, let root = DataRootResolver.dataRoot(of: home) else { throw changed() }
            let frozen = resolver.snapshot()
            let current = try await background {
                let assembly = try PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: root)
                let original = try readInputs(dataRoot: root, timeline: timeline, resolver: originalResolver, assembly: assembly)
                guard original == expected else { throw changed() }
                try requireSourceSnapshots(expected.sources, dataRoot: root)
                return try readInputs(dataRoot: root, timeline: timeline, resolver: frozen, sourceOrigins: expected.sources, assembly: assembly)
            }
            guard current == expected else { throw changed() }
        }
    }

    static func capture(editor: EditorViewModel) async throws -> Snapshot {
        let access = try PipelineNativeEditAccess(editor: editor, label: "Build film review")
        defer { access.end(editor: editor) }
        let actualTimeline = editor.timeline
        let resolver = editor.mediaResolver.snapshot()
        let input = try await background { try readInputs(dataRoot: access.root, timeline: actualTimeline, resolver: resolver) }
        let preparedSources = try await background {
            let sourceFence = try SourceFileFence.capture(Array(resolver.expectedURLMap(for: Set(actualTimeline.tracks.flatMap(\.clips).filter { $0.mediaType != .text }.map(\.mediaRef))).values))
            let binding = try ExportQueue.SourceBinding.video(timeline: actualTimeline, resolver: resolver,
                additionalFiles: [], isCancelled: { Task.isCancelled })
            let frozen = try binding.freeze(jobID: "film-review-" + UUID().uuidString, isCancelled: { Task.isCancelled })
            do {
                try frozen.verify(isCancelled: { Task.isCancelled })
                let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: access.root,
                    additionalCanonicalPaths: input.references.filter { !($0.path.hasPrefix("reviews/sequence/sources/")) }.map(\.path))
                let transaction = try ProjectWorkingCopy.preparePipelineTransaction(at: access.root) { staging in
                    for source in input.sources {
                        guard let actual = frozen.files.first(where: { $0.ref == source.mediaID }),
                              actual.state.digest == source.frozen.sha256 else { throw changed() }
                        _ = try ProjectLocalFile.ensureDirectory((source.frozen.path as NSString).deletingLastPathComponent, dataRoot: staging)
                        let destination = staging.appendingPathComponent(source.frozen.path)
                        if !FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.copyItem(at: actual.url, to: destination) }
                        _ = try ProjectLocalFile.requireHash(source.frozen.sha256, at: source.frozen.path, dataRoot: staging)
                        try writeImmutable(PlanningWriterIO.json(source), reference: source.receipt, dataRoot: staging)
                    }
                    try requireSourceSnapshots(input.sources, dataRoot: staging)
                    return true
                }
                do {
                    try binding.verify(isCancelled: { Task.isCancelled })
                    guard try readInputs(dataRoot: access.root, timeline: actualTimeline, resolver: resolver) == input else { throw changed() }
                    try fence.requireUnchanged()
                    try sourceFence.requireUnchanged()
                    frozen.remove()
                    return (transaction, fence, sourceFence)
                } catch { transaction.discard(); throw error }
            } catch { frozen.remove(); throw error }
        }
        defer { Task.detached { preparedSources.0.discard() } }
        try Task.checkCancellation()
        _ = try preparedSources.0.commit { _ in
            try access.requireCurrent(editor: editor)
            guard try timelineHash(editor.timeline) == input.edl.timelineSHA256 else { throw changed() }
            try preparedSources.1.requireCanonicalRootsUnchanged()
            try preparedSources.2.requireUnchanged()
            try ProjectWorkingCopy.markDirty(key: access.key)
        }
        let frozenURLs = Dictionary(uniqueKeysWithValues: input.sources.map { ($0.mediaID, access.root.appendingPathComponent($0.frozen.path)) })
        let exportResolver = resolver.snapshot(overriding: frozenURLs)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("production-review-" + UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: output) }
        let authorization = ReelAuthorization(home: access.home, expected: input, output: output, originalResolver: resolver)
        let exporter = ExportService()
        await withTaskCancellationHandler {
            await exporter.export(timeline: actualTimeline, resolver: exportResolver, format: .h264, resolution: .r720p,
                outputURL: output, nativeReviewAuthorization: authorization)
        } onCancel: { Task { @MainActor in exporter.cancel() } }
        try Task.checkCancellation()
        if let error = exporter.error { throw GateBlocked("The film review could not be rendered: " + error) }
        guard exporter.lastReport?.offlineMediaRefs.isEmpty == true,
              exporter.lastReport?.unprocessableMediaRefs.isEmpty == true else { throw changed() }
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            guard try readInputs(dataRoot: access.root, timeline: actualTimeline, resolver: resolver) == input else { throw changed() }
            let originalSources = try SourceFileFence.capture(Array(resolver.expectedURLMap(for: Set(input.sources.map(\.mediaID))).values))
            let film = AVURLAsset(url: output)
            let duration = try await film.load(.duration)
            let video = try await film.loadTracks(withMediaType: .video)
            let expectedDuration = CMTime(value: input.edl.outputDurationTicks, timescale: Int32(input.edl.timebase.ticksPerSecond))
            guard !video.isEmpty, duration.isNumeric,
                  PipelineDeliveryStore.exactDurationMatches(actual: duration, expected: expectedDuration) else {
                throw GateBlocked("The review film lasts " + seconds(duration) + " instead of its selected output range of "
                    + seconds(expectedDuration) + ".")
            }
            let generator = AVAssetImageGenerator(asset: film)
            generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
            let first = try await generator.image(at: .zero)
            let lastTime = CMTime(value: Int64(input.durationFrames - 1), timescale: Int32(actualTimeline.fps))
            let last = try await generator.image(at: lastTime)
            guard CMTimeCompare(first.actualTime, .zero) == 0, CMTimeCompare(last.actualTime, lastTime) == 0 else {
                throw GateBlocked("The actual review film's first or last decoded frame does not match its output interval.")
            }
            let pictureCuts = input.cutScope?.cuts ?? []
            let measurements = try await ProductionCutMeasurement.measure(film: output, cuts: pictureCuts, fps: actualTimeline.fps)
            let previousChecks = input.cutScope == nil ? nil
                : ProductionCutChecksV1.newestReadable(fingerprint: input.fingerprint, projectID: input.projectID, dataRoot: access.root)
            let history = try newestReview(fingerprint: input.fingerprint, projectID: input.projectID, dataRoot: access.root)
                .map { ProductionCutRejectionHistory.open(in: $0.review) } ?? [:]
            let cuts = ProductionCutChecksV1.rows(cuts: pictureCuts, measurements: measurements, previous: previousChecks?.checks,
                history: history)
            let mirrors = (input.cutScope?.mirrored ?? []).map { ProductionCutChecksV1.Mirror(clip: $0) }
            let audio = try await film.loadTracks(withMediaType: .audio)
            if expectsAudibleAudio(timeline: actualTimeline, outputStartTicks: input.edl.outputStartTicks,
                outputDurationTicks: input.edl.outputDurationTicks, timebase: input.edl.timebase) {
                guard !audio.isEmpty else { throw GateBlocked("The review film is missing the timeline's sound.") }
            }
            if let audioEnd = input.soundtrackEndTicks {
                let expectedEnd = CMTime(value: audioEnd, timescale: Int32(input.edl.timebase.ticksPerSecond))
                var ends: [CMTime] = []
                for track in audio { ends.append(try await track.load(.timeRange).end) }
                let actualEnd = ends.max(by: { CMTimeCompare($0, $1) < 0 })
                guard let actualEnd, PipelineDeliveryStore.exactDurationMatches(actual: actualEnd, expected: expectedEnd) else {
                    throw GateBlocked("The review soundtrack ends at " + (actualEnd.map(seconds) ?? "no time")
                        + " instead of its planned end at " + seconds(expectedEnd) + ".")
                }
            }
            let hash = try FileDigest.sha256(of: output)
            let values = try output.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, size > 0 else { throw changed() }
            let directory = "reviews/sequence/reels/" + input.fingerprint + "-" + hash
            let timelineBytes = try PlanningWriterIO.json(actualTimeline)
            let edlBytes = try PlanningWriterIO.json(input.edl)
            let timeline = PlanningWriterIO.reference(directory + "/timeline.v2.json", id: "sequence-timeline", role: "host.sequence-timeline", bytes: timelineBytes)
            let edl = PlanningWriterIO.reference(directory + "/edl.v2.json", id: "sequence-edl", role: "host.sequence-edl", bytes: edlBytes)
            let reel = CanonicalArtifactReferenceV1(id: "sequence-reel", role: "host.sequence-reel", path: directory + "/film.mp4", sha256: hash)
            let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: access.root,
                additionalCanonicalPaths: input.references.map(\.path))
            let transaction = try ProjectWorkingCopy.preparePipelineTransaction(at: access.root) { staging in
                for (reference, bytes) in [(timeline, timelineBytes), (edl, edlBytes)] {
                    try writeImmutable(bytes, reference: reference, dataRoot: staging)
                }
                let destination = staging.appendingPathComponent(reel.path)
                if FileManager.default.fileExists(atPath: destination.path) {
                    _ = try ProjectLocalFile.requireHash(reel.sha256, at: reel.path, dataRoot: staging)
                } else { try FileManager.default.copyItem(at: output, to: destination) }
                _ = try ProjectLocalFile.requireHash(reel.sha256, at: reel.path, dataRoot: staging)
                return Snapshot(home: access.home, dataRoot: access.root, key: access.key, input: input,
                    timeline: timeline, edl: edl, reel: reel, reelByteCount: Int64(size), cuts: cuts, mirrors: mirrors)
            }
            do { try fence.requireUnchanged(); try originalSources.requireUnchanged(); return (transaction, fence, originalSources) }
            catch { transaction.discard(); throw error }
        }
        let result = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        defer { Task.detached { result.0.discard() } }
        try Task.checkCancellation()
        let written = try result.0.commit { _ in
            try access.requireCurrent(editor: editor)
            guard try timelineHash(editor.timeline) == input.edl.timelineSHA256 else { throw changed() }
            try result.1.requireCanonicalRootsUnchanged()
            try result.2.requireUnchanged()
            try ProjectWorkingCopy.markDirty(key: access.key)
        }
        editor.onPipelineChanged?()
        return written
    }

    /// Without `includingCutChecks` the recorded review is read alone, so a rebuilt film never depends on the checks
    /// it is about to replace.
    static func loadCurrent(editor: EditorViewModel, matchingInputFingerprint: String? = nil,
                            includingCutChecks: Bool = true) async throws -> (Snapshot, ProductionSequenceReviewV2)? {
        guard let home = editor.workingRoot, let root = DataRootResolver.dataRoot(of: home), let key = editor.openWorkingCopyKey else { return nil }
        let timeline = editor.timeline
        let resolver = editor.mediaResolver.snapshot()
        let result = try await background { () throws -> (Snapshot, ProductionSequenceReviewV2)? in
            let input = try readInputs(dataRoot: root, timeline: timeline, resolver: resolver)
            guard matchingInputFingerprint == nil || matchingInputFingerprint == input.fingerprint,
                  let head = try readInputHead(input.fingerprint, projectID: input.projectID, dataRoot: root) else { return nil }
            let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(head.review.sha256, at: head.review.path, dataRoot: root))
            let review = try requireReview(bytes: bytes, inputs: input, dataRoot: root, rejectBlocking: false)
            let checks = includingCutChecks ? try requireCutChecks(review, inputs: input, dataRoot: root, requireClear: false) : nil
            return (Snapshot(home: home, dataRoot: root, key: key, input: input, timeline: review.timeline, edl: review.edl,
                reel: review.reel, reelByteCount: review.reelByteCount, cuts: checks?.cuts ?? [], mirrors: checks?.mirrors ?? []), review)
        }
        guard editor.workingRoot == home, editor.openWorkingCopyKey == key,
              try timelineHash(editor.timeline) == timelineHash(timeline) else { throw changed() }
        return result
    }

    static func openFinding(_ finding: SequenceReviewFindingV1, snapshot: Snapshot, editor: EditorViewModel) async throws {
        let generation = editor.openWorkingCopyGeneration
        let access = try PipelineNativeEditAccess(editor: editor, label: "Open film finding")
        defer { access.end(editor: editor) }
        guard access.home == snapshot.home, access.key == snapshot.key else { throw changed() }
        let timeline = editor.timeline
        let resolver = editor.mediaResolver.snapshot()
        let result = try await background {
            let canonicalFence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: access.root,
                additionalCanonicalPaths: snapshot.input.references.map(\.path) + [snapshot.timeline.path, snapshot.edl.path, snapshot.reel.path])
            let fence = try SourceFileFence.capture(Array(resolver.expectedURLMap(for: Set(snapshot.input.sources.map(\.mediaID))).values))
            guard try readInputs(dataRoot: access.root, timeline: timeline, resolver: resolver) == snapshot.input else { throw changed() }
            try requireSnapshotFiles(snapshot, dataRoot: access.root)
            guard let first = Int(exactly: try ProductionPlanAssemblyV1.frameIndex(for: snapshot.input.edl.outputStartTicks,
                timebase: snapshot.input.edl.timebase)) else { throw changed() }
            let target = try SequenceFindingNavigation(finding: finding, outputStart: first, duration: snapshot.durationFrames,
                placements: snapshot.input.edl.clips.map { .init(clipID: $0.clipID, shotID: $0.shotID,
                    startFrame: $0.startFrame, durationFrames: $0.durationFrames) })
            try canonicalFence.requireUnchanged()
            return (target, fence, canonicalFence)
        }
        try Task.checkCancellation()
        try access.requireCurrent(editor: editor)
        guard editor.openWorkingCopyGeneration == generation,
              try timelineHash(editor.timeline) == snapshot.input.edl.timelineSHA256,
              editor.mediaResolver.expectedURLMap(for: Set(snapshot.input.sources.map(\.mediaID)))
                == resolver.expectedURLMap(for: Set(snapshot.input.sources.map(\.mediaID))) else { throw changed() }
        try result.1.requireUnchanged()
        try result.2.requireCanonicalRootsUnchanged()
        result.0.open(editor: editor)
    }

    static func save(snapshot: Snapshot, adjacentPairCompleted: Bool, wholePlaybackCompleted: Bool,
                     findings: [SequenceReviewFindingV1], musicCoverage: [ProductionMusicCoverageObservationV2] = [],
                     findingResolutions: [ProductionSequenceReviewV2.FindingResolution] = [],
                     cuts: [ProductionCutChecksV1.Cut] = [], mirrors: [ProductionCutChecksV1.Mirror] = [],
                     editor: EditorViewModel) async throws {
        let access = try PipelineNativeEditAccess(editor: editor, label: "Record film review")
        defer { access.end(editor: editor) }
        guard access.home == snapshot.home, access.key == snapshot.key else { throw changed() }
        let timeline = editor.timeline
        let resolver = editor.mediaResolver.snapshot()
        let reviewedAt = ISO8601DateFormatter().string(from: Date())
        let result = try await background {
            let originalSources = try SourceFileFence.capture(Array(resolver.expectedURLMap(for: Set(snapshot.input.sources.map(\.mediaID))).values))
            guard try readInputs(dataRoot: access.root, timeline: timeline, resolver: resolver) == snapshot.input else { throw changed() }
            try requireSnapshotFiles(snapshot, dataRoot: access.root)
            let head = try readInputHead(snapshot.input.fingerprint, projectID: snapshot.input.projectID, dataRoot: access.root)
            let priorBytes = try head.map { try Data(contentsOf: ProjectLocalFile.requireHash($0.review.sha256, at: $0.review.path, dataRoot: access.root)) }
            let prior = try priorBytes.map { try JSONDecoder().decode(ProductionSequenceReviewV2.self, from: $0) }
            let newest = try newestReview(fingerprint: snapshot.input.fingerprint, projectID: snapshot.input.projectID, dataRoot: access.root)
            let previous = newest?.reference ?? head?.review
            if let priorBytes { _ = try requireReview(bytes: priorBytes, inputs: snapshot.input, dataRoot: access.root, rejectBlocking: false) }
            let checks = try cutChecks(snapshot: snapshot, cuts: cuts, mirrors: mirrors, reviewedAt: reviewedAt,
                history: newest.map { ProductionCutRejectionHistory.open(in: $0.review) } ?? [:], dataRoot: access.root)
            let rejections = ProductionCutRejectionHistory.record(rows: checks?.cuts ?? [], previous: newest?.review ?? prior)
            // Blocking findings recorded after a restored older review come back open.
            let restored = newest?.reference == head?.review ? [] : (newest?.review.writtenFindings ?? []).filter { finding in
                finding.severity == .blocking && !findings.contains { $0.id == finding.id }
            }
            let review = ProductionSequenceReviewV2(projectID: snapshot.input.projectID, assembly: snapshot.input.assembly,
                projection: snapshot.input.projection, inputFingerprint: snapshot.input.fingerprint,
                timeline: snapshot.timeline, edl: snapshot.edl, reel: snapshot.reel, reelByteCount: snapshot.reelByteCount,
                durationFrames: snapshot.durationFrames, cutFrames: snapshot.cutFrames, inputs: snapshot.input.references,
                adjacentPairCompleted: checks != nil || adjacentPairCompleted, wholePlaybackCompleted: wholePlaybackCompleted,
                findings: findings.map(nativeFinding) + restored + rejections.findings, reviewedAt: reviewedAt, musicCoverage: musicCoverage,
                findingResolutions: findingResolutions + rejections.resolutions, supersedes: previous)
            try review.validate(edl: snapshot.input.edl, shotIDs: Set(snapshot.shotIDs), rejectBlocking: false,
                musicRequirements: snapshot.input.musicRequirements)
            try requireObservedShots(review, inputs: snapshot.input)
            for earlier in [prior, newest?.review].compactMap({ $0 }) { try requireRetainedObservations(previous: earlier, current: review) }
            let bytes = try PlanningWriterIO.json(review)
            let archive = archiveReference(bytes)
            let headPath = try inputHeadPath(snapshot.input.fingerprint)
            let fence = try PipelineSpatialSceneAuthority.SourceFence.capture(dataRoot: access.root,
                additionalCanonicalPaths: review.artifactReferences.map(\.path) + [headPath, ProductionSequenceReviewV2.relativePath])
            let checkBytes = try checks.map { try PlanningWriterIO.json($0) }
            let checkReference = checkBytes.map(ProductionCutChecksV1.reference)
            let transaction = try ProjectWorkingCopy.preparePipelineTransaction(at: access.root) { staging in
                try writeImmutable(bytes, reference: archive, dataRoot: staging)
                _ = try ProjectLocalFile.ensureDirectory((headPath as NSString).deletingLastPathComponent, dataRoot: staging)
                try PlanningWriterIO.json(InputReviewHead(projectID: review.projectID, inputFingerprint: review.inputFingerprint,
                    review: archive, cutChecks: checkReference)).write(to: staging.appendingPathComponent(headPath), options: .atomic)
                try bytes.write(to: staging.appendingPathComponent(ProductionSequenceReviewV2.relativePath), options: .atomic)
                if let checkBytes, let checkReference { try writeImmutable(checkBytes, reference: checkReference, dataRoot: staging) }
                let stagedResolver = try rebase(resolver: resolver, timeline: timeline, from: access.root, to: staging)
                _ = try requireCurrent(dataRoot: staging, timeline: timeline, resolver: stagedResolver, rejectBlocking: false, sourceOrigins: snapshot.input.sources)
                return true
            }
            do { try fence.requireUnchanged(); try originalSources.requireUnchanged(); return (transaction, fence, originalSources) }
            catch { transaction.discard(); throw error }
        }
        defer { Task.detached { result.0.discard() } }
        try Task.checkCancellation()
        _ = try result.0.commit { _ in
            try access.requireCurrent(editor: editor)
            guard try timelineHash(editor.timeline) == snapshot.input.edl.timelineSHA256 else { throw changed() }
            try result.1.requireCanonicalRootsUnchanged()
            try result.2.requireUnchanged()
            try ProjectWorkingCopy.markDirty(key: access.key)
        }
        editor.onPipelineChanged?()
    }

    /// The reviewer's decisions on the cuts this film was measured at; nil for a project without cut checks.
    nonisolated private static func cutChecks(snapshot: Snapshot, cuts: [ProductionCutChecksV1.Cut], mirrors: [ProductionCutChecksV1.Mirror],
                                              reviewedAt: String, history: [Int: String], dataRoot: URL) throws -> ProductionCutChecksV1? {
        guard let scope = snapshot.input.cutScope else { return nil }
        guard cuts.map(\.cut) == snapshot.cuts.map(\.cut), cuts.map(\.measurement) == snapshot.cuts.map(\.measurement),
              mirrors.map(\.clip) == snapshot.mirrors.map(\.clip) else { throw changed() }
        let previous = ProductionCutChecksV1.newestReadable(fingerprint: snapshot.input.fingerprint,
            projectID: snapshot.input.projectID, dataRoot: dataRoot)
        let checks = ProductionCutChecksV1(projectID: snapshot.input.projectID, inputFingerprint: snapshot.input.fingerprint,
            reel: snapshot.reel, edl: snapshot.edl, cuts: cuts, mirrors: mirrors, reviewedAt: reviewedAt, supersedes: previous?.reference)
        guard checks.isDecided(plan: scope.plan) else {
            throw GateBlocked("Decide every cut and answer every mirrored shot before recording the film review.")
        }
        try checks.requireRetainedRejections(from: previous?.checks, history: history)
        return checks
    }

    /// The checks bound in the review's own head, never another record of the same film; nil without cut checks.
    nonisolated private static func requireCutChecks(_ review: ProductionSequenceReviewV2, inputs: Inputs, dataRoot: URL,
                                                     requireClear: Bool) throws -> ProductionCutChecksV1? {
        guard let scope = inputs.cutScope else { return nil }
        let head = try readInputHead(review.inputFingerprint, projectID: review.projectID, dataRoot: dataRoot)
        guard let bound = head?.cutChecks else {
            throw GateBlocked("The cuts of this film have not been checked. Build the review film and decide every cut.")
        }
        if let newest = try newestReview(fingerprint: review.inputFingerprint, projectID: review.projectID, dataRoot: dataRoot),
           newest.reference != head?.review, !ProductionCutRejectionHistory.open(in: newest.review).isEmpty {
            throw GateBlocked("A newer review of this film rejected a cut. Build the review film again and decide every cut.")
        }
        let checks = try ProductionCutChecksV1.load(bound, dataRoot: dataRoot)
        try checks.validate(review: review, scope: scope, requireClear: requireClear)
        return checks
    }

    /// `assembly` is the caller's verification from the same synchronous checkpoint; nil verifies here.
    nonisolated static func requireCurrent(dataRoot: URL, timeline: Timeline, resolver: MediaResolver? = nil,
                                           assembly: PipelineProductionAssemblyWriter.Verified? = nil) throws -> ProductionSequenceReviewV2 {
        try requireCurrent(dataRoot: dataRoot, timeline: timeline, resolver: resolver, rejectBlocking: true, assembly: assembly)
    }

    nonisolated static func artifactReference(dataRoot: URL) throws -> CanonicalArtifactReferenceV1 {
        try PlanningWriterIO.reference(ProductionSequenceReviewV2.relativePath, id: "production-sequence-review",
            role: "host.production-sequence-review", dataRoot: dataRoot)
    }

    nonisolated static func repairInstructions(dataRoot: URL, phase: String, timeline: Timeline,
                                               resolver: MediaResolver) -> String? {
        guard phase == "render", FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(ProductionSequenceReviewV2.relativePath).path) else { return nil }
        do {
            guard let trusted = resolver.trustedProductionDeclaration else { return nil }
            _ = try ProjectPackGate.requireMutation(projectURL: FrameInventory.projectHome(of: dataRoot),
                declaredPack: trusted.packName, declaredBinding: trusted.binding, declaredProductionContract: trusted.productionContract)
            guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: trusted.binding,
                expectedProductionContract: trusted.productionContract) else { return nil }
            let bytes = try Data(contentsOf: ProjectLocalFile.resolve(ProductionSequenceReviewV2.relativePath, dataRoot: dataRoot))
            let review = try JSONDecoder().decode(ProductionSequenceReviewV2.self, from: bytes)
            try requireInputHead(review: review, bytes: bytes, dataRoot: dataRoot)
            try requireReviewHistory(review, dataRoot: dataRoot)
            let archive = archiveReference(bytes)
            _ = try ProjectLocalFile.requireHash(archive.sha256, at: archive.path, dataRoot: dataRoot)
            for ref in review.artifactReferences { _ = try ProjectLocalFile.requireHash(ref.sha256, at: ref.path, dataRoot: dataRoot) }
            let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
            guard review.projectID == projection.header.projectID,
                  review.projection.path == ProductionPlanProjectionV1.versionPath(projection.header.revision),
                  try timelineHash(timeline) == review.timeline.sha256 else { return nil }
            let edl = try PlanningWriterIO.read(ProductionSequenceEDLV2.self, at: review.edl.path, dataRoot: dataRoot)
            let musicRequirements: [ProductionMusicCoverageRequirementV2]
            if workflow.packID == "musicvideo" {
                musicRequirements = try ProductionMusicCoverageRequirementV2.requirements(for:
                    MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: dataRoot))
            } else { musicRequirements = [] }
            try review.validate(edl: edl, shotIDs: Set(projection.shots.map(\.id)), rejectBlocking: false, musicRequirements: musicRequirements)
            let sources = try review.inputs.filter { $0.role == "host.sequence-source-snapshot" }.map {
                try PlanningWriterIO.read(SourceSnapshot.self, at: $0.path, dataRoot: dataRoot)
            }
            let mediaIDs = Set(timeline.tracks.flatMap(\.clips).filter { $0.mediaType != .text }.map(\.mediaRef))
            guard Set(sources.map(\.mediaID)) == mediaIDs else { return nil }
            for source in sources {
                guard source.schema == "native-film-source-snapshot/v2", source.projectID == review.projectID,
                      let url = resolver.resolveURL(for: source.mediaID),
                      try FileDigest.sha256(of: url) == source.frozen.sha256,
                      source.originIdentity == originIdentity(url: url, dataRoot: dataRoot) else { return nil }
            }
            let resolved = Set(review.findingResolutions.map(\.findingID))
            let failedRoles = review.musicCoverage.filter { !$0.visible }
            let plan = try? SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot)
            let bound = try readInputHead(review.inputFingerprint, projectID: review.projectID, dataRoot: dataRoot)?.cutChecks
            let checks = bound.flatMap { try? ProductionCutChecksV1.load($0, dataRoot: dataRoot) }
            // Readable cut checks already name every rejected cut.
            let findings = (checks == nil ? review.findings : review.writtenFindings)
                .filter { !resolved.contains($0.id) && ($0.severity != .info || $0.recommendedAction != .accept) }
            let openCuts = checks?.cuts.filter { !$0.blockers(plan: plan).isEmpty } ?? []
            guard !findings.isEmpty || !failedRoles.isEmpty || !openCuts.isEmpty else { return nil }
            let observations = String(decoding: try PlanningWriterIO.json(findings), as: UTF8.self)
            let music = String(decoding: try PlanningWriterIO.json(failedRoles), as: UTF8.self)
            let openCutRows = String(decoding: try PlanningWriterIO.json(openCuts), as: UTF8.self)
            let cuts = openCuts.isEmpty ? "" : "\nCuts that are not clear, with their measurements: " + openCutRows
            return """
            Historical native film-review observations, bound to the exact retained reel and unchanged cut: \(observations)
            Observed missing musical/spatial roles: \(music)\(cuts)
            These observations are repair context, not current phase approval or delivery authorization. Propose only attributed repairs for the recorded shots and ranges. Explicit rewind, canonical writer validation and host-owned paid-generation approval remain required. Never mutate a take, timeline, canon, approval or budget from a finding.
            """
        } catch { return nil }
    }

    nonisolated private static func requireCurrent(dataRoot: URL, timeline: Timeline, resolver: MediaResolver?,
                                                  rejectBlocking: Bool, sourceOrigins: [SourceSnapshot]? = nil,
                                                  assembly: PipelineProductionAssemblyWriter.Verified? = nil) throws -> ProductionSequenceReviewV2 {
        guard let resolver else { throw GateBlocked("Restore the current film's media before validating its native review.") }
        let inputs = try readInputs(dataRoot: dataRoot, timeline: timeline, resolver: resolver, sourceOrigins: sourceOrigins, assembly: assembly)
        let bytes = try Data(contentsOf: ProjectLocalFile.resolve(ProductionSequenceReviewV2.relativePath, dataRoot: dataRoot))
        let review = try requireReview(bytes: bytes, inputs: inputs, dataRoot: dataRoot, rejectBlocking: rejectBlocking)
        _ = try requireCutChecks(review, inputs: inputs, dataRoot: dataRoot, requireClear: rejectBlocking)
        return review
    }

    nonisolated private static func requireReview(bytes: Data, inputs: Inputs, dataRoot: URL,
                                                  rejectBlocking: Bool) throws -> ProductionSequenceReviewV2 {
        let review = try JSONDecoder().decode(ProductionSequenceReviewV2.self, from: bytes)
        guard review.projectID == inputs.projectID, review.assembly == inputs.assembly, review.projection == inputs.projection,
              review.inputFingerprint == inputs.fingerprint, review.inputs == inputs.references else { throw changed() }
        if rejectBlocking {
            try requireObservedShots(review, inputs: inputs)
            let rejected = ProductionCutRejectionHistory.open(in: review).keys.sorted()
            guard rejected.isEmpty else {
                throw GateBlocked("The film review is not complete. Check these cuts in Film review: "
                    + rejected.map { "cut at frame \($0): rejected" }.joined(separator: "; ") + ".")
            }
        }
        try review.validate(edl: inputs.edl, shotIDs: Set(inputs.shotIDs), rejectBlocking: rejectBlocking,
            musicRequirements: inputs.musicRequirements)
        try requireSourceSnapshots(inputs.sources, dataRoot: dataRoot)
        try requireInputHead(review: review, bytes: bytes, dataRoot: dataRoot)
        try requireReviewHistory(review, dataRoot: dataRoot)
        for reference in review.artifactReferences {
            _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
        }
        guard try Data(contentsOf: ProjectLocalFile.resolve(archiveReference(bytes).path, dataRoot: dataRoot)) == bytes,
              try PlanningWriterIO.read(ProductionSequenceEDLV2.self, at: review.edl.path, dataRoot: dataRoot) == inputs.edl else { throw changed() }
        let size = try ProjectLocalFile.resolve(review.reel.path, dataRoot: dataRoot).resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard size.map(Int64.init) == review.reelByteCount else { throw changed() }
        return review
    }

    nonisolated private static func requireObservedShots(_ review: ProductionSequenceReviewV2, inputs: Inputs) throws {
        guard let missed = ProductionMusicCoverageObservationV2.outsideRequiredShots(review.musicCoverage,
            requirements: inputs.musicRequirements, visibleFrames: inputs.visibleShotFrames,
            framesPerSecond: inputs.edl.timebase.framesPerSecond).first else { return }
        let shots = missed.shotIDs.compactMap { id in inputs.shotIDs.firstIndex(of: id).map { "Shot \($0 + 1)" } }.joined(separator: ", ")
        throw GateBlocked("The observed frames for \(missed.roleID) do not show \(shots) long enough. Enter the frames of \(shots) in the film review.")
    }

    /// The one record that binds the current review of a film input and its cut checks.
    nonisolated static func inputHeadPath(_ fingerprint: String) throws -> String {
        guard fingerprint.count == 64, fingerprint.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { throw changed() }
        return "reviews/sequence/by-input/" + fingerprint + ".v2.json"
    }

    nonisolated private static func readInputHead(_ fingerprint: String, projectID: String, dataRoot: URL) throws -> InputReviewHead? {
        let path = try inputHeadPath(fingerprint)
        guard FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(path).path) else { return nil }
        let head = try PlanningWriterIO.read(InputReviewHead.self, at: path, dataRoot: dataRoot)
        let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(head.review.sha256, at: head.review.path, dataRoot: dataRoot))
        let review = try JSONDecoder().decode(ProductionSequenceReviewV2.self, from: bytes)
        guard head.projectID == projectID, head.inputFingerprint == fingerprint,
              review.projectID == projectID, review.inputFingerprint == fingerprint,
              head.review == archiveReference(bytes) else { throw changed() }
        return head
    }

    /// The latest archived review of a film input, also when an older head was restored.
    nonisolated private static func newestReview(fingerprint: String, projectID: String, dataRoot: URL) throws
        -> (review: ProductionSequenceReviewV2, reference: CanonicalArtifactReferenceV1)? {
        let directory = "reviews/sequence/archive"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dataRoot.appendingPathComponent(directory).path)) ?? []
        var records: [(review: ProductionSequenceReviewV2, reference: CanonicalArtifactReferenceV1)] = []
        for name in names {
            try Task.checkCancellation()
            let path = directory + "/" + name
            guard let bytes = try? Data(contentsOf: ProjectLocalFile.resolve(path, dataRoot: dataRoot)), archiveReference(bytes).path == path,
                  let review = try? JSONDecoder().decode(ProductionSequenceReviewV2.self, from: bytes),
                  review.projectID == projectID, review.inputFingerprint == fingerprint else { continue }
            records.append((review, archiveReference(bytes)))
        }
        let superseded = Set(records.compactMap { $0.review.supersedes?.sha256 })
        return records.filter { !superseded.contains($0.reference.sha256) }.max { $0.review.reviewedAt < $1.review.reviewedAt }
    }

    nonisolated private static func requireInputHead(review: ProductionSequenceReviewV2, bytes: Data, dataRoot: URL) throws {
        guard let head = try readInputHead(review.inputFingerprint, projectID: review.projectID, dataRoot: dataRoot),
              head.review == archiveReference(bytes) else { throw changed() }
    }

    nonisolated private static func requireRetainedObservations(previous: ProductionSequenceReviewV2, current: ProductionSequenceReviewV2) throws {
        guard previous.projectID == current.projectID, previous.inputFingerprint == current.inputFingerprint,
              previous.edl.sha256 == current.edl.sha256 else { throw changed() }
        for finding in previous.findings where finding.severity == .blocking {
            guard current.findings.contains(finding) else {
                throw GateBlocked("Keep the recorded blocking finding. Describe its resolution after inspecting the current film.")
            }
        }
        for failed in previous.musicCoverage where !failed.visible {
            guard let observed = current.musicCoverage.first(where: { $0.id == failed.id }),
                  !observed.visible || observed.evidence != failed.evidence else {
                throw GateBlocked("Describe the newly observed musical role before confirming its visibility.")
            }
        }
    }

    nonisolated private static func requireReviewHistory(_ review: ProductionSequenceReviewV2, dataRoot: URL) throws {
        var current = review
        var visited = Set<String>()
        while let reference = current.supersedes {
            try Task.checkCancellation()
            guard visited.insert(reference.sha256).inserted else { throw changed() }
            let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot))
            guard archiveReference(bytes) == reference else { throw changed() }
            let previous = try JSONDecoder().decode(ProductionSequenceReviewV2.self, from: bytes)
            try requireRetainedObservations(previous: previous, current: current)
            current = previous
        }
    }

    nonisolated private static func readInputs(dataRoot: URL, timeline: Timeline, resolver: MediaResolver, sourceOrigins: [SourceSnapshot]? = nil,
                                               assembly verifiedAssembly: PipelineProductionAssemblyWriter.Verified? = nil) throws -> Inputs {
        let home = FrameInventory.projectHome(of: dataRoot)
        guard let trusted = resolver.trustedProductionDeclaration else { throw GateBlocked("Reopen the project to restore its trusted production workflow.") }
        _ = try ProjectPackGate.requireMutation(projectURL: home, declaredPack: trusted.packName,
            declaredBinding: trusted.binding, declaredProductionContract: trusted.productionContract)
        guard let workflow = try PhaseContractRuntime.resolveWorkflow(dataRoot: dataRoot, expectedPack: trusted.binding,
            expectedProductionContract: trusted.productionContract) else { throw changed() }
        let gates = try YAMLArtifactStore(dataRoot: dataRoot).load(Gates.self, at: PipelineLayout.gatesFile)
        guard gates.get("render").approved else { throw GateBlocked("Complete Render approval before reviewing the finished film.") }
        let registry = PackCatalog.registry(activePack: workflow.packID)
        guard let lineage = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: "render", registry: registry) else { throw changed() }
        try PipelineLineageStore.requireCurrent(phase: "render", snapshot: lineage(dataRoot), dataRoot: dataRoot)
        let projection = try ProductionPlanningLineageV2.projection(dataRoot: dataRoot)
        let verified = try verifiedAssembly ?? PipelineProductionAssemblyWriter.verifyCurrent(dataRoot: dataRoot)
        let assembly = verified.proof
        let mediaIDs = Set(timeline.tracks.flatMap(\.clips).filter { $0.mediaType != .text }.map(\.mediaRef))
        let urls = resolver.expectedURLMap(for: mediaIDs)
        let sourceFence = try SourceFileFence.capture(Array(urls.values))
        try PipelineProductionAssemblyWriter.requireExportTimeline(verified, dataRoot: dataRoot, timeline: timeline, mediaURLs: urls)
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot)
        let output = try ProductionPlanAssemblyV1.outputInterval(proof: assembly, timing: board.timing)
        let frameRate = Int64(timeline.fps).multipliedReportingOverflow(by: assembly.timebase.fpsDenominator)
        guard timeline.fps > 0, !frameRate.overflow, frameRate.partialValue == assembly.timebase.fpsNumerator,
              let frames = Int(exactly: try ProductionPlanAssemblyV1.coveringFrameCount(for: output.durationTicks, timebase: assembly.timebase)) else { throw changed() }
        let startFrame = try ProductionPlanAssemblyV1.frameIndex(for: output.startTicks, timebase: assembly.timebase)
        let outputEndFrame = startFrame.addingReportingOverflow(Int64(frames))
        guard !outputEndFrame.overflow, let firstFrame = Int(exactly: startFrame),
              let endFrame = Int(exactly: outputEndFrame.partialValue) else { throw changed() }
        var refs = verified.references
        let musicRequirements: [ProductionMusicCoverageRequirementV2]
        if workflow.packID == "musicvideo" {
            let music = try MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: dataRoot)
            musicRequirements = try ProductionMusicCoverageRequirementV2.requirements(for: music)
            refs += music.artifactReferences
            refs.append(try PlanningWriterIO.reference(MusicvideoProductionExtensionV2.path(revision: projection.header.revision),
                id: MusicvideoProductionExtensionV2.artifactID, role: "musicvideo.production", dataRoot: dataRoot))
        } else { musicRequirements = [] }
        var sourceByMedia: [String: CanonicalArtifactReferenceV1] = [:]
        var sourceSnapshots: [SourceSnapshot] = []
        for id in mediaIDs.sorted() {
            guard let url = urls[id] else { throw GateBlocked("Restore all offline media before reviewing the film.") }
            let actual = url.standardizedFileURL.resolvingSymlinksInPath()
            guard try actual.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw changed() }
            let sha = try FileDigest.sha256(of: actual)
            let identity: String
            if let original = sourceOrigins?.first(where: { $0.mediaID == id }),
               actual == dataRoot.appendingPathComponent(original.frozen.path).standardizedFileURL.resolvingSymlinksInPath(),
               sha == original.frozen.sha256 {
                identity = original.originIdentity
            } else { identity = originIdentity(url: actual, dataRoot: dataRoot) }
            let ext = actual.pathExtension.lowercased()
            guard ext.count <= 16, ext.allSatisfy({ $0.isLetter || $0.isNumber }) else { throw changed() }
            let path = "reviews/sequence/sources/" + sha + "/source" + (ext.isEmpty ? "" : "." + ext)
            let reference = CanonicalArtifactReferenceV1(id: "film-media-" + FileDigest.sha256(of: Data(id.utf8)),
                role: "host.sequence-source", path: path, sha256: sha)
            let source = SourceSnapshot(schema: "native-film-source-snapshot/v2", projectID: projection.header.projectID,
                mediaID: id, originalFilename: resolver.interchangeFilename(for: id), originIdentity: identity, frozen: reference)
            sourceSnapshots.append(source)
            sourceByMedia[id] = reference
            refs += [reference, try source.receipt]
        }
        let assemblyRef = try PlanningWriterIO.reference(ProductionPlanAssemblyProofV1.relativePath,
            id: "film-assembly", role: "core.production-assembly", dataRoot: dataRoot)
        let projectionRef = try PlanningWriterIO.reference(ProductionPlanProjectionV1.versionPath(projection.header.revision),
            id: "film-projection", role: "core.production-plan", dataRoot: dataRoot)
        refs += [assemblyRef, projectionRef]
        let timelineSHA = try timelineHash(timeline)
        let placed = Dictionary(uniqueKeysWithValues: assembly.placements.map { ($0.clipID, $0) })
        var clips: [ProductionSequenceEDLV2.Clip] = []
        var cuts = Set<Int>()
        for track in timeline.tracks {
            for clip in track.clips {
                guard clip.startFrame >= 0, clip.durationFrames > 0, clip.trimStartFrame >= 0,
                      clip.speed.isFinite, clip.speed > 0 else { throw GateBlocked("Repair empty or invalid timeline clips before reviewing the film.") }
                let source = clip.mediaType == .text ? nil : sourceByMedia[clip.mediaRef]
                guard clip.mediaType == .text || source != nil else { throw changed() }
                let placement = placed[clip.id]
                let shotID: String?
                if let placement, let source, source.sha256 == placement.output.sha256 { shotID = placement.shotID }
                else { shotID = nil }
                clips.append(.init(trackID: track.id, clipID: clip.id, shotID: shotID, mediaID: source == nil ? nil : clip.mediaRef,
                    source: source, startFrame: clip.startFrame, durationFrames: clip.durationFrames, sourceStartFrame: clip.trimStartFrame, speed: clip.speed))
                if !track.hidden && clip.mediaType.isVisual && (clip.opacity > 0 || clip.opacityTrack != nil) {
                    for edge in [clip.startFrame, clip.endFrame] where edge > firstFrame && edge < endFrame { cuts.insert(edge - firstFrame) }
                }
            }
        }
        guard !clips.isEmpty else { throw GateBlocked("Add the intended film to the timeline before reviewing it.") }
        let edl = ProductionSequenceEDLV2(projectID: projection.header.projectID, timelineSHA256: timelineSHA,
            timebase: assembly.timebase, outputStartTicks: output.startTicks, outputDurationTicks: output.durationTicks,
            clips: clips, cutFrames: cuts.sorted())
        refs = try unique(refs)
        let fingerprintBytes = try PlanningWriterIO.json(refs) + PlanningWriterIO.json(edl)
        let fingerprint = FileDigest.sha256(of: fingerprintBytes)
        let soundtrackEnd: Int64?
        if workflow.packID == "musicvideo", let audio = assembly.audio {
            let end = audio.startTicks.addingReportingOverflow(audio.durationTicks)
            let outputEnd = output.startTicks.addingReportingOverflow(output.durationTicks)
            guard !end.overflow, !outputEnd.overflow else { throw changed() }
            let relative = min(end.partialValue, outputEnd.partialValue) - output.startTicks
            soundtrackEnd = relative > 0 ? relative : nil
        } else { soundtrackEnd = nil }
        var visibleShotFrames: [String: [Range<Int>]] = [:]
        if !musicRequirements.isEmpty {
            let shots = Dictionary(clips.compactMap { clip in clip.shotID.map { (clip.clipID, $0) } }, uniquingKeysWith: { first, _ in first })
            let pictures = timeline.tracks.filter { !$0.hidden }.flatMap(\.clips).filter { $0.mediaType == .video || $0.mediaType == .image }
            let opaque = Set(pictures.filter { clip in urls[clip.mediaRef].map { isOpaque($0, type: clip.mediaType) } ?? false }.map(\.mediaRef))
            visibleShotFrames = Self.visibleShotFrames(timeline: timeline, shotIDs: shots, opaqueMedia: opaque, film: firstFrame..<endFrame)
        }
        let assembled = Dictionary(uniqueKeysWithValues: verified.receipt.tracks.flatMap(\.clips).map { ($0.id, $0) })
        let picture = ProductionVisiblePicture(timeline: timeline,
            shotID: { ProductionCutScope.shotID(of: $0, sourceSHA256: sourceByMedia[$0.mediaRef]?.sha256,
                placements: assembly.placements, assembled: assembled) },
            isOpaqueImage: { urls[$0.mediaRef].map(ProductionVisiblePicture.isOpaqueImage) ?? true })
        let cutScope: ProductionCutScope?
        if try ProductionKnowledgePinStoreV1.revision(dataRoot: dataRoot).appliesEvidenceDoctrine {
            let range = firstFrame..<endFrame, fps = Double(timeline.fps)
            let usedSeconds = picture.usedSource(in: range).mapValues { used in used.map { ($0.lowerBound / fps)..<($0.upperBound / fps) } }
            // A multicam edit chooses between parallel cameras, so no single camera has to keep its whole action.
            let expected = projection.mode == .multicam ? [] : ProductionLostResult.expected(assembly.placements,
                timeline: timeline, sourceSHA256: { sourceByMedia[$0.mediaRef]?.sha256 })
            cutScope = ProductionCutScope(cuts: picture.cuts(in: range),
                mirrored: picture.mirrored(in: range, shotIDs: Set(projection.shots.filter { $0.sourceMode != .imported }.map(\.id))),
                lostResults: try ProductionLostResult.find(used: usedSeconds, placements: expected,
                    shotIDs: projection.shots.map(\.id), fps: timeline.fps, dataRoot: dataRoot),
                plan: try SceneContinuityPlanStoreV1.loadIfPresent(dataRoot: dataRoot))
        } else { cutScope = nil }
        try sourceFence.requireUnchanged()
        return Inputs(projectID: projection.header.projectID, fingerprint: fingerprint, assembly: assemblyRef,
            projection: projectionRef, references: refs, sources: sourceSnapshots, edl: edl, shotIDs: projection.shots.map(\.id), durationFrames: frames, soundtrackEndTicks: soundtrackEnd, musicRequirements: musicRequirements,
            visibleShotFrames: visibleShotFrames, picture: picture, cutScope: cutScope)
    }

    /// The film frames in which the picture of each placed shot can be seen, relative to the film start.
    nonisolated static func visibleShotFrames(timeline: Timeline, shotIDs: [String: String], opaqueMedia: Set<String>,
                                              film: Range<Int>) -> [String: [Range<Int>]] {
        var result: [String: [Range<Int>]] = [:]
        var above: [Clip] = []
        let canvas = CGSize(width: timeline.width, height: timeline.height)
        // The first track is the topmost picture.
        for track in timeline.tracks where !track.hidden {
            for clip in track.clips where clip.mediaType.isVisual {
                guard let shotID = shotIDs[clip.id] else { continue }
                let covers = above.filter { $0.startFrame < clip.endFrame && $0.endFrame > clip.startFrame }
                var start: Int?
                let end = min(clip.endFrame, film.upperBound)
                for frame in max(clip.startFrame, film.lowerBound)..<max(end, clip.startFrame, film.lowerBound) {
                    let visible = isSeen(clip, under: covers, at: frame, canvas: canvas)
                    if visible { start = start ?? frame }
                    else if let first = start {
                        result[shotID, default: []].append(first - film.lowerBound..<frame - film.lowerBound)
                        start = nil
                    }
                }
                if let start { result[shotID, default: []].append(start - film.lowerBound..<end - film.lowerBound) }
            }
            above += track.clips.filter { ($0.mediaType == .video || $0.mediaType == .image) && opaqueMedia.contains($0.mediaRef) }
        }
        return result
    }

    nonisolated private static func isSeen(_ clip: Clip, under covers: [Clip], at frame: Int, canvas: CGSize) -> Bool {
        clip.opacityAt(frame: frame) > 0 && isUncovered(clip, under: covers, at: frame, canvas: canvas)
    }

    /// Whether any of the clip's picture lies inside the canvas and outside the opaque pictures above it.
    nonisolated static func isUncovered(_ clip: Clip, under covers: [Clip], at frame: Int, canvas: CGSize) -> Bool {
        let picture = PictureArea(clip, at: frame, canvas: canvas)
        guard picture.area > 1 else { return false }
        var uncovered = [picture]
        for cover in covers where hidesPicturesBelow(cover, at: frame) {
            let hidden = PictureArea(cover, at: frame, canvas: canvas)
            uncovered = uncovered.flatMap { $0.subtracting(hidden) }
            if uncovered.isEmpty { return false }
        }
        // A rounding edge along a cover shows nothing of the shot.
        return uncovered.reduce(0) { $0 + $1.area } > max(1, picture.area * 0.01)
    }

    /// Only a certainly opaque picture counts, so a logo with alpha or a keyed layer never removes a shot.
    nonisolated static func hidesPicturesBelow(_ clip: Clip, at frame: Int) -> Bool {
        clip.contains(timelineFrame: frame) && clip.opacityAt(frame: frame) >= 1 && clip.blendMode == .normal
            && !(clip.effects ?? []).contains(where: { $0.enabled && $0.type == "key.chroma" })
    }

    /// A convex part of the canvas, in canvas pixels.
    struct PictureArea {
        private let points: [CGPoint]

        /// Where the renderer places the cropped and transformed picture, cut off at the canvas edges.
        init(_ clip: Clip, at frame: Int, canvas: CGSize) {
            let crop = clip.cropAt(frame: frame)
            var transform = clip.transformAt(frame: frame)
            transform.flipHorizontal = clip.transform.flipHorizontal
            transform.flipVertical = clip.transform.flipVertical
            let placement = CompositionBuilder.affineTransform(for: transform, natSize: canvas, renderSize: canvas)
            let left = CGFloat(crop.left) * canvas.width, right = CGFloat(1 - crop.right) * canvas.width
            let top = CGFloat(crop.top) * canvas.height, bottom = CGFloat(1 - crop.bottom) * canvas.height
            var picture = [CGPoint(x: left, y: top), CGPoint(x: right, y: top), CGPoint(x: right, y: bottom), CGPoint(x: left, y: bottom)]
                .map { $0.applying(placement) }
            // A mirrored picture runs the other way around.
            if Self.signedArea(picture) < 0 { picture.reverse() }
            let edges = [CGPoint(x: 0, y: 0), CGPoint(x: canvas.width, y: 0), CGPoint(x: canvas.width, y: canvas.height), CGPoint(x: 0, y: canvas.height)]
            for index in edges.indices {
                picture = Self.cut(picture, from: edges[index], to: edges[(index + 1) % edges.count], inside: true)
            }
            points = picture
        }

        private init(points: [CGPoint]) { self.points = points }

        var area: CGFloat { Self.signedArea(points) }

        /// True when no more than a rounding edge of the canvas stays open.
        static func fills(_ clip: Clip, at frame: Int, canvas: CGSize) -> Bool {
            PictureArea(clip, at: frame, canvas: canvas).area >= canvas.width * canvas.height * 0.996
        }

        /// What `other` leaves open, in convex parts.
        func subtracting(_ other: PictureArea) -> [PictureArea] {
            guard other.area > 0 else { return [self] }
            var parts: [PictureArea] = []
            var rest = points
            for index in other.points.indices {
                let from = other.points[index], to = other.points[(index + 1) % other.points.count]
                let outside = PictureArea(points: Self.cut(rest, from: from, to: to, inside: false))
                if outside.area > 0 { parts.append(outside) }
                rest = Self.cut(rest, from: from, to: to, inside: true)
            }
            return parts
        }

        private static func signedArea(_ points: [CGPoint]) -> CGFloat {
            guard points.count > 2 else { return 0 }
            var sum: CGFloat = 0
            for index in points.indices {
                let a = points[index], b = points[(index + 1) % points.count]
                sum += a.x * b.y - b.x * a.y
            }
            return sum / 2
        }

        /// The part of a convex polygon on one side of the line through `from` and `to`.
        private static func cut(_ points: [CGPoint], from: CGPoint, to: CGPoint, inside: Bool) -> [CGPoint] {
            func side(_ point: CGPoint) -> CGFloat {
                let value = (to.x - from.x) * (point.y - from.y) - (to.y - from.y) * (point.x - from.x)
                return inside ? value : -value
            }
            var result: [CGPoint] = []
            for index in points.indices {
                let a = points[index], b = points[(index + 1) % points.count]
                let sideA = side(a), sideB = side(b)
                if sideA >= 0 { result.append(a) }
                if (sideA > 0 && sideB < 0) || (sideA < 0 && sideB > 0) {
                    let t = sideA / (sideA - sideB)
                    result.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                }
            }
            return result
        }
    }

    nonisolated private static func isOpaque(_ url: URL, type: ClipType) -> Bool {
        if type == .image {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return false }
            return properties[kCGImagePropertyHasAlpha] as? Bool != true
        }
        guard let format = AVURLAsset(url: url).tracks(withMediaType: .video).first?.formatDescriptions.first,
              CFGetTypeID(format as CFTypeRef) == CMFormatDescriptionGetTypeID() else { return false }
        return CMFormatDescriptionGetExtension(format as! CMFormatDescription,
            extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel) as? Bool != true
    }

    nonisolated static func expectsAudibleAudio(timeline: Timeline, outputStartTicks: Int64, outputDurationTicks: Int64,
                                               timebase: RationalTimebaseV1) -> Bool {
        let start = CMTime(value: outputStartTicks, timescale: Int32(timebase.ticksPerSecond))
        let end = CMTimeAdd(start, CMTime(value: outputDurationTicks, timescale: Int32(timebase.ticksPerSecond)))
        return timeline.tracks.contains { track in
            track.type == .audio && !track.muted && track.clips.contains { clip in
                clip.volume > 0 && CMTimeCompare(CMTime(value: Int64(clip.startFrame), timescale: Int32(timeline.fps)), end) < 0
                    && CMTimeCompare(CMTime(value: Int64(clip.endFrame), timescale: Int32(timeline.fps)), start) > 0
            }
        }
    }

    nonisolated private static func originIdentity(url: URL, dataRoot: URL) -> String {
        let actual = url.standardizedFileURL.resolvingSymlinksInPath()
        let home = FrameInventory.projectHome(of: dataRoot).standardizedFileURL
        let root = dataRoot.standardizedFileURL
        if actual.path.hasPrefix(root.path + "/") { return "pipeline:" + String(actual.path.dropFirst(root.path.count + 1)) }
        if actual.path.hasPrefix(home.path + "/") { return "project:" + String(actual.path.dropFirst(home.path.count + 1)) }
        return "external:" + actual.path
    }

    nonisolated private static func rebase(resolver: MediaResolver, timeline: Timeline, from root: URL, to staging: URL) throws -> MediaResolver {
        let input = try readInputs(dataRoot: root, timeline: timeline, resolver: resolver)
        let urls = try Dictionary(uniqueKeysWithValues: input.sources.map {
            ($0.mediaID, try ProjectLocalFile.requireHash($0.frozen.sha256, at: $0.frozen.path, dataRoot: staging))
        })
        return resolver.snapshot(overriding: urls)
    }

    nonisolated private static func requireSourceSnapshots(_ sources: [SourceSnapshot], dataRoot: URL) throws {
        for source in sources {
            _ = try ProjectLocalFile.requireHash(source.frozen.sha256, at: source.frozen.path, dataRoot: dataRoot)
            let receipt = try source.receipt
            let bytes = try Data(contentsOf: ProjectLocalFile.requireHash(receipt.sha256, at: receipt.path, dataRoot: dataRoot))
            guard try JSONDecoder().decode(SourceSnapshot.self, from: bytes) == source else { throw changed() }
        }
    }

    nonisolated private static func requireSnapshotFiles(_ value: Snapshot, dataRoot: URL) throws {
        for reference in [value.timeline, value.edl, value.reel] {
            _ = try ProjectLocalFile.requireHash(reference.sha256, at: reference.path, dataRoot: dataRoot)
        }
        guard value.timeline.sha256 == value.input.edl.timelineSHA256,
              try PlanningWriterIO.read(ProductionSequenceEDLV2.self, at: value.edl.path, dataRoot: dataRoot) == value.input.edl else { throw changed() }
    }

    nonisolated private static func nativeFinding(_ finding: SequenceReviewFindingV1) -> SequenceReviewFindingV1 {
        .init(id: finding.id, scope: finding.scope, category: finding.category, severity: finding.severity,
            shotIDs: finding.shotIDs, startFrame: finding.startFrame, endFrame: finding.endFrame, evidence: finding.evidence,
            recommendedAction: finding.recommendedAction, provenance: .init(kind: .nativeUser, reviewerID: "native-sequence-review"))
    }

    nonisolated private static func archiveReference(_ bytes: Data) -> CanonicalArtifactReferenceV1 {
        PlanningWriterIO.reference("reviews/sequence/archive/" + FileDigest.sha256(of: bytes) + ".v2.json",
            id: "production-film-review", role: "host.production-sequence-review", bytes: bytes)
    }

    nonisolated private static func writeImmutable(_ bytes: Data, reference: CanonicalArtifactReferenceV1, dataRoot: URL) throws {
        _ = try ProjectLocalFile.ensureDirectory((reference.path as NSString).deletingLastPathComponent, dataRoot: dataRoot)
        let destination = dataRoot.appendingPathComponent(reference.path)
        if FileManager.default.fileExists(atPath: destination.path) {
            guard try Data(contentsOf: destination) == bytes else { throw changed() }
        } else { try bytes.write(to: destination, options: .atomic) }
    }

    nonisolated private static func unique(_ refs: [CanonicalArtifactReferenceV1]) throws -> [CanonicalArtifactReferenceV1] {
        var result: [String: CanonicalArtifactReferenceV1] = [:]
        for ref in refs {
            if let previous = result[ref.path] { guard previous.sha256 == ref.sha256 else { throw changed() } }
            else { result[ref.path] = ref }
        }
        return result.values.sorted { $0.path < $1.path }
    }

    nonisolated private static func timelineHash(_ timeline: Timeline) throws -> String { FileDigest.sha256(of: try PlanningWriterIO.json(timeline)) }
    nonisolated private static func seconds(_ time: CMTime) -> String { String(format: "%.4f s", time.seconds) }
    nonisolated private static func changed() -> GateBlocked { GateBlocked("The film, its production sources or its output range changed. Build and review the current film again.") }
    nonisolated private static func background<Value: Sendable>(_ operation: @escaping @Sendable () throws -> Value) async throws -> Value {
        let task = Task.detached(priority: .userInitiated) { try Task.checkCancellation(); return try operation() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
