import Foundation
import NexGenEngine

// In-process native reader for every cockpit read kind — no venv, no Python, no subprocess. Each
// function returns raw JSON bytes in the former Python read CLI shape, extended where the native host
// owns authoritative state such as the generation money journal.
enum NativeCockpitReader {
    private static let approvalEvidenceDigests =
        FileDigestReadinessCache()

    struct PhaseApprovalEvidence: Sendable, Equatable {
        let current: Bool
        let blocker: String?
    }

    /// True for the kinds served natively — which, after M7, is every cockpit read kind. Retained as
    /// the CockpitDataService entry gate; there is no non-native path.
    static func servesNatively(_ kind: String) -> Bool {
        [
            "state", "phases", "contract", "router", "brief", "treatment",
            "bible", "shotlist", "sanity", "frames", "ledger", "cost",
        ].contains(kind)
    }

    /// The project's data root (`<projectDir>/pipeline` in the v2 layout, or the flat dir), or nil
    /// when `projectDir` is not a project yet — mirrors `read.py`'s `data_root_of` precheck.
    static func dataRoot(of projectDir: URL) -> URL? {
        DataRootResolver.dataRoot(of: projectDir)
    }

    enum NativeError: Error, Sendable, Equatable {
        case notInitialized
        case encode(String)
        case load(String)
    }

    // MARK: - Projectless kinds

    /// `read.py` "phases": the active pack contract's ordered pipeline as a JSON string array.
    static func phasesJSON(activePack: String? = nil, workflow: HostWorkflowKey? = nil) throws -> Data {
        try serialize(try workflow.map { try PhaseContractRuntime.order(workflow: $0) }
            ?? mergedPhaseOrder(activePack: activePack))
    }

    /// The pipeline order for a project's active pack.
    static func mergedPhaseOrder(activePack: String?) throws -> [String] {
        try PhaseContractRuntime.order(activePack: activePack)
    }

    /// `read.py` "contract": `{surfaces:[...], phases:{phase:{surface, task_class}}}`.
    /// `core.ui_contract.full_contract()` overlaid with the active pack's entries.
    static func contractJSON(activePack: String? = nil, workflow: HostWorkflowKey? = nil) throws -> Data {
        let registry = PackCatalog.registry(activePack: activePack)
        var contract = UIContract.fullContract(packEntries: registry.uiContracts)
        if let workflow, workflow.isProductionV2 {
            contract["script"] = .init(surface: "prose", taskClass: "interpretation")
            contract["shot_planning"] = .init(surface: "review", taskClass: "planning")
            contract["render_review"] = .init(surface: "review", taskClass: "review")
            let order = try PhaseContractRuntime.order(workflow: workflow)
            guard order.allSatisfy({ contract[$0] != nil }) else {
                throw NativeError.load("The production workflow has an unavailable review surface.")
            }
            contract = contract.filter { order.contains($0.key) }
        }
        var phases: [String: Any] = [:]
        for (phase, entry) in contract {
            phases[phase] = ["surface": entry.surface, "task_class": entry.taskClass]
        }
        let surface = registry.declarativeCockpitSurface
            ?? registry.cockpitSurfaces.first.flatMap(legacyCockpitSurface)
        let cockpitSurfaces = surface.map { [cockpitSurfaceDictionary($0)] } ?? []
        return try serialize([
            "surfaces": UIContract.surfaces, "phases": phases, "cockpit_surfaces": cockpitSurfaces,
        ])
    }

    private static func legacyCockpitSurface(
        _ surface: CockpitSurface
    ) -> DeclarativeCockpitSurface? {
        guard surface.kind == "beatAnalysis" else { return nil }
        return analysisCockpitSurface(
            id: surface.id,
            title: surface.title,
            symbol: surface.symbol,
            phase: surface.phase
        )
    }

    private static func analysisCockpitSurface(
        id: String,
        title: String,
        symbol: String,
        phase: String
    ) -> DeclarativeCockpitSurface {
        DeclarativeCockpitSurface(
            id: id,
            title: title,
            symbol: symbol,
            phase: phase,
            dataFile: "analysis/{songStem}.json",
            layout: [
                .statRow(items: [
                    CockpitValueBinding(label: "Track", field: "song_path", format: .fileName),
                    CockpitValueBinding(label: "Duration", field: "duration_s", format: .duration),
                    CockpitValueBinding(
                        label: "Tempo",
                        field: "bpm",
                        format: .bpm,
                        factorField: "tempo_multiplier"
                    ),
                    CockpitValueBinding(
                        label: "Key",
                        field: "key",
                        format: .text,
                        visibility: .whenPresent
                    ),
                    CockpitValueBinding(
                        label: "Sections",
                        field: "sections",
                        format: .count,
                        visibility: .whenCanonicalSections
                    ),
                ]),
                .beatTimeline(
                    title: "Beat grid",
                    durationField: "duration_s",
                    beatsField: "beats",
                    downbeatsField: "downbeats",
                    sectionsField: "sections",
                    sectionsVisibility: .whenCanonicalSections
                ),
                .sectionList(
                    title: "Song structure",
                    sectionsField: "sections",
                    visibility: .whenCanonicalSections
                ),
            ]
        )
    }

    private static func cockpitSurfaceDictionary(
        _ surface: DeclarativeCockpitSurface
    ) -> [String: Any] {
        [
            "id": surface.id,
            "title": surface.title,
            "symbol": surface.symbol,
            "phase": surface.phase,
            "data_file": surface.dataFile,
            "layout": surface.layout.map(cockpitPrimitiveDictionary),
        ]
    }

    private static func cockpitPrimitiveDictionary(
        _ primitive: CockpitSurfacePrimitive
    ) -> [String: Any] {
        switch primitive {
        case .statRow(let items):
            return ["type": "statRow", "items": items.map(cockpitBindingDictionary)]
        case .beatTimeline(
            let title,
            let duration,
            let beats,
            let downbeats,
            let sections,
            let sectionsVisibility
        ):
            return [
                "type": "beatTimeline",
                "title": title,
                "duration_field": duration,
                "beats_field": beats,
                "downbeats_field": downbeats,
                "sections_field": sections,
                "sections_visibility": sectionsVisibility.rawValue,
            ]
        case .sectionList(let title, let sections, let visibility):
            return [
                "type": "sectionList",
                "title": title,
                "sections_field": sections,
                "visibility": visibility.rawValue,
            ]
        case .keyValue(let title, let items):
            var value: [String: Any] = [
                "type": "keyValue",
                "items": items.map(cockpitBindingDictionary),
            ]
            if let title { value["title"] = title }
            return value
        }
    }

    private static func cockpitBindingDictionary(
        _ binding: CockpitValueBinding
    ) -> [String: Any] {
        var value: [String: Any] = [
            "label": binding.label,
            "field": binding.field,
            "format": binding.format.rawValue,
            "visibility": binding.visibility.rawValue,
        ]
        if let factor = binding.factorField { value["factor_field"] = factor }
        return value
    }

    /// `read.py` "router": `{tiers:{tier: family or pinned id}, models:{tier: newest discovered id},
    /// task_classes:{name:{tier, effort}}}`.
    static func routerJSON(
        dataRoot: URL? = nil,
        catalog: AnthropicModelCatalogStore = AnthropicModelCatalogStore()
    ) throws -> Data {
        var taskClasses: [String: Any] = [:]
        for tc in ModelRouter.taskClasses {
            taskClasses[tc.name] = ["tier": tc.tier, "effort": tc.effort]
        }
        let manifest = ModelRouter.manifest(dataRoot: dataRoot)
        var models: [String: Any] = [:]
        for (tier, value) in manifest {
            if let id = catalog.resolveRoute(value).modelID { models[tier] = id }
        }
        return try serialize(["tiers": manifest, "models": models, "task_classes": taskClasses])
    }

    // MARK: - Project kinds

    /// `read.py` "state": `mcp_server.project_state()` → `ProjectState.model_dump()` (snake_case, no
    /// aliasing). Phase order comes from the active pack contract.
    static func stateJSON(dataRoot: URL, activePack: String? = nil, workflow: HostWorkflowKey? = nil) throws -> Data {
        let order = try workflow.map { try PhaseContractRuntime.order(workflow: $0) }
            ?? mergedPhaseOrder(activePack: activePack)
        let snapshot = try ProjectStateBuilder.buildSnapshot(dataRoot: dataRoot, order: order)
        let spend = try projectSpendSnapshot(dataRoot: dataRoot)
        // One path memo per read pass keeps the lineage walk linear; files are still hashed per snapshot.
        let approvalEvidence = ProductionPlanningLineageV2.$pathMemo.withValue(ProductionPlanningLineagePathMemo()) {
            FileDigest.$readinessCache.withValue(approvalEvidenceDigests) {
                phaseApprovalEvidence(
                    snapshot,
                    dataRoot: dataRoot,
                    activePack: activePack,
                    workflow: workflow
                )
            }
        }
        let recovery = ConfirmedIdentityProvenanceRecovery.status(
            dataRoot: dataRoot
        )
        return try serialize(stateDictionary(
            snapshot,
            spend: spend,
            approvalEvidence: approvalEvidence,
            confirmedIdentityRecovery: recovery
        ))
    }

    /// The pipeline state plus the host-owned generation money journal used by the Cockpit.
    static func stateDictionary(
        _ s: ProjectStateBuilder.ProjectState,
        spend: ProjectSpendSnapshot,
        approvalEvidence: [String: PhaseApprovalEvidence] = [:],
        confirmedIdentityRecovery:
            ConfirmedIdentityProvenanceRecoveryStatus? = nil
    ) -> [String: Any] {
        let phases: [[String: Any]] = s.phases.map { p in
            let evidence = approvalEvidence[p.phase]
            return [
                "phase": p.phase,
                "approved": p.approved,
                "approval_current": evidence?.current ?? p.approved,
                "approval_blocker": evidence?.blocker.map { $0 as Any }
                    ?? NSNull(),
                "state": p.state.rawValue,
                "notes": p.notes.map { $0 as Any } ?? NSNull(),
            ]
        }
        let remaining: Any = spend.isComplete
            ? max(0.0, s.budgetEur - spend.verifiedEur)
            : NSNull()
        var state: [String: Any] = [
            "project": s.project,
            "mode": s.mode,
            "budget_eur": s.budgetEur,
            "budget_stop_eur": NSNull(),
            "budget_spent_eur": spend.verifiedEur,
            "budget_remaining_eur": remaining,
            "hard_stop_remaining_eur": NSNull(),
            "phases": phases,
            "next_phase": s.nextPhase.map { $0 as Any } ?? NSNull(),
        ]
        state.merge(spendFields(spend)) { _, new in new }
        if let confirmedIdentityRecovery {
            state["confirmed_identity_recovery"] = [
                "affected_targets": confirmedIdentityRecovery.affectedTargets,
                "discarded_targets": confirmedIdentityRecovery.discardedTargets,
                "eligible": confirmedIdentityRecovery.eligible,
                "blocker": confirmedIdentityRecovery.blocker.map {
                    $0 as Any
                } ?? NSNull(),
                "action": ConfirmedIdentityProvenanceRecoveryStatus.action,
            ]
        }
        return state
    }

    static func phaseApprovalEvidence(
        _ snapshot: ProjectStateBuilder.ProjectState,
        dataRoot: URL,
        activePack: String?,
        workflow: HostWorkflowKey? = nil
    ) -> [String: PhaseApprovalEvidence] {
        let registry = PackCatalog.registry(activePack: activePack)
        let wiringBlocker: String? = {
            do {
                try GateGuard.requireWiredPack(
                    declared: activePack,
                    resolved: activePack,
                    registry: registry
                )
                return nil
            } catch {
                return error.localizedDescription
            }
        }()
        var priorEvidenceIsCurrent = true
        var result: [String: PhaseApprovalEvidence] = [:]
        for phase in snapshot.phases {
            guard phase.approved else {
                result[phase.phase] = PhaseApprovalEvidence(
                    current: false,
                    blocker: nil
                )
                priorEvidenceIsCurrent = false
                continue
            }
            if let wiringBlocker {
                result[phase.phase] = PhaseApprovalEvidence(
                    current: false,
                    blocker: wiringBlocker
                )
                priorEvidenceIsCurrent = false
                continue
            }
            guard priorEvidenceIsCurrent else {
                result[phase.phase] = PhaseApprovalEvidence(
                    current: false,
                    blocker: "An earlier phase approval is no longer current."
                )
                continue
            }
            do {
                if let workflow, workflow.isProductionV2 {
                    try GateGuard.checkApprovable(phase: phase.phase, dataRoot: dataRoot,
                        requirement: PhaseContractRuntime.gateRequirement(workflow: workflow, phase: phase.phase, registry: registry))
                    if try PhaseContractRuntime.contract(workflow: workflow).phase(phase.phase)?.nativeLineageRequiresRecord == true {
                        guard let provider = try PhaseContractRuntime.lineageProvider(workflow: workflow, phase: phase.phase, registry: registry) else {
                            throw GateBlocked("This approval has no current production evidence.")
                        }
                        try PipelineLineageStore.requireCurrent(phase: phase.phase, snapshot: provider(dataRoot), dataRoot: dataRoot)
                    }
                } else {
                    try PipelineGateEvidenceValidator.requireCurrent(phase: phase.phase, dataRoot: dataRoot,
                        requirement: PhaseContractRuntime.gateRequirement(activePack: activePack, phase: phase.phase, registry: registry))
                }
                result[phase.phase] = PhaseApprovalEvidence(
                    current: true,
                    blocker: nil
                )
            } catch {
                result[phase.phase] = PhaseApprovalEvidence(
                    current: false,
                    blocker: error.localizedDescription
                )
                priorEvidenceIsCurrent = false
            }
        }
        return result
    }

    /// `read.py` "brief": the Brief loaded via the engine, re-encoded to the CLI's
    /// `model_dump(by_alias=True, mode="json")` shape (schema alias, snake_case). Literal `null` when
    /// no brief exists yet (mirrors read.py's `FileNotFoundError → None`).
    static func briefJSON(dataRoot: URL) throws -> Data {
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        let brief: Brief
        do {
            brief = try store.load(Brief.self, at: PipelineLayout.briefFile)
        } catch {
            // A missing brief.yaml is the not-yet-drafted state → literal null (like read.py).
            let url = PipelineLayout.url(PipelineLayout.briefFile, in: dataRoot)
            if !FileManager.default.fileExists(atPath: url.path) {
                return Data("null".utf8)
            }
            throw NativeError.load("brief")
        }
        // The engine Brief is JSON-encodable in the by-alias shape already (CodingKeys carry the
        // Python names); a standard encoder omits nil optionals, which the tolerant BriefData decoder
        // accepts. Emit sorted keys for stable output.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(brief)
    }

    /// `read.py` "treatment": `{meta:{...}, body_markdown:...}` — the latest treatment, or literal
    /// `null` when none exists (read.py's `glob("treatment/v*.md")` precheck).
    static func treatmentJSON(dataRoot: URL) throws -> Data {
        let treatment: Treatment
        do {
            treatment = try TreatmentStore.load(dataRoot: dataRoot)
        } catch TreatmentStore.LoadError.noTreatment {
            return Data("null".utf8)
        }
        // meta re-encoded via its Codable (by-alias CodingKeys), wrapped with body_markdown.
        let metaData = try JSONEncoder().encode(treatment.meta)
        let metaObject = try JSONSerialization.jsonObject(with: metaData)
        var result: [String: Any] = ["meta": metaObject, "body_markdown": treatment.bodyMarkdown]
        do {
            if let report = try TreatmentDocumentReader.report(treatment: treatment, dataRoot: dataRoot) {
                result["review"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(report))
            }
        } catch { result["review_failure"] = "The review report can't be read for this Treatment version." }
        return try serialize(result)
    }

    /// `read.py` "bible": `mcp_server.bible` → `Bible.model_dump(by_alias=True)` or literal `null`.
    /// The engine Bible's CodingKeys carry the Python snake_case names, so a standard encoder emits
    /// the by-alias shape the BibleData decoder expects.
    static func bibleJSON(dataRoot: URL) throws -> Data {
        guard let bible = try loadBible(dataRoot: dataRoot) else {
            return Data("null".utf8)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bibleData = try encoder.encode(bible)
        guard var object = try JSONSerialization.jsonObject(
            with: bibleData
        ) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let variants = try BibleIdentityVariantStoreV1.loadIfPresent(
            dataRoot: dataRoot
        ) {
            let variantData = try encoder.encode(variants)
            guard let variantObject = try JSONSerialization.jsonObject(
                with: variantData
            ) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            object["identity_variants"] = variantObject["variants"] ?? []
            object["identity_variant_revision"] = variants.revision
        } else {
            object["identity_variants"] = []
            object["identity_variant_revision"] = 0
        }
        if let states = try BibleEntityStateStoreV1.loadIfPresent(dataRoot: dataRoot) {
            object["entity_states"] = try JSONSerialization.jsonObject(with: encoder.encode(states.states))
        }
        return try serialize(object)
    }

    /// `read.py` "shotlist": the latest shotlist `model_dump(by_alias=True, mode="json")`, or literal
    /// `null` when none exists yet.
    static func shotlistJSON(dataRoot: URL, workflow: HostWorkflowKey? = nil) throws -> Data {
        if workflow?.isProductionV2 == true {
            guard let plan = try ProductionPlanPresentation.projectionIfPresent(dataRoot: dataRoot) else { return Data("null".utf8) }
            let promotion = try PipelineShotPlanningPromotionStore.requireCurrent(projection: plan, dataRoot: dataRoot)
            let graph = try PipelineShotPlanningPromotionStore.plannedGraph(promotion: promotion, dataRoot: dataRoot)
            guard let bible = try loadBible(dataRoot: dataRoot) else { throw NativeError.load("References is missing.") }
            let shots: [[String: Any]] = try plan.shots.map { shot in
                var entityIDs = shot.blocking.map(\.entityID)
                var assetIDs = shot.blocking.compactMap(\.anchorAssetID)
                if let source = shot.sourceAssetID { assetIDs.append(source) }
                if shot.generationRequirement != nil {
                    let demands = try PipelineShotPlanningPromotionStore.plannedDemands(for: shot.id, promotion: promotion, dataRoot: dataRoot)
                    assetIDs += demands.demands.map(\.assetID)
                }
                entityIDs += graph.assets.filter { assetIDs.contains($0.id) }.compactMap(\.entityID)
                var seen = Set<String>()
                let entities: [[String: String]] = entityIDs.compactMap { id in
                    guard seen.insert(id).inserted, let entity = bible.lookupId(id) else { return nil }
                    let kind: String
                    switch entity {
                    case .character: kind = "character"
                    case .ensemble: kind = "ensemble"
                    case .prop: kind = "prop"
                    case .location: kind = "location"
                    }
                    return ["kind": kind, "id": id]
                }
                var result: [String: Any] = ["id": shot.id, "source_mode": shot.sourceMode.rawValue,
                    "description": shot.primaryAction, "production_plan": true,
                    "duration_s": plan.timing(for: shot.id).map { plan.timebase.seconds(for: $0.durationTicks) } ?? 0]
                result["entity_refs"] = entities
                if let framing = shot.camera.framingID { result["framing"] = framing }
                return result
            }
            return try serialize(["schema": plan.schema, "project": plan.header.projectID,
                "mode": plan.mode.rawValue, "generated": "", "shots": shots])
        }
        guard let shotlist = try loadShotlist(dataRoot: dataRoot) else {
            return Data("null".utf8)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(shotlist)
    }

    /// `read.py` "ledger": `ledger.schema.load(...).model_dump(by_alias=True, mode="json")` —
    /// `{schema, objects}`. Missing ledger.yaml loads the empty default (never null).
    static func ledgerJSON(dataRoot: URL) throws -> Data {
        let ledger = loadLedger(dataRoot: dataRoot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(ledger)
    }

    /// `read.py` "frames": `frames.inventory.inventory(...)` → `{project, shots:[{shot_id, frames:
    /// [{name, path}], audit}]}`. The audit passthrough is a YAML mapping (or null).
    static func framesJSON(dataRoot: URL, workflow: HostWorkflowKey? = nil) throws -> Data {
        if workflow?.isProductionV2 == true {
            guard let plan = try ProductionPlanPresentation.projectionIfPresent(dataRoot: dataRoot) else {
                return try serialize(["project": "", "shots": []])
            }
            let manifest: FramesManifest?
            if FileManager.default.fileExists(atPath: dataRoot.appendingPathComponent(PipelineLayout.framesManifestFile).path) {
                manifest = try loadFramesManifest(dataRoot: dataRoot)
                guard manifest?.project == plan.header.projectID else { throw GateBlocked("The Frames inventory belongs to another project.") }
            } else { manifest = nil }
            let current = try manifest?.reconciled(with: plan)
            let shots: [[String: Any]] = try plan.shots.compactMap { shot in
                let roles = plan.requiredFrameRoles(for: shot.id)
                guard !roles.isEmpty else { return nil }
                let frames: [[String: Any]] = try (current?.shot(shot.id)?.frames ?? []).map { frame in
                    _ = try ProjectLocalFile.resolve(frame.path, dataRoot: dataRoot)
                    return ["name": frame.role == "start" ? "Start frame" : "End frame", "path": frame.path]
                }
                return ["shot_id": shot.id, "frames": frames, "audit": NSNull()]
            }
            return try serialize(["project": plan.header.projectID, "shots": shots])
        }
        let inventory = try FrameInventory.inventory(projectDir: dataRoot)
        let shots: [[String: Any]] = inventory.shots.map { shot in
            [
                "shot_id": shot.shotId,
                "frames": shot.frames.map { ["name": $0.name, "path": $0.path] },
                "audit": shot.audit.map { yamlToJSONObject($0) } ?? NSNull(),
            ]
        }
        return try serialize(["project": inventory.project, "shots": shots])
    }

    /// `read.py` "sanity": `mcp_server.run_sanity` → `{project, findings:[{level, code, shot_id,
    /// message}]}`, or `{error:"no shotlist", project_dir}` when there's no shotlist yet.
    static func sanityJSON(dataRoot: URL, activePack: String? = nil, workflow: HostWorkflowKey? = nil) throws -> Data {
        if workflow?.isProductionV2 == true {
            guard let plan = try ProductionPlanPresentation.projectionIfPresent(dataRoot: dataRoot) else {
                return try serialize(["error": "no shotlist", "project_dir": dataRoot.path])
            }
            return try sanityJSON(ProductionPlanAuditV1.report(projection: plan, dataRoot: dataRoot))
        }
        guard let report = sanityReport(dataRoot: dataRoot, activePack: activePack) else {
            return try serialize(["error": "no shotlist", "project_dir": dataRoot.path])
        }
        return try sanityJSON(report)
    }

    static func sanityReport(
        dataRoot: URL,
        activePack: String? = nil
    ) -> SanityReport? {
        guard let shotlist = try? loadShotlist(dataRoot: dataRoot) else { return nil }
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        let brief = try? store.load(Brief.self, at: PipelineLayout.briefFile)
        let bible = (try? loadBible(dataRoot: dataRoot)) ?? nil
        let registry = PackCatalog.registry(activePack: activePack)
        let productionProfileIDs = registry.activeProductionProfileIDs(metadata: [
            "concept_type": brief?.conceptType.rawValue ?? "",
        ])
        var context = AuditContext(
            shotlist: shotlist,
            brief: brief,
            bible: bible,
            extra: ["data_root": dataRoot.path],
            productionProfileIDs: productionProfileIDs
        )
        context.productionDisciplineSidecar = PipelineProductionRouting.disciplineSidecar(
            shotlist: shotlist,
            dataRoot: dataRoot
        )
        return audit(context, checks: registry.sanityChecks)
    }

    static func sanityJSON(_ report: SanityReport) throws -> Data {
        let findings: [[String: Any]] = report.findings.map { f in
            [
                "level": f.level.rawValue,
                "code": f.code,
                "shot_id": f.shotId.map { $0 as Any } ?? NSNull(),
                "message": f.message,
            ]
        }
        return try serialize(["project": report.project, "findings": findings])
    }

    /// The verified project spend and remaining budget picture, not a forward per-shot estimate.
    static func costJSON(dataRoot: URL, activePack: String? = nil) throws -> Data {
        return try serialize(costDictionary(dataRoot: dataRoot, activePack: activePack))
    }

    /// The `estimate_cost` return dict — shared by the cost read kind and the `estimate_cost` tool.
    /// `next_phase` walks the merged phase order (core + pack), so a musicvideo project's open
    /// `analysis` gate is honored rather than hidden.
    static func costDictionary(dataRoot: URL, activePack: String? = nil) throws -> [String: Any] {
        let snapshot: ProjectStateBuilder.ProjectState
        do {
            snapshot = try ProjectStateBuilder.buildSnapshot(
                dataRoot: dataRoot,
                order: try mergedPhaseOrder(activePack: activePack)
            )
        } catch {
            throw NativeError.notInitialized
        }
        let spend = try projectSpendSnapshot(dataRoot: dataRoot)
        let verifiedTotal: Any = spend.isComplete
            ? spend.verifiedEur
            : NSNull()
        // The budget is a display, never a limit; these keys stay for pinned packs.
        let base: [String: Any] = [
            "project": snapshot.project,
            "budget_eur": snapshot.budgetEur,
            "budget_stop_eur": NSNull(),
            "spent_eur": verifiedTotal,
            "remaining_eur": NSNull(),
            "hard_stop_remaining_eur": NSNull(),
            "over_budget": false,
            "next_phase": snapshot.nextPhase.map { $0 as Any } ?? NSNull(),
        ]
        return base.merging(spendFields(spend)) { _, new in new }
    }

    /// The honest spend picture shared by `estimate_cost` and the cockpit state: billed money, provider
    /// credits in their own unit, and counts of runs whose money is unknown, legacy or still running.
    static func spendFields(_ spend: ProjectSpendSnapshot) -> [String: Any] {
        [
            "verified_spend_eur": spend.verifiedEur,
            "spend_complete": spend.isComplete,
            "active_reservations": spend.inFlightCount + spend.unresolvedCount,
            "in_flight_runs": spend.inFlightCount,
            "unresolved_runs": spend.unresolvedCount,
            "unpriced_transactions": spend.unknownCostCount + spend.creditOnlyCount,
            "unknown_cost_runs": spend.unknownCostCount,
            "legacy_generations": spend.legacyGenerationCount,
            "provider_credits": spend.providerCredits.map { credit -> [String: Any] in
                [
                    "provider": credit.provider.rawValue,
                    "provider_name": credit.provider.displayName,
                    "unit": credit.unit,
                    "amount": credit.amount,
                    "runs": credit.runs,
                ]
            },
        ]
    }

    private static func projectSpendSnapshot(dataRoot: URL) throws -> ProjectSpendSnapshot {
        let home = FrameInventory.projectHome(of: dataRoot)
        let logURL = home.appendingPathComponent(Project.generationLogFilename)
        let log: GenerationLog
        if FileManager.default.fileExists(atPath: logURL.path) {
            do {
                log = try JSONDecoder().decode(
                    GenerationLog.self,
                    from: Data(contentsOf: logURL)
                )
            } catch {
                throw NativeError.load("generation-log.json is unreadable")
            }
        } else {
            log = GenerationLog()
        }
        let manifestURL = home.appendingPathComponent(Project.manifestFilename)
        let generatedInputs: [GenerationInput]
        if FileManager.default.fileExists(atPath: manifestURL.path) {
            do {
                generatedInputs = try JSONDecoder().decode(
                    MediaManifest.self,
                    from: Data(contentsOf: manifestURL)
                ).entries.compactMap(\.generationInput)
            } catch {
                throw NativeError.load("media.json is unreadable")
            }
        } else {
            generatedInputs = []
        }
        do {
            return try GenerationBudgetGuard.spendSnapshot(
                log: log,
                generatedInputs: generatedInputs,
                completedTransactionIDs: GenerationBatchStore.completedTransactionIDs(home: home),
                activeTransactionIDs: ActiveSpendTransactions.current
            )
        } catch {
            throw NativeError.load(error.localizedDescription)
        }
    }

    /// The Intent Ledger loaded from `ledger.yaml`, or the empty default when the file is missing —
    /// mirrors `ledger.schema.load` (never raises for an absent file).
    static func loadLedger(dataRoot: URL) -> Ledger {
        let store = YAMLArtifactStore(dataRoot: dataRoot)
        return (try? store.load(Ledger.self, at: PipelineLayout.ledgerFile)) ?? Ledger()
    }

    /// A YAMLValue passthrough (the frame-audit mapping) as a Foundation JSON object graph.
    static func yamlToJSONObject(_ value: YAMLValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let d): return d
        case .string(let s): return s
        case .sequence(let arr): return arr.map { yamlToJSONObject($0) }
        case .mapping(let map):
            var out: [String: Any] = [:]
            for (k, v) in map { out[k] = yamlToJSONObject(v) }
            return out
        }
    }

    // MARK: - Serialization

    /// JSON bytes for a Foundation object graph. `.sortedKeys` for deterministic output; key SPELLING
    /// (not order) is what the decoders and goldens care about.
    static func serialize(_ object: Any) throws -> Data {
        do {
            return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
        } catch {
            throw NativeError.encode(String(describing: error))
        }
    }
}
