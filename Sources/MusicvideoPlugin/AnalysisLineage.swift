import CryptoKit
import Foundation
import NexGenEngine

enum MusicvideoAnalysisLineage {
    enum LineageError: Swift.Error {
        case unreadableFile(String)
        case unsafeProjectPath(String)
    }

    static func snapshot(dataRoot: URL) throws -> PhaseLineageSnapshot {
        PhaseLineageSnapshot(
            inputFingerprint: try fingerprint(
                selectors: ["audio", "lyrics"],
                files: [],
                dataRoot: dataRoot
            ),
            artifactFingerprint: try fingerprint(
                selectors: [],
                files: try artifactFiles(dataRoot: dataRoot),
                dataRoot: dataRoot
            )
        )
    }

    static func artifactPaths(dataRoot: URL) throws -> [String] {
        let projectRoot = FrameInventory.projectHome(of: dataRoot).standardizedFileURL
        var paths = Set<String>()
        for file in try artifactFiles(dataRoot: dataRoot) {
            let path = try canonicalPath(
                file.standardizedFileURL,
                dataRoot: dataRoot,
                projectRoot: projectRoot
            )
            do {
                _ = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
            } catch {
                throw LineageError.unsafeProjectPath(path)
            }
            paths.insert(path)
        }
        return paths.sorted()
    }

    private static func artifactFiles(dataRoot: URL) throws -> [URL] {
        var files = [
            AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot),
            AnalysisMeasurementProofStore.url(dataRoot: dataRoot),
        ].compactMap { $0 }.filter {
            FileManager.default.fileExists(atPath: $0.path)
        }
        if let proofURL = AnalysisMeasurementProofStore.url(dataRoot: dataRoot),
           FileManager.default.fileExists(atPath: proofURL.path) {
            let proof = try AnalysisMeasurementProofStore.load(dataRoot: dataRoot)
            if let sourcePath = proof.lyricsAlignment?.sourcePath {
                files.append(try projectFile(sourcePath, dataRoot: dataRoot))
            }
            if let sourcePath = proof.recognizedLyrics?.sourcePath {
                files.append(try projectFile(sourcePath, dataRoot: dataRoot))
            }
        }
        return files
    }

    private static func projectFile(
        _ rawPath: String,
        dataRoot: URL
    ) throws -> URL {
        let path = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty,
              path == rawPath,
              !NSString(string: path).isAbsolutePath,
              !path.split(separator: "/").contains("..") else {
            throw LineageError.unsafeProjectPath(rawPath)
        }
        do {
            return try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
        } catch {
            throw LineageError.unsafeProjectPath(path)
        }
    }

    private static func fingerprint(
        selectors: [String],
        files: [URL],
        dataRoot: URL
    ) throws -> String {
        let home = FrameInventory.projectHome(of: dataRoot).standardizedFileURL
        var hasher = SHA256()
        var selected: [String: URL] = [:]
        for selector in selectors {
            hasher.update(data: Data("selector:\(selector)\u{0}".utf8))
            let url = dataRoot.appendingPathComponent(selector)
            for file in try regularFiles(at: url, inside: home) {
                selected[try canonicalPath(
                    file,
                    dataRoot: dataRoot,
                    projectRoot: home
                )] = file
            }
        }
        for file in files {
            let canonical = try canonicalPath(
                file.standardizedFileURL,
                dataRoot: dataRoot,
                projectRoot: home
            )
            do {
                selected[canonical] = try ProjectLocalFile.resolve(
                    canonical,
                    dataRoot: dataRoot
                )
            } catch {
                throw LineageError.unsafeProjectPath(canonical)
            }
        }
        for (path, url) in selected.sorted(by: { $0.key < $1.key }) {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            do {
                hasher.update(data: Data(
                    try FileDigest.sha256(of: url).utf8
                ))
            } catch {
                throw LineageError.unreadableFile(path)
            }
            hasher.update(data: Data([0xff]))
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func regularFiles(
        at url: URL,
        inside home: URL
    ) throws -> [URL] {
        let candidate = url.standardizedFileURL
        guard candidate.path == home.path
                || candidate.path.hasPrefix(home.path + "/") else {
            throw LineageError.unsafeProjectPath(candidate.path)
        }
        try requireNoSymbolicLink(candidate, inside: home)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(
            atPath: candidate.path,
            isDirectory: &isDirectory
        ) else { return [] }
        if !isDirectory.boolValue {
            let values = try candidate.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw LineageError.unsafeProjectPath(candidate.path)
            }
            return [candidate]
        }
        var enumerationError: (any Error)?
        guard let enumerator = FileManager.default.enumerator(
            at: candidate,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else { return [] }
        var files: [URL] = []
        for case let file as URL in enumerator {
            let standardized = file.standardizedFileURL
            guard standardized.path.hasPrefix(home.path + "/") else {
                throw LineageError.unsafeProjectPath(standardized.path)
            }
            try requireNoSymbolicLink(standardized, inside: home)
            let values = try standardized.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isSymbolicLink != true else {
                throw LineageError.unsafeProjectPath(standardized.path)
            }
            guard values.isRegularFile == true else {
                continue
            }
            files.append(standardized)
        }
        if enumerationError != nil {
            throw LineageError.unreadableFile(candidate.path)
        }
        return files
    }

    private static func requireNoSymbolicLink(_ url: URL, inside home: URL) throws {
        guard (try? FileManager.default.destinationOfSymbolicLink(
            atPath: home.path
        )) == nil else {
            throw LineageError.unsafeProjectPath(home.path)
        }
        let suffix = url.path.dropFirst(home.path.count)
        var current = home
        for component in suffix.split(separator: "/") {
            current.appendPathComponent(String(component))
            if (try? FileManager.default.destinationOfSymbolicLink(
                atPath: current.path
            )) != nil {
                throw LineageError.unsafeProjectPath(current.path)
            }
        }
    }

    private static func relativePath(_ url: URL, home: URL) -> String {
        let prefix = home.path + "/"
        return url.path.hasPrefix(prefix)
            ? String(url.path.dropFirst(prefix.count))
            : url.lastPathComponent
    }

    private static func canonicalPath(
        _ url: URL,
        dataRoot: URL,
        projectRoot: URL
    ) throws -> String {
        let file = url.standardizedFileURL
        let resolvedDataRoot = dataRoot.standardizedFileURL
        if file.path.hasPrefix(resolvedDataRoot.path + "/") {
            return String(file.path.dropFirst(resolvedDataRoot.path.count + 1))
        }
        guard file.path.hasPrefix(projectRoot.path + "/") else {
            throw LineageError.unsafeProjectPath(file.path)
        }
        return relativePath(file, home: projectRoot)
    }
}
