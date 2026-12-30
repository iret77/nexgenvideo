import Foundation
import NexGenEngine

@MainActor
enum ProjectPackMigration {
    struct Request: Codable, Equatable, Sendable {
        let source: ProjectPackBinding
        let target: ProjectPackBinding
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
        guard let data = UserDefaults.standard.data(forKey: keyPrefix + workingCopyKey),
              let request = try? JSONDecoder().decode(Request.self, from: data) else { return false }
        return request.source.id == request.target.id
            && request.source != request.target
            && !usesProductionContract(request.target)
            && ProjectPluginSettings.bindingResolution(projectURL: projectURL) == .bound(request.source)
            && recovered == request.target
    }

    static func request(for projectURL: URL) -> Request? {
        guard let key = ProjectIdentity.existingKey(for: projectURL),
              let data = UserDefaults.standard.data(forKey: keyPrefix + key) else {
            return nil
        }
        return try? JSONDecoder().decode(Request.self, from: data)
    }

    static func restartResolution(
        required: ProjectPackBinding,
        projectURL: URL
    ) -> RestartResolution {
        if let request = request(for: projectURL),
           request.target == required,
           ProjectPluginSettings.bindingResolution(projectURL: projectURL) == .bound(request.source) {
            return .pending(request)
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
        target: ProjectPackBinding
    ) throws -> PreparedRequest {
        guard source.id == target.id,
              source != target,
              let key = ProjectIdentity.existingKey(for: projectURL) else {
            throw MigrationError.invalidSource
        }
        let data = try JSONEncoder().encode(Request(source: source, target: target))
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
        guard request(for: projectURL) != nil else { return }
        if let key = ProjectIdentity.existingKey(for: projectURL), relaunchKeys.contains(key) { return }
        cancel(projectURL: projectURL)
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
            && usesProductionContract(source) && usesProductionContract(target)
    }

    nonisolated static func usesProductionContract(_ binding: ProjectPackBinding) -> Bool {
        binding.id == "musicvideo" && binding.projectSchema == HostWorkflowKey.musicvideoV2Schema
    }

    /// The target must declare the project's schema. No project is converted into the Music Video production
    /// contract: versions on it keep their pin, and a production started without it can't continue on it.
    nonisolated static func declaresUpgrade(
        source: ProjectPackBinding,
        target: ProjectPackBinding,
        targetMigratesFrom: [String]
    ) -> Bool {
        source.id == target.id && !usesProductionContract(target)
            && (upgradeKind(source: source, target: target) == .bindingOnly
                || targetMigratesFrom.contains(source.projectSchema))
    }

    nonisolated static func compatibleUpgradeKind(
        source: ProjectPackBinding,
        target: ProjectPackBinding,
        targetMigratesFrom: [String],
        hasRuntimeMigration: Bool
    ) -> UpgradeKind? {
        guard declaresUpgrade(source: source, target: target, targetMigratesFrom: targetMigratesFrom),
              let sourceVersion = SemanticVersion(source.version),
              let targetVersion = SemanticVersion(target.version),
              targetVersion > sourceVersion else { return nil }
        let kind = upgradeKind(source: source, target: target)
        return kind == .bindingOnly || hasRuntimeMigration ? kind : nil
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
        guard let request = request(for: projectURL) else { return false }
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
            return true
        }
        guard let info = PluginLoader.installedInfo(
            id: request.target.id,
            version: request.target.version
        )?.info,
              info.projectSchema == request.target.projectSchema,
              declaresUpgrade(source: request.source, target: request.target, targetMigratesFrom: info.migratesFrom) else {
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
            key: workingCopyKey,
            target: request.target,
            migrate: migrate
        )
        return true
    }

    static func cancel(projectURL: URL) {
        if let request = request(for: projectURL) {
            PluginLoader.requestVersionForNextLaunch(
                id: request.source.id,
                version: request.source.version
            )
        }
        clear(projectURL: projectURL)
    }

    struct WorkInTrash: Equatable {
        let name: String
        /// Damaged format settings are kept as they are, so that copy only preserves the files.
        let opens: Bool

        var explanation: String {
            (opens
                ? "It no longer fits the project's format pack. “\(name)” opens as a project of its own once you put it back. "
                : "Its format settings are damaged, so “\(name)” can't be opened as a project. It keeps the files of the unsaved work. ")
                + "The saved project is unchanged."
        }
    }

    /// Cancels an upgrade that may already have changed the Recovery copy. Without a format conversion the copy returns to
    /// the previous version with all unsaved work. Otherwise that work goes to the Trash, which is returned.
    /// The request goes last: until then an interrupted cancel can be repeated.
    static func cancelUpgrade(
        projectURL: URL,
        trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> WorkInTrash? {
        var setAside: WorkInTrash?
        if let request = request(for: projectURL), let key = ProjectIdentity.existingKey(for: projectURL),
           ProjectWorkingCopy.holdsUnsavedWork(key: key) {
            try ProjectPluginSettings.validateProductionContractForOpen(projectURL: projectURL)
            let recovery = ProjectWorkingCopy.home(key)
            if ProjectPluginSettings.bindingResolution(projectURL: projectURL) == .bound(request.source),
               ProjectPluginSettings.bindingResolution(projectURL: recovery) == .bound(request.target),
               upgradeKind(source: request.source, target: request.target) == .bindingOnly {
                try ProjectWorkingCopy.transact(key: key) { staging in
                    try ProjectPluginSettings.setActivePlugin(request.source, projectURL: staging)
                }
            }
            // Anything the saved project can't continue on without the request would block every later open.
            if !continuesSavedProject(recovery, projectURL: projectURL, key: key) {
                let name = projectURL.deletingPathExtension().lastPathComponent + " (Unsaved Upgrade)"
                setAside = WorkInTrash(name: name, opens: try ProjectWorkingCopy.setAside(key: key, named: name, trash: trash))
            }
        }
        cancel(projectURL: projectURL)
        return setAside
    }

    private static func continuesSavedProject(_ recovery: URL, projectURL: URL, key: String) -> Bool {
        let binding = ProjectPluginSettings.bindingResolution(projectURL: recovery)
        let contract = ProjectPluginSettings.productionContractResolution(projectURL: recovery)
        return (binding != .unreadable && contract != .unreadable
            && binding == ProjectPluginSettings.bindingResolution(projectURL: projectURL)
            && contract == ProjectPluginSettings.productionContractResolution(projectURL: projectURL))
            || ProjectWorkingCopy.holdsUnsavedProductionStart(recovery, packageURL: projectURL, key: key)
    }

    enum PackRepair: Equatable {
        /// The project keeps its version.
        case reinstall(PluginCatalog.Entry)
        case upgrade(PluginCatalog.Entry)
        case unavailable
    }

    /// The pinned version first; a newer one only when it can take the project over.
    nonisolated static func repair(
        for pinned: ProjectPackBinding, catalog: [PluginCatalog.Entry], appVersion: String?
    ) -> PackRepair {
        let installable = catalog.filter {
            $0.id == pinned.id && PluginManager.installableEntry($0, appVersion: appVersion) != nil
        }
        if let same = installable.first(where: { $0.version == pinned.version && $0.projectSchema == pinned.projectSchema }) {
            return .reinstall(same)
        }
        guard let current = SemanticVersion(pinned.version) else { return .unavailable }
        let upgrades = installable.compactMap { entry -> (SemanticVersion, PluginCatalog.Entry)? in
            guard let version = SemanticVersion(entry.version), version > current,
                  let target = ProjectPackBinding(id: entry.id, version: entry.version, projectSchema: entry.projectSchema),
                  declaresUpgrade(source: pinned, target: target, targetMigratesFrom: entry.migratesFrom) else { return nil }
            return (version, entry)
        }
        guard let newest = upgrades.max(by: { $0.0 < $1.0 }) else { return .unavailable }
        return .upgrade(newest.1)
    }

    static func complete(projectURL: URL) {
        clear(projectURL: projectURL)
    }

    private static func clear(projectURL: URL) {
        guard let key = ProjectIdentity.existingKey(for: projectURL) else { return }
        relaunchKeys.remove(key)
        UserDefaults.standard.removeObject(forKey: keyPrefix + key)
    }

    static func migrateWorkingCopy(
        key: String,
        target: ProjectPackBinding,
        migrate: @escaping @Sendable (URL) throws -> Void
    ) throws {
        try ProjectWorkingCopy.transact(key: key) { staging in
            try migrate(staging)
            try ProjectPluginSettings.setActivePlugin(
                target,
                projectURL: staging
            )
            try VideoProject.validateEditableContents(at: staging)
        }
    }
}
