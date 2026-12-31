import AppKit
import NexGenEngine

@MainActor
enum ProductionV2PreRenderAcceptance {
    static func references(context: ProductionPlanningAcceptanceFixture.Context,
                           driver: ProductionVisualSourcesDriver, additionalAudioPath: String? = nil, requiresNativeLook: Bool = true,
                           typedBibleGeneration: ProductionV2GenerationAcceptance? = nil) async throws {
        let root = context.dataRoot, window = driver.window
        try await ProductionPlanningAcceptanceFixture.writeBible(in: context)
        if let typedBibleGeneration {
            try await ProductionBibleEntityAcceptance.prepareAndInspect(context: context, generation: typedBibleGeneration, driver: driver)
        }
        let design = try await Task.detached { try YAMLArtifactStore(dataRoot: root).load(ProductionDesign.self, at: PipelineLayout.productionDesignFile) }.value
        guard let reference = design.refs.first else { throw GateBlocked("The real Production Design has no image candidate.") }
        try await OwnerFlowData.prepareReferences(in: context, additionalAudioPath: additionalAudioPath)
        // The look stays for the native confirmation below; continuity sheets are assigned as data.
        try await OwnerFlowData.resolveObligations(in: context, includingLook: false)
        try await ProductionV2PlanningAcceptance.selectPhase("bible", context: context, driver: driver)
        try await driver.choice("bible.section", title: "Shot references", titles: BiblePanelView.Section.allCases.map(\.rawValue), in: window)
        let snapshot = try await Task.detached { try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root) }.value
        if requiresNativeLook {
            guard let shot = snapshot.draft.shots.first,
                  let candidate = snapshot.eligibleAssets(shotID: shot.shotID, obligationID: "look").first(where: { $0.path == reference.path }),
                  snapshot.resolutions.allSatisfy({ $0.shotID != shot.shotID || $0.obligationID != "look" }) else {
                throw GateBlocked("The style obligation was preselected or has no genuine prepared Design image.")
            }
            let prefix = shot.shotID + ".look"
            let asset = "production.references.asset." + prefix, confirm = "production.references.confirm." + prefix
            let tile = prefix + "." + candidate.id
            try await driver.wait("native reference choices loaded") { driver.text(asset, in: window) != nil }
            // Nothing is selected or recorded, so no confirmation is offered.
            guard driver.text(asset, in: window) == "", driver.state(confirm, in: window) == nil else {
                throw GateBlocked("An unselected style reference can already be confirmed.")
            }
            // The card's header leads to its tiles, which the grid builds only near the visible part.
            let details = "production.references.details." + prefix
            try await driver.reveal(details, in: window)
            try await driver.realizeLazyControl("production.references.choice." + tile, order: [details]
                + snapshot.eligibleAssets(shotID: shot.shotID, obligationID: "look").map { "production.references.choice." + prefix + "." + $0.id }, in: window)
            try await driver.wait("reference tile selectable") { driver.state("production.references.choice." + tile, in: window) == true }
            try await driver.click("production.references.choice." + tile, in: window)
            try await driver.wait("reference tile selected") {
                driver.text(asset, in: window) == candidate.id
                    && driver.text("production.references.choice." + tile, in: window) == "selected"
            }
            let picture = "production.references.picture." + tile
            // The tile reports a picture only after decoding it from bytes with the recorded hash.
            try await driver.wait("real reference picture decoded") {
                driver.state(picture, in: window) == true && driver.text(picture, in: window)?.hasPrefix(candidate.sha256 + "|") == true
            }
            try await driver.reveal(picture, in: window)
            try driver.visible([picture], in: window)
            try driver.capture("reference-candidate-inspected", target: window)
            try await driver.wait("reference choice confirmable") { driver.state(confirm, in: window) == true }
            try await driver.click(confirm, in: window)
            // The confirmation leaves once the choice equals the persisted assignment; the tile then carries the check mark.
            try await driver.wait("native reference choice committed", seconds: 30) {
                guard driver.state(confirm, in: window) == nil,
                      driver.text(asset, in: window) == candidate.id,
                      driver.text("production.references.choice." + tile, in: window) == "selected|confirmed",
                      context.editor.pipelinePhaseRunCoordinator.activeMutation(projectRoot: root) == nil,
                      let saved = try? PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root) else { return false }
                return saved.resolutions.contains { $0.shotID == shot.shotID && $0.obligationID == "look" }
            }
            let saved = try await Task.detached { try PipelineShotPlanningPromotionStore.readSnapshot(dataRoot: root) }.value
            guard let choice = saved.resolutions.first(where: { $0.shotID == shot.shotID && $0.obligationID == "look" }),
                  case .asset(let id, _) = choice.outcome, id == candidate.id, saved.fingerprint != snapshot.fingerprint else {
                throw GateBlocked("The native reference confirmation did not publish its exact candidate binding.")
            }
            try driver.record("native shot reference", fields: ["shotID": shot.shotID, "assetID": candidate.id, "sha256": candidate.sha256])
        } else {
            let optional = snapshot.draft.shots.flatMap { shot in shot.obligations.map { shot.shotID + ":" + $0.id } }
            guard snapshot.draft.shots.allSatisfy({ $0.sourceMode == .imported && $0.obligations.allSatisfy { !$0.required } }),
                  Set(optional) == Set(snapshot.resolutions.map { $0.shotID + ":" + $0.obligationID }) else {
                throw GateBlocked("The private source path may omit reference selection only for actual imported shots without open obligations.")
            }
            try driver.capture("imported-reference-plan", target: window)
            try driver.record("imported reference contract", fields: ["shotIDs": snapshot.draft.shots.map(\.shotID),
                "requiredObligations": [], "nativeReferenceSelectionClaim": false])
        }
        try await ProductionV2PlanningAcceptance.approve("bible", artifact: PipelineLayout.bibleFile,
            next: "shotlist", context: context, driver: driver)
    }

    @discardableResult
    static func review(context: ProductionPlanningAcceptanceFixture.Context,
                       driver: ProductionVisualSourcesDriver) async throws -> Bool {
        try await approveShotList(context: context, driver: driver)
        return try await preRender(context: context, driver: driver)
    }

    static func approveShotList(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver) async throws {
        let root = context.dataRoot, window = driver.window
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        try await ProductionV2PlanningAcceptance.selectPhase("shotlist", context: context, driver: driver)
        try await driver.wait("canonical production plan visible") { driver.state("production.plan.workspace", in: window) != nil }
        try driver.capture("resolved-production-plan", target: window)
        try await ProductionV2PlanningAcceptance.approve("shotlist", artifact: ProductionPlanProjectionV1.versionPath(projection.header.revision),
            next: "sanity", context: context, driver: driver)
    }

    /// Sanity, Frames and the native input review of the approved Shot List.
    @discardableResult
    static func preRender(context: ProductionPlanningAcceptanceFixture.Context, driver: ProductionVisualSourcesDriver) async throws -> Bool {
        let root = context.dataRoot
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        try await OwnerFlowData.runSanity(in: context)
        try await ProductionV2PlanningAcceptance.selectPhase("sanity", context: context, driver: driver)
        try await ProductionV2PlanningAcceptance.approve("sanity", artifact: PipelineLayout.sanityReportFile,
            next: "frames", context: context, driver: driver)
        guard projection.shots.allSatisfy({ projection.requiredFrameRoles(for: $0.id).isEmpty }) else {
            throw GateBlocked("The reference-only fixture unexpectedly requires generated keyframes; it may not skip them.")
        }
        try await ProductionPlanningAcceptanceFixture.prepareEmptyFrames(in: context)
        let frames = try await Task.detached { try ProductionPlanFramesV1.requireCurrent(projection: projection, dataRoot: root) }.value
        guard frames.shots.isEmpty else { throw GateBlocked("The approved reference-only route unexpectedly generated a keyframe.") }
        try await ProductionV2PlanningAcceptance.selectPhase("frames", context: context, driver: driver)
        try await ProductionV2PlanningAcceptance.approve("frames", artifact: PipelineLayout.framesManifestFile,
            next: "render_review", context: context, driver: driver)
        let nativePhaseApproval = context.editor.projectState?.phases.first(where: { $0.phase == "frames" })?.approved == true
            && context.editor.projectState?.nextPhaseName == "render_review"
        try driver.record("reference-only Frames contract", fields: ["requiredFrameRoles": [], "manifestShots": frames.shots.count,
            "nativePhaseApproval": nativePhaseApproval, "generatedFrameClaim": false])
        return try await reviewCurrentInputs(context: context, driver: driver)
    }

    @discardableResult
    static func reviewCurrentInputs(context: ProductionPlanningAcceptanceFixture.Context,
                                    driver: ProductionVisualSourcesDriver) async throws -> Bool {
        let root = context.dataRoot, window = driver.window
        let projection = try await Task.detached { try ProductionPlanningLineageV2.projection(dataRoot: root) }.value
        try await ProductionV2PlanningAcceptance.selectPhase("render_review", context: context, driver: driver)
        try await driver.wait("current pre-render inputs displayed", seconds: 60) {
            driver.text("render-review.workspace", in: window)?.isEmpty == false
        }
        let snapshot = try await PipelineRenderReviewWriter.capture(editor: context.editor)
        guard driver.text("render-review.workspace", in: window) == snapshot.fingerprint,
              snapshot.shots.map(\.shotID) == projection.shots.map(\.id) else { throw GateBlocked("The visible input review does not match the current plan.") }
        // Each capture of the inputs, by the view and just now by this driver, is an operation on the project: when it ends, the phase
        // is checked again and the result re-lays out the dock and the text above the shots.
        try await driver.waitForPresentation(of: window, control: "render-review.workspace") {
            ProductionV2PlanningAcceptance.reviewSettled(context.editor, in: window)
        }
        for shot in snapshot.shots {
            guard driver.state("render-review.inspected." + shot.shotID, in: window) == false else { throw GateBlocked("A shot was already inspected before native input.") }
            // Everything bound to the shot counts, also what was prepared from its original footage or a still is animated from.
            let animatedStill = projection.shots.first { $0.id == shot.shotID }.flatMap { ShotDeliveryModeResolverV1.resolve($0) } == .timelineAnimatedStill
            let visibleRefs = RenderReviewPresentation.inputs(of: shot, animatedStill: animatedStill, names: [:]).used
                .filter { $0.medium != .audio }.map(\.reference)
            guard !animatedStill || shot.review.evidence.contains(where: { $0.role == "host.render-review-input" && visibleRefs.contains($0) }) else {
                throw GateBlocked("An animated still shows no start frame among its inputs.")
            }
            if let predecessor = shot.review.predecessor {
                guard let previous = snapshot.shots.firstIndex(where: { $0.shotID == predecessor.predecessorShotID }),
                      let current = snapshot.shots.firstIndex(where: { $0.shotID == shot.shotID }), previous < current else {
                    throw GateBlocked("The deferred render input does not identify an actual preceding shot.")
                }
                let id = "render-review.predecessor." + shot.shotID
                try await driver.reveal(id, in: window)
                guard driver.text(id, in: window) == predecessor.strategy.rawValue + ":" + predecessor.predecessorShotID else {
                    throw GateBlocked("The visible predecessor recipe differs from the actual render inputs.")
                }
                try driver.visible([id], in: window)
                try driver.capture("pre-render-predecessor-" + shot.shotID, target: window)
                try driver.record("native predecessor recipe inspected", fields: ["shotID": shot.shotID,
                    "predecessorShotID": predecessor.predecessorShotID, "strategy": predecessor.strategy.rawValue,
                    "visibleCurrentMediaIDs": visibleRefs.map(\.id)])
            } else if visibleRefs.isEmpty {
                throw GateBlocked("A shot has no visible real source or conditioning input.")
            }
            for ref in visibleRefs {
                let id = "render-review.preview." + shot.shotID + "." + ref.id
                try await driver.reveal(id, in: window)
                guard driver.text(id, in: window) == ref.sha256 else { throw GateBlocked("The visible pre-render media differs from its exact source.") }
                try await driver.wait("pre-render input decoded", seconds: 30) { driver.state(id, in: window) == true }
                try driver.visible([id], in: window)
                try driver.capture("pre-render-input-" + shot.shotID, target: window)
            }
            if let prompt = shot.compiledPrompt {
                let id = "render-review.final-direction." + shot.shotID
                let toggle = id + ".expand"
                try await driver.reveal(toggle, in: window)
                if driver.text(toggle, in: window) != "expanded" {
                    try await driver.click(toggle, in: window)
                    try await driver.wait("final direction expanded") { driver.text(toggle, in: window) == "expanded" }
                }
                try await ProductionNativeReadingAcceptance.read(id, expected: prompt, driver: driver)
            }
            try await driver.click("render-review.inspected." + shot.shotID, in: window, enabled: false)
            try await driver.wait("shot inputs explicitly inspected") { driver.state("render-review.inspected." + shot.shotID, in: window) == true }
        }
        try await driver.click("render-review.record-native", in: window)
        try await driver.wait("native input inspection persisted", seconds: 30) {
            (try? PipelineRenderReviewWriter.loadIfPresent(dataRoot: root))?.reviewer.kind == .nativeUser
        }
        let review = try await Task.detached {
            guard let value = try PipelineRenderReviewWriter.loadIfPresent(dataRoot: root) else { throw GateBlocked("The input inspection was not saved.") }
            try PipelineRenderReviewWriter.requireCurrent(value, root)
            return value
        }.value
        guard review.shots == snapshot.shots.map(\.review) else { throw GateBlocked("The saved inspection changed its reviewed inputs.") }
        try driver.record("native pre-render inspection", fields: ["fingerprint": snapshot.fingerprint,
            "shotIDs": snapshot.shots.map(\.shotID), "reviewEvidenceSHA256": review.reviewEvidence.sha256])
        try await ProductionV2PlanningAcceptance.approve("render_review", artifact: RenderReviewV1.currentPath,
            next: "render", context: context, driver: driver)
        return review.reviewer.kind == .nativeUser
            && context.editor.projectState?.phases.first(where: { $0.phase == "render_review" })?.approved == true
    }
}
