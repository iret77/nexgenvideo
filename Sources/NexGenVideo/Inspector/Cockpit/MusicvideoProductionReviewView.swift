import Foundation
import NexGenEngine
import SwiftUI

struct MusicvideoProductionReviewView: View {
    let snapshot: ProductionPlanPresentation.Snapshot
    let pictures: [String: ProductionShotPicture]
    let home: URL
    let dataRoot: URL
    /// The probe ids of the open disclosures.
    @State private var opened: Set<String> = []
    @State private var details: Details?
    @State private var failure: String?
    @State private var generation = UUID()

    private struct LoadKey: Equatable {
        let root: URL
        let projection: ProductionPlanProjectionV1
    }

    private struct Details: Sendable {
        struct Analysis: Decodable, Sendable {
            struct Section: Decodable, Sendable { let index: Int; let label: String?; let start: Double; let end: Double }
            let sections: [Section]
        }
        let value: MusicvideoProductionExtensionV2
        let names: [String: String]
        let sections: [String: Analysis.Section]
        func name(_ id: String) -> String { names[id] ?? Self.readable(id) }
        func section(_ id: String) -> String {
            [sectionName(id), sectionRange(id)].compactMap { $0 }.joined(separator: " · ")
        }
        func sectionName(_ id: String) -> String {
            sections[id].map { $0.label ?? "Section \($0.index + 1)" } ?? Self.readable(id)
        }
        func sectionRange(_ id: String) -> String? {
            sections[id].map { MusicvideoProductionReviewView.sectionRange($0.start, $0.end) }
        }
        static func readable(_ value: String) -> String {
            value.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(details.map { "Music Video · \(ProductionPlanPresentation.count($0.value.visualArc.sections.count, "section"))" } ?? "Music Video")
                .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
            if let failure {
                Text(failure).foregroundStyle(AppTheme.Status.errorColor)
                Button("Reload music plan") { Task { await load() } }.buttonStyle(InlineActionButtonStyle())
            } else if let details {
                concept(details)
                ForEach(details.value.visualArc.sections, id: \.sectionID) { card($0, details) }
                WrapLayout(spacing: AppTheme.Spacing.lg) {
                    toggle("Song and final mix", Self.mixID)
                    toggle("Performance · \(ProductionPlanPresentation.count(details.value.performanceSegments.count, "audio segment"))", Self.performanceID)
                    toggle("Performance coverage · \(ProductionPlanPresentation.count(details.value.coverage.count, "group"))", Self.coverageID)
                }
                if opened.contains(Self.mixID) { panel { mix(details) } }
                if opened.contains(Self.performanceID) {
                    panel {
                        if details.value.performanceSegments.isEmpty {
                            Text("No generated performance audio segments are planned.").foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        ForEach(details.value.performanceSegments, id: \.draft.id) { segment in performance(segment, details) }
                    }
                }
                if opened.contains(Self.coverageID) {
                    panel {
                        if details.value.coverage.isEmpty {
                            Text("No dance, concert, instrument or staged vocal coverage is planned.").foregroundStyle(AppTheme.Text.secondaryColor)
                        }
                        ForEach(details.value.coverage, id: \.id) { item in coverage(item, details) }
                    }
                }
            } else { ProgressView("Reading music plan…") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .reviewAcceptanceProbe("production.musicvideo.review", state: details != nil && failure == nil)
        .task(id: LoadKey(root: dataRoot, projection: snapshot.projection)) { await load() }
        .onDisappear { generation = UUID() }
    }

    private func mix(_ details: Details) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            let mix = details.value.finalMix
            field("Original song", "\(mix.originalSongOccurrences) occurrence · starts at \(PackSurfaceFormat.position(mix.originalSongTimelineStartSeconds))")
            field("Generated song audio", mix.providerSongAudioMuted ? "Muted in the final mix" : "Included in the final mix")
            field("Additional audio layers", mix.approvedAdditionalLayerIDs.isEmpty ? "None" : mix.approvedAdditionalLayerIDs.map(details.name).joined(separator: ", "))
            if let note = mix.creditAndUsageNote { field("Credits and usage", note) }
            ProductionInputPreview(reference: details.value.track, dataRoot: dataRoot, title: "Original song", wholeSong: true)
        }
    }

    private static let moreID = "production.musicvideo.arc.open"
    private static let mixID = "production.musicvideo.mix.open"
    private static let performanceID = "production.musicvideo.performance.open"
    private static let coverageID = "production.musicvideo.coverage.open"

    /// The disclosure control alone; its content follows in the full width below the row.
    private func toggle(_ title: LocalizedStringKey, _ id: String, spoken: Text? = nil) -> some View {
        DisclosureSection(probe: id, isExpanded: Binding { opened.contains(id) } set: { expanded in
            if expanded { _ = opened.insert(id) } else { _ = opened.remove(id) }
        }, accessibilityTitle: spoken) { EmptyView() } label: { Text(title) }
            .fixedSize()
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) { content() }
            .padding(AppTheme.Spacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.Background.raisedColor, in: RoundedRectangle(cornerRadius: AppTheme.Radius.md))
    }

    private func concept(_ details: Details) -> some View {
        let arc = details.value.visualArc, expanded = opened.contains(Self.moreID)
        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .lastTextBaseline, spacing: AppTheme.Spacing.md) {
                Text(arc.concept)
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(expanded ? nil : 2).truncationMode(.tail)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(arc.concept)
                    .reviewAcceptanceProbe("production.musicvideo.concept", state: true, text: arc.concept)
                    .frame(maxWidth: .infinity, alignment: .leading)
                toggle("More", Self.moreID, spoken: Text("More about the concept"))
            }
            if expanded {
                if arc.motifs.isEmpty { Text("No recurring motifs are planned.").foregroundStyle(AppTheme.Text.secondaryColor) }
                ForEach(arc.motifs, id: \.id) { motif in
                    field("Motif · \(details.name(motif.id))", motif.description, probe: "production.musicvideo.motif." + motif.id)
                    if !motif.setupIDs.isEmpty { field("Setups", motif.setupIDs.map(details.name).joined(separator: ", ")) }
                }
            }
        }
    }

    private func card(_ section: MusicArcSectionV1, _ details: Details) -> some View {
        let name = details.sectionName(section.sectionID)
        let detailsID = "production.musicvideo.section." + section.sectionID + ".open"
        let images = section.shotIDs.compactMap { id in
            snapshot.number(id).flatMap { pictures[id]?.viewerImage(shotID: id, number: $0, home: home) }
        }
        return panel {
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(name).fontWeight(AppTheme.FontWeight.semibold).accessibilityAddTraits(.isHeader)
                Spacer(minLength: AppTheme.Spacing.sm)
                if let range = details.sectionRange(section.sectionID) {
                    Text(range).monospacedDigit().foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
            .lineLimit(1)
            WrapLayout(spacing: AppTheme.Spacing.md, topAligned: true) {
                ForEach(section.shotIDs, id: \.self) { shot($0, in: section.sectionID, images: images) }
            }
            HStack(spacing: AppTheme.Spacing.sm) {
                Text(section.visualFunction.replacingOccurrences(of: "\n", with: " "))
                    .foregroundStyle(AppTheme.Text.secondaryColor)
                    .lineLimit(1).truncationMode(.tail)
                    .help(section.visualFunction)
                Spacer(minLength: AppTheme.Spacing.none)
                toggle("Details", detailsID, spoken: Text("Details of \(name)"))
            }
            if opened.contains(detailsID) {
                field("Visual function", section.visualFunction)
                field("Musical function", section.musicalFunction, probe: "production.musicvideo.function." + section.sectionID)
                field("Lyrics", section.lyricsRelation == .unused ? "Not used visually" : section.lyricsRelation.rawValue.capitalized)
                if !section.motifIDs.isEmpty { field("Motifs", section.motifIDs.map(details.name).joined(separator: ", ")) }
                parameters("Preserved", section.constants, details)
                parameters("Changed", section.variations, details)
                field("Development", section.changeExplanation)
            }
        }
    }

    @ViewBuilder private func shot(_ id: String, in sectionID: String, images: [ProductionImage]) -> some View {
        if let number = snapshot.number(id) {
            ProductionShotPictureFace(shotID: id, number: number, picture: pictures[id] ?? .missing, home: home,
                backLabel: "Shot List", probe: "production.musicvideo.shot." + sectionID + "." + id, images: images) {
                RenderReviewTileFace(title: "Shot \(number)", picture: $0)
            }
        } else {
            RenderReviewTileFace(title: "Unavailable shot", picture: .unavailable)
        }
    }

    private func performance(_ segment: MaterializedMusicPerformanceSegmentV1, _ details: Details) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            let draft = segment.draft
            let start = Double(draft.sourceStartSample) / Double(draft.sampleRate)
            let end = Double(draft.sourceEndSample) / Double(draft.sampleRate)
            Text("\(shotNames(draft.shotIDs)) · \(purpose(draft.purpose))").fontWeight(AppTheme.FontWeight.semibold)
                .reviewAcceptanceProbe("production.musicvideo.purpose." + draft.id, text: "\(shotNames(draft.shotIDs)) · \(purpose(draft.purpose))")
            field("Song range", Self.excerpt(start, end))
            field("Timeline start", PackSurfaceFormat.position(draft.timelineStartSeconds))
            if !draft.performerIDs.isEmpty { field("Performers", draft.performerIDs.map(details.name).joined(separator: ", "), probe: "production.musicvideo.performers." + draft.id) }
            if !draft.audibleVoiceIDs.isEmpty { field("Audible voices", draft.audibleVoiceIDs.joined(separator: ", "), probe: "production.musicvideo.voices." + draft.id) }
            ForEach(Array(draft.mouthOwnership.enumerated()), id: \.offset) { offset, mouth in
                field("Mouth and voice", "\(details.name(mouth.performerID)) → \(mouth.voiceID) · \(Self.excerpt(mouth.timelineStartSeconds, mouth.timelineEndSeconds))", probe: "production.musicvideo.mouth." + draft.id + "." + String(offset))
            }
            field("Phrase boundary", draft.phraseBoundaryEvidence)
            if draft.lyricsAlignmentPath != nil { Text("Uses the approved lyrics alignment").foregroundStyle(AppTheme.Text.secondaryColor) }
            ProductionInputPreview(reference: .init(id: draft.id, role: "musicvideo.performance-audio",
                path: segment.segmentPath, sha256: segment.segmentSHA256), dataRoot: dataRoot, title: "Performance audio")
        }
    }

    private func coverage(_ item: MusicPerformanceCoverageItemV1, _ details: Details) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text(Details.readable(item.kind.rawValue).capitalized).fontWeight(AppTheme.FontWeight.semibold)
            field("Song sections", item.sectionIDs.map(details.section).joined(separator: "\n"))
            field("Required coverage", item.requiredRoleIDs.map(Details.readable).joined(separator: ", "), probe: "production.musicvideo.required." + item.id)
            ForEach(item.evidence, id: \.roleID) { evidence in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    field(Details.readable(evidence.roleID).capitalized,
                        "\(shotNames(evidence.shotIDs)) · at least \(ProductionPlanPresentation.minimumDuration(evidence.minimumContinuousSeconds)) continuously", probe: "production.musicvideo.coverage." + item.id + "." + evidence.roleID)
                    if !evidence.performerIDs.isEmpty { field("Performers", evidence.performerIDs.map(details.name).joined(separator: ", ")) }
                    if !evidence.setupIDs.isEmpty { field("Setups", evidence.setupIDs.map(details.name).joined(separator: ", ")) }
                    if item.kind == .dance {
                        field("Framing", "Full body: \(evidence.showsFullBody ? "yes" : "no") · floor contact: \(evidence.showsFloorContact ? "yes" : "no")")
                    }
                    if let instrument = evidence.instrumentID {
                        field("Instrument", details.name(instrument))
                        field("Hands and orientation", evidence.showsHandsAndOrientation ? "Visible" : "Not visible")
                    }
                    field("Assembly role", Details.readable(evidence.assemblyRoleID))
                }
            }
            if !item.approvedExceptionRoleIDs.isEmpty {
                field("Approved exceptions", item.approvedExceptionRoleIDs.map(Details.readable).joined(separator: ", "))
            }
            if !item.choreographyBeatIDs.isEmpty { field("Choreography beats", item.choreographyBeatIDs.map(Details.readable).joined(separator: ", ")) }
            if let risk = item.risk { field("Risk", risk) }
            if let rescue = item.rescue { field("Rescue", rescue) }
        }
    }

    private func parameters(_ title: String, _ values: [MusicArcParameterV1], _ details: Details) -> some View {
        ForEach(Array(values.enumerated()), id: \.offset) { _, value in
            field("\(title) · \(value.kind.rawValue.capitalized) · \(details.name(value.targetID))", "\(value.value)\n\(value.rationale)")
        }
    }

    private func field(_ title: String, _ value: String, probe: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(title).foregroundStyle(AppTheme.Text.secondaryColor)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .background { if let probe { AppTheme.Background.clearColor.reviewAcceptanceProbe(probe, state: true, text: value) } }
        }
    }

    private func shotNames(_ ids: [String]) -> String {
        ids.map { snapshot.number($0).map { "Shot \($0)" } ?? "Unavailable shot" }.joined(separator: ", ")
    }

    private func purpose(_ value: MusicPerformancePurposeV1) -> String {
        switch value { case .timingOnly: "Timing reference"; case .performedSong: "Performed song"; case .dialogueDiegetic: "Dialogue / scene audio" }
    }

    /// A song section in whole seconds, such as "0:12–0:34".
    nonisolated static func sectionRange(_ start: Double, _ end: Double) -> String {
        "\(PackSurfaceFormat.mmss(start))–\(PackSurfaceFormat.mmss(end))"
    }

    /// A chosen excerpt; it keeps hundredths where it starts or ends between whole seconds.
    nonisolated static func excerpt(_ start: Double, _ end: Double) -> String {
        "\(PackSurfaceFormat.position(start))–\(PackSurfaceFormat.position(end))"
    }

    private func load() async {
        let token = UUID(); generation = token; details = nil; failure = nil
        do {
            let projection = snapshot.projection, root = dataRoot
            let loaded = try await Task.detached(priority: .userInitiated) {
                let value = try MusicvideoProductionExtensionStoreV2.requireCurrent(projection: projection, dataRoot: root)
                let bible = try YAMLArtifactStore(dataRoot: root).load(Bible.self, at: PipelineLayout.bibleFile)
                let analysis = try JSONDecoder().decode(Details.Analysis.self, from: Data(contentsOf:
                    ProjectLocalFile.requireHash(value.analysis.sha256, at: value.analysis.path, dataRoot: root)))
                var names: [String: String] = [:]
                for character in bible.characters { names[character.id] = character.name }
                for ensemble in bible.ensembles { names[ensemble.id] = ensemble.name }
                for prop in bible.props { names[prop.id] = prop.name }
                for location in bible.locations { names[location.id] = location.name }
                for scene in try SpatialSceneStore.index(in: root).scenes {
                    let revision = try SpatialSceneStore.load(scene, in: root)
                    for camera in revision.snapshot.cameras { names[camera.id] = "\(scene.name) · \(camera.name)" }
                }
                var sections: [String: Details.Analysis.Section] = [:]
                for section in analysis.sections {
                    guard sections.updateValue(section, forKey: "section-\(section.index)") == nil else {
                        throw GateBlocked("The song analysis contains duplicate sections. Repair the analysis before reviewing the music plan.")
                    }
                }
                return Details(value: value, names: names, sections: sections)
            }.value
            guard generation == token, !Task.isCancelled else { return }
            details = loaded
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            failure = "The music plan is unavailable or has changed. Prepare the Music Video Shot List again before approving it. \(error.localizedDescription)"
        }
    }
}
