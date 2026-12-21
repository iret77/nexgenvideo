import Foundation

/// The canonical relative paths inside a data root, mirroring the Python
/// engine's save locations and `core/layout.py::CORE_SUBDIRS`. Values are
/// relative to the data root (the `pipeline` directory in the v2 layout).
///
/// Verified against the Python schema `save` functions:
/// - `core/project.py`  → `project.yaml`
/// - `core/gates.py`    → `gates.yaml`
/// - `brief/schema.py`  → `brief.yaml`
/// - `ledger/schema.py` → `ledger.yaml`
/// - `bible/schema.py`  → `bible/bible.yaml`
/// - `treatment/schema.py` → `treatment/vN.md` (+ `current.md`)
/// - `storyboard/schema.py` → `storyboard/vN.yaml` (+ `current.yaml`)
/// - `shotlist/schema.py` → `shotlist/vN.yaml`
public enum PipelineLayout {
    // MARK: Single-file artifacts (relative to the data root)

    public static let projectFile = "project.yaml"
    public static let gatesFile = "gates.yaml"
    public static let lineageFile = "lineage.json"
    public static let briefFile = "brief.yaml"
    public static let productionDesignFile = "production_design/production_design.yaml"
    public static let ledgerFile = "ledger.yaml"
    public static let bibleFile = "bible/bible.yaml"
    public static let confirmedIdentityAssetsFile =
        "import/confirmed-identity-assets.v1.json"
    public static let confirmedIdentityAdoptionsFile =
        "bible/confirmed-identity-adoptions.v1.json"
    public static let bibleIdentityVariantsFile =
        "bible/identity-variants.v1.json"
    public static let bibleEntityStatesFile = "bible/entity-states.v1.json"

    // MARK: Directories (relative to the data root)

    public static let bibleDir = "bible"
    public static let treatmentDir = "treatment"
    public static let storyboardDir = "storyboard"
    public static let shotlistDir = "shotlist"
    public static let framesDir = "frames"
    public static let framesManifestFile = "frames/manifest.json"
    public static let sanityDir = "sanity"
    public static let sanityReportFile = "sanity/report.json"
    public static let rendersDir = "renders"
    public static let executionDir = "execution"
    public static let executionPlanFile = "execution/plan.v1.json"
    public static let creativeContextFile = "execution/creative-context.v1.json"
    public static let executionShotInputsFile = "execution/shot-inputs.v1.json"
    public static let conditioningStrategyFile =
        "execution/extensions/conditioning-strategy.v1.json"
    public static let cameraSetupPlanFile =
        "execution/extensions/camera-setup-plan.v1.json"
    public static let shotGenerationCutPlanFile =
        "execution/extensions/shot-generation-cut-plan.v1.json"
    public static let stateLadderFile =
        "execution/extensions/state-ladder.v1.json"
    public static let layoutPanelsFile =
        "execution/extensions/layout-panels.v1.json"
    public static let blockoutProofFile =
        "execution/extensions/blockout-proof.v1.json"
    public static let blockoutDir = "execution/blockout"
    public static let musicPerformanceBindingFile =
        "execution/extensions/music-performance-binding.v1.json"
    public static let musicVisualArcFile =
        "execution/extensions/music-visual-arc.v1.json"
    public static let musicPerformanceCoverageFile =
        "execution/extensions/music-performance-coverage.v1.json"
    public static let musicAssemblyProofFile =
        "execution/extensions/music-assembly-proof.v1.json"
    public static let musicPerformanceSegmentsDir = "execution/audio-performance"
    public static let assetGraphFile = "execution/asset-graph.v1.json"
    public static let productionInputsPublicationFile =
        "execution/production-inputs-publication.v1.json"
    public static let referencePlansDir = "execution/references"
    public static let executionExtensionsDir = "execution/extensions"

    /// Format-neutral data-root subdirs created at init — exact order and names
    /// from `core/layout.py::CORE_SUBDIRS`. Pack dirs come separately.
    public static let coreSubdirs: [String] = [
        "production_design/refs",
        "treatment",
        "storyboard",
        "bible",
        "shotlist",
        "sanity",
        "frames",
        "renders",
        "execution/extensions",
        "execution/references",
        "import",
        "import/characters",
        "import/locations",
    ]

    /// Absolute URL of a layout entry within a data root.
    public static func url(_ relative: String, in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(relative)
    }

    // MARK: Versioned families (treatment/storyboard/shotlist)

    /// `treatment/vN.md` — treatment.py's `_treatment_dir(...) / f"v{n}.md"`.
    public static func treatmentVersionFile(_ version: Int) -> String {
        "\(treatmentDir)/v\(version).md"
    }

    public static let treatmentCurrentFile = "treatment/current.md"

    /// `storyboard/vN.yaml` — storyboard.py's `_dir(...) / f"v{n}.yaml"`.
    public static func storyboardVersionFile(_ version: Int) -> String {
        "\(storyboardDir)/v\(version).yaml"
    }

    public static let storyboardCurrentFile = "storyboard/current.yaml"

    /// `shotlist/vN.yaml` — shotlist.py's `shotlist_path(...)`. Shotlist has
    /// no `current.yaml` mirror; the highest version wins on load.
    public static func shotlistVersionFile(_ version: Int) -> String {
        "\(shotlistDir)/v\(version).yaml"
    }

    /// `renders/manifest-<phase>.json` — render/manifest.py's `manifest_path`.
    public static func renderManifestFile(phase: String) -> String {
        "\(rendersDir)/manifest-\(phase).json"
    }

    public static func renderProofFile(phase: String) -> String {
        "\(rendersDir)/proof-\(phase).json"
    }

    public static func renderRoutingProofFile(phase: String) -> String {
        "\(rendersDir)/routing-proof-\(phase).v1.json"
    }

    public static func assetProofFile(scope: String) -> String {
        "\(scope)/provenance.json"
    }

    public static func referenceDemandSetFile(shotID: String) -> String {
        "\(referencePlansDir)/\(shotID)/demand-set.v1.json"
    }

    public static func productionInputTemplateFile(shotID: String) -> String {
        "\(referencePlansDir)/\(shotID)/input-template.v1.json"
    }

    public static func referencePlanFile(shotID: String) -> String {
        "\(referencePlansDir)/\(shotID)/plan.v2.json"
    }

    public static func productionRouteFile(shotID: String) -> String {
        "\(referencePlansDir)/\(shotID)/route.v1.json"
    }
}

/// Loads and saves engine artifacts of a given `Codable` type by their
/// canonical location under a data root. Concrete artifact types land in M1;
/// this is the seam the store and its tests build on.
public protocol ArtifactStore: Sendable {
    /// The data root all artifact paths are resolved against.
    var dataRoot: URL { get }

    /// Decode an artifact from `relativePath` under the data root.
    func load<Artifact: Decodable>(_ type: Artifact.Type, at relativePath: String) throws -> Artifact

    /// Encode `artifact` to `relativePath` under the data root.
    func save<Artifact: Encodable>(_ artifact: Artifact, to relativePath: String) throws
}

/// A YAML-backed `ArtifactStore` over a data root on disk. Pure I/O + YAML —
/// no schema knowledge yet (that arrives with the M1 artifact types).
public struct YAMLArtifactStore: ArtifactStore {
    public let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public func load<Artifact: Decodable>(_ type: Artifact.Type, at relativePath: String) throws -> Artifact {
        let url = PipelineLayout.url(relativePath, in: dataRoot)
        return try YAMLCoding.decode(type, from: url)
    }

    public func save<Artifact: Encodable>(_ artifact: Artifact, to relativePath: String) throws {
        let url = PipelineLayout.url(relativePath, in: dataRoot)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let yaml = try YAMLCoding.encode(artifact)
        try yaml.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// A JSON-backed `ArtifactStore` over a data root on disk, for the one
/// artifact family the Python engine persists as JSON (`render/manifest.py`)
/// rather than YAML.
public struct JSONArtifactStore: ArtifactStore {
    public let dataRoot: URL

    public init(dataRoot: URL) {
        self.dataRoot = dataRoot
    }

    public func load<Artifact: Decodable>(_ type: Artifact.Type, at relativePath: String) throws -> Artifact {
        let url = PipelineLayout.url(relativePath, in: dataRoot)
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(type, from: data)
    }

    public func save<Artifact: Encodable>(_ artifact: Artifact, to relativePath: String) throws {
        let url = PipelineLayout.url(relativePath, in: dataRoot)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(artifact)
        try data.write(to: url, options: .atomic)
    }
}
