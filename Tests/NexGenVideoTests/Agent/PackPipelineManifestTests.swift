import Foundation
import MusicvideoPlugin
import NexGenEngine
import Testing

@testable import NexGenVideo

@Suite("Declarative pack pipeline contract")
struct PackPipelineManifestTests {
    private func temporaryDirectory(_ prefix: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: url, options: .atomic)
    }

    private func phase(
        _ id: String,
        index: Int,
        after: String?,
        artifact: String = "host.brief",
        writer: String = "host.brief_writer",
        phaseBound: [ToolName] = [.writeBrief],
        supporting: [ToolName] = []
    ) -> PackPipelineManifest.Phase {
        PackPipelineManifest.Phase(
            id: id,
            executionIndex: index,
            dependencies: after.map { [$0] } ?? [],
            roles: [.canonicalWriter, .reviewGate],
            selectors: .init(artifact: artifact, writer: writer, gate: "registry.\(id)", lineage: "registry.\(id)"),
            capabilities: .init(
                phaseBound: phaseBound.map(\.rawValue),
                supporting: supporting.map(\.rawValue)
            ),
            instructions: "phases/\(id).md"
        )
    }

    private func manifest(_ root: URL, _ phases: [PackPipelineManifest.Phase]) -> PackPipelineManifest {
        PackPipelineManifest(
            contractID: "fixture.pipeline.v1",
            packID: "fixture",
            resourceRoot: root.lastPathComponent,
            hardStepsManifestID: "hardsteps/1.0",
            display: .init(title: "Fixture"),
            phases: phases
        )
    }

    @Test("unknown manifest fields are rejected")
    func closedSchemaRejectsUnknownFields() {
        let data = Data(#"{"schema":"pipeline-contract/v1","unexpected":true}"#.utf8)
        #expect(throws: DecodingError.self) {
            try PackPipelineManifest.decode(data)
        }
    }

    @Test("duplicate phases and non-linear dependencies are rejected")
    func invalidGraphsFailClosed() throws {
        let root = try temporaryDirectory("phase-contract-invalid")
        defer { try? FileManager.default.removeItem(at: root) }
        for phase in ["brief", "treatment"] {
            try write("Instructions", to: root.appendingPathComponent("phases/\(phase).md"))
        }
        #expect(throws: PhaseContractError.self) {
            try PhaseContractResolver.validateStructure(
                manifest(root, [phase("brief", index: 0, after: nil), phase("brief", index: 1, after: "brief")]),
                resourceRoot: root,
                hardSteps: .empty
            )
        }
        let registry = EngineRegistry()
        registry.registerGateRequirement("brief") { _ in }
        registry.registerPhaseLineageProvider("brief") { _ in
            PhaseLineageSnapshot(inputFingerprint: "", artifactFingerprint: "")
        }
        func resolve(phaseBound: [ToolName]) throws {
            _ = try PhaseContractResolver.resolve(
                manifest: manifest(root, [phase("brief", index: 0, after: nil, phaseBound: phaseBound)]),
                packVersion: "1.0.0",
                engineContract: EngineContract.current,
                projectSchema: "fixture/1.0.0",
                resourceRoot: root,
                hardSteps: .empty,
                registry: registry
            )
        }
        try resolve(phaseBound: [.writeBrief])
        #expect(throws: PhaseContractError.self) {
            try resolve(phaseBound: [.writeBrief, .generateImage])
        }
        #expect(throws: PhaseContractError.self) {
            try PhaseContractResolver.validateStructure(
                manifest(root, [phase("brief", index: 0, after: nil), phase("treatment", index: 1, after: "treatment")]),
                resourceRoot: root,
                hardSteps: .empty
            )
        }
    }

    @Test("a manifest in an unknown contract format is refused")
    func unknownManifestSchemaIsRefused() throws {
        let root = try temporaryDirectory("phase-contract-schema")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Write.", to: root.appendingPathComponent("phases/brief.md"))
        let current = manifest(root, [phase("brief", index: 0, after: nil)])
        try PhaseContractResolver.validateStructure(current, resourceRoot: root, hardSteps: .empty)
        let newer = PackPipelineManifest(schema: "pipeline-contract/v2", contractID: current.contractID, packID: current.packID,
            resourceRoot: current.resourceRoot, hardStepsManifestID: current.hardStepsManifestID, display: current.display,
            phases: current.phases)
        #expect(throws: PhaseContractError.self) {
            try PhaseContractResolver.validateStructure(newer, resourceRoot: root, hardSteps: .empty)
        }
    }

    @Test("manifest and runtime registry must agree")
    func registryMismatchBlocksResolution() throws {
        let root = try temporaryDirectory("phase-contract-registry")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Initialize.", to: root.appendingPathComponent("phases/init.md"))
        let phase = PackPipelineManifest.Phase(
            id: "project_init",
            executionIndex: 0,
            dependencies: [],
            roles: [.canonicalWriter, .reviewGate],
            selectors: .init(
                artifact: "host.project_track",
                writer: "host.project_init_intake",
                gate: "registry.project_init"
            ),
            capabilities: .init(phaseBound: [], supporting: []),
            instructions: "phases/init.md"
        )
        let manifest = PackPipelineManifest(
            contractID: "fixture.pipeline.v1",
            packID: "fixture",
            resourceRoot: root.lastPathComponent,
            hardStepsManifestID: "hardsteps/1.0",
            display: .init(title: "Fixture"),
            phases: [phase]
        )
        #expect(throws: PhaseContractError.self) {
            try PhaseContractResolver.resolve(
                manifest: manifest,
                packVersion: "1.0.0",
                engineContract: EngineContract.current,
                projectSchema: "fixture/1.0.0",
                resourceRoot: root,
                hardSteps: .empty,
                registry: EngineRegistry()
            )
        }

        let wrongWriterPhase = PackPipelineManifest.Phase(
            id: "analysis",
            executionIndex: 0,
            dependencies: [],
            roles: [.canonicalWriter, .reviewGate],
            selectors: .init(
                artifact: "host.analysis",
                writer: "host.project_init_intake",
                gate: "registry.analysis",
                lineage: "registry.analysis"
            ),
            capabilities: .init(phaseBound: [], supporting: []),
            instructions: "phases/init.md"
        )
        let wrongWriterManifest = PackPipelineManifest(
            contractID: "fixture.pipeline.v1",
            packID: "fixture",
            resourceRoot: root.lastPathComponent,
            hardStepsManifestID: "hardsteps/1.0",
            display: .init(title: "Fixture"),
            phases: [wrongWriterPhase]
        )
        let wrongWriterRegistry = EngineRegistry()
        wrongWriterRegistry.registerGateRequirement("analysis") { _ in }
        wrongWriterRegistry.registerPhaseLineageProvider("analysis") { _ in
            PhaseLineageSnapshot(inputFingerprint: "", artifactFingerprint: "")
        }
        #expect(throws: PhaseContractError.registryMismatch(
            "writer selector host.project_init_intake is unknown or not granted by analysis"
        )) {
            try PhaseContractResolver.resolve(
                manifest: wrongWriterManifest,
                packVersion: "1.0.0",
                engineContract: EngineContract.current,
                projectSchema: "fixture/1.0.0",
                resourceRoot: root,
                hardSteps: .empty,
                registry: wrongWriterRegistry
            )
        }
    }

    @Test("deterministic registry steps must match declaration order and multiplicity")
    func deterministicStepRegistryIsExact() throws {
        let root = try temporaryDirectory("phase-contract-step-order")
        defer { try? FileManager.default.removeItem(at: root) }
        try write("Analyze.", to: root.appendingPathComponent("phases/analysis.md"))
        let phase = PackPipelineManifest.Phase(
            id: "analysis",
            executionIndex: 0,
            dependencies: [],
            roles: [.deterministicRunner, .canonicalWriter, .reviewGate],
            selectors: .init(
                artifact: "host.analysis",
                writer: "host.analysis_writer",
                runner: "registry.analysis",
                gate: "registry.analysis",
                lineage: "registry.analysis",
                deterministicSteps: ["first", "second"]
            ),
            capabilities: .init(
                phaseBound: [
                    ToolName.runPhase.rawValue,
                    ToolName.writeAnalysisInterpretation.rawValue,
                ],
                supporting: []
            ),
            instructions: "phases/analysis.md"
        )
        let manifest = PackPipelineManifest(
            contractID: "fixture.pipeline.v1",
            packID: "fixture",
            resourceRoot: root.lastPathComponent,
            hardStepsManifestID: "hardsteps/1.0",
            display: .init(title: "Fixture"),
            phases: [phase]
        )

        for registeredIDs in [["second", "first"], ["first", "first"]] {
            let registry = EngineRegistry()
            registry.registerPhase("analysis") { _ in }
            registry.registerGateRequirement("analysis") { _ in }
            registry.registerPhaseLineageProvider("analysis") { _ in
                PhaseLineageSnapshot(inputFingerprint: "", artifactFingerprint: "")
            }
            for id in registeredIDs {
                registry.registerDeterministicStep(
                    id,
                    phase: "analysis",
                    summary: id
                ) { _ in }
            }
            #expect(throws: PhaseContractError.registryMismatch(
                "analysis deterministic-step selectors do not match the registry"
            )) {
                try PhaseContractResolver.resolve(
                    manifest: manifest,
                    packVersion: "1.0.0",
                    engineContract: EngineContract.current,
                    projectSchema: "fixture/1.0.0",
                    resourceRoot: root,
                    hardSteps: .empty,
                    registry: registry
                )
            }
        }
    }

    @Test("the intake phase notices changed files and its own declined steps, and grants stay per phase")
    func intakeLineageAndGrants() throws {
        let root = try temporaryDirectory("phase-contract-intake")
        defer { try? FileManager.default.removeItem(at: root) }
        for phase in ["project_init", "treatment"] {
            try write("Instructions", to: root.appendingPathComponent("phases/\(phase).md"))
        }
        let intake = PackPipelineManifest.Phase(
            id: "project_init",
            executionIndex: 0,
            dependencies: [],
            roles: [.intake, .canonicalWriter, .reviewGate],
            selectors: .init(
                artifact: "host.project_track",
                writer: "host.project_init_intake",
                gate: "registry.project_init"
            ),
            capabilities: .init(phaseBound: [], supporting: []),
            instructions: "phases/project_init.md"
        )
        let treatment = phase(
            "treatment",
            index: 1,
            after: "project_init",
            artifact: "host.treatment",
            writer: "host.treatment_writer",
            phaseBound: [.writeTreatment],
            supporting: [.compilePrompt]
        )
        let hardSteps = try HardStepManifest.decode(Data(#"""
        {"schema":"hardsteps/1.0","phases":[{"phase":"project_init","steps":[
          {"id":"project_init.story","attachAs":"script","title":"Script"}
        ]}]}
        """#.utf8))
        let registry = EngineRegistry()
        registry.registerGateRequirement("project_init") { _ in }
        registry.registerGateRequirement("treatment") { _ in }
        registry.registerPhaseLineageProvider("treatment") { _ in
            PhaseLineageSnapshot(inputFingerprint: "", artifactFingerprint: "")
        }
        func resolve() throws -> ResolvedPhaseContract {
            try PhaseContractResolver.resolve(
                manifest: manifest(root, [intake, treatment]),
                packVersion: "1.0.0",
                engineContract: EngineContract.current,
                projectSchema: "fixture/1.0.0",
                resourceRoot: root,
                hardSteps: hardSteps,
                registry: registry
            )
        }
        let contract = try resolve()
        #expect(contract.allowsPhaseBound(.writeTreatment, phase: "treatment"))
        #expect(!contract.allowsPhaseBound(.generateImage, phase: "treatment"))
        #expect(contract.allowsSupporting(.compilePrompt, phase: "treatment"))
        #expect(!contract.allowsSupporting(.compilePrompt, phase: "project_init"))

        let lineage = try #require(contract.phase("project_init")?.nativeLineageProvider)
        let dataRoot = root.appendingPathComponent("data", isDirectory: true)
        let script = dataRoot.appendingPathComponent("import/script.md")
        try write("name: fixture", to: dataRoot.appendingPathComponent(PipelineLayout.projectFile))
        try write("Script", to: script)
        let approved = try lineage(dataRoot)

        try IntakeLedger(declined: ["later.optional.step"]).save(dataRoot: dataRoot)
        #expect(try lineage(dataRoot) == approved)
        try write("Changed script", to: script)
        #expect(try lineage(dataRoot).artifactFingerprint != approved.artifactFingerprint)
        try write("Script", to: script)
        #expect(try lineage(dataRoot) == approved)
        try IntakeLedger(declined: ["project_init.story"]).save(dataRoot: dataRoot)
        #expect(try lineage(dataRoot).inputFingerprint != approved.inputFingerprint)

        registry.registerGateRequirement("undeclared") { _ in }
        #expect(throws: PhaseContractError.self) { try resolve() }
    }

    @Test("new packs without their declared contract fail before code loading")
    func missingNewPackManifestFailsClosed() throws {
        let bundle = try temporaryDirectory("phase-contract-bundle")
            .appendingPathExtension("ngvpack")
        try FileManager.default.createDirectory(
            at: bundle.appendingPathComponent("Contents/Resources/FixturePack"),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: bundle) }
        try write(
            #"{"schema":"hardsteps/1.0","phases":[]}"#,
            to: bundle.appendingPathComponent("Contents/Resources/FixturePack/hardsteps.json")
        )
        #expect(throws: PhaseContractError.self) {
            try PhaseContractBundleLoader.prepare(
                identity: PhaseContractBundleIdentity(
                    id: "fixture",
                    version: "1.0.0",
                    engineContract: EngineContract.current,
                    pipelineContractVersion: 1,
                    resourceRoot: "FixturePack"
                ),
                bundleURL: bundle
            )
        }
    }

    @Test("a Music Video contract with another project schema is refused")
    func musicvideoContractRequiresItsProjectSchema() throws {
        let resolved = try CurrentMusicvideoFixture.resolve(projectSchema: "musicvideo/2.0.0")
        #expect(throws: PhaseContractError.self) { try ProductionWorkflowV2.validate(resolved) }
    }

    @Test("shipped Music Video contract preserves the locked graph and startup")
    func shippedMusicvideoContractIsExact() throws {
        let resolved = try CurrentMusicvideoFixture.resolve()
        try ProductionWorkflowV2.validate(resolved)

        #expect(resolved.order == CurrentMusicvideoFixture.phases)
        #expect(!resolved.order.contains("finish"))
        #expect(resolved.hardSteps.steps(for: "project_init").map(\.kind) == [.song, .lyrics])
        #expect(resolved.hardSteps.steps(for: "analysis").isEmpty)
        for phase in CurrentMusicvideoFixture.phases {
            let declaration = try #require(resolved.phase(phase))
            #expect(
                declaration.phaseBoundCapabilities
                    == CurrentMusicvideoFixture.phaseBound(phase)
            )
            #expect(
                declaration.supportingCapabilities
                    == CurrentMusicvideoFixture.supporting(phase)
            )
        }
        #expect(
            Set(resolved.manifest.postPipelineCapabilities.compactMap {
                ToolName(rawValue: $0)
            })
                == PipelineAgentContract.postPipelineUtilityCapabilities
        )
    }
}
