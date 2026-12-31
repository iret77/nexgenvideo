import AVFoundation
import Foundation
import ImageIO
import NexGenEngine

struct TimelineWord {
    let index: Int
    let clipId: String
    let trackIndex: Int
    let clipStartFrame: Int
    let clipEndFrame: Int
    let text: String
    let startFrame: Int
    let endFrame: Int
}

extension ToolExecutor {
    private static let defaultReadVideoFrames = 6
    private static let readVideoMaxFrames = 12
    private nonisolated static let readVideoFrameMaxDimension: CGFloat = 512
    private nonisolated static let readVideoJPEGQuality: CGFloat = 0.7
    private static let inspectMaxSegments = 400
    private static let inspectMaxWords = 10000

    private static let getTimelineAllowedKeys: Set<String> = ["startFrame", "endFrame"]
    private static let captionRowLimit = 200
    private static let captionRowFormat = ["clipId", "startFrame", "durationFrames", "text"]

    func getTimeline(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        let home = editor.workingRoot
        let styleState = await Task.detached(priority: .utility) { () -> (ResolvedProductionStyleV1?, Bool, String?) in
            guard let home, let root = DataRootResolver.dataRoot(of: home) else { return (nil, false, nil) }
            do {
                guard let style = try ProductionStyleStoreV1.load(dataRoot: root) else { return (nil, false, nil) }
                let approved = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile).get("production_design").approved
                return (style, approved, nil)
            } catch { return (nil, false, error.localizedDescription) }
        }.value
        guard editor.workingRoot == home else { throw ToolError("The project changed while reading the timeline. Read the active project again.") }
        try validateUnknownKeys(args, allowed: Self.getTimelineAllowedKeys, path: "get_timeline")
        var window: Range<Int>?
        if args.int("startFrame") != nil || args.int("endFrame") != nil {
            let s = args.int("startFrame") ?? 0
            let e = args.int("endFrame") ?? Int.max
            guard s < e else {
                throw ToolError("Invalid window [\(s), \(e)): startFrame must be less than endFrame")
            }
            window = s..<e
        }

        guard var dict = try? JSONSerialization.jsonObject(
            with: JSONEncoder().encode(editor.timeline)
        ) as? [String: Any] else { throw ToolError("Failed to encode timeline") }
        if var tracks = dict["tracks"] as? [[String: Any]] {
            for i in tracks.indices {
                if let clips = tracks[i]["clips"] as? [[String: Any]] {
                    tracks[i]["clips"] = zip(clips, editor.timeline.tracks[i].clips).map { encoded, clip in
                        var encoded = encoded
                        encoded.removeValue(forKey: "compositing")
                        if clip.mediaType.isVisual {
                            let unsupported = clip.compositing != nil && clip.compositing?.supportedMode == nil
                            if clip.blendMode != .normal || unsupported { encoded["blendMode"] = clip.blendMode.rawValue }
                            if unsupported { encoded["blendModeUnsupported"] = true }
                        }
                        return encoded
                    }
                }
                tracks[i] = Self.compactTrack(tracks[i], window: window)
                // Report the displayed label (mirrored video numbering), not the stored seed.
                tracks[i]["label"] = editor.timelineTrackDisplayLabel(at: i)
            }
            dict["tracks"] = tracks
        }
        let visibleMarkers = window.map { range in
            editor.timeline.markers.filter { $0.intersects(range) }
        } ?? editor.timeline.markers
        dict["markers"] = visibleMarkers.map(Self.timelineMarkerPayload)
        dict["totalFrames"] = editor.timeline.totalFrames
        dict["blendModeContract"] = ["version": 1, "modes": ClipBlendMode.allCases.map(\.rawValue)]
        if let window {
            dict["window"] = [window.lowerBound, min(window.upperBound, editor.timeline.totalFrames)]
        }
        dict["currentFrame"] = editor.currentFrame
        if let style = styleState.0 {
            dict["productionStyle"] = [
                "approved": styleState.1,
                "resolved": try JSONSerialization.jsonObject(with: JSONEncoder().encode(style)),
                "editingInstruction": "Apply editing and timing to actual clip order and source ranges. Sequence criteria require observed assembled media; frame audits do not satisfy them.",
                "audioOwnership": editor.declaredPluginName == "musicvideo"
                    ? "The approved original song owns Musicvideo timing and music."
                    : "Follow the project's approved audio decisions; style is not spending approval.",
            ]
        } else if let failure = styleState.2 {
            dict["productionStyle"] = ["state": "stale_or_unreadable", "reason": failure,
                "action": "Explicitly rewind Production Design and replace or clear the style before production."]
        }
        guard let json = Self.jsonString(roundJSONFloatingPointNumbers(dict, toPlaces: 3)) else {
            throw ToolError("Failed to encode timeline")
        }
        return .ok(json)
    }

    static func timelineMarkerPayload(_ marker: TimelineMarker) -> [String: Any] {
        var payload: [String: Any] = [
            "markerId": marker.id,
            "startFrame": marker.startFrame,
            "durationFrames": marker.durationFrames,
            "endFrame": marker.endFrame,
            "title": marker.title,
            "note": marker.note,
        ]
        if let type = marker.type { payload["type"] = type.rawValue }
        if let color = marker.color { payload["color"] = color.hexString }
        return payload
    }

    private static let trackDefaults: [String: Any] = ["muted": false, "hidden": false, "syncLocked": true]

    private static let clipDefaults: [String: Any] = {
        var clip = Clip(mediaRef: "", startFrame: 0, durationFrames: 0)
        clip.textStyle = TextStyle()
        guard let data = try? JSONEncoder().encode(clip),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        // Identity fields stay; sourceClipType strips only when it matches mediaType.
        for key in ["id", "mediaRef", "startFrame", "durationFrames", "sourceClipType"] {
            obj.removeValue(forKey: key)
        }
        return obj
    }()

    private static func compactTrack(_ track: [String: Any], window: Range<Int>?) -> [String: Any] {
        var out = strippingDefaults(track, trackDefaults)
        guard let rawClips = track["clips"] as? [[String: Any]] else { return out }
        let compacted = rawClips.map { compactClip($0) }

        var loose: [[String: Any]] = []
        var groupOrder: [String] = []
        var grouped: [String: [[String: Any]]] = [:]
        for clip in compacted {
            if let gid = clip["captionGroupId"] as? String {
                if grouped[gid] == nil { groupOrder.append(gid) }
                grouped[gid, default: []].append(clip)
            } else {
                loose.append(clip)
            }
        }

        var groups: [[String: Any]] = []
        for gid in groupOrder {
            let (group, deviants) = captionGroup(gid: gid, members: grouped[gid] ?? [], window: window)
            groups.append(group)
            loose.append(contentsOf: deviants)
        }
        loose.sort { intValue($0["startFrame"]) < intValue($1["startFrame"]) }

        let visible = window.map { w in loose.filter { clipIntersects($0, w) } } ?? loose
        out["clips"] = visible
        if visible.count < loose.count { out["totalClips"] = loose.count }
        if !groups.isEmpty { out["captionGroups"] = groups }
        return out
    }

    private static func compactClip(_ clip: [String: Any]) -> [String: Any] {
        var out = compactClipKeyframes(clip)
        if let s = out["sourceClipType"] as? String, s == out["mediaType"] as? String {
            out.removeValue(forKey: "sourceClipType")
        }
        // Text has no source media; trims are placement bookkeeping, not signal.
        if out["mediaType"] as? String == "text" {
            out.removeValue(forKey: "trimStartFrame")
            out.removeValue(forKey: "trimEndFrame")
        }
        return strippingDefaults(out, clipDefaults)
    }

    /// Removes keys whose values equal the defaults; recurses into nested objects.
    private static func strippingDefaults(_ dict: [String: Any], _ defaults: [String: Any]) -> [String: Any] {
        var out = dict
        for (key, def) in defaults {
            guard let val = out[key] else { continue }
            if let v = val as? [String: Any], let d = def as? [String: Any] {
                let stripped = strippingDefaults(v, d)
                if stripped.isEmpty { out.removeValue(forKey: key) } else { out[key] = stripped }
            } else if (val as? NSObject)?.isEqual(def) == true {
                out.removeValue(forKey: key)
            }
        }
        return out
    }

    /// Collapses one caption group into shared properties + compact rows.
    private static func captionGroup(
        gid: String, members: [[String: Any]], window: Range<Int>?
    ) -> (group: [String: Any], deviants: [[String: Any]]) {
        let rowKeys: Set<String> = ["id", "startFrame", "durationFrames", "textContent", "captionGroupId"]
        var counts: [String: Int] = [:]
        var modalKey = ""
        var shared: [String: Any] = [:]
        let entries: [(clip: [String: Any], key: String)] = members.map { clip in
            var residual = clip.filter { !rowKeys.contains($0.key) }
            // Caption boxes are auto-fit per text; size is derived data, not signal.
            if var t = residual["transform"] as? [String: Any] {
                t.removeValue(forKey: "width")
                t.removeValue(forKey: "height")
                if t.isEmpty { residual.removeValue(forKey: "transform") } else { residual["transform"] = t }
            }
            let key = canonicalJSON(residual)
            counts[key, default: 0] += 1
            if counts[key]! > counts[modalKey, default: 0] {
                modalKey = key
                shared = residual
            }
            return (clip, key)
        }

        var rows: [[Any]] = []
        var deviants: [[String: Any]] = []
        var frameMin = Int.max
        var frameMax = 0
        for (clip, key) in entries {
            let start = intValue(clip["startFrame"])
            let end = start + intValue(clip["durationFrames"])
            frameMin = min(frameMin, start)
            frameMax = max(frameMax, end)
            if key == modalKey {
                rows.append([clip["id"] ?? "", start, end - start, clip["textContent"] ?? ""])
            } else {
                deviants.append(clip)
            }
        }

        let total = rows.count
        if let window {
            rows = rows.filter { intValue($0[1]) < window.upperBound && intValue($0[1]) + intValue($0[2]) > window.lowerBound }
        }
        rows.sort { intValue($0[1]) < intValue($1[1]) }
        let shown = Array(rows.prefix(captionRowLimit))

        var group: [String: Any] = [
            "captionGroupId": gid,
            "clipCount": total,
            "frameRange": [frameMin, frameMax],
            "clipFormat": captionRowFormat,
            "clips": shown,
        ]
        if !shared.isEmpty { group["shared"] = shared }
        if shown.count < total {
            group["clipsNote"] = "Showing \(shown.count) of \(total) caption clips. Page with startFrame/endFrame."
        }
        return (group, deviants)
    }

    private static func canonicalJSON(_ obj: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private static func clipIntersects(_ clip: [String: Any], _ window: Range<Int>) -> Bool {
        let start = intValue(clip["startFrame"])
        return start < window.upperBound && start + intValue(clip["durationFrames"]) > window.lowerBound
    }

    private static func intValue(_ value: Any?) -> Int {
        guard let value else { return 0 }
        return ToolIntegerArgument.exact(value) ?? 0
    }

    private static func compactClipKeyframes(_ clip: [String: Any]) -> [String: Any] {
        var out = clip
        var keyframes: [String: Any] = [:]
        for (trackKey, propKey, valueShape) in [
            ("volumeTrack", "volume", KeyframeValueShape.scalar),
            ("opacityTrack", "opacity", KeyframeValueShape.scalar),
            ("rotationTrack", "rotation", KeyframeValueShape.scalar),
            ("positionTrack", "position", KeyframeValueShape.pair),
            ("scaleTrack", "scale", KeyframeValueShape.pair),
            ("cropTrack", "crop", KeyframeValueShape.crop),
        ] {
            if let track = clip[trackKey] as? [String: Any],
               let kfs = track["keyframes"] as? [[String: Any]],
               !kfs.isEmpty {
                keyframes[propKey] = kfs.map { kf -> [Any] in
                    var row: [Any] = [kf["frame"] ?? 0]
                    row.append(contentsOf: valueShape.values(from: kf["value"]))
                    if let interp = kf["interpolationOut"] as? String, interp != "smooth" {
                        row.append(interp)
                    }
                    return row
                }
            }
            out.removeValue(forKey: trackKey)
        }
        if !keyframes.isEmpty { out["keyframes"] = keyframes }
        return out
    }

    private enum KeyframeValueShape {
        case scalar, pair, crop

        func values(from raw: Any?) -> [Any] {
            switch self {
            case .scalar:
                return [raw ?? 0]
            case .pair:
                guard let v = raw as? [String: Any] else { return [0, 0] }
                return [v["a"] ?? 0, v["b"] ?? 0]
            case .crop:
                guard let v = raw as? [String: Any] else { return [0, 0, 0, 0] }
                return [v["top"] ?? 0, v["right"] ?? 0, v["bottom"] ?? 0, v["left"] ?? 0]
            }
        }
    }

    func getMedia(_ editor: EditorViewModel) throws -> ToolResult {
        // Source from the live library (`mediaAssets`), not the persisted manifest: only the
        // library knows an asset is generating/downloading/failed. A manifest entry appears
        // only once a generation SUCCEEDS, so reading the manifest here left the agent blind to
        // anything in-flight or failed (it would poll forever and conclude the job never ran).
        // Per-entry shape stays identical to the manifest (toManifestEntry) plus generationStatus.
        let projectURL = editor.workingRoot
        var entries: [Any] = []
        for asset in editor.mediaAssets {
            guard var obj = Self.encodeAsJSONObject(asset.toManifestEntry(projectURL: projectURL)) as? [String: Any] else {
                continue
            }
            obj["fileName"] = asset.userFacingFilename
            obj["generationStatus"] = asset.generationStatusToken
            if case .failed(let message) = asset.generationStatus {
                obj["error"] = message
            }
            entries.append(obj)
        }
        let manifest: [String: Any] = [
            "version": editor.mediaManifest.version,
            "entries": entries,
            "folders": Self.encodeAsJSONObject(editor.mediaManifest.folders) ?? [],
        ]
        guard let json = Self.jsonString(roundJSONFloatingPointNumbers(manifest, toPlaces: 3)) else {
            throw ToolError("Failed to encode media")
        }
        return .ok(json)
    }

    private static let inspectMediaAllowedKeys: Set<String> = [
        "mediaRef", "clipId", "maxFrames", "startSeconds", "endSeconds", "wordTimestamps", "overview",
        "coordinateGrid",
    ]

    func inspectMedia(_ editor: EditorViewModel, _ args: [String: Any]) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: Self.inspectMediaAllowedKeys, path: "inspect_media")
        let mediaRef = try args.requireString("mediaRef")
        let asset = try asset(mediaRef, editor: editor)
        let coordinateGrid = args.bool("coordinateGrid") ?? false
        if coordinateGrid {
            guard asset.type == .image || asset.type == .video || asset.type == .lottie else {
                throw ToolError("coordinateGrid requires image, video, or Lottie frames")
            }
            if args.bool("overview") == true {
                throw ToolError("coordinateGrid is unavailable with overview because each storyboard tile has its own source coordinates")
            }
        }
        let url = asset.url
        guard FileManager.default.fileExists(atPath: url.path) else {
            switch asset.generationStatus {
            case .downloading:
                throw ToolError("Asset \(asset.id) is still downloading. Poll get_media and retry once generationStatus becomes 'none'.")
            case .generating:
                throw ToolError("Asset \(asset.id) is still generating. Poll get_media and retry once generationStatus becomes 'none'.")
            case .rendering:
                throw ToolError("Asset \(asset.id) is still rendering. Poll get_media and retry once generationStatus becomes 'none'.")
            case .failed(let msg):
                throw ToolError("Asset \(asset.id) failed: \(msg)")
            case .none:
                throw ToolError("Media file not on disk: \(asset.userFacingFilename)")
            }
        }

        var mapping: (clip: Clip, fps: Int)?
        if let clipId = args.string("clipId") {
            guard let loc = editor.findClip(id: clipId) else {
                throw ToolError("Clip not found: \(clipId)")
            }
            let clip = editor.timeline.tracks[loc.trackIndex].clips[loc.clipIndex]
            guard clip.mediaRef == mediaRef else {
                throw ToolError("Clip \(clipId) does not reference mediaRef \(mediaRef) (it references \(clip.mediaRef))")
            }
            mapping = (clip, editor.timeline.fps)
        }

        switch asset.type {
        case .image: return try await readImage(asset: asset, coordinateGrid: coordinateGrid, editor: editor)
        case .video: return try await readVideo(editor: editor, asset: asset, args: args, mapping: mapping, coordinateGrid: coordinateGrid)
        case .audio: return try await readAudio(editor: editor, asset: asset, args: args, mapping: mapping)
        case .lottie: return try await readLottie(asset: asset, args: args, coordinateGrid: coordinateGrid)
        case .subtitle: return try await readSubtitle(asset: asset)
        case .document: return try readDocument(asset: asset)
        case .text: throw ToolError("Text clips are not stored as media assets.")
        }
    }

    private func readSubtitle(asset: MediaAsset) async throws -> ToolResult {
        let document: SubtitleDocument
        do {
            document = try await SubtitleFileParser.parseFile(at: asset.url)
        } catch {
            throw ToolError("Failed to parse caption file: \(error.localizedDescription)")
        }
        let limit = 500
        var meta = Self.baseMeta(for: asset)
        meta["cueCount"] = document.cues.count
        meta["language"] = document.languageIdentifier ?? NSNull()
        meta["cues"] = document.cues.prefix(limit).map { cue in
            [
                "startSeconds": cue.start.seconds,
                "endSeconds": cue.end.seconds,
                "text": cue.text,
            ] as [String: Any]
        }
        if document.cues.count > limit {
            meta["note"] = "Showing the first \(limit) of \(document.cues.count) cues."
        }
        guard let json = Self.jsonString(roundJSONFloatingPointNumbers(meta, toPlaces: 3)) else {
            throw ToolError("Failed to encode caption metadata")
        }
        return .ok(json)
    }

    private static func sourceRange(_ args: [String: Any], duration: Double) throws -> ClosedRange<Double>? {
        let start = args.double("startSeconds")
        let end = args.double("endSeconds")
        guard start != nil || end != nil else { return nil }
        let s = max(start ?? 0, 0)
        let e = min(end ?? duration, duration)
        guard s < e else {
            throw ToolError("Invalid time range [\(s), \(e)] for media of duration \(duration)s")
        }
        return s...e
    }

    static func timelineMappingMeta(clip: Clip, fps: Int) -> [String: Any] {
        [
            "clipId": clip.id,
            "clipStartFrame": clip.startFrame,
            "clipEndFrame": clip.endFrame,
            "fps": fps,
            "note": "transcription segments/words are project frames for this clip; out-of-range entries are dropped.",
        ]
    }

    private func readImage(asset: MediaAsset, coordinateGrid: Bool, editor: EditorViewModel) async throws -> ToolResult {
        let inspectedProject = editor.workingRoot
        let url = asset.url
        let before = try await Task.detached(priority: .utility) { try FileDigest.sha256(of: url) }.value
        let encoded = await Task.detached(priority: .userInitiated) {
            let output: ImageEncoder.Output?
            if coordinateGrid,
               let image = ImageEncoder.thumbnail(url: url, maxPixelSize: ImageEncoder.maxLongestEdge) {
                output = InspectFrameGrid.encode(image)
            } else {
                output = ImageEncoder.encode(url: url)
            }
            return output.map {
                (base64: $0.data.base64EncodedString(), mime: $0.mime, encodedByteSize: $0.data.count)
            }
        }.value
        guard let encoded else {
            throw ToolError("Failed to read or decode image file")
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
        var meta = Self.baseMeta(for: asset)
        meta["mimeType"] = encoded.mime
        meta["byteSize"] = fileSize
        meta["encodedByteSize"] = encoded.encodedByteSize
        if coordinateGrid { meta["coordinateGrid"] = InspectFrameGrid.metadata }
        if let props = Self.imagePropertiesSummary(at: url) {
            meta["imageProperties"] = props
        }
        let wholeImage = Data(base64Encoded: encoded.base64)
        var detail: (coverage: FrameInspectionCoverageV1, tiles: [ImageEncoder.Output])?
        if !coordinateGrid, asset.isGenerated, let wholeImage,
           let root = inspectedProject.flatMap({ DataRootResolver.dataRoot(of: $0) }),
           try ProductionKnowledgePinStoreV1.load(dataRoot: root)?.revision.appliesEvidenceDoctrine == true {
            detail = await Task.detached(priority: .userInitiated) {
                FrameInspectionCoverageV1.inspect(url: url, sourceSHA256: before, whole: wholeImage)
            }.value
            guard detail != nil else { throw ToolError("The generated image could not be read at source resolution.") }
        }
        let after = try await Task.detached(priority: .utility) { try FileDigest.sha256(of: url) }.value
        guard before == after else {
            throw ToolError("The image changed during inspection. Inspect it again.")
        }
        guard editor.workingRoot == inspectedProject else {
            throw ToolError("The project changed during image inspection. Inspect the image in the active project again.")
        }
        if let home = inspectedProject, DataRootResolver.dataRoot(of: home) != nil,
           let wholeImage {
            let receipt = try imageObservations.observe(project: home, sourceSHA256: before, image: wholeImage, mediaID: asset.id,
                                                        coverage: detail?.coverage)
            meta["observationReceipt"] = receipt.id
            meta["observationNote"] = "This receipt identifies the image supplied in this tool result; it is not a visual verdict."
            if asset.generationInput != nil, let root = DataRootResolver.dataRoot(of: home),
               let request = try? ImageVerdictBasis.current(of: asset, editor: editor, dataRoot: root).request {
                meta["expected"] = request.expected
                meta["depicts"] = request.depicts
                meta["lettering"] = request.lettering
                meta["referenceShotID"] = request.referenceShotID
                meta["obligationID"] = request.obligationID
                meta["look"] = request.look
            }
        }
        if let coverage = detail?.coverage {
            meta["coverage"] = coverage.statement
            meta["detailTiles"] = coverage.tiles.enumerated().map { index, tile in
                ["image": index + 2, "x": tile.x, "y": tile.y, "width": tile.width, "height": tile.height]
            }
            meta["inspectionNote"] = "Image 1 is the whole picture: read it first, with its edges and background. The following images are its tiles in the listed order, located in source pixels from the top left; neighbouring tiles overlap. Trace limbs, grips and contacts across tile edges."
        }

        guard let metaJSON = Self.jsonString(roundJSONFloatingPointNumbers(meta, toPlaces: 3)) else {
            throw ToolError("Failed to encode metadata")
        }
        var content: [ToolResult.Block] = [.image(base64: encoded.base64, mediaType: encoded.mime)]
        for tile in detail?.tiles ?? [] {
            content.append(.image(base64: tile.data.base64EncodedString(), mediaType: tile.mime))
        }
        content.append(.text(metaJSON))
        return ToolResult(content: content, isError: false)
    }

    private func readVideo(
        editor: EditorViewModel,
        asset: MediaAsset,
        args: [String: Any],
        mapping: (clip: Clip, fps: Int)? = nil,
        coordinateGrid: Bool
    ) async throws -> ToolResult {
        guard asset.duration > 0 else { throw ToolError("Video has zero duration: \(asset.name)") }

        let range = try Self.sourceRange(args, duration: asset.duration)
        let windowStart = range?.lowerBound ?? 0
        let windowEnd = range?.upperBound ?? asset.duration

        var meta = Self.baseMeta(for: asset)
        meta["hasAudio"] = asset.hasAudio
        if let range { meta["timeRange"] = [range.lowerBound, range.upperBound] }

        // A generated video of a pipeline project can be judged later; the receipt says which bytes and frames were shown.
        let judged = asset.generationInput == nil ? nil : editor.workingRoot.flatMap { DataRootResolver.dataRoot(of: $0) == nil ? nil : $0 }
        let source = asset.url
        let before = judged == nil ? nil : try await Task.detached(priority: .utility) { try FileDigest.sha256(of: source) }.value

        // Frames/overview and transcription touch independent subsystems — run them concurrently
        let url = asset.url
        let hasAudio = asset.hasAudio
        let wantsOverview = args.bool("overview") == true
        let requested = args.int("maxFrames") ?? Self.defaultReadVideoFrames
        let frameCount = max(1, min(requested, Self.readVideoMaxFrames))
        async let visualTask = Self.extractVisual(
            url: url, name: asset.name, overview: wantsOverview,
            frameCount: frameCount, start: windowStart, end: windowEnd,
            coordinateGrid: coordinateGrid
        )
        async let transcriptTask: Result<TranscriptionResult, Error>? = {
            guard hasAudio else { return nil }
            do { return .success(try await TranscriptCache.shared.transcript(for: url, isVideo: true, range: range)) }
            catch { return .failure(error) }
        }()

        var imageBlocks: [ToolResult.Block] = []
        let shown: Data
        switch try await visualTask {
        case .overview(let jpeg, let timestamps):
            shown = jpeg
            meta["overview"] = ["tileTimestamps": timestamps.map { $0.jsonRounded(toPlaces: 3) }]
            imageBlocks = [.image(base64: jpeg.base64EncodedString(), mediaType: "image/jpeg")]
        case .frames(let frames):
            shown = frames.reduce(into: Data()) { $0.append($1.jpeg) }
            meta["frameTimestamps"] = frames.map { $0.timestamp.jsonRounded(toPlaces: 3) }
            if coordinateGrid { meta["coordinateGrid"] = InspectFrameGrid.metadata }
            imageBlocks = frames.map { .image(base64: $0.jpeg.base64EncodedString(), mediaType: "image/jpeg") }
        }

        switch await transcriptTask {
        case .success(let transcript):
            meta["transcription"] = Self.transcriptionMeta(
                from: transcript, mapping: mapping, includeWords: args.bool("wordTimestamps") ?? false
            )
        case .failure(let error):
            Log.transcription.error("video transcription failed: \(error.localizedDescription)")
            meta["transcriptionError"] = error.localizedDescription
        case nil:
            break
        }
        if let mapping { meta["timelineMapping"] = Self.timelineMappingMeta(clip: mapping.clip, fps: mapping.fps) }
        if let judged, let before {
            guard try await Task.detached(priority: .utility, operation: { try FileDigest.sha256(of: source) }).value == before,
                  editor.workingRoot == judged else {
                throw ToolError("The video or its project changed during inspection. Inspect it again.")
            }
            meta["observationReceipt"] = try imageObservations.observe(project: judged, sourceSHA256: before, image: shown, mediaID: asset.id).id
            meta["observationNote"] = "This receipt identifies the video frames supplied in this tool result; it is not a visual verdict."
        }

        guard let metaJSON = Self.jsonString(roundJSONFloatingPointNumbers(meta, toPlaces: 3)) else {
            throw ToolError("Failed to encode metadata")
        }
        return ToolResult(content: imageBlocks + [.text(metaJSON)], isError: false)
    }

    private enum Visual: Sendable {
        case frames([(timestamp: Double, jpeg: Data)])
        case overview(jpeg: Data, timestamps: [Double])
    }

    private nonisolated static func extractVisual(
        url: URL, name: String, overview: Bool, frameCount: Int, start: Double, end: Double,
        coordinateGrid: Bool
    ) async throws -> Visual {
        if overview {
            do {
                let sheet = try await OverviewRenderer.make(url: url, start: start, end: end)
                return .overview(jpeg: sheet.jpeg, timestamps: sheet.timestamps)
            } catch {
                throw ToolError("Overview failed: \(error.localizedDescription)")
            }
        }

        let asset = AVURLAsset(url: url)
        guard (try? await asset.loadTracks(withMediaType: .video).first) != nil else {
            throw ToolError("No video track available in \(name)")
        }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(
            width: readVideoFrameMaxDimension,
            height: readVideoFrameMaxDimension
        )
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)

        var frames: [(timestamp: Double, jpeg: Data)] = []
        for i in 0..<frameCount {
            let t = start + (end - start) * (Double(i) + 0.5) / Double(frameCount)
            let cmTime = CMTime(seconds: t, preferredTimescale: 600)
            guard let cgImage = try? await generator.image(at: cmTime).image else { continue }
            let inspectedImage = coordinateGrid ? InspectFrameGrid.apply(to: cgImage) : cgImage
            guard let jpeg = ImageEncoder.encodeJPEG(inspectedImage, quality: readVideoJPEGQuality) else { continue }
            frames.append((timestamp: t, jpeg: jpeg))
        }
        guard !frames.isEmpty else { throw ToolError("Failed to extract frames from \(name)") }
        return .frames(frames)
    }

    /// A document's content IS its inspection — a story script the user put in the library is there to
    /// be read. Bounded: the agent gets a prefix plus the true size, so a novel-length file can't
    /// swamp the context window without the agent knowing it was cut.
    private func readDocument(asset: MediaAsset) throws -> ToolResult {
        guard let data = try? Data(contentsOf: asset.url) else {
            throw ToolError("Couldn't read \(asset.name) — the file is missing or unreadable.")
        }
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
            throw ToolError("\(asset.name) isn't readable as text.")
        }
        let limit = Self.readDocumentMaxCharacters
        let body = String(text.prefix(limit))
        var meta = Self.baseMeta(for: asset)
        meta["characters"] = text.count
        meta["truncated"] = text.count > limit
        if text.count > limit {
            meta["note"] = "First \(limit) characters of \(text.count). Ask for a specific section if you need more."
        }
        guard let metaJSON = Self.jsonString(meta) else { throw ToolError("Failed to encode metadata") }
        return ToolResult(content: [.text(body), .text(metaJSON)], isError: false)
    }

    private static let readDocumentMaxCharacters = 20_000

    private func readLottie(asset: MediaAsset, args: [String: Any], coordinateGrid: Bool) async throws -> ToolResult {
        let count = max(1, min(args.int("maxFrames") ?? Self.defaultReadVideoFrames, Self.readVideoMaxFrames))
        let (lottieMeta, frames) = try await LottieVideoGenerator.sampleFrames(fileAt: asset.url, count: count)
        guard !frames.isEmpty else { throw ToolError("Failed to render Lottie frames from \(asset.name)") }

        var meta = Self.baseMeta(for: asset)
        meta["framerate"] = lottieMeta.framerate
        meta["frameCount"] = lottieMeta.frameCount
        meta["durationSeconds"] = lottieMeta.duration
        meta["sampledFrameIndices"] = frames.map(\.frameIndex)
        if coordinateGrid { meta["coordinateGrid"] = InspectFrameGrid.metadata }
        meta["note"] = "Lottie frames sampled evenly across the animation; transparent areas composited over gray."

        let imageBlocks: [ToolResult.Block] = frames.compactMap { frame in
            Self.compositeJPEG(frame.image, coordinateGrid: coordinateGrid).map { .image(base64: $0.base64EncodedString(), mediaType: "image/jpeg") }
        }
        guard !imageBlocks.isEmpty else { throw ToolError("Failed to encode Lottie frames") }
        guard let metaJSON = Self.jsonString(roundJSONFloatingPointNumbers(meta, toPlaces: 3)) else {
            throw ToolError("Failed to encode metadata")
        }
        return ToolResult(content: imageBlocks + [.text(metaJSON)], isError: false)
    }

    /// Composites an alpha frame over mid-gray so transparent regions read clearly to the model.
    private static func compositeJPEG(_ image: CGImage, coordinateGrid: Bool, quality: CGFloat = 0.7) -> Data? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage().flatMap {
            ImageEncoder.encodeJPEG(coordinateGrid ? InspectFrameGrid.apply(to: $0) : $0, quality: quality)
        }
    }

    private func readAudio(editor: EditorViewModel, asset: MediaAsset, args: [String: Any], mapping: (clip: Clip, fps: Int)? = nil) async throws -> ToolResult {
        let range = try Self.sourceRange(args, duration: asset.duration)
        let transcript: TranscriptionResult
        do {
            transcript = try await TranscriptCache.shared.transcript(for: asset.url, isVideo: false, range: range)
        } catch {
            throw ToolError("Transcription failed: \(error.localizedDescription)")
        }

        var meta = Self.baseMeta(for: asset)
        if let range { meta["timeRange"] = [range.lowerBound, range.upperBound] }
        let transcription = Self.transcriptionMeta(
            from: transcript, mapping: mapping, includeWords: args.bool("wordTimestamps") ?? false
        )
        for (k, v) in transcription { meta[k] = v }
        if let mapping { meta["timelineMapping"] = Self.timelineMappingMeta(clip: mapping.clip, fps: mapping.fps) }
        guard let metaJSON = Self.jsonString(roundJSONFloatingPointNumbers(meta, toPlaces: 3)) else {
            throw ToolError("Failed to encode metadata")
        }
        return .ok(metaJSON)
    }

    private static func transcriptionMeta(
        from transcript: TranscriptionResult,
        mapping: (clip: Clip, fps: Int)? = nil,
        includeWords: Bool = false
    ) -> [String: Any] {
        var out: [String: Any] = [
            "timing": mapping == nil ? "sourceSeconds" : "projectFrames",
        ]
        if let lang = transcript.language { out["language"] = lang }

        let rows: [(row: [Any], sourceEnd: Double)]
        if let mapping {
            rows = transcript.segments.compactMap { s in
                guard let f = spanFrames(start: s.start, end: s.end, clip: mapping.clip, fps: mapping.fps) else { return nil }
                return ([s.text, f.start, f.end], s.end)
            }
        } else {
            rows = transcript.segments.map { ([$0.text, round2OrNull($0.start), round2OrNull($0.end)], $0.end) }
        }
        out["segments"] = rows.prefix(inspectMaxSegments).map(\.row)
        if rows.count > inspectMaxSegments, let lastEnd = rows.prefix(inspectMaxSegments).last?.sourceEnd {
            out["totalSegments"] = rows.count
            out["nextStartSeconds"] = round2OrNull(lastEnd)
            out["segmentsNote"] = "First \(inspectMaxSegments) of \(rows.count) segments. Continue with startSeconds = nextStartSeconds."
        }

        if includeWords {
            let words: [[Any]]
            if let mapping {
                words = wordFrames(transcript, clip: mapping.clip, fps: mapping.fps).map { [$0.text, $0.start, $0.end] }
            } else {
                words = transcript.words.map { [$0.text, round2OrNull($0.start), round2OrNull($0.end)] }
            }
            out["words"] = Array(words.prefix(inspectMaxWords))
            if words.count > inspectMaxWords {
                out["totalWords"] = words.count
                out["wordsNote"] = "First \(inspectMaxWords) of \(words.count) words. Narrow with startSeconds/endSeconds."
            }
        }
        return out
    }

    private static let getTranscriptAllowedKeys: Set<String> = ["startFrame", "endFrame", "clipId", "wordTimestamps"]

    func getTranscript(_ editor: EditorViewModel, _ args: [String: Any], origin: ToolCallOrigin = .direct) async throws -> ToolResult {
        try validateUnknownKeys(args, allowed: Self.getTranscriptAllowedKeys, path: "get_transcript")
        let fps = editor.timeline.fps
        let clipFilter = args.string("clipId")
        let windowStart = args.int("startFrame")
        let windowEnd = args.int("endFrame")
        if let s = windowStart, let e = windowEnd, s >= e {
            throw ToolError("startFrame (\(s)) must be less than endFrame (\(e))")
        }
        if let clipFilter {
            guard editor.findClip(id: clipFilter) != nil else {
                throw ToolError("Clip \(clipFilter) not found.")
            }
            guard editor.captionTargets(ids: []).contains(where: { $0.id == clipFilter }) else {
                throw ToolError("Clip \(clipFilter) has no transcribable audio. If it's a video with linked audio, scope to the linked audio clip instead.")
            }
        }

        let assigned = editor.agentService.captionRevisionScope(from: origin)
        let (allWords, skipped) = try await timelineWords(editor, scope: assigned?.kind == .speechCuts ? assigned : nil)

        var clipsOut: [[String: Any]] = []
        var totalWords = 0
        var remaining = Self.inspectMaxWords
        var lastEnd: Int?
        forEachTimelineClipGroup(in: allWords) { clipId, trackIndex, clipStartFrame, clipEndFrame, clipWords in
            if let clipFilter, clipId != clipFilter { return }

            var rows: [[Any]] = []
            for w in clipWords {
                if let ws = windowStart, w.endFrame <= ws { continue }
                if let we = windowEnd, w.startFrame >= we { continue }
                totalWords += 1
                guard remaining > 0 else { continue }
                rows.append([w.index, w.text, w.startFrame, w.endFrame])
                remaining -= 1
                lastEnd = w.endFrame
            }
            guard !rows.isEmpty else { return }
            clipsOut.append(["clipId": clipId, "trackIndex": trackIndex,
                             "startFrame": clipStartFrame, "endFrame": clipEndFrame,
                             "words": rows])
        }

        var out: [String: Any] = [
            "fps": fps, "timing": "projectFrames",
            "wordFormat": ["index", "text", "start", "end"], "clips": clipsOut,
        ]
        if totalWords > Self.inspectMaxWords {
            out["totalWords"] = totalWords
            if let lastEnd {
                out["nextStartFrame"] = lastEnd
                out["wordsNote"] = "First \(Self.inspectMaxWords) of \(totalWords) words. Continue with startFrame = nextStartFrame."
            }
        }
        if !skipped.isEmpty { out["skipped"] = skipped }

        guard let json = Self.jsonString(out) else { throw ToolError("Failed to encode transcript") }
        return .ok(json)
    }

    func timelineWords(_ editor: EditorViewModel, scope: CaptionRevisionScope? = nil) async throws -> (words: [TimelineWord], skipped: [[String: Any]]) {
        try scope?.validateIdentity(editor)
        let state = CaptionProjectState(editor)
        let fps = editor.timeline.fps
        let assetsById = Dictionary(editor.mediaAssets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var filenamesByURL: [URL: String] = [:]
        struct Frag { let clipId: String; let trackIndex: Int; let clip: Clip; let url: URL; let isVideo: Bool }
        var frags: [Frag] = []
        var skipped: [[String: Any]] = []
        var isVideoByURL: [URL: Bool] = [:]
        for clip in editor.captionTargets(ids: []) {
            guard let loc = editor.findClip(id: clip.id) else { continue }
            guard let asset = assetsById[clip.mediaRef] else {
                skipped.append(["clipId": clip.id, "reason": "The source is unavailable."]); continue
            }
            guard let url = editor.mediaResolver.resolveURL(for: asset.id) else {
                skipped.append(["clipId": clip.id, "file": asset.userFacingFilename, "reason": "The source is unavailable."]); continue
            }
            let isVideo = asset.type == .video
            frags.append(Frag(clipId: clip.id, trackIndex: loc.trackIndex, clip: clip, url: url, isVideo: isVideo))
            filenamesByURL[url] = asset.userFacingFilename
            isVideoByURL[url] = isVideo || isVideoByURL[url] == true
        }

        let inputs = Dictionary(frags.map { ($0.clip.mediaRef, $0.url) }, uniquingKeysWith: { first, _ in first })
        let preparation = Task.detached(priority: .userInitiated) { try CaptionInputSnapshot.freeze(inputs, skippingUnavailable: scope == nil) }
        let frozen = try await withTaskCancellationHandler { try await preparation.value } onCancel: { preparation.cancel() }
        defer { frozen.discard() }
        try state.validate(editor)
        try scope?.validateFrozen(frozen)
        var reported = Set<URL>()
        for (id, reason) in frozen.unavailable.sorted(by: { $0.key < $1.key }) {
            guard let url = inputs[id], reported.insert(url).inserted else { continue }
            skipped.append(["file": filenamesByURL[url] ?? "Unavailable source", "reason": reason])
        }
        var transcripts: [URL: TranscriptionResult] = [:]
        var attempted = Set<URL>()
        for source in frozen.sources.values.sorted(by: { $0.original.path < $1.original.path }) where attempted.insert(source.original).inserted {
            do {
                transcripts[source.original] = try await editor.captionTranscriptionClient.transcribeFrozen(source,
                    video: isVideoByURL[source.original] ?? true, range: nil, censor: false, locale: nil)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                skipped.append(["file": filenamesByURL[source.original] ?? MediaFilename.display(
                    originalFilename: nil, name: "", storageURL: source.original), "reason": error.localizedDescription])
            }
            try state.validate(editor)
        }
        let verification = Task.detached(priority: .userInitiated) { try frozen.validateSources() }
        try await withTaskCancellationHandler { try await verification.value } onCancel: { verification.cancel() }
        try state.validate(editor)
        guard frozen.sources.allSatisfy({ editor.mediaResolver.resolveURL(for: $0.key) == $0.value.original }) else {
            throw EditorViewModel.CaptionError.sourceChanged
        }

        try scope?.validateIdentity(editor)
        if scope != nil, !skipped.isEmpty {
            throw ToolError("The complete speech transcript is unavailable. Relink or transcribe the missing source before requesting cuts.")
        }
        var words: [TimelineWord] = []
        for frag in frags.sorted(by: { ($0.clip.startFrame, $0.trackIndex, $0.clipId) < ($1.clip.startFrame, $1.trackIndex, $1.clipId) }) {
            guard let transcript = transcripts[frag.url] else { continue }
            let visStart = Double(frag.clip.trimStartFrame)
            let visEnd = visStart + Double(frag.clip.durationFrames) * max(frag.clip.speed, 0.0001)
            var rows: [(start: Int, end: Int, text: String)] = []
            for w in transcript.words {
                guard let s = w.start, let e = w.end else { continue }
                // Assign a word to the clip whose visible range contains its midpoint.
                let midFrame = (s + e) / 2 * Double(fps)
                guard midFrame >= visStart, midFrame < visEnd,
                      let f = Self.spanFrames(start: s, end: e, clip: frag.clip, fps: fps) else { continue }
                rows.append((f.start, f.end, w.text))
            }
            rows.sort { ($0.start, $0.end) < ($1.start, $1.end) }
            for r in rows {
                words.append(TimelineWord(
                    index: words.count, clipId: frag.clipId, trackIndex: frag.trackIndex,
                    clipStartFrame: frag.clip.startFrame, clipEndFrame: frag.clip.endFrame,
                    text: r.text, startFrame: r.start, endFrame: r.end
                ))
            }
        }
        return (words, skipped)
    }

    func forEachTimelineClipGroup(
        in allWords: [TimelineWord],
        _ body: (String, Int, Int, Int, ArraySlice<TimelineWord>) -> Void
    ) {
        var i = allWords.startIndex
        while i < allWords.endIndex {
            let clipId = allWords[i].clipId
            var j = allWords.index(after: i)
            while j < allWords.endIndex, allWords[j].clipId == clipId { j = allWords.index(after: j) }
            body(clipId, allWords[i].trackIndex, allWords[i].clipStartFrame, allWords[i].clipEndFrame, allWords[i..<j])
            i = j
        }
    }

    func msToFrames(_ ms: Double, fps: Int) -> Int {
        Int((ms / 1000 * Double(fps)).rounded())
    }

    /// Maps a clip's transcript words to (text, startFrame, endFrame) in project frames,
    /// dropping words that fall outside the clip's visible span.
    private static func wordFrames(_ transcript: TranscriptionResult, clip: Clip, fps: Int) -> [(text: String, start: Int, end: Int)] {
        transcript.words.compactMap { w in
            guard let s = w.start, let e = w.end, let f = spanFrames(start: s, end: e, clip: clip, fps: fps) else { return nil }
            return (w.text, f.start, f.end)
        }
    }

    /// Source-seconds span → project frames, clamped to the clip's visible window first so a boundary-straddler yields its real sliver, not a fabricated full-clip span. nil if not visible.
    private static func spanFrames(start: Double, end: Double, clip: Clip, fps: Int) -> (start: Int, end: Int)? {
        let fpsD = Double(fps)
        let visStart = Double(clip.trimStartFrame)
        let visEnd = visStart + Double(clip.durationFrames) * max(clip.speed, 0.0001)
        let s = max(start * fpsD, visStart)
        let e = min(end * fpsD, visEnd)
        guard e > s else { return nil }
        func toTimeline(_ sourceFrame: Double) -> Int {
            Int((Double(clip.startFrame) + (sourceFrame - visStart) / max(clip.speed, 0.0001)).rounded())
        }
        let a = toTimeline(s)
        return (a, max(a, toTimeline(e)))
    }

    private static func round2OrNull(_ x: Double?) -> Any {
        guard let x, x.isFinite else { return NSNull() }
        return NSDecimalNumber(string: String(format: "%.2f", x))
    }

    private static func baseMeta(for asset: MediaAsset) -> [String: Any] {
        var meta: [String: Any] = [
            "id": asset.id, "name": asset.name,
            "type": asset.type.rawValue, "duration": asset.duration.jsonRounded(toPlaces: 3),
            "fileName": asset.userFacingFilename,
            "generationStatus": generationStatusString(asset.generationStatus),
        ]
        if let originalFilename = asset.originalFilename {
            meta["originalFilename"] = originalFilename
        }
        if let origin = asset.origin {
            meta["origin"] = [
                "kind": origin.kind.rawValue,
                "sourceAssetId": origin.sourceAssetID,
                "sourceFilename": origin.sourceFilename,
                "audioTrackNumber": origin.audioTrackNumber,
                "audioTrackLabel": origin.audioTrackLabel,
            ]
        }
        if let w = asset.sourceWidth { meta["sourceWidth"] = w }
        if let h = asset.sourceHeight { meta["sourceHeight"] = h }
        if let fps = asset.sourceFPS { meta["sourceFPS"] = fps }
        if let gi = asset.generationInput, let obj = encodeAsJSONObject(gi) {
            meta["generationInput"] = obj
        }
        return meta
    }

    private static func encodeAsJSONObject<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value),
              let obj = try? JSONSerialization.jsonObject(with: data)
        else { return nil }
        return obj
    }

    private static func generationStatusString(_ status: MediaAsset.GenerationStatus) -> String {
        switch status {
        case .none: "none"
        case .generating: "generating"
        case .downloading: "downloading"
        case .rendering: "rendering"
        case .failed(let message): "failed: \(message)"
        }
    }

    private static func imagePropertiesSummary(at url: URL) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        var out: [String: Any] = [:]
        if let v = props[kCGImagePropertyPixelWidth] { out["pixelWidth"] = v }
        if let v = props[kCGImagePropertyPixelHeight] { out["pixelHeight"] = v }
        if let v = props[kCGImagePropertyOrientation] { out["orientation"] = v }
        if let v = props[kCGImagePropertyDepth] { out["depth"] = v }
        if let v = props[kCGImagePropertyColorModel] { out["colorModel"] = v }
        return out.isEmpty ? nil : out
    }
}
