import Foundation
import Yams

/// Project directory resolution — Swift port of
/// `engine/nexgen_engine/core/paths.py` (`data_root_of` + `_is_project_marker`).
///
/// A project's *data root* is the directory that holds
/// `project.yaml` / `gates.yaml` / `brief.yaml`:
/// - `<project-home>/pipeline/` for a project home.
/// - The directory itself when it already is a data root.
public enum DataRootResolver {
    /// The data-root subdirectory name.
    public static let pipelineDirname = "pipeline"
    /// The file whose presence (and validity) marks a project.
    public static let projectMarker = "project.yaml"

    /// Return the data root if `directory` is a project home or data root.
    ///
    /// Checks `<directory>/pipeline/project.yaml`, then `<directory>/project.yaml`.
    /// Returns `nil` if none marks a project.
    public static func dataRoot(of directory: URL) -> URL? {
        let base = directory.standardizedFileURL
        let pipeline = base.appendingPathComponent(pipelineDirname)
        return [pipeline, base].first { isProjectMarker($0.appendingPathComponent(projectMarker)) }
    }

    /// True if `path` is a readable project.yaml with both mandatory ProjectMeta
    /// fields (`project` and `mode`) — mirrors `paths._is_project_marker`. The
    /// two-field requirement stops an unrelated `project.yaml` from being
    /// mistaken for a project during an upward search.
    static func isProjectMarker(_ path: URL) -> Bool {
        guard let text = try? String(contentsOf: path, encoding: .utf8),
              let node = try? Yams.compose(yaml: text),
              case .mapping(let mapping) = node
        else { return false }
        return hasNonEmptyString(mapping, key: "project")
            && hasNonEmptyString(mapping, key: "mode")
    }

    /// Python `bool(data.get(key))` for a YAML scalar: present, non-null,
    /// non-empty. A `false`/`0` scalar would also be falsy in Python, but the
    /// two guarded keys (`project`, `mode`) are always strings here.
    private static func hasNonEmptyString(_ mapping: Node.Mapping, key: String) -> Bool {
        guard let value = mapping[key], case .scalar(let scalar) = value else { return false }
        if scalar.tag == Tag(Tag.Name.null) { return false }
        return !scalar.string.isEmpty
    }
}
