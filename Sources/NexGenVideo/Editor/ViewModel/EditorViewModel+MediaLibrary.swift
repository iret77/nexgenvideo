import AppKit
import AVFoundation
import CryptoKit

enum MediaPanelItemKey {
    static let folderPrefix = "folder-"

    static func folder(_ id: String) -> String {
        folderPrefix + id
    }

    static func folderId(from key: String) -> String? {
        guard key.hasPrefix(folderPrefix) else { return nil }
        return String(key.dropFirst(folderPrefix.count))
    }
}

private struct MediaImportPlan: Sendable {
    enum Parent: Sendable {
        case existingFolderId(String?)
        case plannedFolder(Int)
    }

    struct Folder: Sendable {
        let name: String
        let parent: Parent
    }

    struct File: Sendable {
        let url: URL
        let type: ClipType
        let name: String
        let parent: Parent
        let storageExtension: String?
    }

    var folders: [Folder] = []
    var files: [File] = []
    var rejectedUnsupportedNames: [String] = []
    var rejectedLottieNames: [String] = []
    var scanFailure: MediaImportError?
}

private enum MediaImportMode: Sendable {
    case register(folderId: String?)
    case copyOnly(type: ClipType?, fileExtension: String?)

    var folderId: String? {
        switch self {
        case .register(let folderId): folderId
        case .copyOnly(_, _): nil
        }
    }

    var typeOverride: ClipType? {
        guard case .copyOnly(let type, _) = self else { return nil }
        return type
    }

    var fileExtensionOverride: String? {
        guard case .copyOnly(_, let fileExtension) = self else { return nil }
        return fileExtension
    }
}

private enum MediaImportScanner {
    struct Root: Sendable {
        let url: URL
        let parentFolderId: String?
        let typeOverride: ClipType?
        let fileExtensionOverride: String?
    }

    static func scan(roots: [Root]) -> MediaImportPlan {
        var plan = MediaImportPlan()
        var visitedDirectories: Set<String> = []
        for root in roots {
            if Task.isCancelled {
                plan.scanFailure = .cancelled
                break
            }
            guard plan.scanFailure == nil else { break }
            let parent = MediaImportPlan.Parent.existingFolderId(root.parentFolderId)
            if isDirectory(root.url) {
                scanFolder(
                    at: root.url,
                    parent: parent,
                    visitedDirectories: &visitedDirectories,
                    into: &plan
                )
            } else {
                scanFile(
                    at: root.url,
                    parent: parent,
                    isRootItem: true,
                    typeOverride: root.typeOverride,
                    fileExtensionOverride: root.fileExtensionOverride,
                    into: &plan
                )
            }
        }
        return plan
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    private static func scan(
        entries: [URL],
        parent: MediaImportPlan.Parent,
        visitedDirectories: inout Set<String>,
        into plan: inout MediaImportPlan
    ) {
        let sorted = entries.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for entry in sorted {
            if Task.isCancelled {
                plan.scanFailure = .cancelled
                break
            }
            guard plan.scanFailure == nil else { break }
            if isDirectory(entry) {
                scanFolder(
                    at: entry,
                    parent: parent,
                    visitedDirectories: &visitedDirectories,
                    into: &plan
                )
            } else {
                scanFile(
                    at: entry,
                    parent: parent,
                    isRootItem: false,
                    typeOverride: nil,
                    fileExtensionOverride: nil,
                    into: &plan
                )
            }
        }
    }

    private static func scanFolder(
        at url: URL,
        parent: MediaImportPlan.Parent,
        visitedDirectories: inout Set<String>,
        into plan: inout MediaImportPlan
    ) {
        guard !Task.isCancelled else {
            plan.scanFailure = .cancelled
            return
        }
        let identity = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard visitedDirectories.insert(identity).inserted else { return }
        let entries: [URL]
        do {
            entries = try directoryEntries(at: url)
        } catch {
            plan.scanFailure = .folderUnreadable(url.lastPathComponent, error.localizedDescription)
            return
        }
        let folderIndex = plan.folders.count
        plan.folders.append(.init(name: url.lastPathComponent, parent: parent))
        scan(
            entries: entries,
            parent: .plannedFolder(folderIndex),
            visitedDirectories: &visitedDirectories,
            into: &plan
        )
    }

    private static func directoryEntries(at url: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )
    }

    private static func scanFile(
        at url: URL,
        parent: MediaImportPlan.Parent,
        isRootItem: Bool,
        typeOverride: ClipType?,
        fileExtensionOverride: String?,
        into plan: inout MediaImportPlan
    ) {
        guard !Task.isCancelled else {
            plan.scanFailure = .cancelled
            return
        }
        guard let type = typeOverride
            ?? ClipType(fileExtension: url.pathExtension.lowercased()) else {
            if isRootItem { plan.rejectedUnsupportedNames.append(url.lastPathComponent) }
            return
        }
        if type == .lottie, !LottieVideoGenerator.isLottie(at: url) {
            plan.rejectedLottieNames.append(url.lastPathComponent)
            return
        }
        plan.files.append(.init(
            url: url,
            type: type,
            name: url.deletingPathExtension().lastPathComponent,
            parent: parent,
            storageExtension: fileExtensionOverride
        ))
    }
}

enum MediaImportError: LocalizedError, Equatable, Sendable {
    case projectMustBeSaved
    case projectChanged
    case destinationChanged
    case unsupportedFile(String)
    case invalidLottie(String)
    case invalidSubtitle(String, String)
    case sourceUnavailable(String)
    case sourceNotFile(String)
    case folderUnreadable(String, String)
    case prepareFailed(String)
    case copyFailed(String, String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .projectMustBeSaved:
            "Save the project before importing media."
        case .projectChanged:
            "The project changed during media import. Import again."
        case .destinationChanged:
            "The destination folder was removed. Choose a folder and import again."
        case .unsupportedFile(let name):
            "Can't import \"\(name)\" — unsupported file type."
        case .invalidLottie(let name):
            "Can't import \"\(name)\" — not a Lottie animation."
        case .invalidSubtitle(let name, let reason):
            "Can't import \"\(name)\" — \(reason)"
        case .sourceUnavailable(let name):
            "Can't import \"\(name)\" — the file is unavailable."
        case .sourceNotFile(let name):
            "Can't import \"\(name)\" — choose a file, not a folder."
        case .folderUnreadable(let name, let detail):
            "Can't import folder \"\(name)\" — its contents couldn't be read: \(detail)"
        case .prepareFailed(let detail):
            "Can't import media — the project media folder couldn't be prepared: \(detail)"
        case .copyFailed(let name, let detail):
            "Can't import \"\(name)\" — it couldn't be copied into the project: \(detail)"
        case .cancelled:
            "Media import canceled."
        }
    }
}

struct DurableMediaCopy: Sendable {
    let url: URL
    let created: Bool
    let digest: String
}

private struct PreparedMediaImport: Sendable {
    struct File: Sendable {
        let source: MediaImportPlan.File
        let url: URL
    }

    let files: [File]
    let createdURLs: [URL]
}

enum DurableMediaStore {
    private static let chunkBytes = 4 * 1024 * 1024
    @TaskLocal static var copyChunkObserver: (@Sendable (URL) async -> Void)?

    static func digest(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: chunkBytes), !data.isEmpty {
            if Task.isCancelled { throw CancellationError() }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func copy(
        _ fileURL: URL,
        into mediaDirectory: URL,
        reusableByDigest: [String: URL],
        fileExtension: String? = nil
    ) async throws -> DurableMediaCopy {
        let fm = FileManager.default
        let source = fileURL.standardizedFileURL.resolvingSymlinksInPath()
        let requestedMedia = mediaDirectory.standardizedFileURL
        let projectMedia = requestedMedia.resolvingSymlinksInPath()
        guard projectMedia.path == requestedMedia.path else {
            throw MediaImportError.prepareFailed(
                "the project media folder resolves outside its expected location"
            )
        }
        let values: URLResourceValues
        do {
            values = try source.resourceValues(forKeys: [.isRegularFileKey])
        } catch {
            throw MediaImportError.sourceUnavailable(fileURL.lastPathComponent)
        }
        guard values.isRegularFile == true else {
            throw MediaImportError.sourceNotFile(fileURL.lastPathComponent)
        }
        if source.path == projectMedia.path || source.path.hasPrefix(projectMedia.path + "/") {
            do {
                return DurableMediaCopy(
                    url: source,
                    created: false,
                    digest: try digest(of: source)
                )
            } catch is CancellationError {
                throw MediaImportError.cancelled
            } catch {
                throw MediaImportError.copyFailed(
                    fileURL.lastPathComponent,
                    error.localizedDescription
                )
            }
        }

        let staging = projectMedia.appendingPathComponent(
            ".import-\(UUID().uuidString).partial",
            isDirectory: false
        )
        guard fm.createFile(atPath: staging.path, contents: nil) else {
            throw MediaImportError.copyFailed(
                fileURL.lastPathComponent,
                "the staging file couldn't be created"
            )
        }
        var completed = false
        defer {
            if !completed { try? fm.removeItem(at: staging) }
        }

        do {
            let input = try FileHandle(forReadingFrom: source)
            let output = try FileHandle(forWritingTo: staging)
            defer {
                try? input.close()
                try? output.close()
            }
            var hasher = SHA256()
            while let data = try input.read(upToCount: chunkBytes), !data.isEmpty {
                await Task.yield()
                try Task.checkCancellation()
                hasher.update(data: data)
                try output.write(contentsOf: data)
                await copyChunkObserver?(staging)
            }
            try output.synchronize()
            let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            if let reusable = reusableByDigest[digest] {
                let normalizedReusable = reusable.standardizedFileURL
                let resolvedReusable = normalizedReusable.resolvingSymlinksInPath()
                if resolvedReusable.path == normalizedReusable.path,
                   resolvedReusable.path.hasPrefix(projectMedia.path + "/"),
                   fm.fileExists(atPath: resolvedReusable.path),
                   try Self.matchesDigest(digest, at: resolvedReusable) {
                    try fm.removeItem(at: staging)
                    completed = true
                    return DurableMediaCopy(
                        url: resolvedReusable,
                        created: false,
                        digest: digest
                    )
                }
            }

            let ext = (fileExtension ?? fileURL.pathExtension).lowercased()
            let filename = ext.isEmpty ? digest : "\(digest).\(ext)"
            let destination = projectMedia.appendingPathComponent(filename)
            if fm.fileExists(atPath: destination.path) {
                guard destination.standardizedFileURL.resolvingSymlinksInPath().path
                    == destination.standardizedFileURL.path else {
                    throw MediaImportError.copyFailed(
                        fileURL.lastPathComponent,
                        "the content-addressed destination is a symbolic link"
                    )
                }
                guard try Self.digest(of: destination) == digest else {
                    throw MediaImportError.copyFailed(
                        fileURL.lastPathComponent,
                        "the content-addressed destination is corrupt"
                    )
                }
                try fm.removeItem(at: staging)
                completed = true
                return DurableMediaCopy(url: destination, created: false, digest: digest)
            }
            do {
                try fm.moveItem(at: staging, to: destination)
            } catch {
                guard destination.standardizedFileURL.resolvingSymlinksInPath().path
                        == destination.standardizedFileURL.path,
                      fm.fileExists(atPath: destination.path),
                      try Self.matchesDigest(digest, at: destination) else {
                    throw error
                }
                try fm.removeItem(at: staging)
                completed = true
                return DurableMediaCopy(url: destination, created: false, digest: digest)
            }
            guard destination.standardizedFileURL.resolvingSymlinksInPath().path
                == destination.standardizedFileURL.path else {
                throw MediaImportError.copyFailed(
                    fileURL.lastPathComponent,
                    "the content-addressed destination escaped project storage"
                )
            }
            completed = true
            return DurableMediaCopy(url: destination, created: true, digest: digest)
        } catch is CancellationError {
            throw MediaImportError.cancelled
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.copyFailed(
                fileURL.lastPathComponent,
                error.localizedDescription
            )
        }
    }

    private static func matchesDigest(_ expected: String, at url: URL) throws -> Bool {
        do {
            return try digest(of: url) == expected
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return false
        }
    }
}

private enum MediaImportPreparer {
    typealias Progress = @Sendable (_ completed: Int, _ currentName: String) async -> Void

    static func rollback(
        _ createdURLs: [URL],
        mediaDirectory: URL
    ) {
        let root = mediaDirectory.standardizedFileURL
            .resolvingSymlinksInPath()
        for url in createdURLs.reversed() {
            let target = url.standardizedFileURL
                .resolvingSymlinksInPath()
            guard target.path.hasPrefix(root.path + "/"),
                  (try? target.resourceValues(
                      forKeys: [.isRegularFileKey]
                  ).isRegularFile) == true else {
                continue
            }
            try? FileManager.default.removeItem(at: target)
        }
    }

    static func prepare(
        _ plan: MediaImportPlan,
        mediaDirectory: URL,
        existingMediaURLs: [URL],
        progress: Progress
    ) async throws -> PreparedMediaImport {
        var reusableByDigest: [String: URL] = [:]
        for url in existingMediaURLs {
            if Task.isCancelled { throw MediaImportError.cancelled }
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            if stem.count == 64, stem.allSatisfy(\.isHexDigit) {
                reusableByDigest[stem] = reusableByDigest[stem] ?? url
            }
        }

        var files: [PreparedMediaImport.File] = []
        var createdURLs: [URL] = []
        do {
            for (index, file) in plan.files.enumerated() {
                if Task.isCancelled { throw MediaImportError.cancelled }
                await progress(index, file.name)
                if file.type == .subtitle {
                    do {
                        _ = try await SubtitleFileParser.parseFile(at: file.url)
                    } catch {
                        throw MediaImportError.invalidSubtitle(
                            file.url.lastPathComponent,
                            error.localizedDescription
                        )
                    }
                }
                let copy = try await DurableMediaStore.copy(
                    file.url,
                    into: mediaDirectory,
                    reusableByDigest: reusableByDigest,
                    fileExtension: file.storageExtension
                )
                reusableByDigest[copy.digest] = copy.url
                files.append(.init(source: file, url: copy.url))
                if copy.created { createdURLs.append(copy.url) }
            }
            if Task.isCancelled { throw MediaImportError.cancelled }
            await progress(plan.files.count, "")
            return PreparedMediaImport(files: files, createdURLs: createdURLs)
        } catch {
            rollback(createdURLs, mediaDirectory: mediaDirectory)
            throw error
        }
    }
}

extension EditorViewModel {

    func prepareWorkingMediaDirectory() throws -> URL {
        guard let workingRoot, let key = openWorkingCopyKey else {
            throw MediaImportError.projectMustBeSaved
        }
        let canonicalRoot = workingRoot.standardizedFileURL.resolvingSymlinksInPath()
        let mediaDir = canonicalRoot.appendingPathComponent(
            Project.mediaDirectoryName,
            isDirectory: true
        )
        do {
            try ProjectWorkingCopy.markDirty(key: key)
            try FileManager.default.createDirectory(
                at: mediaDir,
                withIntermediateDirectories: true
            )
            let canonicalMedia = mediaDir.standardizedFileURL.resolvingSymlinksInPath()
            guard canonicalMedia.path == mediaDir.standardizedFileURL.path else {
                throw MediaImportError.prepareFailed(
                    "the project media folder resolves outside its expected location"
                )
            }
            return canonicalMedia
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.prepareFailed(error.localizedDescription)
        }
    }

    func importMediaAsset(_ asset: MediaAsset, skipAppend: Bool = false) {
        if !skipAppend {
            mediaAssets.append(asset)
        }
        let entry = asset.toManifestEntry(projectURL: workingRoot)
        // A retried download finalizes an asset that may already have its entry.
        if let index = mediaManifest.entries.firstIndex(where: { $0.id == asset.id }) {
            mediaManifest.entries[index] = entry
        } else {
            mediaManifest.entries.append(entry)
        }
        Log.project.notice(
            "media imported asset=\(asset.id.prefix(8)) type=\(asset.type.rawValue)",
            telemetry: "Media asset imported",
            data: [
                "assetId": Telemetry.shortId(asset.id),
                "type": asset.type.rawValue,
                "skipAppend": skipAppend,
                "media": mediaAssets.count,
                "manifestEntries": mediaManifest.entries.count
            ]
        )
        onPipelineChanged?()
    }

    /// Resolve a drag pasteboard payload (one `nexgen-asset://<id>` per line).
    func assetsFromDragPayload(_ payload: String) -> [MediaAsset] {
        var seen: Set<String> = []
        return payload.split(separator: "\n").compactMap { line in
            let text = String(line)
            guard let id = MediaTab.assetId(fromDragString: text), seen.insert(id).inserted,
                  let asset = mediaAssets.first(where: { $0.id == id && ($0.type.isPlaceable || $0.type == .subtitle) }) else { return nil }
            if text.contains("#") {
                guard let segment = MediaTab.assetSegment(fromDragString: text),
                      asset.type == .audio || asset.type == .video, asset.duration.isFinite,
                      segment.upperBound <= asset.duration else { return nil }
            }
            return asset
        }
    }

    /// Source-second ranges carried by search-moment drags, keyed by asset id.
    func segmentsFromDragPayload(_ payload: String) -> [String: ClosedRange<Double>] {
        var segments: [String: ClosedRange<Double>] = [:]
        let allowed = Set(assetsFromDragPayload(payload).map(\.id))
        for line in payload.split(separator: "\n") {
            guard let id = MediaTab.assetId(fromDragString: String(line)), allowed.contains(id), segments[id] == nil,
                  let segment = MediaTab.assetSegment(fromDragString: String(line)) else { continue }
            segments[id] = segment
        }
        return segments
    }

    func dismissMediaPanelToast() {
        mediaPanelToast = nil
    }

    func cancelMediaImport() {
        mediaImportCancellationGeneration &+= 1
        mediaImportCancellation?()
        mediaPanelToast = MediaPanelToast(
            message: MediaImportError.cancelled.localizedDescription
        )
    }

    @discardableResult
    func addMediaAsset(from url: URL, folderId: String? = nil) async -> MediaAsset? {
        do {
            return try await addMediaAssetThrowing(from: url, folderId: folderId)
        } catch {
            reportMediaImportFailure(error)
            return nil
        }
    }

    @discardableResult
    func addMediaAssetThrowing(from url: URL, folderId: String? = nil) async throws -> MediaAsset {
        guard ClipType(fileExtension: url.pathExtension.lowercased()) != nil else {
            throw MediaImportError.unsupportedFile(url.lastPathComponent)
        }
        let summary = await importFinderItems([url], into: folderId)
        if let error = summary.importError {
            throw error
        }
        guard let assetID = summary.assetIDs.first,
              let asset = mediaAssets.first(where: { $0.id == assetID }) else {
            throw MediaImportError.copyFailed(
                url.lastPathComponent,
                "the media copy completed but no library asset was registered"
            )
        }
        return asset
    }

    func durableProjectMediaURLs(for fileURLs: [URL]) async throws -> [URL] {
        try await durableProjectMediaCopies(for: fileURLs).urls
    }

    struct DurableMediaCopies: Sendable {
        let urls: [URL]
        let createdURLs: [URL]
        let mediaDirectory: URL?
    }

    func durableProjectMediaCopies(for fileURLs: [URL],
        commit: (@MainActor (DurableMediaCopies) throws -> Void)? = nil
    ) async throws -> DurableMediaCopies {
        let summary = await enqueueMediaImport(
            fileURLs,
            mode: .copyOnly(type: nil, fileExtension: nil),
            commitCopies: commit
        )
        if let error = summary.importError { throw error }
        return DurableMediaCopies(urls: summary.durableURLs, createdURLs: summary.createdURLs,
                                  mediaDirectory: summary.mediaDirectory)
    }

    func discardUnreferencedMediaCopies(_ copies: DurableMediaCopies) {
        guard let directory = copies.mediaDirectory else { return }
        let referenced = Set(mediaAssets.map { $0.url.standardizedFileURL })
        MediaImportPreparer.rollback(copies.createdURLs.filter { !referenced.contains($0.standardizedFileURL) },
                                    mediaDirectory: directory)
    }

    func durableProjectMediaURL(
        for fileURL: URL,
        type: ClipType,
        fileExtension: String
    ) async throws -> URL {
        let summary = await enqueueMediaImport(
            [fileURL],
            mode: .copyOnly(type: type, fileExtension: fileExtension)
        )
        if let error = summary.importError { throw error }
        guard let durableURL = summary.durableURLs.first else {
            throw MediaImportError.copyFailed(
                fileURL.lastPathComponent,
                "the media copy completed without a durable project file"
            )
        }
        return durableURL
    }

    struct MediaImportSummary: Sendable {
        var assetCount: Int
        var folderCount: Int
        var failure: String?
        private(set) var assetIDs: [String]
        fileprivate var importError: MediaImportError?
        fileprivate var durableURLs: [URL]
        fileprivate var createdURLs: [URL]
        fileprivate var mediaDirectory: URL?

        init(
            assetCount: Int,
            folderCount: Int,
            failure: String? = nil,
            assetIDs: [String] = [],
            importError: MediaImportError? = nil,
            durableURLs: [URL] = [],
            createdURLs: [URL] = [],
            mediaDirectory: URL? = nil
        ) {
            self.assetCount = assetCount
            self.folderCount = folderCount
            self.failure = failure ?? importError?.localizedDescription
            self.assetIDs = assetIDs
            self.importError = importError
            self.durableURLs = durableURLs
            self.createdURLs = createdURLs
            self.mediaDirectory = mediaDirectory
        }
    }

    /// Import files and folders from the open panel or a Finder drop as one undo step
    @discardableResult
    func importFinderItems(_ urls: [URL], into folderId: String?) async -> MediaImportSummary {
        await enqueueMediaImport(urls, mode: .register(folderId: folderId))
    }

    private func enqueueMediaImport(
        _ urls: [URL],
        mode: MediaImportMode,
        commitCopies: (@MainActor (DurableMediaCopies) throws -> Void)? = nil
    ) async -> MediaImportSummary {
        let previous = mediaImportTail
        mediaImportSequence &+= 1
        let sequence = mediaImportSequence
        let cancellationGeneration = mediaImportCancellationGeneration
        let destination = MediaLibraryDestination(self, folderID: mode.folderId)
        let task = Task { @MainActor in
            _ = await previous?.value
            guard cancellationGeneration == mediaImportCancellationGeneration,
                  !Task.isCancelled else {
                return MediaImportSummary(
                    assetCount: 0,
                    folderCount: 0,
                    importError: .cancelled
                )
            }
            let summary = await performMediaImport(
                urls,
                mode: mode,
                destination: destination,
                cancellationGeneration: cancellationGeneration
            )
            if summary.importError == nil, let commitCopies {
                let copies = DurableMediaCopies(urls: summary.durableURLs, createdURLs: summary.createdURLs,
                                                mediaDirectory: summary.mediaDirectory)
                do { try commitCopies(copies) }
                catch {
                    discardUnreferencedMediaCopies(copies)
                    return MediaImportSummary(assetCount: 0, folderCount: 0,
                        importError: (error as? MediaImportError) ?? .copyFailed("media", error.localizedDescription))
                }
            }
            return summary
        }
        mediaImportTail = task

        let summary = await task.value
        if mediaImportSequence == sequence {
            mediaImportTail = nil
        }
        return summary
    }

    @discardableResult
    private func performMediaImport(
        _ urls: [URL],
        mode: MediaImportMode,
        destination: MediaLibraryDestination,
        cancellationGeneration: Int
    ) async -> MediaImportSummary {
        do { try destination.validate(self) }
        catch {
            let failure = (error as? MediaImportError) ?? .projectChanged
            reportMediaImportFailure(failure)
            return MediaImportSummary(assetCount: 0, folderCount: 0, importError: failure)
        }
        let operationRoot = destination.root
        let before = mediaLibraryUndoSnapshot()
        let roots = urls.map {
            MediaImportScanner.Root(
                url: $0,
                parentFolderId: mode.folderId,
                typeOverride: mode.typeOverride,
                fileExtensionOverride: mode.fileExtensionOverride
            )
        }

        mediaImportProgress = MediaImportProgress(
            completed: 0,
            total: 0,
            currentName: "Preparing import…"
        )
        let scanner = Task.detached(priority: .userInitiated) {
            MediaImportScanner.scan(roots: roots)
        }
        mediaImportCancellation = { scanner.cancel() }
        let plan = await scanner.value
        mediaImportCancellation = nil
        guard cancellationGeneration == mediaImportCancellationGeneration,
              !Task.isCancelled else {
            mediaImportProgress = nil
            let error = MediaImportError.cancelled
            reportMediaImportFailure(error)
            return MediaImportSummary(
                assetCount: 0,
                folderCount: 0,
                importError: error
            )
        }
        mediaImportProgress = nil
        do { try destination.validate(self) }
        catch {
            let failure = (error as? MediaImportError) ?? .projectChanged
            reportMediaImportFailure(failure)
            return MediaImportSummary(assetCount: 0, folderCount: 0, importError: failure)
        }
        if let error = plan.scanFailure {
            reportMediaImportFailure(error)
            return MediaImportSummary(
                assetCount: 0,
                folderCount: 0,
                importError: error
            )
        }
        if plan.files.isEmpty, plan.folders.isEmpty,
           let error = rejectedRootError(in: plan) {
            reportMediaImportFailure(error)
            return MediaImportSummary(
                assetCount: 0,
                folderCount: 0,
                importError: error
            )
        }
        if case .copyOnly(_, _) = mode,
           (!plan.folders.isEmpty || plan.files.count != urls.count) {
            let error = MediaImportError.sourceNotFile(
                urls.first?.lastPathComponent ?? "media"
            )
            reportMediaImportFailure(error)
            return MediaImportSummary(
                assetCount: 0,
                folderCount: 0,
                importError: error
            )
        }
        if plan.files.isEmpty, plan.folders.isEmpty {
            return applyMediaImportPlan(
                plan,
                prepared: PreparedMediaImport(files: [], createdURLs: []),
                restoringFrom: before
            )
        }
        do {
            let prepared = try await prepareMediaImport(
                plan,
                cancellationGeneration: cancellationGeneration
            )
            guard cancellationGeneration == mediaImportCancellationGeneration,
                  !Task.isCancelled else {
                let createdURLs = prepared.createdURLs
                let mediaDirectory = operationRoot?.appendingPathComponent(
                    Project.mediaDirectoryName,
                    isDirectory: true
                )
                if let mediaDirectory {
                    await Task.detached(priority: .utility) {
                        MediaImportPreparer.rollback(
                            createdURLs,
                            mediaDirectory: mediaDirectory
                        )
                    }.value
                }
                throw MediaImportError.cancelled
            }
            do { try destination.validate(self) }
            catch {
                if let operationRoot {
                    let createdURLs = prepared.createdURLs
                    let mediaDirectory = operationRoot.appendingPathComponent(
                        Project.mediaDirectoryName,
                        isDirectory: true
                    )
                    await Task.detached(priority: .utility) {
                        MediaImportPreparer.rollback(
                            createdURLs,
                            mediaDirectory: mediaDirectory
                        )
                    }.value
                }
                throw error
            }
            switch mode {
            case .register:
                return applyMediaImportPlan(plan, prepared: prepared, restoringFrom: before)
            case .copyOnly(_, _):
                return MediaImportSummary(
                    assetCount: 0,
                    folderCount: 0,
                    durableURLs: prepared.files.map(\.url),
                    createdURLs: prepared.createdURLs,
                    mediaDirectory: operationRoot?.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true)
                )
            }
        } catch {
            let reported = (error as? MediaImportError) ?? .copyFailed(
                "media",
                error.localizedDescription
            )
            reportMediaImportFailure(reported)
            return MediaImportSummary(
                assetCount: 0,
                folderCount: 0,
                importError: reported
            )
        }
    }

    private func prepareMediaImport(
        _ plan: MediaImportPlan,
        cancellationGeneration: Int
    ) async throws -> PreparedMediaImport {
        let mediaDirectory = try prepareWorkingMediaDirectory()
        guard !Task.isCancelled else {
            throw MediaImportError.cancelled
        }

        mediaImportProgress = MediaImportProgress(
            completed: 0,
            total: plan.files.count,
            currentName: plan.files.first?.name
        )
        let existingMediaURLs = mediaAssets.map(\.url)
        let copyChunkObserver = DurableMediaStore.copyChunkObserver
        let worker = Task.detached(priority: .userInitiated) {
            try await DurableMediaStore.$copyChunkObserver.withValue(copyChunkObserver) {
                try await MediaImportPreparer.prepare(
                    plan,
                    mediaDirectory: mediaDirectory,
                    existingMediaURLs: existingMediaURLs,
                    progress: { [weak self] completed, currentName in
                        await MainActor.run {
                            self?.mediaImportProgress = MediaImportProgress(
                                completed: completed,
                                total: plan.files.count,
                                currentName: currentName.isEmpty ? nil : currentName
                            )
                        }
                    }
                )
            }
        }
        mediaImportCancellation = { worker.cancel() }
        let result = await worker.result
        let wasCancelled = cancellationGeneration != mediaImportCancellationGeneration
            || Task.isCancelled
        mediaImportCancellation = nil
        mediaImportProgress = nil

        if wasCancelled {
            if case .success(let prepared) = result {
                let createdURLs = prepared.createdURLs
                await Task.detached(priority: .utility) {
                    MediaImportPreparer.rollback(
                        createdURLs,
                        mediaDirectory: mediaDirectory
                    )
                }.value
            }
            throw MediaImportError.cancelled
        }
        do {
            return try result.get()
        } catch let error as MediaImportError {
            throw error
        } catch {
            throw MediaImportError.copyFailed("media", error.localizedDescription)
        }
    }

    private func rejectedRootError(in plan: MediaImportPlan) -> MediaImportError? {
        if let name = plan.rejectedLottieNames.first {
            return .invalidLottie(name)
        }
        if let name = plan.rejectedUnsupportedNames.first {
            return .unsupportedFile(name)
        }
        return nil
    }

    @discardableResult
    private func applyMediaImportPlan(
        _ plan: MediaImportPlan,
        prepared: PreparedMediaImport,
        restoringFrom before: MediaLibraryUndoSnapshot
    ) -> MediaImportSummary {
        undoManager?.disableUndoRegistration()

        var folderIds = Array(repeating: "", count: plan.folders.count)
        var createdFolderCount = 0
        for (index, folder) in plan.folders.enumerated() {
            let parentId = parentFolderId(for: folder.parent, plannedFolderIds: folderIds)
            if let existing = mediaManifest.folders.first(where: {
                $0.name == folder.name && $0.parentFolderId == parentId
            }) {
                folderIds[index] = existing.id
            } else {
                folderIds[index] = createFolder(name: folder.name, in: parentId)
                createdFolderCount += 1
            }
        }

        var importedAssets: [MediaAsset] = []
        var assetByURL = Dictionary(
            mediaAssets.map {
                ($0.url.standardizedFileURL.resolvingSymlinksInPath().path, $0)
            },
            uniquingKeysWith: { first, _ in first }
        )
        var resolvedAssetIDs: [String] = []
        for preparedFile in prepared.files {
            let path = preparedFile.url.standardizedFileURL.resolvingSymlinksInPath().path
            if let existing = assetByURL[path] {
                resolvedAssetIDs.append(existing.id)
                continue
            }
            let file = preparedFile.source
            let folderId = parentFolderId(for: file.parent, plannedFolderIds: folderIds)
            let asset = MediaAsset(
                url: preparedFile.url,
                type: file.type,
                name: file.name,
                originalFilename: file.url.lastPathComponent
            )
            asset.folderId = folderId
            importedAssets.append(asset)
            assetByURL[path] = asset
            resolvedAssetIDs.append(asset.id)
        }
        if !importedAssets.isEmpty {
            mediaAssets.append(contentsOf: importedAssets)
            mediaManifest.entries.append(
                contentsOf: importedAssets.map { $0.toManifestEntry(projectURL: workingRoot) }
            )
            Log.project.notice(
                "media import applied assets=\(importedAssets.count) folders=\(plan.folders.count)",
                telemetry: "Media import applied",
                data: [
                    "assets": importedAssets.count,
                    "folders": plan.folders.count,
                    "media": mediaAssets.count,
                    "manifestEntries": mediaManifest.entries.count
                ]
            )
        }
        undoManager?.enableUndoRegistration()
        if let name = plan.rejectedUnsupportedNames.last {
            mediaPanelToast = "Can't import \"\(name)\" — unsupported file type."
        } else if let name = plan.rejectedLottieNames.last {
            mediaPanelToast = "Can't import \"\(name)\" — not a Lottie animation."
        }

        let summary = MediaImportSummary(
            assetCount: importedAssets.count,
            folderCount: createdFolderCount,
            assetIDs: resolvedAssetIDs
        )
        guard summary.assetCount != 0
            || summary.folderCount != 0
            || !prepared.createdURLs.isEmpty else { return summary }
        let createdURLs = prepared.createdURLs
        let after = mediaLibraryUndoSnapshot()
        let stash = workingRoot?.appendingPathComponent(
            Project.mediaDirectoryName,
            isDirectory: true
        ).appendingPathComponent(
            ".import-undo-\(UUID().uuidString).partial",
            isDirectory: true
        )
        undoManager?.registerUndo(withTarget: self) { vm in
            vm.restoreMediaImportSnapshot(
                before,
                inverse: after,
                createdURLs: createdURLs,
                stash: stash,
                actionName: "Import Media"
            )
        }
        undoManager?.setActionName("Import Media")
        onPipelineChanged?()
        refreshMissingMediaCache()
        for asset in importedAssets {
            Task { await finalizeImportedAsset(asset) }
        }
        return summary
    }

    private func restoreMediaImportSnapshot(
        _ snapshot: MediaLibraryUndoSnapshot,
        inverse: MediaLibraryUndoSnapshot,
        createdURLs: [URL],
        stash: URL?,
        actionName: String
    ) {
        let required = snapshot.availableMediaPaths
        var restoredFromStash: [URL] = []
        var movedToStash: [URL] = []
        do {
            if !createdURLs.isEmpty {
                guard let stash else {
                    throw MediaImportError.prepareFailed(
                        "the undo staging folder is unavailable"
                    )
                }
                try FileManager.default.createDirectory(
                    at: stash,
                    withIntermediateDirectories: true
                )
                for url in createdURLs {
                    let path = url.standardizedFileURL.path
                    let staged = stash.appendingPathComponent(url.lastPathComponent)
                    if required.contains(path) {
                        guard !FileManager.default.fileExists(atPath: url.path) else { continue }
                        guard FileManager.default.fileExists(atPath: staged.path) else {
                            throw MediaImportError.sourceUnavailable(url.lastPathComponent)
                        }
                        try FileManager.default.moveItem(at: staged, to: url)
                        restoredFromStash.append(url)
                    } else if FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.moveItem(at: url, to: staged)
                        movedToStash.append(url)
                    }
                }
            }
        } catch {
            if let stash {
                for url in movedToStash.reversed() {
                    let staged = stash.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.moveItem(at: staged, to: url)
                }
                for url in restoredFromStash.reversed() {
                    let staged = stash.appendingPathComponent(url.lastPathComponent)
                    try? FileManager.default.moveItem(at: url, to: staged)
                }
            }
            Log.project.error(
                "media import undo transaction failed: \(error.localizedDescription)"
            )
            mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            return
        }

        applyMediaLibrarySnapshot(snapshot)

        undoManager?.registerUndo(withTarget: self) { vm in
            vm.restoreMediaImportSnapshot(
                inverse,
                inverse: snapshot,
                createdURLs: createdURLs,
                stash: stash,
                actionName: actionName
            )
        }
        undoManager?.setActionName(actionName)
    }

    private func parentFolderId(for parent: MediaImportPlan.Parent, plannedFolderIds: [String]) -> String? {
        switch parent {
        case .existingFolderId(let id):
            id
        case .plannedFolder(let index):
            plannedFolderIds[index]
        }
    }

    @discardableResult
    func importPastedImageData(_ data: Data, fileExtension: String = "png", folderID: String? = nil,
                               originalFilename: String? = nil) async -> MediaAsset? {
        let destination = MediaLibraryDestination(self, folderID: folderID)
        guard workingRoot != nil else {
            reportMediaImportFailure(MediaImportError.projectMustBeSaved)
            return nil
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pasted-" + UUID().uuidString, isDirectory: true)
        let filename = MediaFilename.normalized(originalFilename) ?? "Pasted image.\(fileExtension)"
        let destURL = directory.appendingPathComponent(filename)
        do {
            try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try data.write(to: destURL, options: .atomic)
            }.value
            try destination.validate(self)
            let summary = await importFinderItems([destURL], into: folderID)
            if let error = summary.importError { throw error }
            let asset = summary.assetIDs.first.flatMap { id in mediaAssets.first { $0.id == id } }
            await Self.removeTemporaryImportFile(directory)
            return asset
        } catch {
            await Self.removeTemporaryImportFile(directory)
            Log.project.error("importPastedImageData: write failed \(error.localizedDescription)")
            reportMediaImportFailure(error)
            return nil
        }
    }

    nonisolated private static func removeTemporaryImportFile(_ url: URL) async {
        _ = await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: url)
        }.value
    }

    private func reportMediaImportFailure(_ error: Error) {
        let message = error.localizedDescription
        mediaPanelToast = MediaPanelToast(message: message)
        Log.project.error("media import failed error=\(message)")
    }

    func fitTextClipToContent(clipId: String) {
        guard let loc = findClip(id: clipId) else { return }
        let clip = timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
        guard clip.mediaType == .text else { return }
        let canvasW = Double(timeline.width)
        let canvasH = Double(timeline.height)
        let natural = TextLayout.naturalSize(
            content: clip.textContent ?? " ",
            style: clip.textStyle ?? TextStyle(),
            maxWidth: CGFloat(canvasW) * 0.9,
            canvasHeight: CGFloat(canvasH)
        )
        let needW = Double(natural.width) / canvasW
        let needH = Double(natural.height) / canvasH
        let currentW = clip.transform.width
        let currentH = clip.transform.height
        if abs(needW - currentW) < 0.0001 && abs(needH - currentH) < 0.0001 { return }
        let tl = clip.transform.topLeft
        let cy = tl.y + currentH / 2
        let alignment = (clip.textStyle ?? TextStyle()).alignment
        let cx: Double
        switch alignment {
        case .left:
            cx = tl.x + needW / 2
        case .right:
            cx = (tl.x + currentW) - needW / 2
        case .center:
            cx = tl.x + currentW / 2
        }
        applyClipProperty(clipId: clipId, rebuild: false) {
            $0.transform = Transform(center: (cx, cy), width: needW, height: needH)
        }
    }

    func clipDisplayLabel(for clip: Clip) -> String {
        if clip.mediaType == .text {
            let content = clip.textContent ?? ""
            if content.isEmpty { return "Text" }
            // Timeline label bar is single-line.
            return content
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
        }
        if let asset = mediaAssets.first(where: { $0.id == clip.mediaRef }), asset.isGenerating {
            return asset.name
        }
        return mediaResolver.displayName(for: clip.mediaRef)
    }

    /// missing on disk or present-but-unloadable (no permission, ejected volume)
    func isMediaOffline(_ mediaRef: String) -> Bool {
        offlineMediaRefs.contains(mediaRef)
            || unprocessableMediaRefs.contains(mediaRef)
            || missingMediaRefs.contains(mediaRef)
    }

    /// Present-but-unpreparable (e.g. failed to encode)
    func isMediaUnprocessable(_ mediaRef: String) -> Bool {
        unprocessableMediaRefs.contains(mediaRef) && !missingMediaRefs.contains(mediaRef)
    }

    /// Recompute `missingMediaRefs` off the main thread, then publish on the main actor.
    func refreshMissingMediaCache() {
        let entries = mediaManifest.entries
        let projectPath = workingRoot?.path
        missingMediaRefreshTask?.cancel()
        missingMediaRefreshTask = Task { [weak self] in
            let missing = await Task.detached(priority: .utility) {
                MediaResolver.missingAssetIds(entries: entries, projectPath: projectPath)
            }.value
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                if self.missingMediaRefs != missing {
                    self.missingMediaRefs = missing
                }
                self.missingMediaRefreshTask = nil
            }
        }
    }

    func isClipMediaOffline(_ clip: Clip) -> Bool {
        clip.mediaType != .text && isMediaOffline(clip.mediaRef)
    }

    func isClipMediaGenerating(_ clip: Clip) -> Bool {
        guard clip.mediaType != .text else { return false }
        return mediaAssets.first(where: { $0.id == clip.mediaRef })?.isGenerating ?? false
    }

    enum MediaSelectionDirection {
        case left, right, up, down

        func step(columnCount: Int) -> Int {
            switch self {
            case .left: -1
            case .right: +1
            case .up: -columnCount
            case .down: +columnCount
            }
        }

        var startsFromEnd: Bool { self == .left || self == .up }
    }

    func moveMediaSelection(direction: MediaSelectionDirection) {
        let ordered = mediaPanelOrderedItemIds
        guard !ordered.isEmpty else { return }
        let selectedKeys = mediaPanelSelectedKeys()

        let next: String
        if let anchor = ordered.last(where: { selectedKeys.contains($0) }),
           let idx = ordered.firstIndex(of: anchor) {
            let raw = idx + direction.step(columnCount: max(1, mediaPanelColumnCount))
            let target = max(0, min(ordered.count - 1, raw))
            guard target != idx else { return }
            next = ordered[target]
        } else {
            next = direction.startsFromEnd ? ordered[ordered.count - 1] : ordered[0]
        }

        selectMediaPanelItem(next)
    }

    private func mediaPanelSelectedKeys() -> Set<String> {
        var keys = selectedMediaAssetIds
        keys.formUnion(selectedFolderIds.map(MediaPanelItemKey.folder))
        return keys
    }


    func renameMediaAsset(id: String, name: String) {
        guard let asset = mediaAssets.first(where: { $0.id == id }) else { return }
        let oldName = asset.name
        asset.name = name
        if let idx = mediaManifest.entries.firstIndex(where: { $0.id == id }) {
            mediaManifest.entries[idx].name = name
        }
        undoManager?.registerUndo(withTarget: self) { vm in
            vm.renameMediaAsset(id: id, name: oldName)
        }
        undoManager?.setActionName("Rename Asset")
    }

    func updateManifestMetadata(for asset: MediaAsset) {
        if let idx = mediaManifest.entries.firstIndex(where: { $0.id == asset.id }) {
            mediaManifest.entries[idx].duration = asset.duration
            mediaManifest.entries[idx].sourceWidth = asset.sourceWidth
            mediaManifest.entries[idx].sourceHeight = asset.sourceHeight
            mediaManifest.entries[idx].sourceFPS = asset.sourceFPS
            mediaManifest.entries[idx].hasAudio = asset.hasAudio
            mediaManifest.entries[idx].originalFilename = asset.originalFilename
            mediaManifest.entries[idx].origin = asset.origin
        }
    }

    func captureCurrentFrameToMedia() {
        guard let currentItem = videoEngine?.player.currentItem else {
            Log.project.error("captureCurrentFrameToMedia: no preview item")
            return
        }

        let tab = activePreviewTab
        let isTimelineTab: Bool
        let frame: Int
        let nameBase: String
        switch tab {
        case .referenceImage:
            return
        case .timeline:
            isTimelineTab = true
            frame = currentFrame
            nameBase = "Frame"
        case .mediaAsset(let id, _, let type):
            guard type == .video else { return }
            isTimelineTab = false
            frame = sourcePlayheadFrame
            nameBase = mediaAssets.first(where: { $0.id == id })?.name ?? "Frame"
        }

        let asset = currentItem.asset
        let fps = timeline.fps
        let canvas = CGSize(width: timeline.width, height: timeline.height)
        let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))

        let videoComposition = isTimelineTab ? currentItem.videoComposition : nil
        let destination = MediaLibraryDestination(self, folderID: mediaPanelCurrentFolderId)

        Task.detached {
            guard (try? await asset.loadTracks(withMediaType: .video).first) != nil else {
                Log.project.error("captureCurrentFrameToMedia: no video track")
                return
            }
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            if let videoComposition {
                generator.videoComposition = videoComposition
                generator.maximumSize = canvas
            }

            let videoCG: CGImage
            do {
                videoCG = try await generator.image(at: time).image
            } catch {
                Log.project.error("captureCurrentFrameToMedia: generate failed \(error.localizedDescription)")
                return
            }

            let data = await MainActor.run { () -> Data? in
                // Captured timeline PNGs must re-import through the opaque, color-tagged video path.
                guard let image = isTimelineTab ? OpaqueImage.flatten(videoCG) : videoCG else { return nil }
                let rep = NSBitmapImageRep(cgImage: image)
                guard let data = rep.representation(using: .png, properties: [:]) else {
                    Log.project.error("captureCurrentFrameToMedia: png encode failed")
                    return nil
                }
                return data
            }
            guard let data else { return }
            await Task { @MainActor in
                guard destination.isCurrent(self) else { return }
                await self.importPastedImageData(data, folderID: destination.folderID,
                                                originalFilename: "\(nameBase) \(frame).png")
            }.value
        }
    }

    static func compositeCapture(video: CGImage, textRoot: CALayer, canvas: CGSize) -> CGImage? {
        let width = Int(canvas.width)
        let height = Int(canvas.height)
        let colorSpace = video.colorSpace?.model == .rgb
            ? video.colorSpace!
            : (CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB())
        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        context.draw(video, in: CGRect(origin: .zero, size: canvas))
        // CALayer.render ignores isGeometryFlipped; flip the context to land glyphs upright.
        context.saveGState()
        context.translateBy(x: 0, y: canvas.height)
        context.scaleBy(x: 1, y: -1)
        textRoot.render(in: context)
        context.restoreGState()
        return context.makeImage()
    }

    @discardableResult
    func finalizeImportedAsset(_ asset: MediaAsset) async -> Bool {
        let destination = MediaLibraryDestination(self, folderID: nil)
        let sourceURL = asset.url
        func isCurrent() -> Bool {
            (try? destination.validate(self)) != nil && asset.url == sourceURL
                && mediaAssets.contains(where: { $0 === asset })
        }
        guard isCurrent() else { return false }

        Log.project.notice(
            "media finalize start asset=\(asset.id.prefix(8)) type=\(asset.type.rawValue)",
            telemetry: "Media asset finalize started",
            data: ["assetId": Telemetry.shortId(asset.id), "type": asset.type.rawValue]
        )
        let metadata = MediaAsset(id: asset.id, url: sourceURL, type: asset.type, name: asset.name, duration: asset.duration)
        metadata.sourceWidth = asset.sourceWidth; metadata.sourceHeight = asset.sourceHeight
        metadata.sourceFPS = asset.sourceFPS; metadata.hasAudio = asset.hasAudio; metadata.thumbnail = asset.thumbnail
        if asset.type == .subtitle {
            do {
                let document = try await SubtitleFileParser.parseFile(at: sourceURL)
                metadata.duration = document.cues.map(\.end.milliseconds).max()
                    .map { Double($0) / 1_000 } ?? 0
            } catch {
                guard isCurrent() else { return false }
                reportMediaImportFailure(MediaImportError.invalidSubtitle(
                    asset.userFacingFilename,
                    error.localizedDescription
                ))
                return false
            }
        } else {
            await metadata.loadMetadata()
        }
        guard isCurrent() else { return false }
        asset.duration = metadata.duration
        asset.sourceWidth = metadata.sourceWidth; asset.sourceHeight = metadata.sourceHeight
        asset.sourceFPS = metadata.sourceFPS; asset.hasAudio = metadata.hasAudio; asset.thumbnail = metadata.thumbnail
        updateManifestMetadata(for: asset)
        refreshMissingMediaCache()
        searchIndex.schedule(asset)
        switch asset.type {
        case .video:
            mediaVisualCache.generateWaveform(for: asset)
            mediaVisualCache.generateVideoThumbnails(for: asset)
        case .audio:
            mediaVisualCache.generateWaveform(for: asset)
        case .image:
            mediaVisualCache.generateImageThumbnail(for: asset)
        case .text, .lottie, .subtitle, .document:
            break
        }
        Log.project.notice(
            "media finalize ok asset=\(asset.id.prefix(8)) type=\(asset.type.rawValue)",
            telemetry: "Media asset finalize finished",
            data: [
                "assetId": Telemetry.shortId(asset.id),
                "type": asset.type.rawValue,
                "duration": asset.duration,
                "width": asset.sourceWidth ?? 0,
                "height": asset.sourceHeight ?? 0,
                "fps": asset.sourceFPS ?? 0,
                "hasAudio": asset.hasAudio
            ]
        )
        return true
    }

    struct TextClipSpec: Sendable {
        var trackIndex: Int
        let startFrame: Int
        var durationFrames: Int
        let content: String
        let style: TextStyle
        /// When nil the box is auto-fit to content and centered on the canvas.
        let transform: Transform?
        var captionGroupId: String? = nil
        var captionProvenance: CaptionProvenance? = nil
    }

    /// Batch variant of `addTextClip` for agent flows.
    /// Caller owns undo + track creation.
    @discardableResult
    func placeTextClips(_ specs: [TextClipSpec]) -> [String] {
        guard !specs.isEmpty else { return [] }
        let canvasW = Double(timeline.width)
        let canvasH = Double(timeline.height)
        var createdIds = [String?](repeating: nil, count: specs.count)

        let indicesByTrack = Dictionary(grouping: specs.indices, by: { specs[$0].trackIndex })
        for (_, indices) in indicesByTrack {
            let ordered = indices.sorted { specs[$0].startFrame < specs[$1].startFrame }
            for i in ordered {
                let spec = specs[i]
                guard timeline.tracks.indices.contains(spec.trackIndex) else { continue }
                let start = max(0, spec.startFrame)
                let duration = max(1, spec.durationFrames)
                clearRegion(trackIndex: spec.trackIndex, start: start, end: start + duration, prune: false)

                let resolved: Transform
                if let t = spec.transform {
                    resolved = t
                } else {
                    let natural = TextLayout.naturalSize(
                        content: spec.content, style: spec.style, maxWidth: CGFloat(canvasW) * 0.9, canvasHeight: CGFloat(canvasH)
                    )
                    let w = Double(natural.width) / canvasW
                    let h = Double(natural.height) / canvasH
                    resolved = Transform(topLeft: ((1 - w) / 2, (1 - h) / 2), width: w, height: h)
                }
                var clip = Clip(
                    mediaRef: "",
                    mediaType: .text,
                    sourceClipType: .text,
                    startFrame: start,
                    durationFrames: duration,
                    transform: resolved
                )
                clip.textContent = spec.content
                clip.textStyle = spec.style
                clip.captionGroupId = spec.captionGroupId
                clip.captionProvenance = spec.captionProvenance
                timeline.tracks[spec.trackIndex].clips.append(clip)
                createdIds[i] = clip.id
            }
        }

        for i in Set(specs.map(\.trackIndex)) where timeline.tracks.indices.contains(i) {
            sortClips(trackIndex: i)
        }
        videoEngine?.refreshTextCompositing()
        return createdIds.compactMap { $0 }
    }

    @discardableResult
    func addTextClip(content: String = "Text", style: TextStyle = TextStyle()) -> String? {
        let durationFrames = max(1, secondsToFrame(seconds: Defaults.textDurationSeconds, fps: timeline.fps))

        let canvasW = Double(timeline.width)
        let canvasH = Double(timeline.height)
        let natural = TextLayout.naturalSize(content: content, style: style, maxWidth: CGFloat(canvasW) * 0.9, canvasHeight: CGFloat(canvasH))
        let w = Double(natural.width) / canvasW
        let h = Double(natural.height) / canvasH
        let transform = Transform(topLeft: ((1 - w) / 2, (1 - h) / 2), width: w, height: h)

        var clip = Clip(
            mediaRef: "",
            mediaType: .text,
            sourceClipType: .text,
            startFrame: max(0, currentFrame),
            durationFrames: durationFrames,
            transform: transform
        )
        clip.textContent = content
        clip.textStyle = style
        let clipId = clip.id

        withTimelineSwap(actionName: "Add Text") {
            let trackIdx = insertTrack(at: 0, type: .video)
            timeline.tracks[trackIdx].clips.append(clip)
            sortClips(trackIndex: trackIdx)
        }

        selectedClipIds = [clipId]
        videoEngine?.refreshTextCompositing()
        return clipId
    }
}
