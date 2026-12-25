import CryptoKit
import Foundation
import NexGenEngine

enum HostPhaseIntakeLineage {
    static func snapshot(
        steps: [HardStep],
        dataRoot: URL
    ) throws -> PhaseLineageSnapshot {
        let kinds = Set(steps.map(\.kind))
        let ledger = IntakeLedger.load(dataRoot: dataRoot)
        return PhaseLineageSnapshot(
            inputFingerprint: try fingerprint(
                markers: steps.map {
                    "\($0.id):\($0.kind.rawValue):"
                        + (ledger.isDeclined($0.id) ? "declined" : "accepted_or_pending")
                },
                files: projectMetadataFiles(dataRoot: dataRoot),
                dataRoot: dataRoot
            ),
            artifactFingerprint: try fingerprint(
                markers: kinds.map(\.rawValue).sorted(),
                files: try intakeFiles(kinds: kinds, dataRoot: dataRoot),
                dataRoot: dataRoot
            )
        )
    }

    private static func projectMetadataFiles(dataRoot: URL) -> [URL] {
        [
            dataRoot.appendingPathComponent(PipelineLayout.projectFile),
        ]
    }

    private static func intakeFiles(
        kinds: Set<HardStep.Kind>,
        dataRoot: URL
    ) throws -> [URL] {
        var files: [URL] = []
        if kinds.contains(.song) {
            files += try regularFiles(
                at: "audio",
                recursive: false,
                extensions: AudioProjectLayout.audioExtensions,
                dataRoot: dataRoot
            )
        }
        if kinds.contains(.lyrics) {
            files.append(dataRoot.appendingPathComponent("lyrics/lyrics.txt"))
        }
        if kinds.contains(.script) {
            files.append(dataRoot.appendingPathComponent("import/script.md"))
        }
        if kinds.contains(.character) {
            files += try regularFiles(
                at: "import/characters",
                recursive: true,
                dataRoot: dataRoot
            )
        }
        if kinds.contains(.location) {
            files += try regularFiles(
                at: "import/locations",
                recursive: true,
                dataRoot: dataRoot
            )
        }
        if kinds.contains(.style) {
            files += try regularFiles(
                at: "import",
                recursive: false,
                extensions: IntakeSatisfaction.styleReferenceExtensions,
                dataRoot: dataRoot
            )
        }
        return Array(Set(files.map(\.standardizedFileURL))).sorted {
            $0.path < $1.path
        }
    }

    private static func regularFiles(
        at relativeDirectory: String,
        recursive: Bool,
        extensions: Set<String>? = nil,
        dataRoot: URL
    ) throws -> [URL] {
        let directory = dataRoot.appendingPathComponent(
            relativeDirectory,
            isDirectory: true
        )
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        let directoryValues = try directory.resourceValues(forKeys: [
            .isDirectoryKey,
            .isSymbolicLinkKey,
        ])
        guard directoryValues.isDirectory == true,
              directoryValues.isSymbolicLink != true else {
            throw GateBlocked("Pipeline intake input \(relativeDirectory) is not a real directory.")
        }
        var result: [URL] = []
        let entries = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ],
            options: [.skipsHiddenFiles]
        ).sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in entries {
            let values = try entry.resourceValues(forKeys: [
                .isDirectoryKey,
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard values.isSymbolicLink != true else {
                throw GateBlocked("Pipeline intake inputs must not contain symbolic links.")
            }
            if values.isDirectory == true, recursive {
                let child = relativeDirectory + "/" + entry.lastPathComponent
                result += try regularFiles(
                    at: child,
                    recursive: true,
                    extensions: extensions,
                    dataRoot: dataRoot
                )
            } else if values.isRegularFile == true,
                      extensions?.contains(entry.pathExtension.lowercased()) ?? true {
                result.append(entry)
            }
        }
        return result
    }

    private static func fingerprint(
        markers: [String],
        files: [URL],
        dataRoot: URL
    ) throws -> String {
        let root = dataRoot.standardizedFileURL.resolvingSymlinksInPath()
        var hasher = SHA256()
        for marker in markers.sorted() {
            hasher.update(data: Data("marker:\(marker)\u{0}".utf8))
        }
        for file in files.sorted(by: { $0.path < $1.path }) {
            let standardized = file.standardizedFileURL
            let relative = standardized.path.hasPrefix(root.path + "/")
                ? String(standardized.path.dropFirst(root.path.count + 1))
                : standardized.lastPathComponent
            guard FileManager.default.fileExists(atPath: standardized.path) else {
                hasher.update(data: Data("missing:\(relative)\u{0}".utf8))
                continue
            }
            let values = try standardized.resourceValues(forKeys: [
                .isRegularFileKey,
                .isSymbolicLinkKey,
            ])
            guard standardized.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                throw GateBlocked("Pipeline intake input \(relative) is not a real project file.")
            }
            hasher.update(data: Data(relative.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: try Data(contentsOf: standardized))
            hasher.update(data: Data([0xff]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
