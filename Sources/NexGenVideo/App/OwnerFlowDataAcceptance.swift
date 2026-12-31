import AppKit
import Foundation
import NexGenEngine

/// The data of the owner flows, one function per step from Script on. Each step brings a project from the previous
/// step's state to its own through the tool calls the agent makes; the native drivers call the same functions and add
/// only their clicks. Approvals stay with the caller: a click natively, `advance` without a window.
@MainActor
enum OwnerFlowData {
    typealias Context = ProductionPlanningAcceptanceFixture.Context

    enum Variant: String, CaseIterable, Sendable {
        /// Music Video with imported footage only.
        case musicvideo
        /// Core film whose first shot is generated and whose other shots are imported.
        case core
        /// Music Video whose first shot is generated and whose other shots are imported.
        case mixed
        /// The mixed Music Video with a timing-only performance phrase.
        case performance

        var isMusicvideo: Bool { self != .core }
        var generatesFirstShot: Bool { self != .musicvideo }
        var timingAudio: Bool { self == .performance }
    }

    enum Step: String, CaseIterable, Sendable {
        case storyboard, shotPlanning, audio, references, shotList, sanity, frames, renderReview, take, alignment, render, filmReview

        /// The phase this step's data belongs to; `advance` approves it after the step. The effect audio is inserted
        /// between Shot Planning and the Bible, the take and its performance alignment are part of Render, and film review
        /// follows the approved Render.
        var phase: String? {
            switch self {
            case .audio, .take, .alignment, .filmReview: nil
            case .storyboard: "storyboard"
            case .shotPlanning: "shot_planning"
            case .references: "bible"
            case .shotList: "shotlist"
            case .sanity: "sanity"
            case .frames: "frames"
            case .renderReview: "render_review"
            case .render: "render"
            }
        }

        /// Whether the variant has this step: only a Music Video adds an effect audio layer, and only the performance
        /// aligns its timing phrase.
        func applies(to variant: Variant) -> Bool {
            switch self {
            case .audio: variant.isMusicvideo
            case .alignment: variant.timingAudio
            default: true
            }
        }
    }

    /// The generated shot's provider route. The native drivers wrap it with the isolated HTTP simulator.
    @MainActor struct Route {
        let catalog: ModelCatalog
        let activation = ProviderActivation(active: [.init(provider: .fal, transport: .api)])
        let modelID: String
        var candidates: [CatalogProductionRouteCandidate] {
            catalog.productionRouteCandidates(activation: activation).filter { $0.modelID == modelID }
        }

        init(modelID: String = "bytedance/seedance-2.5/reference-to-video", catalog: ModelCatalog = ModelCatalog()) throws {
            self.modelID = modelID
            self.catalog = catalog
            catalog.load(entries: ModelCatalog.launchEntries)
            guard !candidates.isEmpty else { throw GateBlocked("The actual reference-video catalog route is unavailable.") }
        }

        func executor(editor: EditorViewModel) -> ToolExecutor {
            // Each query reads the catalog again, so a change before the commit stays visible to the writer.
            ToolExecutor(editor: editor, providerActivation: { self.activation }, modelCatalog: catalog,
                productionRouteCandidates: { _ in self.candidates }, catalogReadiness: { true },
                modelAvailability: ModelAvailabilityGate(), isModelEnabled: { _ in true },
                generationQuoteLoader: { _, _ in throw GenerationBackendError.transport("The isolated acceptance provider has no live price.") })
        }
    }

    /// What one step hands to the next.
    @MainActor struct State {
        let variant: Variant
        let route: Route
        let sourceVideo: URL
        /// The isolated HTTP provider of a generating variant's take.
        var simulator: Simulator?
        var generatedShot: PipelineProductionPlanWriter.ShotProposal?
        var takeID: String?
        var rangeID: String?
        /// The timing phrase the performance take uploaded with its request.
        var timingAudio: GeneratedTake.TimingAudio?
        /// The effect audio layer a Music Video inserts before its Bible.
        var additionalAudio: ProductionV2AudioAcceptance.Selection?
        /// The generated shot's sketches come from the native sketch pass of the Shot List section.
        var sketchesGeneratedShotNatively = false
    }

    // MARK: - Chain

    /// Runs `step` and approves its phase the way `NativeGateWriter` does for a native click.
    /// The prompt technique the agent records in Treatment under the current production knowledge.
    static let promptTechniqueReason = "Separate camera, lighting and color instructions keep the chosen look consistent."
    static var promptTechnique: [String: Any] { ["technique": "B", "reason": promptTechniqueReason] }

    static func recordPromptTechnique(in context: Context) async throws {
        try await ProductionPlanningAcceptanceFixture.run("record_prompt_technique", args: promptTechnique, in: context)
    }

    static func advance(_ step: Step, state: inout State, context: Context) async throws {
        guard step.applies(to: state.variant) else { return }
        try await prepare(step, state: &state, context: context)
        guard let phase = step.phase else { return }
        try await ProductionPlanningAcceptanceFixture.approve(phase, in: context)
        guard context.editor.projectState?.phases.first(where: { $0.phase == phase })?.approved == true else {
            throw GateBlocked("Approving \(phase) after the \(step.rawValue) data did not persist.")
        }
    }

    /// The data of one step without a window: native-only actions use the editor call the control makes.
    static func prepare(_ step: Step, state: inout State, context: Context) async throws {
        switch step {
        case .storyboard:
            let board = try await writeStoryboard(in: context, variant: state.variant)
            let second = try secondMoment(board)
            _ = try await PipelineStoryboardEditor.apply(.insertMoment(shotID: second.shotID, offsetTicks: second.offsetTicks,
                intent: second.intent), expectedFingerprint: board.fingerprint, editor: context.editor)
            // Natively the generated shot's sketches come from the later sketch pass; without a provider they are attached here.
            try await attachSketches(in: context, skippingFirstShot: state.sketchesGeneratedShotNatively && state.variant.generatesFirstShot)
            try requireMomentRows(dataRoot: context.dataRoot, variant: state.variant)
        case .shotPlanning:
            _ = try await writeShotPlanning(in: context, variant: state.variant)
            try await assignImportedSources(state.sourceVideo, in: context, skippingFirstShot: state.variant.generatesFirstShot)
        case .audio:
            state.additionalAudio = try await ProductionV2AudioAcceptance.insert(context: context)
        case .references:
            try await ProductionPlanningAcceptanceFixture.writeBible(in: context)
            if state.variant.generatesFirstShot {
                let sheet = try await importedSheet(in: context)
                try await writeTypedEntities(in: context, sheet: sheet)
            }
            try await prepareReferences(in: context, additionalAudioPath: state.additionalAudio?.path)
            try await resolveObligations(in: context, includingLook: true)
        case .shotList:
            if state.variant.generatesFirstShot {
                state.generatedShot = try await generatedShot(context: context, route: state.route, timingAudio: state.variant.timingAudio)
            }
            try await writeShotList(in: context, variant: state.variant, generatedShot: state.generatedShot,
                additionalAudio: state.additionalAudio)
        case .sanity:
            try await runSanity(in: context)
        case .frames:
            try await ProductionPlanningAcceptanceFixture.prepareEmptyFrames(in: context)
        case .renderReview:
            let review = try await PipelineRenderReviewWriter.capture(editor: context.editor)
            _ = try await PipelineRenderReviewWriter.recordNativeReview(snapshot: review, findings: [], editor: context.editor)
        case .take:
            try await take(state: &state, context: context)
        case .alignment:
            try await alignPerformance(in: context)
        case .render:
            try await assemble(in: context)
        case .filmReview:
            try await reviewFilm(in: context)
            try await reviewStyle(in: context)
        }
    }

    // MARK: - Storyboard

    /// The moments of the generated shot show the same performer its Shot Planning row names.
    static func writeStoryboard(in context: Context, variant: Variant) async throws -> StoryboardBundleSnapshot {
        try await ProductionPlanningAcceptanceFixture.writeStoryboard(in: context, shows: { shown(shot: $0, variant: variant) })
    }

    /// Every moment, also one added natively, keeps the row of its shot.
    static func requireMomentRows(dataRoot: URL, variant: Variant) throws {
        let timing = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false).timing
        guard let rows = try PipelineContinuityStore.storyboardRows(timing, dataRoot: dataRoot) else {
            throw GateBlocked("The Storyboard has no moment rows.")
        }
        for (index, shot) in timing.shots.enumerated() {
            for moment in shot.moments where rows.first(where: { $0.targetID == moment.id })?.shows != shown(shot: index, variant: variant) {
                throw GateBlocked("The row of \(moment.id) in shot \(index + 1) does not show what its shot shows.")
            }
        }
    }

    /// The first shot's second sketch moment, halfway through it on a frame boundary.
    static func secondMoment(_ board: StoryboardBundleSnapshot) throws -> (shotID: String, offsetTicks: Int64, intent: String) {
        guard let first = board.timing.shots.first, first.durationTicks > 1 else { throw GateBlocked("Storyboard has no usable shot.") }
        let clock = board.timing.timebase
        try clock.validate()
        let frameTicks = clock.ticksPerSecond * clock.fpsDenominator / clock.fpsNumerator
        let offset = first.durationTicks / 2 / frameTicks * frameTicks
        guard offset > 0, offset < first.durationTicks else { throw GateBlocked("The planned shot has no distinct interior source frame.") }
        return (first.id, offset, "The same action reaches its second visible position.")
    }

    static func attachSketches(in context: Context, skippingFirstShot: Bool) async throws {
        var board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        let targets = board.timing.shots.enumerated().dropFirst(skippingFirstShot ? 1 : 0)
            .flatMap { index, shot in shot.moments.map { (index, shot.id, $0.id) } }
        for (index, shotID, momentID) in targets {
            let source = FileManager.default.temporaryDirectory.appendingPathComponent("Sketch-\(UUID().uuidString).png")
            try ProductionPlanningAcceptanceFixture.imageBytes(index: index % 2).write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }
            board = try await PipelineStoryboardEditor.attachImage(from: source, shotID: shotID, momentID: momentID,
                expectedFingerprint: board.fingerprint, editor: context.editor)
        }
        await context.editor.refreshEngineState()
    }

    // MARK: - Shot Planning

    /// The first shot of a generating flow shows the typed performer its Shot List places; nothing else recurs.
    static func shown(shot index: Int, variant: Variant) -> [ContinuityRowV1.Appearance] {
        variant.generatesFirstShot && index == 0 ? [.init(kind: .character, entityID: ProductionBibleEntityAcceptance.performerID)] : []
    }

    static func continuity(_ shots: [ShotPlanningDraftV1.ShotIntent], variant: Variant) -> [ContinuityRowV1] {
        shots.enumerated().map { index, shot in .init(targetID: shot.shotID, shows: shown(shot: index, variant: variant)) }
    }

    @discardableResult
    static func writeShotPlanning(in context: Context, variant: Variant) async throws -> ShotPlanningDraftV1 {
        try await writeShotPlanning(in: context, lookOnFirstShot: variant.generatesFirstShot, continuity: { continuity($0, variant: variant) })
    }

    /// A generated first shot carries the approved look and the optional places; an imported one can carry the places alone.
    @discardableResult
    static func writeShotPlanning(in context: Context, lookOnFirstShot: Bool, placesOnFirstShot: Bool = false,
                                  continuity: ([ShotPlanningDraftV1.ShotIntent]) -> [ContinuityRowV1]) async throws -> ShotPlanningDraftV1 {
        let draft = try await ProductionPlanningAcceptanceFixture.writeShotPlanning(in: context, continuity: continuity)
        guard lookOnFirstShot || placesOnFirstShot else { return draft }
        let look = ShotPlanningDraftV1.Obligation(id: "look", kind: .look, subject: "Approved side lighting",
            requirement: "Use the actual approved Production Design reference.", required: true)
        // The draft's own look and optional place obligations; continuity obligations are derived from the rows and stay.
        let proposal = draft.shots.enumerated().map { index, shot in
            ShotPlanningDraftV1.ShotIntent(shotID: shot.shotID, sourceMode: shot.sourceMode, camera: shot.camera,
                obligations: index == 0 ? (lookOnFirstShot ? [look] : []) + locationObligations : [])
        }
        try await ProductionPlanningAcceptanceFixture.run("write_shot_planning_draft", args: [
            "origin": "agentRevision", "shots": try ProductionPlanningAcceptanceFixture.object(proposal),
            "objectContents": try ProductionPlanningAcceptanceFixture.object(locationContents)], in: context)
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        return try ProductionPlanningStoreV1.readShotPlanning(dataRoot: context.dataRoot, storyboard: board)
    }

    /// The places the controlled location sheets show; the finished shot does without them.
    static let locationNames = ["Western main street", "Sheriff's office interior", "Desert cliff at dusk"]
    static var locationObligations: [ShotPlanningDraftV1.Obligation] {
        locationNames.enumerated().map { index, name in
            .init(id: "location-\(index)", kind: .locationAppearance, subject: name, requirement: "Show the place in its controlled sheet.",
                required: false, allowedSkipReason: "The abstract composition shows no place.")
        }
    }

    /// Every place says which signs it has; the street's are ordered in each of its sheets.
    static let locationContents: [StoryContentClaim] = [
        .init(entityID: locationNames[0], lettering: [.init(text: "SALOON", place: "the sign above the porch"),
            .init(text: "SHERIFF", place: "the sign above the office door")]),
        .init(entityID: locationNames[1], blankBecause: .notVisible, blankReason: "The office is seen from inside only."),
        .init(entityID: locationNames[2], blankBecause: .nothingToRead, blankReason: "The open desert has no signs."),
    ]

    /// The native source picker and range fields call these editor functions.
    static func assignImportedSources(_ video: URL, in context: Context, skippingFirstShot: Bool) async throws {
        let board = try PlanningWriterIO.storyboard(dataRoot: context.dataRoot, requireVisuals: false)
        var draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: context.dataRoot, storyboard: board)
        for (index, planned) in board.timing.shots.enumerated() where index != 0 || !skippingFirstShot {
            guard let original = draft.shots.first(where: { $0.shotID == planned.id }) else { throw GateBlocked("The Shot Planning draft lost \(planned.id).") }
            let candidate = ShotPlanningDraftV1.ShotIntent(shotID: planned.id, sourceMode: .imported, camera: original.camera, obligations: [])
            draft = try await PipelineShotPlanningEditor.attachSource(from: video, to: candidate, in: draft, editor: context.editor)
            guard let imported = draft.shots.first(where: { $0.shotID == planned.id }), let source = imported.source else {
                throw GateBlocked("The source assignment of \(planned.id) failed.")
            }
            draft = try await PipelineShotPlanningEditor.replace(.init(shotID: planned.id, sourceMode: .imported, source: source,
                camera: imported.camera, obligations: [], sourceInputRange: .init(source: source, timebase: board.timing.timebase,
                    startTicks: 0, durationTicks: planned.durationTicks)), in: draft, editor: context.editor)
        }
        await context.editor.refreshEngineState()
    }

    // MARK: - References

    /// The typed entities a generating flow adds to its Bible, each with its own sheet. Only the performer is required:
    /// ensemble and prop sheets need generated provenance, which only the native image route records.
    static func typedEntities(adding sheets: [String: String], to original: Bible) throws -> Bible {
        let performerID = ProductionBibleEntityAcceptance.performerID
        let ensembleID = ProductionBibleEntityAcceptance.ensembleID, propID = ProductionBibleEntityAcceptance.propID
        guard let performer = sheets[performerID] else { throw GateBlocked("The typed performer needs its own sheet.") }
        var candidate = original
        candidate.characters.append(try .init(id: performerID, name: "Reference performer",
            visualPrompt: "Controlled geometric stand-in for typed reference navigation, not a human identity-quality claim.",
            attributes: ["fixture": "geometric stand-in"], referenceImages: [performer], sheets: ["front": performer]))
        if let ensemble = sheets[ensembleID] {
            candidate.ensembles.append(try Ensemble(id: ensembleID, name: "Reference ensemble",
                visualPrompt: "Two controlled geometric stand-ins sharing the same reference palette.", memberCount: 2,
                membersDescription: "Two explicit fixture members.", referenceImages: [ensemble], sheets: ["group_wide": ensemble]))
        }
        if let prop = sheets[propID] {
            candidate.props.append(try Prop(id: propID, name: "Reference prop",
                visualPrompt: "Controlled geometric reference prop for typed source navigation.",
                referenceImages: [prop], sheets: ["front": prop]))
        }
        return candidate
    }

    /// The same PNG with its first pixel changed, so two references never share bytes.
    nonisolated static func distinctImage(from bytes: Data) throws -> Data {
        guard let bitmap = NSBitmapImageRep(data: bytes), bitmap.pixelsWide > 0, bitmap.pixelsHigh > 0,
              let color = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else {
            throw GateBlocked("The reference fixture is not a readable bitmap.")
        }
        bitmap.setColor(NSColor(deviceRed: 1 - color.redComponent, green: 1 - color.greenComponent,
            blue: 1 - color.blueComponent, alpha: 1), atX: 0, y: 0)
        guard let changed = bitmap.representation(using: .png, properties: [:]), changed != bytes else {
            throw GateBlocked("The distinct reference fixture could not be encoded.")
        }
        return changed
    }

    static var typedEntityIDs: [String] {
        [ProductionBibleEntityAcceptance.performerID, ProductionBibleEntityAcceptance.ensembleID, ProductionBibleEntityAcceptance.propID]
    }

    /// The bible sheet path of one typed entity.
    static func typedSheetPath(_ id: String, dataRoot: URL) throws -> String {
        try ProductionOutputNamespace.outputPath(area: "bible", leaf: "typed-" + id + ".png", dataRoot: dataRoot)
    }

    /// Without the image provider the sheets come from one confirmed project image, the way a user supplies them.
    static func importedSheet(in context: Context) async throws -> String {
        let original = "import/characters/" + ProductionBibleEntityAcceptance.performerID + "/front.png"
        _ = try ProjectLocalFile.ensureDirectory((original as NSString).deletingLastPathComponent, dataRoot: context.dataRoot)
        // Not the look's image: each reference of the generated shot is uploaded as distinct bytes.
        try ProductionPlanningAcceptanceFixture.imageBytes(index: 1).write(to: context.dataRoot.appendingPathComponent(original))
        try ConfirmedIdentityAssetStoreV1.recordIntake(role: .character, identityName: "Reference performer",
            identitySlug: ProductionBibleEntityAcceptance.performerID, paths: [original], dataRoot: context.dataRoot)
        return original
    }

    /// The confirmed identity image becomes the performer's sheet.
    static func writeTypedEntities(in context: Context, sheet original: String) async throws {
        let path = try typedSheetPath(ProductionBibleEntityAcceptance.performerID, dataRoot: context.dataRoot)
        try await ProductionPlanningAcceptanceFixture.run("copy_project_file", args: ["from": original, "to": path], in: context)
        let sheets = [ProductionBibleEntityAcceptance.performerID: path]
        guard let bible = try loadBible(dataRoot: context.dataRoot) else { throw GateBlocked("Write the Look before the typed entities.") }
        try await ProductionPlanningAcceptanceFixture.run("write_bible", args: ProductionBibleToolFixture.arguments(
            try typedEntities(adding: sheets, to: bible)), in: context)
    }

    /// Imported sources, the Design image and every sheet a continuity row needs become production assets.
    static func referenceAssets(dataRoot: URL, additionalAudioPath: String? = nil) throws -> [[String: Any]] {
        let board = try PlanningWriterIO.storyboard(dataRoot: dataRoot, requireVisuals: false)
        let draft = try ProductionPlanningStoreV1.readShotPlanning(dataRoot: dataRoot, storyboard: board)
        let design = try YAMLArtifactStore(dataRoot: dataRoot).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile)
        guard let reference = design.refs.first else { throw GateBlocked("The real Production Design has no image candidate.") }
        var assets = Set(draft.shots.compactMap { $0.source?.path }).sorted().map {
            ["path": $0, "modality": "video", "allowed_use_ids": []] as [String: Any]
        }
        if let additionalAudioPath { assets.append(["path": additionalAudioPath, "modality": "audio", "allowed_use_ids": []]) }
        assets.append(["path": reference.path, "modality": "image", "allowed_use_ids": [CoreReferenceSemanticJobIDV1.styleReference]])
        let shown = Set(draft.shots.flatMap(\.obligations).filter { $0.id.hasPrefix(ContinuityLedgerV1.obligationPrefix) }.map(\.subject))
        let canon = ContinuityCanonV1(bible: try loadBible(dataRoot: dataRoot))
        for id in shown.sorted() {
            guard let anchor = canon.anchor(of: .init(kind: canon.kind(of: id) ?? .character, entityID: id)) else {
                throw GateBlocked("The Bible has no sheet of \(id), which Shot Planning shows.")
            }
            assets.append(["path": anchor.path, "modality": "image", "entity_id": id, "view_id": anchor.viewID,
                "allowed_use_ids": [CoreReferenceSemanticJobIDV1.referenceAnchor]])
        }
        return assets
    }

    static func prepareReferences(in context: Context, additionalAudioPath: String? = nil) async throws {
        try await ProductionPlanningAcceptanceFixture.run("prepare_production_assets", args: [
            "assets": try referenceAssets(dataRoot: context.dataRoot, additionalAudioPath: additionalAudioPath)], in: context)
    }

    /// Assigns each required obligation its only prepared candidate, as the References confirmation does.
    /// The native driver leaves the look to its own click.
    static func resolveObligations(in context: Context, includingLook: Bool) async throws {
        let root = context.dataRoot
        let snapshot = try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root)
        for shot in snapshot.draft.shots {
            for obligation in shot.obligations where includingLook || obligation.id != "look" {
                let current = try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root)
                guard !current.resolutions.contains(where: { $0.shotID == shot.shotID && $0.obligationID == obligation.id }) else { continue }
                if let skipReason = obligation.allowedSkipReason {
                    try await PipelineShotPlanningPromotionStore.recordResolution(shotID: shot.shotID, obligationID: obligation.id,
                        assetID: nil, skipReason: skipReason, expectedDraftFingerprint: current.preparation.draft.sha256,
                        expectedPreparationFingerprint: current.fingerprint, editor: context.editor)
                    continue
                }
                let expected: String?
                if obligation.id == "look" {
                    expected = try YAMLArtifactStore(dataRoot: root).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile).refs.first?.path
                } else {
                    let canon = ContinuityCanonV1(bible: try loadBible(dataRoot: root))
                    expected = canon.anchor(of: .init(kind: canon.kind(of: obligation.subject) ?? .character, entityID: obligation.subject))?.path
                }
                guard current.canAssign, let asset = current.eligibleAssets(shotID: shot.shotID, obligationID: obligation.id)
                        .first(where: { $0.path == expected }) else {
                    throw GateBlocked("Obligation \(obligation.id) of \(shot.shotID) has no prepared candidate \(expected ?? "").")
                }
                try await PipelineShotPlanningPromotionStore.recordResolution(shotID: shot.shotID, obligationID: obligation.id,
                    assetID: asset.id, skipReason: nil, expectedDraftFingerprint: current.preparation.draft.sha256,
                    expectedPreparationFingerprint: current.fingerprint, editor: context.editor)
            }
        }
        await context.editor.refreshEngineState()
    }

    // MARK: - Shot List

    /// The generated first shot: its look and every continuity element it shows, placed and named at both boundaries.
    static func generatedShot(context: Context, route: Route, timingAudio: Bool = false,
                              frameBoundaries: Bool = false) async throws -> PipelineProductionPlanWriter.ShotProposal {
        let root = context.dataRoot
        let board = try await Task.detached { try PlanningWriterIO.storyboard(dataRoot: root, requireVisuals: false) }.value
        let state = try await Task.detached { try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root) }.value
        let performerID = ProductionBibleEntityAcceptance.performerID
        let performer = try await Task.detached { try loadBible(dataRoot: root)?.characters.first { $0.id == performerID }?.id }.value
        guard let intent = state.draft.shots.first, let planned = board.timing.shots.first,
              intent.shotID == planned.id, intent.sourceMode == .generated,
              let resolution = state.resolutions.first(where: { $0.shotID == intent.shotID && $0.obligationID == "look" }),
              case .asset(let assetID, _) = resolution.outcome,
              let candidate = route.candidates.first,
              let mode = candidate.candidate.inputSlots.first(where: {
                  $0.id == (frameBoundaries ? CoreReferenceInputSlotIDV1.firstFrame : CoreReferenceInputSlotIDV1.referenceImage)
              })?.modeIDs.first else {
            throw GateBlocked("The generated proposal needs its actual native reference choice and available provider offering.")
        }
        if frameBoundaries {
            guard !timingAudio, candidate.candidate.inputSlots.contains(where: {
                $0.id == CoreReferenceInputSlotIDV1.lastFrame && $0.modeIDs.contains(mode)
            }) else { throw GateBlocked("The actual chosen video offering cannot accept both boundary frames in this mode.") }
        }
        if timingAudio {
            guard candidate.candidate.inputSlots.contains(where: { $0.id == CoreReferenceInputSlotIDV1.audioTiming && $0.modeIDs.contains(mode) }) else {
                throw GateBlocked("The actual provider offering has no timing-audio slot in the selected video mode.")
            }
        }
        let steps = Dictionary(uniqueKeysWithValues: board.storyboard.steps.map { ($0.id, $0) })
        let action = try planned.stepIDs.map { id in
            guard let step = steps[id] else { throw GateBlocked("The generated proposal lost a canonical story step.") }
            return step.action
        }.joined(separator: "\n")
        let nativeSeconds = 8.0
        guard board.timing.timebase.seconds(for: planned.durationTicks) + 2 <= nativeSeconds else {
            throw GateBlocked("This bounded acceptance source must contain both real handles around the planned cut.")
        }
        var anchors: [String] = []
        var demands = frameBoundaries ? [] : [ReferenceDemandV1(id: "look-" + intent.shotID, assetID: assetID, modality: .image,
            semanticJobID: CoreReferenceSemanticJobIDV1.styleReference, isRequired: true, priority: 0,
            inputSlotID: CoreReferenceInputSlotIDV1.referenceImage, modeID: mode)]
        let shown = state.draft.shots.first?.obligations.filter { $0.id.hasPrefix(ContinuityLedgerV1.obligationPrefix) }.map(\.subject) ?? []
        if !frameBoundaries {
            for (index, id) in shown.enumerated() {
                guard let anchor = state.resolutions.first(where: { $0.shotID == intent.shotID && $0.obligationID == ContinuityLedgerV1.obligationPrefix + id }),
                      case .asset(let anchorID, _) = anchor.outcome else { throw GateBlocked("Assign the sheet of \(id) before the Shot List.") }
                anchors.append(anchorID)
                demands.append(.init(id: "anchor-" + id, assetID: anchorID, modality: .image,
                    semanticJobID: CoreReferenceSemanticJobIDV1.referenceAnchor, isRequired: true, priority: index + 1,
                    inputSlotID: CoreReferenceInputSlotIDV1.referenceImage, modeID: mode))
            }
        }
        // Sanity refuses generated character blocking without a set anchor; the approved look asset is that set.
        let blocking: [ExecutionBlockingV1] = performer.map {
            [.init(entityID: $0, anchorAssetID: assetID, relation: "The geometric stand-in occupies the planned composition.")]
        } ?? []
        let shot = ExecutionShotV1(id: intent.shotID, sourceMode: .generated,
            startState: .init(summary: "The pale background is unobstructed.", entityStateIDs: shown),
            endState: .init(summary: "The approved moving shape reaches its planned composition.", entityStateIDs: shown),
            primaryAction: action, camera: .init(movementID: intent.camera.movement.rawValue,
                movementDetail: intent.camera.movementDetail, framingID: intent.camera.framing.scale,
                placement: frameBoundaries ? "Camera level with the centre of the shape." : nil,
                endpoint: frameBoundaries ? "Camera level with the centre of the shape." : nil),
            blocking: blocking,
            renderability: .green, acceptance: [.init(id: "composition", requirement: "Preserve the approved composition and side lighting.", severity: "error")],
            generationRequirement: .init(modalityID: "video", modeIDs: [mode], visibleEntityCount: performer == nil ? 0 : 1,
                identityLockAssetIDs: anchors, referenceDemandIDs: demands.map(\.id), requiresFirstFrame: frameBoundaries, requiresLastFrame: frameBoundaries,
                duration: .init(preferredSeconds: nativeSeconds,
                    minimumSeconds: nativeSeconds, maximumSeconds: nativeSeconds), resolution: "720p", aspectRatio: "16:9"))
        return .init(execution: shot, nativeDurationTicks: 8 * board.timing.timebase.ticksPerSecond,
            sourceInTicks: board.timing.timebase.ticksPerSecond, sourceInputRange: nil,
            coreInputs: .init(firstFrameModeID: frameBoundaries ? mode : nil, lastFrameModeID: frameBoundaries ? mode : nil,
                audioTimingModeID: timingAudio ? mode : nil),
            referenceDemands: demands, selectedModelID: route.modelID, selectedOffering: candidate.candidate.capabilities.offering,
            endFrameBoundary: frameBoundaries ? .init(characterCount: 0, characterPositions: "", gaze: "",
                visibleZones: [intent.camera.framing.composition], framing: intent.camera.framing.scale,
                cameraAngle: intent.camera.framing.cameraView, cameraHeight: "Level with the centre of the shape.") : nil)
    }

    /// The Music Video plan of a variant: the natively inserted audio layer, then the timing-only phrase.
    static func musicvideoPlan(in context: Context, variant: Variant,
                               additionalAudio: ProductionV2AudioAcceptance.Selection? = nil) async throws -> MusicvideoProductionPlanDraftV1? {
        guard variant.isMusicvideo else { return nil }
        var plan = try await ProductionPlanningAcceptanceFixture.musicvideoPlan(in: context)
        if let additionalAudio { plan = try await ProductionV2AudioAcceptance.bind(additionalAudio, in: plan, context: context) }
        return variant.timingAudio ? try await ProductionPerformanceAlignmentAcceptance.bind(plan, context: context) : plan
    }

    static func writeShotList(in context: Context, variant: Variant, generatedShot: PipelineProductionPlanWriter.ShotProposal?,
                              additionalAudio: ProductionV2AudioAcceptance.Selection? = nil) async throws {
        _ = try await ProductionPlanningAcceptanceFixture.promoteImported(in: context, generatedShots: generatedShot.map { [$0] } ?? [],
            musicvideoPlan: try await musicvideoPlan(in: context, variant: variant, additionalAudio: additionalAudio))
    }

    // MARK: - Sanity

    static func runSanity(in context: Context) async throws {
        try await ProductionPlanningAcceptanceFixture.prepareImportedSanity(in: context)
        let root = context.dataRoot
        let sanity = try await Task.detached { try SanityArtifactStore.load(dataRoot: root) }.value
        guard sanity.errors.isEmpty else {
            throw GateBlocked("The actual Sanity audit reported blocking errors: "
                + sanity.errors.map { "\($0.code)@\($0.shotId ?? "plan")" }.joined(separator: ", "))
        }
    }
}
