import AVFoundation
import Foundation
import NexGenEngine

enum SongAnchorError: LocalizedError {
    case unsupported(String)
    case sourceUnavailable(String)
    case invalidAudio(String)
    case replacementRequired([String])
    case preparationFailed(String)
    case placementFailed
    case projectChanged
    case formatChanged(String)
    case alreadyInProgress

    var errorDescription: String? {
        switch self {
        case .unsupported(let name):
            "Choose a supported audio file for the project song: \(name)."
        case .sourceUnavailable(let detail):
            "Couldn't read the project song: \(detail)"
        case .invalidAudio(let detail):
            "Couldn't decode the project song: \(detail)"
        case .replacementRequired(let names):
            "audio/ already holds a different song (\(names.joined(separator: ", "))). Pass replace: true to swap it."
        case .preparationFailed(let detail):
            "Couldn't prepare the project song: \(detail)"
        case .placementFailed:
            "Couldn't place the project song on the timeline."
        case .projectChanged:
            "The project changed while the song was being prepared. Attach it again."
        case .formatChanged(let detail):
            "The project format changed while the song was being prepared: \(detail)"
        case .alreadyInProgress:
            "Another project song is still being attached. Wait for it to finish."
        }
    }
}

struct SongAnchorResult: Sendable {
    let assetId: String
    let filename: String
    let replaced: Bool
}

private struct PreparedProjectSong: Sendable {
    let audioDirectory: URL
    let stagingAudioDirectory: URL
    /// Holds the song files before and after this change, and the media only one of the two states uses.
    let undoStash: URL
    let destinationFilename: String
    let durableCopy: DurableMediaCopy
    let duration: Double
    let currentDigest: String?
    let currentNames: [String]

    func discard(removeDurableCopy: Bool) {
        try? FileManager.default.removeItem(at: stagingAudioDirectory)
        try? FileManager.default.removeItem(at: undoStash)
        if removeDurableCopy, durableCopy.created {
            try? FileManager.default.removeItem(at: durableCopy.url)
        }
    }
}

/// Everything choosing a song changes, limited to the assets it touches so later library changes survive an undo.
private struct ProjectSongState {
    struct Item {
        let id: String
        let asset: MediaAsset?
        let assetIndex: Int
        let entry: MediaManifestEntry?
        let entryIndex: Int
        let role: String?
        let originalFilename: String?
        let duration: Double
        let fileExists: Bool
    }

    let timeline: Timeline
    let anchorAssetId: String?
    let ownsAsset: Bool
    let anchorClip: Clip?
    let items: [Item]
    /// Folder in the undo stash that holds this state's song files.
    let songs: String
}

extension EditorViewModel {
    private static let chooseSongActionName = "Choose Song"

    func attachProjectSong(
        from sourceURL: URL,
        dataRoot: URL,
        replace: Bool,
        originalFilename: String? = nil,
        declaration: ProjectPackGate.MutationDeclaration
    ) async throws -> SongAnchorResult {
        let source = sourceURL.standardizedFileURL.resolvingSymlinksInPath()
        let ext = source.pathExtension.lowercased()
        guard AudioProjectLayout.audioExtensions.contains(ext) else {
            throw SongAnchorError.unsupported(source.lastPathComponent)
        }
        guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            throw SongAnchorError.sourceUnavailable(source.path)
        }
        guard !songAttachInProgress else {
            throw SongAnchorError.alreadyInProgress
        }
        let destinationFilename = MediaFilename.storageFilename(
            originalFilename ?? source.lastPathComponent,
            matchingExtension: source.pathExtension
        ) ?? source.lastPathComponent
        songAttachInProgress = true
        defer { songAttachInProgress = false }

        let projectHome = FrameInventory.projectHome(of: dataRoot)
        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectHome,
                declaredPack: declaration.packName,
                declaredBinding: declaration.binding,
                declaredProductionContract: declaration.productionContract
            )
        } catch {
            throw SongAnchorError.formatChanged(error.localizedDescription)
        }
        let expectedWorkingRoot = workingRoot?.standardizedFileURL
        let expectedWorkingCopyKey = openWorkingCopyKey
        let expectedAnchorId = mediaManifest.songAnchorAssetId
        let mediaDirectory = projectHome.appendingPathComponent(
            Project.mediaDirectoryName,
            isDirectory: true
        )
        if let key = openWorkingCopyKey {
            try ProjectWorkingCopy.markDirty(key: key)
        }
        do {
            try FileManager.default.createDirectory(
                at: mediaDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            throw SongAnchorError.preparationFailed(error.localizedDescription)
        }
        let prepared: PreparedProjectSong
        do {
            prepared = try await Task.detached(priority: .userInitiated) {
                try await Self.prepareProjectSong(
                    source,
                    destinationFilename: destinationFilename,
                    dataRoot: dataRoot,
                    mediaDirectory: mediaDirectory
                )
            }.value
        } catch let error as SongAnchorError {
            throw error
        } catch {
            throw SongAnchorError.preparationFailed(error.localizedDescription)
        }
        guard workingRoot?.standardizedFileURL == expectedWorkingRoot,
              openWorkingCopyKey == expectedWorkingCopyKey,
              mediaManifest.songAnchorAssetId == expectedAnchorId,
              workingCopyWriteBlockReason == nil,
              FileManager.default.fileExists(atPath: prepared.durableCopy.url.path) else {
            prepared.discard(removeDurableCopy: prepared.durableCopy.created)
            throw SongAnchorError.projectChanged
        }
        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectHome,
                declaredPack: declaration.packName,
                declaredBinding: declaration.binding,
                declaredProductionContract: declaration.productionContract
            )
        } catch {
            prepared.discard(removeDurableCopy: prepared.durableCopy.created)
            throw SongAnchorError.formatChanged(error.localizedDescription)
        }

        let sameSongContent = prepared.currentDigest == prepared.durableCopy.digest
            && prepared.currentNames.count == 1
        let pipelineSongReady = sameSongContent
            && prepared.currentNames == [prepared.destinationFilename]
        if !sameSongContent, !prepared.currentNames.isEmpty, !replace {
            prepared.discard(removeDurableCopy: prepared.durableCopy.created)
            throw SongAnchorError.replacementRequired(prepared.currentNames)
        }

        let before = mediaLibraryUndoSnapshot()
        let previousAnchorId = mediaManifest.songAnchorAssetId
        let previousAnchorOwned = mediaManifest.songAnchorOwnsAsset
        let existing = mediaAssets.first {
            $0.url.standardizedFileURL.resolvingSymlinksInPath()
                == prepared.durableCopy.url.standardizedFileURL.resolvingSymlinksInPath()
        }
        let previousOriginalFilename = existing?.originalFilename
        let previousDuration = existing?.duration
        let song = existing ?? MediaAsset(
            url: prepared.durableCopy.url,
            type: .audio,
            name: URL(fileURLWithPath: destinationFilename)
                .deletingPathExtension().lastPathComponent,
            duration: prepared.duration,
            originalFilename: destinationFilename
        )
        let touched = [song.id] + [previousAnchorId].compactMap { $0 }.filter { $0 != song.id }
        let previousState = projectSongState(of: touched, songs: Self.previousSongs)
        song.duration = prepared.duration
        song.originalFilename = destinationFilename
        let ownsSongAsset = existing == nil
            || (previousAnchorId == song.id && previousAnchorOwned)

        do {
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: projectHome,
                declaredPack: declaration.packName,
                declaredBinding: declaration.binding,
                declaredProductionContract: declaration.productionContract
            )
            // The whole choice is one undo step, registered below.
            undoManager?.disableUndoRegistration()
            defer { undoManager?.enableUndoRegistration() }
            if existing == nil {
                mediaAssets.append(song)
                mediaManifest.entries.append(
                    song.toManifestEntry(projectURL: workingRoot ?? projectHome)
                )
            } else {
                updateManifestMetadata(for: song)
            }
            mediaManifest.songAnchorClip = try placeProjectSong(song)
            mediaManifest.songAnchorAssetId = song.id
            mediaManifest.songAnchorOwnsAsset = ownsSongAsset
            mediaManifest.intakeRoleByAssetID[song.id] = "song"
            if let previousAnchorId, previousAnchorId != song.id {
                mediaManifest.intakeRoleByAssetID.removeValue(forKey: previousAnchorId)
                if previousAnchorOwned, !timeline.tracks.contains(where: { $0.clips.contains { $0.mediaRef == previousAnchorId } }) {
                    mediaAssets.removeAll { $0.id == previousAnchorId }
                    mediaManifest.entries.removeAll { $0.id == previousAnchorId }
                }
            }
            try commitProjectSong(audio: pipelineSongReady ? nil : prepared.stagingAudioDirectory, dataRoot: dataRoot)
            if pipelineSongReady {
                try? FileManager.default.removeItem(at: prepared.stagingAudioDirectory)
            }
        } catch {
            applyMediaLibrarySnapshot(before)
            if let existing {
                existing.originalFilename = previousOriginalFilename
                existing.duration = previousDuration ?? existing.duration
            }
            // The change on disk may still name the new song.
            prepared.discard(removeDurableCopy: prepared.durableCopy.created && !workingCopyChangeIsUnsettled)
            if let error = error as? SongAnchorError { throw error }
            throw SongAnchorError.preparationFailed(error.localizedDescription)
        }

        let chosenState = projectSongState(of: touched, songs: Self.chosenSongs)
        parkMedia(droppedFrom: previousState, to: chosenState, in: prepared.undoStash)
        registerProjectSongUndo(restoring: previousState, otherSongs: chosenState.songs, stash: prepared.undoStash.lastPathComponent)

        refreshMissingMediaCache()
        searchIndex.schedule(song)
        mediaVisualCache.generateWaveform(for: song)
        notifyTimelineChanged()
        onPipelineChanged?()
        return SongAnchorResult(
            assetId: song.id,
            filename: prepared.destinationFilename,
            replaced: !sameSongContent && !prepared.currentNames.isEmpty
        )
    }

    // MARK: - Undo

    private nonisolated static let previousSongs = "previous"
    private nonisolated static let chosenSongs = "chosen"
    private nonisolated static func undoStash(_ name: String, in root: URL) -> URL {
        root.appendingPathComponent(Project.mediaDirectoryName, isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }
    private nonisolated static func parked(_ url: URL, in stash: URL) -> URL {
        stash.appendingPathComponent("media", isDirectory: true).appendingPathComponent(url.lastPathComponent)
    }

    private func projectSongState(of ids: [String], songs: String) -> ProjectSongState {
        ProjectSongState(
            timeline: timeline,
            anchorAssetId: mediaManifest.songAnchorAssetId,
            ownsAsset: mediaManifest.songAnchorOwnsAsset,
            anchorClip: mediaManifest.songAnchorClip,
            items: ids.map { id in
                let assetIndex = mediaAssets.firstIndex { $0.id == id }
                let entryIndex = mediaManifest.entries.firstIndex { $0.id == id }
                let asset = assetIndex.map { mediaAssets[$0] }
                return ProjectSongState.Item(
                    id: id,
                    asset: asset,
                    assetIndex: assetIndex ?? mediaAssets.count,
                    entry: entryIndex.map { mediaManifest.entries[$0] },
                    entryIndex: entryIndex ?? mediaManifest.entries.count,
                    role: mediaManifest.intakeRoleByAssetID[id],
                    originalFilename: asset?.originalFilename,
                    duration: asset?.duration ?? 0,
                    fileExists: asset.map { FileManager.default.fileExists(atPath: $0.url.path) } ?? false
                )
            },
            songs: songs
        )
    }

    /// Where the item's file is in the working copy open now; Save As continues in another one.
    private func mediaURL(of item: ProjectSongState.Item) -> URL? {
        guard let asset = item.asset else { return nil }
        guard let root = workingRoot, case .project(let path)? = item.entry?.source else { return asset.url }
        return root.appendingPathComponent(path)
    }

    private func applyProjectSongState(_ state: ProjectSongState) {
        timeline = state.timeline
        selectedTimelineMarkerIds.formIntersection(state.timeline.markers.map(\.id))
        for item in state.items {
            mediaAssets.removeAll { $0.id == item.id }
            mediaManifest.entries.removeAll { $0.id == item.id }
        }
        for item in state.items.sorted(by: { $0.assetIndex < $1.assetIndex }) {
            guard let asset = item.asset else { continue }
            asset.originalFilename = item.originalFilename
            asset.duration = item.duration
            if let url = mediaURL(of: item), url != asset.url { asset.url = url }
            mediaAssets.insert(asset, at: min(item.assetIndex, mediaAssets.count))
        }
        for item in state.items.sorted(by: { $0.entryIndex < $1.entryIndex }) {
            guard let entry = item.entry else { continue }
            mediaManifest.entries.insert(entry, at: min(item.entryIndex, mediaManifest.entries.count))
        }
        for item in state.items {
            mediaManifest.intakeRoleByAssetID[item.id] = item.role
            if item.asset == nil { selectedMediaAssetIds.remove(item.id) }
        }
        mediaManifest.songAnchorAssetId = state.anchorAssetId
        mediaManifest.songAnchorOwnsAsset = state.ownsAsset
        mediaManifest.songAnchorClip = state.anchorClip
    }

    private func registerProjectSongUndo(restoring target: ProjectSongState, otherSongs: String, stash: String) {
        let opensGroup = undoManager?.groupingLevel == 0
        if opensGroup { undoManager?.beginUndoGrouping() }
        undoManager?.registerUndo(withTarget: self) { vm in
            vm.restoreProjectSong(target, otherSongs: otherSongs, stash: stash)
        }
        undoManager?.setActionName(Self.chooseSongActionName)
        if opensGroup { undoManager?.endUndoGrouping() }
    }

    private func restoreProjectSong(_ target: ProjectSongState, otherSongs: String, stash stashName: String) {
        let current = projectSongState(of: target.items.map(\.id), songs: otherSongs)
        do {
            if let reason = workingCopyWriteBlockReason { throw SongAnchorError.preparationFailed(reason) }
            guard let root = workingRoot, let dataRoot = DataRootResolver.dataRoot(of: root) else {
                throw SongAnchorError.projectChanged
            }
            let stash = Self.undoStash(stashName, in: root)
            _ = try ProjectPackGate.requireLiveMutation(
                projectURL: root,
                declaredPack: declaredPluginName,
                declaredBinding: declaredPluginBinding,
                declaredProductionContract: declaredProductionContract
            )
            let audio = try Self.stageSongs(from: stash.appendingPathComponent(target.songs, isDirectory: true), dataRoot: dataRoot)
            var returned: [URL] = []
            do {
                try returnMedia(for: target, from: stash, returned: &returned)
                applyProjectSongState(target)
                try commitProjectSong(audio: audio, dataRoot: dataRoot)
            } catch {
                applyProjectSongState(current)
                // The change on disk may still name the returned song.
                if !workingCopyChangeIsUnsettled {
                    for url in returned { try? FileManager.default.moveItem(at: url, to: Self.parked(url, in: stash)) }
                }
                try? FileManager.default.removeItem(at: audio)
                throw error
            }
        } catch {
            Log.project.error("song undo failed: \(error.localizedDescription)")
            mediaPanelToast = MediaPanelToast(message: "Couldn't bring back the other song. The project is unchanged.")
            // Earlier steps would bring back clips whose song file is out of reach.
            Task { @MainActor [weak self] in self?.undoManager?.removeAllActions() }
            return
        }
        if let root = workingRoot { parkMedia(droppedFrom: current, to: target, in: Self.undoStash(stashName, in: root)) }
        registerProjectSongUndo(restoring: current, otherSongs: target.songs, stash: stashName)
        refreshMissingMediaCache()
        if let song = mediaAssets.first(where: { $0.id == target.anchorAssetId }) {
            searchIndex.schedule(song)
            mediaVisualCache.generateWaveform(for: song)
        }
        notifyTimelineChanged()
        onPipelineChanged?()
        Task { @MainActor [weak self] in await self?.refreshEngineState() }
    }

    private func returnMedia(for state: ProjectSongState, from stash: URL, returned: inout [URL]) throws {
        let fm = FileManager.default
        for item in state.items {
            guard let url = mediaURL(of: item), item.fileExists, !fm.fileExists(atPath: url.path) else { continue }
            try fm.moveItem(at: Self.parked(url, in: stash), to: url)
            returned.append(url)
        }
    }

    /// Media only the other state uses leaves the library but stays recoverable while undo can bring it back.
    private func parkMedia(droppedFrom previous: ProjectSongState, to current: ProjectSongState, in stash: URL) {
        let fm = FileManager.default
        for item in previous.items {
            guard let url = mediaURL(of: item), fm.fileExists(atPath: url.path),
                  current.items.contains(where: { $0.id == item.id && $0.asset == nil }),
                  let root = workingRoot?.resolvingSymlinksInPath(),
                  url.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  !mediaAssets.contains(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { continue }
            do {
                let destination = Self.parked(url, in: stash)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: url, to: destination)
            } catch {
                Log.project.error("couldn't set the replaced song aside: \(error.localizedDescription)")
            }
        }
    }

    private nonisolated static func stageSongs(from songs: URL, dataRoot: URL) throws -> URL {
        let fm = FileManager.default
        let chosen = try fm.contentsOfDirectory(at: songs, includingPropertiesForKeys: nil)
        let staging = dataRoot.appendingPathComponent(".song-\(UUID().uuidString).partial", isDirectory: true)
        do {
            try fm.copyItem(at: dataRoot.appendingPathComponent("audio", isDirectory: true), to: staging)
            try removeSongs(in: staging)
            for song in chosen { try fm.copyItem(at: song, to: staging.appendingPathComponent(song.lastPathComponent)) }
            return staging
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    private nonisolated static func removeSongs(in directory: URL) throws {
        for song in try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey]
        ) where AudioProjectLayout.audioExtensions.contains(song.pathExtension.lowercased()) {
            try FileManager.default.removeItem(at: song)
        }
    }

    /// Timeline, media list and song folder change together, so a crash never leaves them on different songs.
    private func commitProjectSong(audio staging: URL?, dataRoot: URL) throws {
        let destination = dataRoot.appendingPathComponent("audio", isDirectory: true)
        guard let key = openWorkingCopyKey,
              ProjectWorkingCopy.home(key).standardizedFileURL == dataRoot.deletingLastPathComponent().standardizedFileURL else {
            if let staging { _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging) }
            return
        }
        var change = WorkingCopyCommit.Change(files: [
            (Project.timelineFilename, try JSONEncoder().encode(timeline)),
            (Project.manifestFilename, try JSONEncoder().encode(mediaManifest)),
            (ProjectEditorState.filename, try ProjectEditorState.capture(timeline)),
        ])
        if let staging {
            change.folders.append((dataRoot.lastPathComponent + "/audio", { try FileManager.default.moveItem(at: staging, to: $0) }))
        }
        try ProjectWorkingCopy.commit(key: key, change: change)
    }

    /// Replaces only the app's own song clip, at the position it has now, and returns the new one, or nil when the user already placed the song.
    private func placeProjectSong(_ song: MediaAsset) throws -> Clip? {
        var freedTrack: Int?
        var startFrame = 0
        if let placed = mediaManifest.songAnchorClip, let location = findClip(id: placed.id) {
            let clip = timeline.tracks[location.trackIndex].clips[location.clipIndex]
            if clip.mediaRef == song.id { return placed }
            if mediaManifest.ownsSongClip(clip) {
                startFrame = clip.startFrame
                timeline.tracks[location.trackIndex].clips.remove(at: location.clipIndex)
                if timeline.tracks[location.trackIndex].type == .audio, timeline.tracks[location.trackIndex].clips.isEmpty {
                    freedTrack = location.trackIndex
                }
            }
        }
        let userClips = timeline.tracks.filter { $0.type == .audio }.flatMap(\.clips).filter { $0.mediaRef == song.id }
        if userClips.count == 1, userClips[0].startFrame == 0 { return nil }
        let trackIndex = freedTrack
            ?? timeline.tracks.firstIndex { $0.type == .audio && $0.clips.isEmpty && !$0.muted }
            ?? insertTrack(at: timeline.tracks.count, type: .audio)
        let frames = max(
            1,
            Int((song.duration * Double(timeline.fps)).rounded())
        )
        let clipIds = placeClip(
            asset: song,
            trackIndex: trackIndex,
            startFrame: startFrame,
            durationFrames: frames,
            addLinkedAudio: false
        )
        guard clipIds.count == 1, let clip = clipFor(id: clipIds[0]) else {
            throw SongAnchorError.placementFailed
        }
        return clip
    }

    nonisolated private static func prepareProjectSong(
        _ source: URL,
        destinationFilename: String,
        dataRoot: URL,
        mediaDirectory: URL
    ) async throws -> PreparedProjectSong {
        let fm = FileManager.default
        let audioDirectory = dataRoot.appendingPathComponent("audio", isDirectory: true)
        let staging = dataRoot.appendingPathComponent(
            ".song-\(UUID().uuidString).partial",
            isDirectory: true
        )
        let undoStash = mediaDirectory.appendingPathComponent(ProjectWorkingCopy.songUndoPrefix + "\(UUID().uuidString).partial", isDirectory: true)
        var durableCopy: DurableMediaCopy?
        do {
            try fm.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            let currentSongs = AudioProjectLayout.songFiles(dataRoot: dataRoot)
            let currentDigest = currentSongs.count == 1
                ? try DurableMediaStore.digest(of: currentSongs[0])
                : nil
            try fm.copyItem(at: audioDirectory, to: staging)
            try removeSongs(in: staging)
            for directory in [previousSongs, chosenSongs] {
                try fm.createDirectory(at: undoStash.appendingPathComponent(directory, isDirectory: true), withIntermediateDirectories: true)
            }
            for song in currentSongs {
                try fm.copyItem(at: song, to: undoStash.appendingPathComponent(previousSongs).appendingPathComponent(song.lastPathComponent))
            }
            let stagedSong = staging.appendingPathComponent(destinationFilename)
            try fm.copyItem(at: source, to: stagedSong)
            try fm.copyItem(at: stagedSong, to: undoStash.appendingPathComponent(chosenSongs).appendingPathComponent(destinationFilename))

            let copy = try await DurableMediaStore.copy(
                source,
                into: mediaDirectory,
                reusableByDigest: [:]
            )
            durableCopy = copy
            let audio = try AVAudioFile(forReading: copy.url)
            guard audio.length > 0, audio.processingFormat.sampleRate > 0 else {
                throw SongAnchorError.invalidAudio(
                    "\(source.lastPathComponent) contains no decodable audio frames."
                )
            }
            let duration = Double(audio.length) / audio.processingFormat.sampleRate
            return PreparedProjectSong(
                audioDirectory: audioDirectory,
                stagingAudioDirectory: staging,
                undoStash: undoStash,
                destinationFilename: destinationFilename,
                durableCopy: copy,
                duration: duration,
                currentDigest: currentDigest,
                currentNames: currentSongs.map(\.lastPathComponent).sorted()
            )
        } catch {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: undoStash)
            if let durableCopy, durableCopy.created {
                try? fm.removeItem(at: durableCopy.url)
            }
            if let error = error as? SongAnchorError { throw error }
            if let error = error as? MediaImportError {
                throw SongAnchorError.preparationFailed(error.localizedDescription)
            }
            throw SongAnchorError.preparationFailed(error.localizedDescription)
        }
    }
}
