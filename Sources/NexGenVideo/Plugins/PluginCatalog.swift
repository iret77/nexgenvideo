import Foundation

/// The `catalog.json` published on the stable `plugins` channel, listing every available
/// pack — possibly in SEVERAL versions per pack, so an older app still finds its last
/// compatible one (`PluginManager.selectCompatiblePerPack` picks). The picker fetches it to
/// offer install/update; a fetch failure is a calm offline state (installed packs keep working).
struct PluginCatalog: Decodable, Equatable {
    let plugins: [Entry]

    struct Entry: Decodable, Equatable, Identifiable {
        let id: String
        let displayName: String
        let tagline: String
        /// A bold one-line card pitch (optional; card falls back to `tagline`).
        let headline: String?
        /// A short benefit line under the headline (optional).
        let benefit: String?
        let version: String
        let projectSchema: String
        let migratesFrom: [String]
        let minAppVersion: String
        let engineContract: Int?
        /// Download URL of the pack's zipped `.ngvpack`.
        let url: URL
        /// Lowercase hex SHA-256 of the zip, verified before install.
        let sha256: String
        /// Optional https URL of the pack's badge art, published as its own release
        /// asset so the gallery can show the real badge BEFORE install. Absent → the
        /// gallery paints its gradient fallback.
        let badge: URL?

        init(
            id: String,
            displayName: String,
            tagline: String,
            headline: String? = nil,
            benefit: String? = nil,
            version: String,
            projectSchema: String,
            migratesFrom: [String] = [],
            minAppVersion: String,
            engineContract: Int? = nil,
            url: URL,
            sha256: String,
            badge: URL? = nil
        ) {
            self.id = id
            self.displayName = displayName
            self.tagline = tagline
            self.headline = headline
            self.benefit = benefit.flatMap { $0.isEmpty ? nil : $0 }
            self.version = version
            self.projectSchema = projectSchema
            self.migratesFrom = migratesFrom
            self.minAppVersion = minAppVersion
            self.engineContract = engineContract
            self.url = url
            self.sha256 = sha256
            self.badge = badge
        }

        private enum CodingKeys: String, CodingKey {
            case id, displayName, tagline, headline, benefit, version
            case projectSchema, migratesFrom, minAppVersion, engineContract, url, sha256, badge
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let id = try values.decode(String.self, forKey: .id)
            self.init(
                id: id,
                displayName: try values.decode(String.self, forKey: .displayName),
                tagline: try values.decode(String.self, forKey: .tagline),
                headline: try values.decodeIfPresent(String.self, forKey: .headline),
                benefit: try values.decodeIfPresent(String.self, forKey: .benefit),
                version: try values.decode(String.self, forKey: .version),
                projectSchema: try values.decodeIfPresent(String.self, forKey: .projectSchema) ?? "",
                migratesFrom: try values.decodeIfPresent(
                    [String].self,
                    forKey: .migratesFrom
                ) ?? [],
                minAppVersion: try values.decode(String.self, forKey: .minAppVersion),
                engineContract: try values.decodeIfPresent(Int.self, forKey: .engineContract),
                url: try values.decode(URL.self, forKey: .url),
                sha256: try values.decode(String.self, forKey: .sha256),
                badge: try values.decodeIfPresent(URL.self, forKey: .badge)
            )
        }
    }
}

/// Fetches the catalog. Kept separate from the model so it can be unit-tested
/// against decoded JSON without the network.
enum PluginCatalogService {
    /// The catalog on the `plugins` channel — a dedicated release that is only ever appended to,
    /// decoupled from the app/DMG release cycle. Deliberately NOT the rolling `dev-latest`, which is
    /// deleted and recreated on every push to main: that made a versioned release ship a fixed pack
    /// the app never read (0.7.7 "Damaged pack" stayed broken in the field until dev-latest was
    /// re-run by hand). Pack assets here are version-stamped, so a URL always addresses one version.
    static let stableCatalogURL = URL(
        string: "https://github.com/iret77/nexgenvideo/releases/download/plugins/catalog.json")!

    static var catalogURL: URL {
        resolvedCatalogURL(
            configuredValue: Bundle.main.object(forInfoDictionaryKey: "NGVPluginCatalogURL") as? String
        )
    }

    nonisolated static func resolvedCatalogURL(configuredValue: String?) -> URL {
        guard let configuredValue,
              let url = URL(string: configuredValue),
              url.scheme?.lowercased() == "https" else {
            return stableCatalogURL
        }
        return url
    }

    @MainActor static var nativeAcceptanceSession: URLSession?

    enum FetchError: Error { case http(Int); case empty; case insecureURL(String) }

    /// Fetch + decode the catalog. Errors (offline, 404 before the first release,
    /// malformed, or a non-https URL) are returned so the caller can fall back to
    /// installed-only.
    static func fetch(from url: URL = catalogURL) async -> Result<PluginCatalog, Error> {
        // Finding 5: the catalog itself is only ever fetched over https.
        guard url.scheme?.lowercased() == "https" else {
            return .failure(FetchError.insecureURL(url.absoluteString))
        }
        do {
            var request = URLRequest(url: url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = 15
            let session = await MainActor.run {
                WorkspaceUIAcceptance.isRequested ? (nativeAcceptanceSession ?? .shared) : .shared
            }
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return .failure(FetchError.http(http.statusCode))
            }
            guard !data.isEmpty else { return .failure(FetchError.empty) }
            return .success(try decode(data))
        } catch {
            return .failure(error)
        }
    }

    /// Pure decode — the unit-testable core.
    static func decode(_ data: Data) throws -> PluginCatalog {
        try JSONDecoder().decode(PluginCatalog.self, from: data)
    }
}
