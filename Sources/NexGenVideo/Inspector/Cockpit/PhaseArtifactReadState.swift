import Foundation
import NexGenEngine

/// Why a saved document cannot be read, in one line; the diagnostic keeps the full error.
enum PhaseReadFailure: Sendable, Equatable {
    case damaged, incomplete, access, unavailable

    init(_ error: any Error) {
        self = switch error {
        case is DecodingError: .incomplete
        case is ProjectLocalFileError: .unavailable
        case let error as CocoaError:
            switch error.code {
            case .fileReadNoPermission: .access
            case .propertyListReadCorrupt, .fileReadCorruptFile, .fileReadInapplicableStringEncoding, .fileReadUnknownStringEncoding: .damaged
            default: .unavailable
            }
        default: .damaged
        }
    }

    var message: String {
        switch self {
        case .damaged: "The saved document is damaged or was only partly saved."
        case .incomplete: "The saved document is missing required parts or has them in the wrong form."
        case .access: "NexGenVideo is not allowed to open the saved document."
        case .unavailable: "The saved document could not be opened."
        }
    }
}

enum PhaseArtifactReadState: Sendable, Equatable {
    case unknown, missing, readable, unreadable(String, PhaseReadFailure = .damaged)

    var diagnostic: String? {
        if case .unreadable(let diagnostic, _) = self { return diagnostic }
        return nil
    }

    var readFailure: PhaseReadFailure? {
        if case .unreadable(_, let failure) = self { return failure }
        return nil
    }

    static func read(phase: String, dataRoot: URL) -> Self {
        do {
            guard let paths = try documentPaths(phase: phase, dataRoot: dataRoot) else { return .unknown }
            var found = false
            for path in paths {
                guard try exists(path, dataRoot: dataRoot) else { continue }
                found = true
                let url = try ProjectLocalFile.resolve(path, dataRoot: dataRoot)
                let bytes = try Data(contentsOf: url)
                if url.pathExtension == "json" {
                    _ = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
                } else if url.pathExtension == "md" {
                    _ = try Treatment.parsing(String(contentsOf: url, encoding: .utf8))
                } else {
                    _ = try YAMLCoding.canonical(String(contentsOf: url, encoding: .utf8))
                }
                try checkDecoding(phase: phase, bytes: bytes, url: url)
            }
            return found ? .readable : .missing
        } catch { return .unreadable(error is DecodingError ? String(describing: error) : error.localizedDescription, PhaseReadFailure(error)) }
    }

    /// Whether `read` will find no document, without opening one.
    static func isMissing(phase: String, dataRoot: URL) -> Bool {
        do {
            guard let paths = try documentPaths(phase: phase, dataRoot: dataRoot) else { return false }
            return try !paths.contains { try exists($0, dataRoot: dataRoot) }
        } catch { return false }
    }

    /// Whether a document is saved for the phase, without opening it.
    static func hasDocument(phase: String, dataRoot: URL) -> Bool {
        do {
            return try documentPaths(phase: phase, dataRoot: dataRoot)?.contains { try exists($0, dataRoot: dataRoot) } ?? false
        } catch { return false }
    }

    /// What the phase's saved documents hold now, with the fingerprint its writer recorded for all files of the phase.
    static func contents(phase: String, dataRoot: URL) throws -> [String: String] {
        var contents: [String: String] = [:]
        for path in try documentPaths(phase: phase, dataRoot: dataRoot) ?? [] {
            guard try exists(path, dataRoot: dataRoot) else { continue }
            contents[path] = try FileDigest.sha256(of: ProjectLocalFile.resolve(path, dataRoot: dataRoot))
        }
        contents[PipelineLayout.lineageFile] = try PipelineLineageStore.loadIfPresent(dataRoot: dataRoot)?.phases[phase]?.artifactFingerprint
        return contents
    }

    private static func documentPaths(phase: String, dataRoot: URL) throws -> [String]? {
        switch phase {
        case "project_init": return [PipelineLayout.projectFile]
        case "analysis":
            guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot) else { return nil }
            return [String(url.path.dropFirst(dataRoot.path.count + 1))]
        case "brief": return [PipelineLayout.briefFile]
        case "production_design": return [PipelineLayout.productionDesignFile]
        case "treatment":
            return [PipelineLayout.treatmentCurrentFile] + (try TreatmentStore.checkedVersions(dataRoot: dataRoot)).suffix(1).map(PipelineLayout.treatmentVersionFile)
        case "script": return [ScriptV1.currentPath]
        case "storyboard": return [StoryboardV2.currentPath]
        case "shot_planning": return [ShotPlanningDraftV1.currentPath]
        case "bible": return [PipelineLayout.bibleFile]
        case "shotlist":
            return try versionPaths(directory: PipelineLayout.shotlistDir, suffix: ".v5.yaml", dataRoot: dataRoot)
        case "sanity": return [PipelineLayout.sanityReportFile]
        case "frames": return [PipelineLayout.framesManifestFile]
        case "render_review": return [RenderReviewV1.currentPath]
        case "render": return [PipelineLayout.renderManifestFile(phase: "final")]
        default: return nil
        }
    }

    private static func checkDecoding(phase: String, bytes: Data, url: URL) throws {
        func decode<T: Decodable>(_ type: T.Type) throws {
            if url.pathExtension == "json" { _ = try JSONDecoder().decode(type, from: bytes) }
            else { _ = try YAMLCoding.decode(type, from: String(contentsOf: url, encoding: .utf8)) }
        }
        do {
            switch phase {
            case "brief": try decode(Brief.self)
            case "production_design": try decode(ProductionDesign.self)
            case "bible": try decode(Bible.self)
            case "script": try decode(ScriptV1.self)
            case "storyboard": try decode(StoryboardV2.self)
            case "shot_planning": try decode(ShotPlanningDraftV1.self)
            case "shotlist": try decode(ProductionPlanProjectionV1.self)
            case "render_review": try decode(RenderReviewV1.self)
            default: break
            }
        } catch let error as DecodingError { throw error }
        catch {
            // Semantic validation belongs to the structural approval check.
        }
    }

    static func exists(_ relative: String, dataRoot: URL) throws -> Bool {
        var url = dataRoot
        for component in relative.split(separator: "/") {
            guard component != "..", component != "." else { throw CocoaError(.fileReadInvalidFileName) }
            url.appendPathComponent(String(component))
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                guard attributes[.type] as? FileAttributeType != .typeSymbolicLink else { throw CocoaError(.fileReadNoPermission) }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return false }
        }
        return true
    }

    private static func versionPaths(directory: String, suffix: String, dataRoot: URL) throws -> [String] {
        guard try exists(directory, dataRoot: dataRoot) else { return [] }
        let entries = try FileManager.default.contentsOfDirectory(at: dataRoot.appendingPathComponent(directory), includingPropertiesForKeys: nil)
        return entries.compactMap { url -> (Int, String)? in
            let name = url.lastPathComponent
            guard name.hasPrefix("v"), name.hasSuffix(suffix), let number = Int(name.dropFirst().dropLast(suffix.count)), number > 0 else { return nil }
            return (number, directory + "/" + name)
        }.sorted { $0.0 > $1.0 }.prefix(1).map(\.1)
    }
}
