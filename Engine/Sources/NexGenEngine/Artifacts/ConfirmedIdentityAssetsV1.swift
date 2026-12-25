import Foundation

public enum ConfirmedIdentityAssetRoleV1: String, Codable, Sendable,
    Equatable, CaseIterable {
    case character
    case location
}

public struct ConfirmedIdentityAssetV1: Codable, Sendable, Equatable {
    public let id: String
    public let role: ConfirmedIdentityAssetRoleV1
    public let identityName: String
    public let identitySlug: String
    public let path: String
    public let sha256: String
    public let originalPath: String
    public let originalSHA256: String
    public let confirmedAt: String

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case identityName = "identity_name"
        case identitySlug = "identity_slug"
        case path
        case sha256
        case originalPath = "original_path"
        case originalSHA256 = "original_sha256"
        case confirmedAt = "confirmed_at"
    }

    public init(
        id: String,
        role: ConfirmedIdentityAssetRoleV1,
        identityName: String,
        identitySlug: String,
        path: String,
        sha256: String,
        originalPath: String,
        originalSHA256: String,
        confirmedAt: String
    ) {
        self.id = id
        self.role = role
        self.identityName = identityName
        self.identitySlug = identitySlug
        self.path = path
        self.sha256 = sha256
        self.originalPath = originalPath
        self.originalSHA256 = originalSHA256
        self.confirmedAt = confirmedAt
    }
}

public struct ConfirmedIdentityAssetManifestV1: Codable, Sendable,
    Equatable {
    public static let schemaVersion = "confirmed-identity-assets/v1"

    public let schema: String
    public let project: String
    public var entries: [String: ConfirmedIdentityAssetV1]

    public init(
        schema: String = schemaVersion,
        project: String,
        entries: [String: ConfirmedIdentityAssetV1] = [:]
    ) {
        self.schema = schema
        self.project = project
        self.entries = entries
    }
}

public struct ConfirmedIdentityAdoptionV1: Codable, Sendable, Equatable {
    public let id: String
    public let sourceConfirmationID: String
    public let role: ConfirmedIdentityAssetRoleV1
    public let identityName: String
    public let identitySlug: String
    public let sourcePath: String
    public let sourceSHA256: String
    public let targetPath: String
    public let targetSHA256: String
    public let originalPath: String
    public let originalSHA256: String
    public let confirmedAt: String
    public let recordedAt: String

    private enum CodingKeys: String, CodingKey {
        case id
        case sourceConfirmationID = "source_confirmation_id"
        case role
        case identityName = "identity_name"
        case identitySlug = "identity_slug"
        case sourcePath = "source_path"
        case sourceSHA256 = "source_sha256"
        case targetPath = "target_path"
        case targetSHA256 = "target_sha256"
        case originalPath = "original_path"
        case originalSHA256 = "original_sha256"
        case confirmedAt = "confirmed_at"
        case recordedAt = "recorded_at"
    }

    public init(
        id: String,
        sourceConfirmationID: String,
        role: ConfirmedIdentityAssetRoleV1,
        identityName: String,
        identitySlug: String,
        sourcePath: String,
        sourceSHA256: String,
        targetPath: String,
        targetSHA256: String,
        originalPath: String,
        originalSHA256: String,
        confirmedAt: String,
        recordedAt: String
    ) {
        self.id = id
        self.sourceConfirmationID = sourceConfirmationID
        self.role = role
        self.identityName = identityName
        self.identitySlug = identitySlug
        self.sourcePath = sourcePath
        self.sourceSHA256 = sourceSHA256
        self.targetPath = targetPath
        self.targetSHA256 = targetSHA256
        self.originalPath = originalPath
        self.originalSHA256 = originalSHA256
        self.confirmedAt = confirmedAt
        self.recordedAt = recordedAt
    }
}

public struct ConfirmedIdentityAdoptionManifestV1: Codable, Sendable,
    Equatable {
    public static let schemaVersion = "confirmed-identity-adoptions/v1"

    public let schema: String
    public let project: String
    public var entries: [String: ConfirmedIdentityAdoptionV1]

    public init(
        schema: String = schemaVersion,
        project: String,
        entries: [String: ConfirmedIdentityAdoptionV1] = [:]
    ) {
        self.schema = schema
        self.project = project
        self.entries = entries
    }
}

public struct BibleViewProvenanceRequirementV1: Sendable, Equatable {
    public let path: String
    public let confirmedRole: ConfirmedIdentityAssetRoleV1?
    public let identityID: String?
    public let identityName: String?

    public init(
        path: String,
        confirmedRole: ConfirmedIdentityAssetRoleV1?,
        identityID: String?,
        identityName: String?
    ) {
        self.path = path
        self.confirmedRole = confirmedRole
        self.identityID = identityID
        self.identityName = identityName
    }
}

public enum BibleViewProvenanceRequirementsV1 {
    public static func make(
        bible: Bible
    ) -> [BibleViewProvenanceRequirementV1] {
        var requirements = bible.characters.flatMap { entity in
            entity.sheets.values.map {
                BibleViewProvenanceRequirementV1(
                    path: $0,
                    confirmedRole: .character,
                    identityID: entity.id,
                    identityName: entity.name
                )
            }
        }
        requirements += bible.ensembles.flatMap { entity in
            entity.sheets.values.map {
                BibleViewProvenanceRequirementV1(
                    path: $0,
                    confirmedRole: nil,
                    identityID: entity.id,
                    identityName: entity.name
                )
            }
        }
        requirements += bible.props.flatMap { entity in
            entity.sheets.values.map {
                BibleViewProvenanceRequirementV1(
                    path: $0,
                    confirmedRole: nil,
                    identityID: entity.id,
                    identityName: entity.name
                )
            }
        }
        requirements += bible.locations.flatMap { entity in
            var paths = entity.sheets.values.map {
                BibleViewProvenanceRequirementV1(
                    path: $0,
                    confirmedRole: .location,
                    identityID: entity.id,
                    identityName: entity.name
                )
            }
            if !entity.scene3d.panorama.isEmpty {
                paths.append(BibleViewProvenanceRequirementV1(
                    path: entity.scene3d.panorama,
                    confirmedRole: .location,
                    identityID: entity.id,
                    identityName: entity.name
                ))
            }
            return paths
        }
        return requirements.sorted {
            if $0.path == $1.path {
                return ($0.identityID ?? "") < ($1.identityID ?? "")
            }
            return $0.path < $1.path
        }
    }
}

public enum ConfirmedIdentityAssetStoreV1 {
    public static func load(dataRoot: URL) throws
        -> ConfirmedIdentityAssetManifestV1 {
        let url = PipelineLayout.url(
            PipelineLayout.confirmedIdentityAssetsFile,
            in: dataRoot
        )
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ConfirmedIdentityAssetManifestV1(project: projectName(dataRoot: dataRoot))
        }
        _ = try ProjectLocalFile.resolve(
            PipelineLayout.confirmedIdentityAssetsFile,
            dataRoot: dataRoot
        )
        return try JSONDecoder().decode(
            ConfirmedIdentityAssetManifestV1.self,
            from: Data(contentsOf: url)
        )
    }

    public static func save(
        _ manifest: ConfirmedIdentityAssetManifestV1,
        dataRoot: URL
    ) throws {
        try validate(manifest, dataRoot: dataRoot)
        try JSONArtifactStore(dataRoot: dataRoot).save(
            manifest,
            to: PipelineLayout.confirmedIdentityAssetsFile
        )
    }

    public static func recordIntake(
        role: ConfirmedIdentityAssetRoleV1,
        identityName: String,
        identitySlug: String,
        paths: [String],
        dataRoot: URL,
        confirmedAt: String = currentTimestamp()
    ) throws {
        var manifest = try load(dataRoot: dataRoot)
        try requireIdentity(
            manifest,
            dataRoot: dataRoot
        )
        for path in paths {
            let sha256 = try currentHash(path: path, dataRoot: dataRoot)
            let idData = Data(
                "\(role.rawValue)\n\(identitySlug)\n\(path)\n\(sha256)"
                    .utf8
            )
            manifest.entries[path] = ConfirmedIdentityAssetV1(
                id: "confirmed-identity-\(FileDigest.sha256(of: idData))",
                role: role,
                identityName: identityName,
                identitySlug: identitySlug,
                path: path,
                sha256: sha256,
                originalPath: path,
                originalSHA256: sha256,
                confirmedAt: confirmedAt
            )
        }
        try save(manifest, dataRoot: dataRoot)
    }

    @discardableResult
    public static func prepareAdoption(
        from sourcePath: String,
        to destinationPath: String,
        dataRoot: URL
    ) throws -> Bool {
        guard destinationPath.hasPrefix("bible/") else { return false }
        let manifest = try load(dataRoot: dataRoot)
        try requireIdentity(manifest, dataRoot: dataRoot)
        guard let source = manifest.entries[sourcePath] else { return false }
        guard source.path == source.originalPath,
              try isCurrent(source, dataRoot: dataRoot) else {
            throw GateBlocked(
                "The confirmed identity source at \(sourcePath) no longer matches "
                    + "its original confirmation. Reconfirm it before staging a Bible reference."
            )
        }
        return true
    }

    @discardableResult
    public static func adopt(
        from sourcePath: String,
        to destinationPath: String,
        dataRoot: URL
    ) throws -> Bool {
        let manifest = try load(dataRoot: dataRoot)
        try requireIdentity(manifest, dataRoot: dataRoot)
        guard let source = manifest.entries[sourcePath],
              source.path == source.originalPath,
              try isCurrent(source, dataRoot: dataRoot) else {
            return false
        }
        guard destinationPath.hasPrefix("bible/") else { return false }
        let destinationSHA256 = try currentHash(
            path: destinationPath,
            dataRoot: dataRoot
        )
        guard destinationSHA256 == source.sha256 else { return false }
        var adoptions = try loadAdoptions(dataRoot: dataRoot)
        let existing = adoptions.entries[destinationPath]
        let entryID = adoptionID(
            sourceConfirmationID: source.id,
            targetPath: destinationPath,
            targetSHA256: destinationSHA256
        )
        let preservesExistingProof = existing?.id == entryID
        let entry = adoption(
            source: source,
            destinationPath: destinationPath,
            destinationSHA256: destinationSHA256,
            recordedAt: preservesExistingProof
                ? existing?.recordedAt ?? currentTimestamp()
                : currentTimestamp()
        )
        if existing == entry,
           try isCurrent(entry, intake: manifest, dataRoot: dataRoot) {
            return true
        }
        adoptions.entries[destinationPath] = entry
        try saveAdoptions(adoptions, dataRoot: dataRoot)
        return true
    }

    @discardableResult
    public static func removeAdoption(
        at destinationPath: String,
        dataRoot: URL
    ) throws -> Bool {
        var manifest = try loadAdoptions(dataRoot: dataRoot)
        guard manifest.entries.removeValue(forKey: destinationPath) != nil else {
            return false
        }
        try saveAdoptions(manifest, dataRoot: dataRoot)
        return true
    }

    public static func loadAdoptions(
        dataRoot: URL
    ) throws -> ConfirmedIdentityAdoptionManifestV1 {
        let path = PipelineLayout.confirmedIdentityAdoptionsFile
        let url = PipelineLayout.url(path, in: dataRoot)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ConfirmedIdentityAdoptionManifestV1(project: projectName(dataRoot: dataRoot))
        }
        _ = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
        let manifest = try JSONDecoder().decode(
            ConfirmedIdentityAdoptionManifestV1.self,
            from: Data(contentsOf: url)
        )
        try validateAdoptionStructure(manifest, dataRoot: dataRoot)
        return manifest
    }

    public static func isCurrent(
        _ path: String,
        dataRoot: URL
    ) throws -> Bool {
        try currentEntry(path, dataRoot: dataRoot) != nil
    }

    public static func currentEntry(
        _ path: String,
        dataRoot: URL
    ) throws -> ConfirmedIdentityAssetV1? {
        let manifest = try load(dataRoot: dataRoot)
        try requireIdentity(manifest, dataRoot: dataRoot)
        if let entry = manifest.entries[path],
           try isCurrent(entry, dataRoot: dataRoot) {
            return entry
        }
        let adoptions = try loadAdoptions(dataRoot: dataRoot)
        guard let adoption = adoptions.entries[path],
              try isCurrent(
                adoption,
                intake: manifest,
                dataRoot: dataRoot
              ) else { return nil }
        return ConfirmedIdentityAssetV1(
            id: adoption.id,
            role: adoption.role,
            identityName: adoption.identityName,
            identitySlug: adoption.identitySlug,
            path: adoption.targetPath,
            sha256: adoption.targetSHA256,
            originalPath: adoption.originalPath,
            originalSHA256: adoption.originalSHA256,
            confirmedAt: adoption.confirmedAt
        )
    }

    public static func matchesCurrent(
        _ path: String,
        role: ConfirmedIdentityAssetRoleV1,
        identityID: String,
        identityName: String,
        dataRoot: URL
    ) throws -> Bool {
        guard let entry = try currentEntry(path, dataRoot: dataRoot),
              entry.role == role else { return false }
        let normalizedID = identityID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        let normalizedSlug = entry.identitySlug
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        let nameMatches = entry.identityName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .caseInsensitiveCompare(identityName.trimmingCharacters(
                in: .whitespacesAndNewlines
            )) == .orderedSame
        return normalizedSlug == normalizedID && nameMatches
    }

    public static func validate(
        _ manifest: ConfirmedIdentityAssetManifestV1,
        dataRoot: URL
    ) throws {
        try requireIdentity(manifest, dataRoot: dataRoot)
        guard Set(manifest.entries.values.map(\.id)).count
                == manifest.entries.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for (path, entry) in manifest.entries {
            guard path == entry.path,
                  entry.path == entry.originalPath,
                  !entry.id.isEmpty,
                  !entry.identityName.trimmingCharacters(
                    in: .whitespacesAndNewlines
                  ).isEmpty,
                  !entry.identitySlug.isEmpty,
                  entry.sha256.count == 64,
                  entry.originalSHA256.count == 64,
                  entry.sha256 == entry.originalSHA256,
                  !entry.confirmedAt.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            _ = try ProjectLocalFile.resolve(
                entry.path,
                dataRoot: dataRoot
            )
            _ = try ProjectLocalFile.resolve(
                entry.originalPath,
                dataRoot: dataRoot
            )
        }
    }

    private static func requireIdentity(
        _ manifest: ConfirmedIdentityAssetManifestV1,
        dataRoot: URL
    ) throws {
        let project = FrameInventory.projectName(of: dataRoot)
            ?? dataRoot.lastPathComponent
        guard manifest.schema == ConfirmedIdentityAssetManifestV1.schemaVersion,
              manifest.project == project else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func requireIdentity(
        _ manifest: ConfirmedIdentityAdoptionManifestV1,
        dataRoot: URL
    ) throws {
        guard manifest.schema == ConfirmedIdentityAdoptionManifestV1.schemaVersion,
              manifest.project == projectName(dataRoot: dataRoot) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    private static func isCurrent(
        _ entry: ConfirmedIdentityAssetV1,
        dataRoot: URL
    ) throws -> Bool {
        let current = try currentHash(path: entry.path, dataRoot: dataRoot)
        let original = try currentHash(
            path: entry.originalPath,
            dataRoot: dataRoot
        )
        return current == entry.sha256
            && original == entry.originalSHA256
            && entry.sha256 == entry.originalSHA256
    }

    private static func isCurrent(
        _ adoption: ConfirmedIdentityAdoptionV1,
        intake: ConfirmedIdentityAssetManifestV1,
        dataRoot: URL
    ) throws -> Bool {
        guard try isSourceCurrent(
            adoption,
            intake: intake,
            dataRoot: dataRoot
        ) else { return false }
        return try currentHash(
            path: adoption.targetPath,
            dataRoot: dataRoot
        ) == adoption.targetSHA256
    }

    private static func isSourceCurrent(
        _ adoption: ConfirmedIdentityAdoptionV1,
        intake: ConfirmedIdentityAssetManifestV1,
        dataRoot: URL
    ) throws -> Bool {
        guard let source = intake.entries[adoption.sourcePath],
              source.path == source.originalPath,
              source.id == adoption.sourceConfirmationID,
              source.role == adoption.role,
              source.identityName == adoption.identityName,
              source.identitySlug == adoption.identitySlug,
              source.sha256 == adoption.sourceSHA256,
              source.originalPath == adoption.originalPath,
              source.originalSHA256 == adoption.originalSHA256,
              source.confirmedAt == adoption.confirmedAt,
              adoption.targetPath.hasPrefix("bible/"),
              adoption.targetSHA256 == adoption.sourceSHA256,
              adoption.id == adoptionID(
                sourceConfirmationID: adoption.sourceConfirmationID,
                targetPath: adoption.targetPath,
                targetSHA256: adoption.targetSHA256
              ),
              try isCurrent(source, dataRoot: dataRoot) else {
            return false
        }
        return true
    }

    private static func saveAdoptions(
        _ manifest: ConfirmedIdentityAdoptionManifestV1,
        dataRoot: URL
    ) throws {
        try validateAdoptionStructure(manifest, dataRoot: dataRoot)
        try JSONArtifactStore(dataRoot: dataRoot).save(
            manifest,
            to: PipelineLayout.confirmedIdentityAdoptionsFile
        )
    }

    private static func validateAdoptionStructure(
        _ manifest: ConfirmedIdentityAdoptionManifestV1,
        dataRoot: URL
    ) throws {
        try requireIdentity(manifest, dataRoot: dataRoot)
        guard Set(manifest.entries.values.map(\.id)).count
                == manifest.entries.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for (path, entry) in manifest.entries {
            guard path == entry.targetPath,
                  entry.targetPath.hasPrefix("bible/"),
                  isNormalizedProjectRelativePath(entry.targetPath),
                  isNormalizedProjectRelativePath(entry.sourcePath),
                  isNormalizedProjectRelativePath(entry.originalPath),
                  entry.sourceSHA256.count == 64,
                  entry.targetSHA256.count == 64,
                  entry.originalSHA256.count == 64,
                  entry.targetSHA256 == entry.sourceSHA256,
                  !entry.sourceConfirmationID.isEmpty,
                  !entry.sourcePath.isEmpty,
                  !entry.originalPath.isEmpty,
                  !entry.identityName.isEmpty,
                  !entry.identitySlug.isEmpty,
                  !entry.confirmedAt.isEmpty,
                  !entry.recordedAt.isEmpty,
                  entry.id == adoptionID(
                    sourceConfirmationID: entry.sourceConfirmationID,
                    targetPath: entry.targetPath,
                    targetSHA256: entry.targetSHA256
                  ) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }

    private static func adoption(
        source: ConfirmedIdentityAssetV1,
        destinationPath: String,
        destinationSHA256: String,
        recordedAt: String
    ) -> ConfirmedIdentityAdoptionV1 {
        ConfirmedIdentityAdoptionV1(
            id: adoptionID(
                sourceConfirmationID: source.id,
                targetPath: destinationPath,
                targetSHA256: destinationSHA256
            ),
            sourceConfirmationID: source.id,
            role: source.role,
            identityName: source.identityName,
            identitySlug: source.identitySlug,
            sourcePath: source.path,
            sourceSHA256: source.sha256,
            targetPath: destinationPath,
            targetSHA256: destinationSHA256,
            originalPath: source.originalPath,
            originalSHA256: source.originalSHA256,
            confirmedAt: source.confirmedAt,
            recordedAt: recordedAt
        )
    }

    private static func adoptionID(
        sourceConfirmationID: String,
        targetPath: String,
        targetSHA256: String
    ) -> String {
        let data = Data(
            "\(sourceConfirmationID)\n\(targetPath)\n\(targetSHA256)".utf8
        )
        return "confirmed-identity-adoption-\(FileDigest.sha256(of: data))"
    }

    private static func isNormalizedProjectRelativePath(_ path: String) -> Bool {
        let components = path.split(
            separator: "/",
            omittingEmptySubsequences: false
        )
        return !path.isEmpty
            && path == path.trimmingCharacters(in: .whitespacesAndNewlines)
            && !NSString(string: path).isAbsolutePath
            && components.allSatisfy {
                !$0.isEmpty && $0 != "." && $0 != ".."
            }
    }

    private static func projectName(dataRoot: URL) -> String {
        FrameInventory.projectName(of: dataRoot) ?? dataRoot.lastPathComponent
    }

    private static func currentHash(path: String, dataRoot: URL) throws
        -> String {
        let url = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true,
              ProjectMediaExtensions.images.contains(
                url.pathExtension.lowercased()
              ) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try FileDigest.sha256(of: url)
    }
}
