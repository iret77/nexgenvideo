import Foundation
import NexGenEngine

/// The mandatory route declaration of skill 3.6.0 (platform-ui-workflows §0 "Mandatory route
/// declaration"; SKILL Scope & version and rule 17): the RECEIPT line of a package's route.
///
/// It is derived only from the package's `GenerationRouteReceipt`, which the live catalog produced:
/// the access route is the receipt's transport, and the state is `live-checked <day>` only when the
/// receipt holds a live check of exactly this target. Without one, the line cites the newest stored
/// receipt of the same ledger prefix from the pinned knowledge's dated evidence as `from reference
/// <KEY>`; a stored receipt never turns into a live check and never makes a route executable.
struct GenerationRouteDeclaration: Sendable, Equatable {
    enum AccessRoute: String, Sendable {
        case api = "API"
        case mcp = "MCP"
    }

    enum State: Sendable, Equatable {
        /// A catalog check of exactly this target, observed on `date` (the check's UTC day).
        case liveChecked(date: String)
        /// No live check: the newest receipt the knowledge stores for this ledger prefix.
        case fromReference(ProductionKnowledgeEvidenceV1.LedgerKey)
        /// No live check and no stored receipt for this ledger prefix.
        case unverified
    }

    /// The ledger prefix of the route (`HF-MCP`, `FAL-API`): the skill's ledger prefix where it has
    /// one, otherwise `<PLATFORM>-<SURFACE>` per its KEY grammar.
    let ledgerPrefix: String
    let platform: String
    let accessRoute: AccessRoute
    /// The MCP tool or API endpoint the request goes to.
    let surface: String
    let model: String
    let mode: String
    /// The live checks the state rests on, as `scope source @ observedAt`.
    let checks: [String]
    let state: State

    init(
        receipt: GenerationRouteReceipt,
        modelName: String,
        operation: String,
        knowledge: ProductionKnowledgeArchiveV1?
    ) throws {
        let target = receipt.target
        let prefix = Self.ledgerPrefix(provider: target.provider, transport: target.transport)
        ledgerPrefix = prefix
        platform = target.provider.displayName
        accessRoute = target.transport == .mcp ? .mcp : .api
        surface = target.endpoint
        model = modelName
        mode = operation
        let live = receipt.state == .liveChecked ? receipt.checks : []
        checks = live.map { "\($0.scope.rawValue) \($0.source) @ \($0.observedAt)" }
        if let day = live.compactMap({ Self.day($0.observedAt) }).max() {
            state = .liveChecked(date: day)
        } else if let stored = try knowledge?.newestLedgerKey(prefix: prefix) {
            state = .fromReference(stored)
        } else {
            state = .unverified
        }
    }

    /// The route's KEY: today's check for a live check, the stored receipt otherwise; nil when the
    /// route has neither.
    var key: String? {
        switch state {
        case .liveChecked(let date): return "\(ledgerPrefix)@\(date)"
        case .fromReference(let stored): return stored.description
        case .unverified: return nil
        }
    }

    /// The receipt state as the skill writes it.
    var stateText: String {
        switch state {
        case .liveChecked(let date):
            return "live-checked \(date)"
        case .fromReference(let stored):
            return "from reference \(stored) (checked \(stored.date)), not live-checked this session; "
                + "confirm model and mode before running"
        case .unverified:
            return "not live-checked and no stored receipt for \(ledgerPrefix); "
                + "confirm model and mode before running"
        }
    }

    /// The RECEIPT line in SKILL order: KEY · platform → access route → surface/tool → model + mode
    /// [→ the live checks] · state. Account and vendor version are omitted: NGV knows neither, and the
    /// skill forbids manufacturing a version a provider does not publish.
    var receiptLine: String {
        var chain = [platform, accessRoute.rawValue, surface, "\(model) · \(mode)"]
        if !checks.isEmpty { chain.append(checks.joined(separator: ", ")) }
        let head = key.map { "\($0) · " } ?? ""
        return head + chain.joined(separator: " → ") + " · " + stateText
    }

    static func ledgerPrefix(provider: GenerationProvider, transport: ProviderTransport) -> String {
        let surface = transport == .mcp ? "MCP" : "API"
        switch provider {
        case .higgsfield: return "HF-\(surface)"
        case .fal: return "FAL-\(surface)"
        case .runway: return "RW-\(surface)"
        case .openart: return "OA-\(surface)"
        case .google: return "GEMINI-\(surface)"
        case .elevenlabs: return "ELEVENLABS-\(surface)"
        case .marble: return "MARBLE-\(surface)"
        case .ace: return "ACE-\(surface)"
        }
    }

    /// The `YYYY-MM-DD` day of an ISO 8601 observation time, nil when it has none.
    static func day(_ observedAt: String) -> String? {
        let day = String(observedAt.prefix(10))
        let characters = Array(day)
        guard characters.count == 10, characters[4] == "-", characters[7] == "-",
              characters.enumerated().allSatisfy({ [4, 7].contains($0.offset) || $0.element.isASCII && $0.element.isNumber })
        else { return nil }
        return day
    }
}
