import Foundation
import NexGenEngine

enum PhaseArtifactReadState: Sendable, Equatable {
    case unknown, missing, readable, unreadable(String)

    var diagnostic: String? {
        if case .unreadable(let reason) = self { return reason }
        return nil
    }

    static func read(phase: String, dataRoot: URL, workflow: HostWorkflowKey?, contract: ResolvedPhaseContract?) -> Self {
        do {
            let paths: [String]
            switch phase {
            case "project_init": paths = [PipelineLayout.projectFile]
            case "analysis":
                guard let url = AudioProjectLayout.expectedAnalysisArtifactURL(dataRoot: dataRoot) else { return .unknown }
                paths = [String(url.path.dropFirst(dataRoot.path.count + 1))]
            case "brief": paths = [PipelineLayout.briefFile]
            case "production_design": paths = [PipelineLayout.productionDesignFile]
            case "treatment":
                paths = [PipelineLayout.treatmentCurrentFile] + (try TreatmentStore.checkedVersions(dataRoot: dataRoot)).suffix(1).map(PipelineLayout.treatmentVersionFile)
            case "script": paths = [ScriptV1.currentPath]
            case "storyboard": paths = [workflow?.isProductionV2 == true ? StoryboardV2.currentPath : PipelineLayout.storyboardCurrentFile]
            case "shot_planning": paths = [ShotPlanningDraftV1.currentPath]
            case "bible": paths = [PipelineLayout.bibleFile]
            case "shotlist":
                paths = try versionPaths(directory: PipelineLayout.shotlistDir, suffix: workflow?.isProductionV2 == true ? ".v5.yaml" : ".yaml", dataRoot: dataRoot)
            case "sanity": paths = [PipelineLayout.sanityReportFile]
            case "frames": paths = [PipelineLayout.framesManifestFile]
            case "render_review": paths = [RenderReviewV1.currentPath]
            case "render": paths = [PipelineLayout.renderManifestFile(phase: "final")]
            default:
                guard let contract, let path = GenericPhaseExtensionWriter.artifactRelativePath(contract: contract, phase: phase) else { return .unknown }
                paths = [path]
            }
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
                try checkDecoding(phase: phase, bytes: bytes, url: url, productionV2: workflow?.isProductionV2 == true)
            }
            return found ? .readable : .missing
        } catch { return .unreadable(error.localizedDescription) }
    }

    private static func checkDecoding(phase: String, bytes: Data, url: URL, productionV2: Bool) throws {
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
            case "storyboard" where productionV2: try decode(StoryboardV2.self)
            case "shot_planning": try decode(ShotPlanningDraftV1.self)
            case "shotlist" where productionV2: try decode(ProductionPlanProjectionV1.self)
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
