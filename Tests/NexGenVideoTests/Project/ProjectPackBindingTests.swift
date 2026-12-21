import Foundation
import MusicvideoPlugin
import NexGenEngine
import Testing

@testable import NexGenVideo

@MainActor
@Suite("Project pack binding")
struct ProjectPackBindingTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(
            "pack-binding-\(UUID().uuidString)",
            isDirectory: true
        )
        try FileManager.default.createDirectory(
            at: url,
            withIntermediateDirectories: true
        )
        return url
    }

    @Test func exactBindingRoundTrips() throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let binding = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.6",
            projectSchema: "musicvideo/1.0.0"
        ))

        try ProjectPluginSettings.setActivePlugin(
            binding,
            projectURL: project
        )

        #expect(
            ProjectPluginSettings.bindingResolution(projectURL: project)
                == .bound(binding)
        )
    }

    @Test func mutationGuardRejectsSameIDSiblingBindings() throws {
        try CurrentMusicvideoFixture.load()
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let trusted = try CurrentMusicvideoFixture.binding
        try ProjectPluginSettings.setActivePlugin(trusted, projectURL: project)

        #expect(try ProjectPackGate.requireMutation(
            projectURL: project,
            declaredPack: trusted.id,
            declaredBinding: trusted
        ) == trusted.id)

        let siblingVersion = try #require(ProjectPackBinding(
            id: trusted.id,
            version: "0.4.5",
            projectSchema: trusted.projectSchema
        ))
        try ProjectPluginSettings.setActivePlugin(
            siblingVersion,
            projectURL: project
        )
        #expect(throws: GateBlocked.self) {
            _ = try ProjectPackGate.requireMutation(
                projectURL: project,
                declaredPack: trusted.id,
                declaredBinding: trusted
            )
        }

        let siblingSchema = try #require(ProjectPackBinding(
            id: trusted.id,
            version: trusted.version,
            projectSchema: "musicvideo/2.0.1"
        ))
        try ProjectPluginSettings.setActivePlugin(
            siblingSchema,
            projectURL: project
        )
        #expect(throws: GateBlocked.self) {
            _ = try ProjectPackGate.requireMutation(
                projectURL: project,
                declaredPack: trusted.id,
                declaredBinding: trusted
            )
        }
    }

    @Test func idOnlyProjectsRemainExplicitlyLegacy() throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        try Data(#"{"activePlugin":"musicvideo"}"#.utf8).write(
            to: project.appendingPathComponent("ngv.json")
        )

        #expect(
            ProjectPluginSettings.bindingResolution(projectURL: project)
                == .legacy("musicvideo")
        )
    }

    @Test func partialBindingFailsClosed() throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        try Data(
            #"{"activePlugin":"musicvideo","activePluginVersion":"0.0.6"}"#.utf8
        ).write(to: project.appendingPathComponent("ngv.json"))

        #expect(
            ProjectPluginSettings.bindingResolution(projectURL: project)
                == .unreadable
        )
    }

    @Test func explicitUpgradeIntentTemporarilySelectsOnlyItsTarget() throws {
        let project = try directory()
        defer {
            ProjectPackMigration.cancel(projectURL: project)
            try? FileManager.default.removeItem(at: project)
        }
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.5",
            projectSchema: "musicvideo/legacy"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.6",
            projectSchema: "musicvideo/1.0.0"
        ))
        try ProjectPluginSettings.setActivePlugin(
            source,
            projectURL: project
        )
        _ = try ProjectIdentity.regenerate(at: project)
        let savedSettings = try Data(
            contentsOf: project.appendingPathComponent(
                ProjectPluginSettings.filename
            )
        )

        let prepared = try ProjectPackMigration.prepareSchedule(
            projectURL: project,
            source: source,
            target: target
        )

        #expect(ProjectPackMigration.request(for: project) == nil)
        #expect(
            ProjectPackMigration.effectiveBinding(
                persisted: source,
                projectURL: project
            ) == source
        )
        ProjectPackMigration.commit(prepared)
        #expect(ProjectPackMigration.request(for: project)?.source == source)
        #expect(
            ProjectPackMigration.restartResolution(
                required: target,
                projectURL: project
            ) == .pending(
                ProjectPackMigration.Request(
                    source: source,
                    target: target
                )
            )
        )
        let restartCopy = AppState.pendingUpgradeRestartCopy(
            ProjectPackMigration.Request(
                source: source,
                target: target
            ),
            projectURL: project
        )
        #expect(restartCopy.informative.contains("0.0.5 to 0.0.6"))
        #expect(restartCopy.informative.contains("return to 0.0.5"))
        #expect(restartCopy.informative.contains("saved project remains unchanged"))
        #expect(
            ProjectPackMigration.effectiveBinding(
                persisted: source,
                projectURL: project
            ) == target
        )
        #expect(try Data(
            contentsOf: project.appendingPathComponent(
                ProjectPluginSettings.filename
            )
        ) == savedSettings)
        ProjectPackMigration.cancel(projectURL: project)
        #expect(
            ProjectPackMigration.effectiveBinding(
                persisted: source,
                projectURL: project
            ) == source
        )
        #expect(try Data(
            contentsOf: project.appendingPathComponent(
                ProjectPluginSettings.filename
            )
        ) == savedSettings)
    }

    @Test func closingKeepsOnlyARequestHandedToTheRestart() throws {
        let source = try #require(ProjectPackBinding(id: "musicvideo", version: "0.0.5", projectSchema: "musicvideo/legacy"))
        let target = try #require(ProjectPackBinding(id: "musicvideo", version: "0.0.6", projectSchema: "musicvideo/1.0.0"))
        let abandoned = try directory(), restarted = try directory()
        defer {
            ProjectPackMigration.cancel(projectURL: abandoned)
            ProjectPackMigration.cancel(projectURL: restarted)
            try? FileManager.default.removeItem(at: abandoned)
            try? FileManager.default.removeItem(at: restarted)
        }
        for project in [abandoned, restarted] {
            try ProjectPluginSettings.setActivePlugin(source, projectURL: project)
            _ = try ProjectIdentity.regenerate(at: project)
        }

        ProjectPackMigration.commit(try ProjectPackMigration.prepareSchedule(projectURL: abandoned, source: source, target: target))
        ProjectPackMigration.withdrawOnClose(projectURL: abandoned)
        #expect(ProjectPackMigration.request(for: abandoned) == nil)
        #expect(PluginLoader.requestedVersionForNextLaunch(id: source.id) == source.version)

        ProjectPackMigration.commitForRelaunch(try ProjectPackMigration.prepareSchedule(projectURL: restarted, source: source, target: target))
        ProjectPackMigration.withdrawOnClose(projectURL: restarted)
        #expect(ProjectPackMigration.request(for: restarted)?.target == target)
        #expect(PluginLoader.requestedVersionForNextLaunch(id: source.id) == target.version)
    }

    @Test func sameSchemaUpgradeChangesOnlyThePinnedVersion() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.6",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.7",
            projectSchema: "musicvideo/1.0.0"
        ))

        #expect(
            ProjectPackMigration.upgradeKind(
                source: source,
                target: target
            ) == .bindingOnly
        )
    }

    @Test func staleUpgradeRequestCannotRedirectRestartToItsTarget() throws {
        let project = try directory()
        defer {
            ProjectPackMigration.cancel(projectURL: project)
            try? FileManager.default.removeItem(at: project)
        }
        let persisted = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let staleSource = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.1.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let staleTarget = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.3.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        try ProjectPluginSettings.setActivePlugin(
            persisted,
            projectURL: project
        )
        _ = try ProjectIdentity.regenerate(at: project)
        let savedSettings = try Data(
            contentsOf: project.appendingPathComponent(
                ProjectPluginSettings.filename
            )
        )
        ProjectPackMigration.commit(
            try ProjectPackMigration.prepareSchedule(
                projectURL: project,
                source: staleSource,
                target: staleTarget
            )
        )

        #expect(
            ProjectPackMigration.effectiveBinding(
                persisted: persisted,
                projectURL: project
            ) == persisted
        )
        #expect(
            ProjectPackMigration.restartResolution(
                required: persisted,
                projectURL: project
            ) == .versionConflict(persisted)
        )
        #expect(try Data(
            contentsOf: project.appendingPathComponent(
                ProjectPluginSettings.filename
            )
        ) == savedSettings)
    }

    @Test func legacyRestartRequiresThePersistedIDAndRequiredTarget() throws {
        let project = try directory()
        defer {
            ProjectPackMigration.cancel(projectURL: project)
            try? FileManager.default.removeItem(at: project)
        }
        try ProjectPluginSettings.setActivePlugin(
            "musicvideo",
            projectURL: project
        )
        _ = try ProjectIdentity.regenerate(at: project)
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.3.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let other = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        try ProjectPackMigration.scheduleLegacy(
            projectURL: project,
            target: target
        )

        #expect(
            ProjectPackMigration.restartResolution(
                required: target,
                projectURL: project
            ) == .legacy(target)
        )
        #expect(
            ProjectPackMigration.restartResolution(
                required: other,
                projectURL: project
            ) == .versionConflict(other)
        )
    }

    @Test func changedSchemaRequiresPackOwnedMigration() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.0.6",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "0.1.0",
            projectSchema: "musicvideo/2.0.0"
        ))

        #expect(
            ProjectPackMigration.upgradeKind(
                source: source,
                target: target
            ) == .schemaMigration
        )
    }

    @Test func oldPinSelectsOnlyACatalogUpgradeThatCanMigrateItsSchema() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo", version: "0.5.8", projectSchema: "musicvideo/2.0.0"
        ))
        func entry(version: String, from schemas: [String], minimum: String = "1.6.0") -> PluginCatalog.Entry {
            PluginCatalog.Entry(id: "musicvideo", displayName: "Music Video", tagline: "",
                version: version, projectSchema: "musicvideo/3.0.0", migratesFrom: schemas, minAppVersion: minimum,
                url: URL(string: "https://example.com/musicvideo-\(version).ngvpack.zip")!, sha256: "abc")
        }
        let unusable = [
            entry(version: "0.5.9", from: [source.projectSchema], minimum: "1.5.8"),
            entry(version: "0.6.1", from: ["musicvideo/legacy"]),
            entry(version: "0.7.0", from: [source.projectSchema], minimum: "1.7.0")
        ]
        #expect(PluginManager.upgradeEntry(for: source, catalog: unusable, appVersion: "1.6.0") == nil)
        let current = entry(version: "0.6.0", from: ["musicvideo/legacy", "musicvideo/2.0.0"])
        #expect(PluginManager.upgradeEntry(for: source, catalog: [current] + unusable, appVersion: "1.6.0") == current)
    }

    @Test func unsupportedPinStaysIntactAndHasACurrentSchemaMigration() throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let source = try #require(ProjectPackBinding(
            id: "musicvideo", version: "0.5.8", projectSchema: "musicvideo/2.0.0"
        ))
        try ProjectPluginSettings.setActivePlugin(source, projectURL: project)
        guard case .incompatible(let id, let reason) = ProjectPackGate.evaluate(projectURL: project) else {
            Issue.record("A blocked pin must never open or prompt for installation of the pinned version")
            return
        }
        #expect(id == source.id)
        #expect(reason.contains("Music Video 0.6.0 or later"))
        #expect(ProjectPluginSettings.bindingResolution(projectURL: project) == .bound(source))
        let target = try CurrentMusicvideoFixture.binding
        let registry = EngineRegistry()
        MusicvideoPack().register(registry)
        let migration = registry.projectSchemaMigrations.contains {
            $0.from == source.projectSchema && $0.to == target.projectSchema
        }
        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source, target: target, targetMigratesFrom: [source.projectSchema],
            hasRuntimeMigration: migration
        ) == .schemaMigration)
    }

    @Test func newerSameSchemaIsACompatibleVersionOnlyUpgrade() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.3.0",
            projectSchema: "musicvideo/1.0.0"
        ))

        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [],
            hasRuntimeMigration: false
        ) == .bindingOnly)
    }

    @Test func schemaUpgradeRequiresDeclarationAndLiveMigration() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.3.0",
            projectSchema: "musicvideo/2.0.0"
        ))

        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [source.projectSchema],
            hasRuntimeMigration: false
        ) == nil)
        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [],
            hasRuntimeMigration: true
        ) == nil)
        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [source.projectSchema],
            hasRuntimeMigration: true
        ) == .schemaMigration)
    }

    @Test func downgradeIsNeverPresentedAsAnUpgrade() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.3.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))

        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [],
            hasRuntimeMigration: false
        ) == nil)
    }

    @Test func aDifferentPackIsNeverPresentedAsAnUpgrade() throws {
        let source = try #require(ProjectPackBinding(
            id: "musicvideo",
            version: "1.2.0",
            projectSchema: "musicvideo/1.0.0"
        ))
        let target = try #require(ProjectPackBinding(
            id: "documentary",
            version: "1.3.0",
            projectSchema: "documentary/1.0.0"
        ))

        #expect(ProjectPackMigration.compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: [],
            hasRuntimeMigration: false
        ) == nil)
    }
}
