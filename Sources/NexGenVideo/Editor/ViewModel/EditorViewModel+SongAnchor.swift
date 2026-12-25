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
    let destinationFilename: String
    let durableCopy: DurableMediaCopy
    let duration: Double
    let currentDigest: String?
    let currentNames: [String]

    func discard(removeDurableCopy: Bool) {
        try? FileManager.default.removeItem(at: stagingAudioDirectory)
        if removeDurableCopy, durableCopy.created {
            try? FileManager.default.removeItem(at: durableCopy.url)
        }
    }
}

extension EditorViewModel {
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
              openWorkingCopyKey == expectedWorkingCopyKey else {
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

            if !pipelineSongReady {
                _ = try ProjectPackGate.requireLiveMutation(
                    projectURL: projectHome,
                    declaredPack: declaration.packName,
                    declaredBinding: declaration.binding,
                    declaredProductionContract: declaration.productionContract
                )
                _ = try FileManager.default.replaceItemAt(
                    prepared.audioDirectory,
                    withItemAt: prepared.stagingAudioDirectory
                )
            } else {
                try? FileManager.default.removeItem(at: prepared.stagingAudioDirectory)
            }

            if let previousAnchorId, previousAnchorId != song.id {
                mediaManifest.intakeRoleByAssetID.removeValue(forKey: previousAnchorId)
                if previousAnchorOwned, !timeline.tracks.contains(where: { $0.clips.contains { $0.mediaRef == previousAnchorId } }) {
                    let retiredURL = mediaAssets.first { $0.id == previousAnchorId }?.url
                    mediaAssets.removeAll { $0.id == previousAnchorId }
                    mediaManifest.entries.removeAll { $0.id == previousAnchorId }
                    if let retiredURL,
                       !mediaAssets.contains(where: {
                           $0.url.standardizedFileURL == retiredURL.standardizedFileURL
                       }) {
                        try? FileManager.default.removeItem(at: retiredURL)
                    }
                }
            }
        } catch {
            applyMediaLibrarySnapshot(before)
            if let existing {
                existing.originalFilename = previousOriginalFilename
                existing.duration = previousDuration ?? existing.duration
            }
            prepared.discard(removeDurableCopy: prepared.durableCopy.created)
            if let error = error as? SongAnchorError { throw error }
            throw SongAnchorError.preparationFailed(error.localizedDescription)
        }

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
        var durableCopy: DurableMediaCopy?
        do {
            try fm.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
            let currentSongs = AudioProjectLayout.songFiles(dataRoot: dataRoot)
            let currentDigest = currentSongs.count == 1
                ? try DurableMediaStore.digest(of: currentSongs[0])
                : nil
            try fm.copyItem(at: audioDirectory, to: staging)
            for song in try fm.contentsOfDirectory(
                at: staging,
                includingPropertiesForKeys: [.isRegularFileKey]
            ) where AudioProjectLayout.audioExtensions.contains(
                song.pathExtension.lowercased()
            ) {
                try fm.removeItem(at: song)
            }
            let stagedSong = staging.appendingPathComponent(destinationFilename)
            try fm.copyItem(at: source, to: stagedSong)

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
                destinationFilename: destinationFilename,
                durableCopy: copy,
                duration: duration,
                currentDigest: currentDigest,
                currentNames: currentSongs.map(\.lastPathComponent).sorted()
            )
        } catch {
            try? fm.removeItem(at: staging)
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
