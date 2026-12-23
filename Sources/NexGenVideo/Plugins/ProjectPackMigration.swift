import Foundation
import NexGenEngine

@MainActor
enum ProjectPackMigration {
    struct Request: Codable, Equatable, Sendable {
        let source: ProjectPackBinding
        let target: ProjectPackBinding
        let productionReset: ProductionWorkflowRecoveryMigration.Intent?

        init(source: ProjectPackBinding, target: ProjectPackBinding,
             productionReset: ProductionWorkflowRecoveryMigration.Intent? = nil) {
            self.source = source
            self.target = target
            self.productionReset = productionReset
        }
    }

    struct PreparedRequest {
        fileprivate let key: String
        fileprivate let data: Data
        fileprivate let target: ProjectPackBinding
    }

    enum UpgradeKind: Equatable {
        case bindingOnly
        case schemaMigration
    }

    struct UpgradeOffer: Equatable {
        let source: ProjectPackBinding
        let target: ProjectPackBinding
        let kind: UpgradeKind
    }

    enum RestartResolution: Equatable {
        case pending(Request)
        case legacy(ProjectPackBinding)
        case versionConflict(ProjectPackBinding)
    }

    enum MigrationError: LocalizedError {
        case invalidSource
        case undeclaredMigration(from: String, to: String)
        case missingRuntimeMigration(from: String, to: String)
        case targetNotLive(id: String, version: String)

        var errorDescription: String? {
            switch self {
            case .invalidSource:
                return "The project changed after its format-pack upgrade was scheduled."
            case .undeclaredMigration(let from, let to):
                return "The format pack doesn't declare a migration from \(from) to \(to)."
            case .missingRuntimeMigration(let from, let to):
                return "The loaded format pack doesn't provide its declared migration from "
                    + "\(from) to \(to)."
            case .targetNotLive(let id, let version):
                return "The \(id) \(version) format pack isn't live for this upgrade."
            }
        }

        var recoverySuggestion: String? {
            "The saved project is untouched. Restart NexGenVideo to reopen it with "
                + "its previous format-pack version."
        }
    }

    nonisolated static let keyPrefix = "NGVPackMigration."
    nonisolated private static let legacyKeyPrefix = "NGVLegacyPackMigration."
    nonisolated private static let resetKeyPrefix = "NGVProductionReset."
    /// Set once a reset-less production upgrade committed into the Recovery copy; production data the copy holds
    /// afterwards was started under the target workflow.
    nonisolated static let rebindKeyPrefix = "NGVProductionRebind."

    /// Production data exists once Start Production scaffolded it; any pipeline folder or marker counts.
    nonisolated static func hasProductionData(_ root: URL) -> Bool {
        DataRootResolver.dataRoot(of: root) != nil
            || [DataRootResolver.pipelineDirname, DataRootResolver.legacyPipelineDirname, DataRootResolver.projectMarker].contains {
                FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
            }
    }

    /// Without production data there is nothing to archive or reset; the upgrade only rebinds the pack.
    nonisolated static func requiresProductionReset(target: ProjectPackBinding, roots: [URL]) -> Bool {
        ProductionWorkflowRecoveryMigration.isProductionTarget(target) && roots.contains { hasProductionData($0) }
    }

    /// A Recovery copy upgraded without a reset may hold production data only if this app's rebind transaction
    /// committed it first; otherwise the data predates the upgrade and still needs the reviewed reset.
    nonisolated private static func rebindKeepsRecovery(_ recoveryURL: URL, workingCopyKey: String) -> Bool {
        !hasProductionData(recoveryURL) || UserDefaults.standard.bool(forKey: rebindKeyPrefix + workingCopyKey)
    }

    nonisolated static func authorizesRecoveredUpgrade(
        projectURL: URL,
        recoveryURL: URL,
        workingCopyKey: String
    ) -> Bool {
        guard ProjectIdentity.existingKey(for: projectURL) == workingCopyKey,
              ProjectIdentity.existingKey(for: recoveryURL) == workingCopyKey,
              case .bound(let recovered) = ProjectPluginSettings.bindingResolution(
                projectURL: recoveryURL
              ) else { return false }
        let persisted = ProjectPluginSettings.bindingResolution(projectURL: projectURL)
        if let data = UserDefaults.standard.data(forKey: keyPrefix + workingCopyKey),
           let request = try? JSONDecoder().decode(Request.self, from: data),
           request.source.id == request.target.id,
           request.source != request.target,
           persisted == .bound(request.source),
           recovered == request.target {
            if let reset = request.productionReset {
                return (try? ProductionWorkflowRecoveryMigration.requireSavedSource(reset, projectURL: projectURL)) != nil
                    && (try? ProductionWorkflowRecoveryMigration.requireCommittedHistory(reset, staging: recoveryURL)) != nil
            }
            if ProductionWorkflowRecoveryMigration.isProductionTarget(request.target) {
                return !hasProductionData(projectURL) && rebindKeepsRecovery(recoveryURL, workingCopyKey: workingCopyKey)
            }
            return true
        }
        if let data = UserDefaults.standard.data(forKey: legacyKeyPrefix + workingCopyKey),
           let target = try? JSONDecoder().decode(ProjectPackBinding.self, from: data),
           persisted == .legacy(target.id),
           recovered == target {
            if ProductionWorkflowRecoveryMigration.isProductionTarget(target) {
                guard let data = UserDefaults.standard.data(forKey: resetKeyPrefix + workingCopyKey),
                      let reset = try? JSONDecoder().decode(ProductionWorkflowRecoveryMigration.Intent.self, from: data) else {
                    return !hasProductionData(projectURL) && rebindKeepsRecovery(recoveryURL, workingCopyKey: workingCopyKey)
                }
                return (try? ProductionWorkflowRecoveryMigration.requireSavedSource(reset, projectURL: projectURL)) != nil
                    && (try? ProductionWorkflowRecoveryMigration.requireCommittedHistory(reset, staging: recoveryURL)) != nil
            }
            return true
        }
        return false
    }

    static func request(for projectURL: URL) -> Request? {
        guard let key = ProjectIdentity.existingKey(for: projectURL),
              let data = UserDefaults.standard.data(forKey: keyPrefix + key) else {
            return nil
        }
        return try? JSONDecoder().decode(Request.self, from: data)
    }

    static func legacyTarget(for projectURL: URL) -> ProjectPackBinding? {
        guard let key = ProjectIdentity.existingKey(for: projectURL),
              let data = UserDefaults.standard.data(
                  forKey: legacyKeyPrefix + key
              ) else { return nil }
        return try? JSONDecoder().decode(ProjectPackBinding.self, from: data)
    }

    static func hasPending(projectURL: URL) -> Bool {
        request(for: projectURL) != nil
            || legacyTarget(for: projectURL) != nil
    }

    static func restartResolution(
        required: ProjectPackBinding,
        projectURL: URL
    ) -> RestartResolution {
        let persisted = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        )
        if let request = request(for: projectURL),
           request.target == required,
           persisted == .bound(request.source) {
            return .pending(request)
        }
        if let target = legacyTarget(for: projectURL),
           target == required,
           persisted == .legacy(target.id) {
            return .legacy(target)
        }
        return .versionConflict(required)
    }

    static func schedule(
        projectURL: URL,
        source: ProjectPackBinding,
        target: ProjectPackBinding
    ) throws {
        commit(try prepareSchedule(
            projectURL: projectURL,
            source: source,
            target: target
        ))
    }

    static func prepareSchedule(
        projectURL: URL,
        source: ProjectPackBinding,
        target: ProjectPackBinding,
        productionReset: ProductionWorkflowRecoveryMigration.Intent? = nil,
        sourceRoot: URL? = nil
    ) throws -> PreparedRequest {
        guard source.id == target.id,
              source != target,
              let key = ProjectIdentity.existingKey(for: projectURL) else {
            throw MigrationError.invalidSource
        }
        if requiresProductionReset(target: target, roots: [sourceRoot ?? projectURL, projectURL]) {
            guard let productionReset, productionReset.source == .pack(source), productionReset.target == .pack(target) else {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            try ProductionWorkflowRecoveryMigration.requireSavedSource(productionReset, projectURL: projectURL)
            try ProductionWorkflowRecoveryMigration.requireSourceCurrent(productionReset, root: sourceRoot ?? projectURL)
        } else if productionReset != nil { throw MigrationError.invalidSource }
        let data = try JSONEncoder().encode(
            Request(source: source, target: target, productionReset: productionReset)
        )
        return PreparedRequest(key: key, data: data, target: target)
    }

    static func commit(_ request: PreparedRequest) {
        UserDefaults.standard.set(
            request.data,
            forKey: keyPrefix + request.key
        )
        PluginLoader.requestVersionForNextLaunch(
            id: request.target.id,
            version: request.target.version
        )
    }

    private static var relaunchKeys: Set<String> = []

    // The next launch owns a request committed for a restart; this process's close must not withdraw it.
    static func commitForRelaunch(_ request: PreparedRequest) {
        commit(request)
        relaunchKeys.insert(request.key)
    }

    static func withdrawOnClose(projectURL: URL) {
        guard hasPending(projectURL: projectURL) else { return }
        if let key = ProjectIdentity.existingKey(for: projectURL), relaunchKeys.contains(key) { return }
        cancel(projectURL: projectURL)
    }

    static func scheduleLegacy(
        projectURL: URL,
        target: ProjectPackBinding,
        productionReset: ProductionWorkflowRecoveryMigration.Intent? = nil,
        sourceRoot: URL? = nil
    ) throws {
        let key = try ProjectIdentity.key(for: projectURL)
        if requiresProductionReset(target: target, roots: [sourceRoot ?? projectURL, projectURL]) {
            guard let productionReset, productionReset.source == .legacyPack(target.id), productionReset.target == .pack(target) else {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            try ProductionWorkflowRecoveryMigration.requireSavedSource(productionReset, projectURL: projectURL)
            try ProductionWorkflowRecoveryMigration.requireSourceCurrent(productionReset, root: sourceRoot ?? projectURL)
            UserDefaults.standard.set(try JSONEncoder().encode(productionReset), forKey: resetKeyPrefix + key)
        } else {
            UserDefaults.standard.removeObject(forKey: resetKeyPrefix + key)
        }
        UserDefaults.standard.set(
            try JSONEncoder().encode(target),
            forKey: legacyKeyPrefix + key
        )
    }

    static func effectiveBinding(
        persisted: ProjectPackBinding,
        projectURL: URL
    ) -> ProjectPackBinding {
        guard let request = request(for: projectURL),
              request.source == persisted else { return persisted }
        return request.target
    }

    nonisolated static func upgradeKind(
        source: ProjectPackBinding,
        target: ProjectPackBinding
    ) -> UpgradeKind {
        source.projectSchema == target.projectSchema
            ? .bindingOnly
            : .schemaMigration
    }

    /// Music Video versions on the same V2 workflow contract need no upgrade: the project keeps its pin.
    nonisolated static func sharesProductionContract(
        source: ProjectPackBinding,
        target: ProjectPackBinding
    ) -> Bool {
        source.id == target.id && source.projectSchema == target.projectSchema
            && ProductionWorkflowRecoveryMigration.isProductionTarget(source)
            && ProductionWorkflowRecoveryMigration.isProductionTarget(target)
    }

    nonisolated static func compatibleUpgradeKind(
        source: ProjectPackBinding,
        target: ProjectPackBinding,
        targetMigratesFrom: [String],
        hasRuntimeMigration: Bool
    ) -> UpgradeKind? {
        guard source.id == target.id,
              !sharesProductionContract(source: source, target: target),
              let sourceVersion = SemanticVersion(source.version),
              let targetVersion = SemanticVersion(target.version),
              targetVersion > sourceVersion else { return nil }
        let kind = upgradeKind(source: source, target: target)
        if kind == .bindingOnly { return kind }
        guard targetMigratesFrom.contains(source.projectSchema),
              hasRuntimeMigration else { return nil }
        return kind
    }

    static func liveUpgradeOffer(
        source: ProjectPackBinding
    ) -> UpgradeOffer? {
        guard let target = PluginLoader.liveBinding(id: source.id),
              let installed = PluginLoader.usableInstalledInfo(for: target) else {
            return nil
        }
        let hasRuntimeMigration: Bool
        if source.projectSchema == target.projectSchema {
            hasRuntimeMigration = false
        } else {
            hasRuntimeMigration = PackCatalog.registry(activePack: target.id)
                .projectSchemaMigrations.contains {
                    $0.from == source.projectSchema
                        && $0.to == target.projectSchema
                }
        }
        guard let kind = compatibleUpgradeKind(
            source: source,
            target: target,
            targetMigratesFrom: installed.info.migratesFrom,
            hasRuntimeMigration: hasRuntimeMigration
        ) else { return nil }
        return UpgradeOffer(source: source, target: target, kind: kind)
    }

    static func applyPending(
        projectURL: URL,
        workingCopyKey: String
    ) throws -> Bool {
        if let target = legacyTarget(for: projectURL) {
            return try applyLegacy(
                projectURL: projectURL,
                workingCopyKey: workingCopyKey,
                target: target
            )
        }
        guard let request = request(for: projectURL) else { return false }
        if let reset = request.productionReset {
            guard ProductionWorkflowRecoveryMigration.isProductionTarget(request.target),
                  reset.source == .pack(request.source), reset.target == .pack(request.target) else {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            try ProductionWorkflowRecoveryMigration.requireSavedSource(reset, projectURL: projectURL)
        } else if requiresProductionReset(target: request.target, roots: [projectURL]) {
            throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
        }
        guard PluginLoader.liveBinding(id: request.target.id)
                == request.target else {
            throw MigrationError.targetNotLive(
                id: request.target.id,
                version: request.target.version
            )
        }
        guard case .bound(let persisted) = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        ), persisted == request.source else {
            throw MigrationError.invalidSource
        }
        if ProjectPluginSettings.bindingResolution(
            projectURL: ProjectWorkingCopy.home(workingCopyKey)
        ) == .bound(request.target) {
            if let reset = request.productionReset {
                try ProductionWorkflowRecoveryMigration.requireCommittedHistory(reset, staging: ProjectWorkingCopy.home(workingCopyKey))
            } else if ProductionWorkflowRecoveryMigration.isProductionTarget(request.target),
                      !rebindKeepsRecovery(ProjectWorkingCopy.home(workingCopyKey), workingCopyKey: workingCopyKey) {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            return true
        }
        guard let info = PluginLoader.installedInfo(
            id: request.target.id,
            version: request.target.version
        )?.info,
              info.projectSchema == request.target.projectSchema else {
            throw MigrationError.undeclaredMigration(
                from: request.source.projectSchema,
                to: request.target.projectSchema
            )
        }
        let migrate: @Sendable (URL) throws -> Void
        if upgradeKind(
            source: request.source,
            target: request.target
        ) == .bindingOnly {
            migrate = { _ in }
        } else {
            guard info.migratesFrom.contains(request.source.projectSchema) else {
                throw MigrationError.undeclaredMigration(
                    from: request.source.projectSchema,
                    to: request.target.projectSchema
                )
            }
            let registry = PackCatalog.registry(activePack: request.target.id)
            guard let migration = registry.projectSchemaMigrations.first(where: {
                $0.from == request.source.projectSchema
                    && $0.to == request.target.projectSchema
            }) else {
                throw MigrationError.missingRuntimeMigration(
                    from: request.source.projectSchema,
                    to: request.target.projectSchema
                )
            }
            migrate = migration.migrate
        }

        try migrateWorkingCopy(
            projectURL: projectURL,
            key: workingCopyKey,
            target: request.target,
            productionReset: request.productionReset,
            migrate: migrate
        )
        return true
    }

    static func bindLegacyProject(
        projectURL: URL,
        workingCopyKey: String
    ) throws -> Bool {
        guard case .legacy(let id) = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        ), let binding = PluginLoader.liveBinding(id: id),
              binding.projectSchema == "\(id)/legacy" else {
            return false
        }
        if ProjectPluginSettings.bindingResolution(
            projectURL: ProjectWorkingCopy.home(workingCopyKey)
        ) == .bound(binding) {
            return false
        }
        try ProjectWorkingCopy.transact(
            key: workingCopyKey,
            markDirty: false
        ) { staging in
            try ProjectPluginSettings.setActivePlugin(
                binding,
                projectURL: staging
            )
        }
        return true
    }

    static func cancel(projectURL: URL) {
        ProductionPackRecoveryAcceptance.recordMigrationCancel(projectURL: projectURL)
        if let request = request(for: projectURL) {
            PluginLoader.requestVersionForNextLaunch(
                id: request.source.id,
                version: request.source.version
            )
        }
        clear(projectURL: projectURL)
    }

    static func complete(projectURL: URL) {
        clear(projectURL: projectURL)
    }

    private static func clear(projectURL: URL) {
        guard let key = ProjectIdentity.existingKey(for: projectURL) else { return }
        relaunchKeys.remove(key)
        UserDefaults.standard.removeObject(forKey: keyPrefix + key)
        UserDefaults.standard.removeObject(forKey: legacyKeyPrefix + key)
        UserDefaults.standard.removeObject(forKey: resetKeyPrefix + key)
        UserDefaults.standard.removeObject(forKey: rebindKeyPrefix + key)
    }

    private static func applyLegacy(
        projectURL: URL,
        workingCopyKey: String,
        target: ProjectPackBinding
    ) throws -> Bool {
        let reset = ProductionWorkflowRecoveryMigration.isProductionTarget(target)
            ? UserDefaults.standard.data(forKey: resetKeyPrefix + workingCopyKey).flatMap {
                try? JSONDecoder().decode(ProductionWorkflowRecoveryMigration.Intent.self, from: $0)
            } : nil
        if let reset {
            guard reset.source == .legacyPack(target.id), reset.target == .pack(target) else {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            try ProductionWorkflowRecoveryMigration.requireSavedSource(reset, projectURL: projectURL)
        } else if requiresProductionReset(target: target, roots: [projectURL]) {
            throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
        }
        guard case .legacy(let id) = ProjectPluginSettings.bindingResolution(
            projectURL: projectURL
        ), id == target.id else {
            throw MigrationError.invalidSource
        }
        guard PluginLoader.liveBinding(id: target.id) == target else {
            throw MigrationError.targetNotLive(
                id: target.id,
                version: target.version
            )
        }
        if ProjectPluginSettings.bindingResolution(
            projectURL: ProjectWorkingCopy.home(workingCopyKey)
        ) == .bound(target) {
            if let reset { try ProductionWorkflowRecoveryMigration.requireCommittedHistory(reset, staging: ProjectWorkingCopy.home(workingCopyKey)) }
            else if ProductionWorkflowRecoveryMigration.isProductionTarget(target),
                    !rebindKeepsRecovery(ProjectWorkingCopy.home(workingCopyKey), workingCopyKey: workingCopyKey) {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            return true
        }
        let sourceSchema = "\(id)/legacy"
        guard let info = PluginLoader.installedInfo(
            id: target.id,
            version: target.version
        )?.info,
              info.projectSchema == target.projectSchema,
              info.migratesFrom.contains(sourceSchema) else {
            throw MigrationError.undeclaredMigration(
                from: sourceSchema,
                to: target.projectSchema
            )
        }
        let registry = PackCatalog.registry(activePack: target.id)
        guard let migration = registry.projectSchemaMigrations.first(where: {
            $0.from == sourceSchema && $0.to == target.projectSchema
        }) else {
            throw MigrationError.missingRuntimeMigration(
                from: sourceSchema,
                to: target.projectSchema
            )
        }
        try migrateWorkingCopy(
            projectURL: projectURL,
            key: workingCopyKey,
            target: target,
            productionReset: reset,
            migrate: migration.migrate
        )
        return true
    }

    static func migrateWorkingCopy(
        projectURL: URL,
        key: String,
        target: ProjectPackBinding,
        productionReset: ProductionWorkflowRecoveryMigration.Intent? = nil,
        migrate: @escaping @Sendable (URL) throws -> Void
    ) throws {
        try ProjectWorkingCopy.transact(key: key) { staging in
            if let productionReset { try ProductionWorkflowRecoveryMigration.archiveAndReset(productionReset, staging: staging) }
            else if requiresProductionReset(target: target, roots: [staging]) {
                throw ProductionWorkflowRecoveryMigration.MigrationError.confirmationRequired
            }
            try migrate(staging)
            try ProjectPluginSettings.setActivePlugin(
                target,
                projectURL: staging
            )
            if let productionReset { try ProductionWorkflowRecoveryMigration.finish(productionReset, staging: staging) }
            try VideoProject.validateEditableContents(at: staging)
            if let productionReset {
                try ProductionWorkflowRecoveryMigration.requireSavedSource(productionReset, projectURL: projectURL)
                try ProductionWorkflowRecoveryMigration.requireSourceCurrent(productionReset, root: ProjectWorkingCopy.home(key))
            }
        }
        if productionReset == nil, ProductionWorkflowRecoveryMigration.isProductionTarget(target) {
            UserDefaults.standard.set(true, forKey: rebindKeyPrefix + key)
        }
    }

    static func migrateCoreWorkingCopy(projectURL: URL, workingCopyKey: String,
                                      intent: ProductionWorkflowRecoveryMigration.Intent) throws {
        guard intent.source == .core && intent.target == .core else { throw MigrationError.invalidSource }
        try ProductionWorkflowRecoveryMigration.requireSavedSource(intent, projectURL: projectURL)
        try ProjectWorkingCopy.transact(key: workingCopyKey) { staging in
            try ProductionWorkflowRecoveryMigration.archiveAndReset(intent, staging: staging)
            try ProjectPluginSettings.setProductionContract(.current, projectURL: staging)
            try ProductionWorkflowRecoveryMigration.finish(intent, staging: staging)
            try VideoProject.validateEditableContents(at: staging)
            try ProductionWorkflowRecoveryMigration.requireSavedSource(intent, projectURL: projectURL)
            try ProductionWorkflowRecoveryMigration.requireSourceCurrent(intent, root: ProjectWorkingCopy.home(workingCopyKey))
        }
    }
}
