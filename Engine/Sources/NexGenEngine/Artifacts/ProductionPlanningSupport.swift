import Foundation

public enum ProductionPlanningError: Error, LocalizedError, Sendable, Equatable {
    case invalid(String)
    case stale(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let field): "Invalid production planning field: \(field)."
        case .stale(let artifact): "Production planning evidence changed: \(artifact)."
        }
    }
}

/// One broken planning rule: its field code, and for the agent where it is, what was received and what the rule asks for.
public struct PlanningViolationV1: Sendable, Equatable {
    public let field: String
    public let detail: String

    public init(field: String, detail: String) {
        self.field = field
        self.detail = detail
    }
}

/// Collects every broken rule in checking order. `throwFirst` keeps the one-field error gates and stores report.
struct PlanningViolationCollector {
    private(set) var violations: [PlanningViolationV1] = []

    @discardableResult
    mutating func require(_ condition: Bool, _ field: String, _ detail: @autoclosure () -> String) -> Bool {
        if !condition { violations.append(.init(field: field, detail: detail())) }
        return condition
    }

    /// A check that throws its own field code; `context` says where it applies.
    @discardableResult
    mutating func attempt(_ context: String, _ check: () throws -> Void) -> Bool {
        do {
            try check()
            return true
        } catch ProductionPlanningError.invalid(let field) {
            violations.append(.init(field: field, detail: "\(context) breaks the rule for \(field)\(Self.rules[field].map { ": " + $0 } ?? "")."))
        } catch ProductionPlanningError.stale(let artifact) {
            violations.append(.init(field: artifact, detail: "\(context) changed since it was read: \(artifact)."))
        } catch {
            violations.append(.init(field: context, detail: "\(context): \(error.localizedDescription)"))
        }
        return false
    }

    @discardableResult
    mutating func text(_ value: String?, _ field: String, _ name: String) -> Bool {
        require((try? PlanningValidation.text(value ?? "", field)) != nil, field, "\(name) is \(value == nil ? "missing" : "empty"); it needs text.")
    }

    @discardableResult
    mutating func identifier(_ value: String, _ field: String, _ name: String) -> Bool {
        require((try? PlanningValidation.identifier(value, field)) != nil, field,
                "\(name) is \(Self.quoted(value)); an ID is not empty and uses only A-Z, a-z, 0-9, '-', '.' and '_'.")
    }

    @discardableResult
    mutating func unique(_ values: [String], _ field: String, _ name: String) -> Bool {
        var seen = Set<String>(), repeated: [String] = []
        for value in values where !seen.insert(value).inserted && !repeated.contains(value) { repeated.append(value) }
        let distinct = require(repeated.isEmpty, field, "\(name) repeat \(Self.list(repeated)); each must occur once.")
        let filled = require(values.allSatisfy { (try? PlanningValidation.text($0, field)) != nil }, field, "\(name) contain an empty entry.")
        return distinct && filled
    }

    @discardableResult
    mutating func reference(_ value: CanonicalArtifactReferenceV1, _ name: String) -> Bool {
        attempt("\(name) \(Self.quoted(value.path))") { try PlanningValidation.reference(value) }
    }

    func throwFirst() throws {
        if let first = violations.first { throw ProductionPlanningError.invalid(first.field) }
    }

    static func quoted(_ value: String) -> String { "\"\(value.count > 80 ? String(value.prefix(80)) + "…" : value)\"" }

    static func list(_ values: some Sequence<String>) -> String { values.map(quoted).joined(separator: ", ") }

    /// The rules of the throwing helpers, by the field code they report.
    private static let rules = [
        "interval": "a start is 0 or later and a duration is greater than 0",
        "interval.overflow": "start plus duration must stay within a 64-bit integer",
        "timebase.ticksPerSecond": "ticksPerSecond is between 1 and 2147483647",
        "timebase.fps": "fpsNumerator and fpsDenominator are greater than 0",
        "timebase.frameTicks": "one frame is a whole number of ticks, so ticksPerSecond × fpsDenominator is divisible by fpsNumerator",
        "path": "a path is relative to the project, without empty, '.' or '..' parts",
        "reference.id": "an ID is not empty and uses only A-Z, a-z, 0-9, '-', '.' and '_'",
        "reference.role": "a role needs text",
        "reference.sha256": "a SHA-256 has 64 lowercase hexadecimal characters",
        "plan_shot_id": "a shot ID is \"shot-\" followed by the lowercase UUID the host assigned",
    ]
}

public struct RationalTimebaseV1: Codable, Sendable, Equatable {
    public let ticksPerSecond: Int64
    public let fpsNumerator: Int64
    public let fpsDenominator: Int64

    public init(ticksPerSecond: Int64, fpsNumerator: Int64, fpsDenominator: Int64 = 1) {
        self.ticksPerSecond = ticksPerSecond
        self.fpsNumerator = fpsNumerator
        self.fpsDenominator = fpsDenominator
    }

    public func validate() throws {
        try PlanningValidation.require(ticksPerSecond > 0 && ticksPerSecond <= Int64(Int32.max), "timebase.ticksPerSecond")
        try PlanningValidation.require(fpsNumerator > 0 && fpsDenominator > 0, "timebase.fps")
        let product = ticksPerSecond.multipliedReportingOverflow(by: fpsDenominator)
        try PlanningValidation.require(!product.overflow && product.partialValue % fpsNumerator == 0, "timebase.frameTicks")
    }

    public func seconds(for ticks: Int64) -> Double {
        Double(ticks) / Double(ticksPerSecond)
    }

    public func representsSameTime(_ ticks: Int64, as otherTicks: Int64, timebase other: Self) -> Bool {
        guard ticksPerSecond > 0, other.ticksPerSecond > 0,
              ticksPerSecond <= Int64(Int32.max), other.ticksPerSecond <= Int64(Int32.max),
              ticks / ticksPerSecond == otherTicks / other.ticksPerSecond else { return false }
        return (ticks % ticksPerSecond) * other.ticksPerSecond == (otherTicks % other.ticksPerSecond) * ticksPerSecond
    }

    public var framesPerSecond: Double { Double(fpsNumerator) / Double(fpsDenominator) }
}

public struct SourceFootageRangeV1: Codable, Sendable, Equatable {
    public let source: CanonicalArtifactReferenceV1
    public let timebase: RationalTimebaseV1
    public let startTicks: Int64
    public let durationTicks: Int64

    public init(source: CanonicalArtifactReferenceV1, timebase: RationalTimebaseV1, startTicks: Int64, durationTicks: Int64) {
        self.source = source
        self.timebase = timebase
        self.startTicks = startTicks
        self.durationTicks = durationTicks
    }

    public func validate() throws {
        try PlanningValidation.reference(source)
        try timebase.validate()
        _ = try PlanningValidation.end(start: startTicks, duration: durationTicks)
    }
}

public struct PlanningArtifactHeaderV1: Codable, Sendable, Equatable {
    public enum Origin: String, Codable, Sendable {
        case agentProposal, agentRevision, userSupplied, userRevision, adopted
    }

    public let projectID: String
    public let revision: Int
    public let origin: Origin
    public let inputs: [CanonicalArtifactReferenceV1]

    public init(projectID: String, revision: Int, origin: Origin, inputs: [CanonicalArtifactReferenceV1]) {
        self.projectID = projectID
        self.revision = revision
        self.origin = origin
        self.inputs = inputs
    }

    public func validate() throws {
        try PlanningValidation.text(projectID, "header.projectID")
        try PlanningValidation.require(revision > 0, "header.revision")
        try PlanningValidation.unique(inputs.map(\.id), "header.inputs.id")
        try PlanningValidation.unique(inputs.map(\.path), "header.inputs.path")
        for input in inputs { try PlanningValidation.reference(input) }
    }

    public func requireCurrentInputs(dataRoot: URL) throws {
        try validate()
        for input in inputs {
            _ = try ProjectLocalFile.requireHash(input.sha256, at: input.path, dataRoot: dataRoot)
        }
    }
}

public enum PlanningValidation {
    static func require(_ condition: Bool, _ field: String) throws {
        guard condition else { throw ProductionPlanningError.invalid(field) }
    }

    static func text(_ value: String, _ field: String) throws {
        try require(!value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, field)
    }

    static func identifier(_ value: String, _ field: String) throws {
        try require(!value.isEmpty && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        }, field)
    }

    public static func shotID(_ value: String) throws {
        guard value.hasPrefix("shot-"), let uuid = UUID(uuidString: String(value.dropFirst(5))),
              value == "shot-" + uuid.uuidString.lowercased() else {
            throw ProductionPlanningError.invalid("plan_shot_id")
        }
    }

    static func unique(_ values: [String], _ field: String) throws {
        try require(Set(values).count == values.count, field)
        for value in values { try text(value, field) }
    }

    static func hash(_ value: String, _ field: String) throws {
        try require(value.count == 64 && value.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }, field)
    }

    static func path(_ value: String) throws {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        try require(!value.isEmpty && !value.hasPrefix("/") && !value.contains("\\")
            && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
            && parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }), "path")
    }

    static func reference(_ value: CanonicalArtifactReferenceV1) throws {
        try identifier(value.id, "reference.id")
        try text(value.role, "reference.role")
        try path(value.path)
        try hash(value.sha256, "reference.sha256")
    }

    static func end(start: Int64, duration: Int64) throws -> Int64 {
        try require(start >= 0 && duration > 0, "interval")
        let sum = start.addingReportingOverflow(duration)
        try require(!sum.overflow, "interval.overflow")
        return sum.partialValue
    }
}
