import Foundation
import NexGenEngine

/// Accessor over the musicvideo pack's bundled knowledge — the pattern YAMLs
/// (`MusicvideoPack/library/`), the neutralized phase docs (`MusicvideoPack/phases/`),
/// and the badge (`MusicvideoPack/badge.png`).
///
/// The pack ships these as `MusicvideoPlugin` target resources. At runtime the
/// directory that contains `MusicvideoPack/` is discovered robustly across every
/// layout we ship in: SwiftPM's generated `NexGenVideo_MusicvideoPlugin.bundle`
/// (dev/test/CI — whether next to the dylib, the test binary, or the app), and the
/// installed `.ngvpack` this dylib was loaded out of (the same generated bundle is
/// copied into `Contents/Resources`, or the resources are flattened there). File
/// paths are built directly and existence-checked — nothing relies on a specific
/// `Bundle.resourceURL` shape, and nothing reads from an absolute disk path.
public enum PackKnowledge {
    private final class BundleFinder {}

    private static let nestedBundleName = "NexGenVideo_MusicvideoPlugin.bundle"

    /// The directory that directly contains `MusicvideoPack/`, or nil if the pack's
    /// resources can't be located (callers then degrade gracefully — empty lists /
    /// thrown notFound, never a crash).
    static let packRoot: URL? = {
        let fm = FileManager.default
        func hasPack(_ dir: URL) -> Bool {
            fm.fileExists(atPath: dir.appendingPathComponent("MusicvideoPack").path)
        }
        func search(_ containers: [URL]) -> URL? {
            for container in containers {
                // Flattened: <container>/MusicvideoPack/…
                if hasPack(container) { return container }
                // Nested generated bundle: <container>/NexGenVideo_MusicvideoPlugin.bundle/…
                let nested = container.appendingPathComponent(nestedBundleName)
                guard fm.fileExists(atPath: nested.path) else { continue }
                if hasPack(nested) { return nested }
                let nestedResources = nested.appendingPathComponent("Contents/Resources")
                if hasPack(nestedResources) { return nestedResources }
                if let bundle = Bundle(url: nested), let res = bundle.resourceURL, hasPack(res) { return res }
            }
            return nil
        }

        let selfBundle = Bundle(for: BundleFinder.self)
        // Fast path: the bundle this code shipped in + the main bundle. This covers
        // every layout we actually ship in (SwiftPM dev/test/CI and the installed
        // `.ngvpack`), so the common case resolves here.
        let primary: [URL] = [
            selfBundle.resourceURL,
            selfBundle.bundleURL,
            selfBundle.bundleURL.deletingLastPathComponent(),
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
        ].compactMap { $0 }
        if let found = search(primary) { return found }

        // Fallback ONLY when the primary layout misses. `Bundle.allBundles` /
        // `Bundle.allFrameworks` enumerate every loaded bundle and are slow +
        // lock-heavy — running them eagerly inside this `static let`'s `swift_once`
        // made many parallel first-touches (swift-testing runs tests as concurrent
        // async tasks) block on the once and starve the Swift concurrency
        // cooperative pool → SIGTRAP at test-process startup. Keeping them off the
        // hot path fixes that while preserving full discovery coverage.
        var fallback: [URL] = Bundle.allBundles.compactMap { $0.resourceURL }
        fallback += Bundle.allBundles.map { $0.bundleURL }
        fallback += Bundle.allFrameworks.compactMap { $0.resourceURL }
        return search(fallback)
    }()

    private static func packDir(_ subpath: String) -> URL? {
        packRoot?.appendingPathComponent("MusicvideoPack").appendingPathComponent(subpath)
    }

    public static func resourceRootURL() -> URL? {
        packRoot?.appendingPathComponent("MusicvideoPack")
    }

    /// URLs of every pattern-library YAML bundled with the pack.
    public static func patternLibraryURLs() -> [URL] {
        guard let dir = packDir("library") else { return [] }
        let entries = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { $0.pathExtension == "yaml" }
    }

    /// A frozen Pattern-fit contract fixture bundled under
    /// `MusicvideoPack/contracts/` (the policy, golden vectors and pilot bundle),
    /// or nil if absent.
    public static func contractResourceURL(_ name: String) -> URL? {
        guard let url = packDir("contracts/\(name)"), FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    /// The pack's declarative hard-step manifest (`hardsteps.json`) — the intake steps the workflow
    /// engine runs before the agent takes a phase. Exposed so a test can assert against the SHIPPED
    /// file: a typo'd `attachAs` is silently dropped at decode time, which would quietly remove a
    /// mandatory step (the song) with nothing to notice it.
    public static func hardStepManifestURL() -> URL? {
        guard let url = packDir("hardsteps.json"), FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        return url
    }

    /// Missing or invalid family rules fail closed as MODEL_RULES_UNREADABLE.
    public static func modelCapabilitiesCatalogURL() -> URL? {
        guard let url = packDir("model-capabilities.json"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// The frozen scoring policy (`pattern-fit-policy.v1.json`).
    public static func patternFitPolicyURL() -> URL? { contractResourceURL("pattern-fit-policy.v1.json") }

    /// The cross-language scorer golden vectors (`pattern-fit-golden-vectors.v1.json`).
    public static func patternFitGoldenVectorsURL() -> URL? {
        contractResourceURL("pattern-fit-golden-vectors.v1.json")
    }

    public enum PhaseDocError: Swift.Error, Sendable {
        case notFound(String)
    }

    /// Loads a neutralized phase doc's markdown text by base name (e.g.
    /// `"analysis"` -> `phases/analysis.md`).
    public static func phaseDoc(name: String) throws -> String {
        guard let url = packDir("phases/\(name).md"),
              FileManager.default.fileExists(atPath: url.path) else {
            throw PhaseDocError.notFound(name)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// The pack's badge art (`MusicvideoPack/badge.png`) — the self-contained gallery visual.
    public static func badgeURL() -> URL? {
        guard let url = packDir("badge.png"), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Base names of every bundled phase doc, sorted.
    public static func phaseDocNames() -> [String] {
        guard let dir = packDir("phases") else { return [] }
        let entries = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return entries.filter { $0.pathExtension == "md" }.map { $0.deletingPathExtension().lastPathComponent }.sorted()
    }
}
