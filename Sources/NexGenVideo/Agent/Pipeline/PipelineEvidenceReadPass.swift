import Foundation
import NexGenEngine

/// One read-only look at the production evidence. The phase requirement, its lineage and the live cut all rest on the same
/// render review, selected takes and assembly, and each take asks for the review again; inside a pass each is verified once.
/// Never wrap a write or an approval in one: those verify anew at every checkpoint.
final class PipelineEvidenceReadPass: @unchecked Sendable {
    enum Check: Hashable, Sendable {
        case renderReview(approval: Bool)
        case selectedTake(shotID: String)
        case assembly
    }

    private struct Key: Hashable { let root: String; let check: Check }
    private final class Stored<Value> {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    @TaskLocal static var current: PipelineEvidenceReadPass?

    private let lock = NSLock()
    private var results: [Key: AnyObject] = [:]
    private var counts: [Check: Int] = [:]

    /// How often each check really ran in this pass.
    var verifications: [Check: Int] { lock.withLock { counts } }

    func reading<T>(digests: FileDigestReadinessCache, _ body: () throws -> T) throws -> T {
        try Self.$current.withValue(self) {
            try PipelineRenderRecordWriter.reading(digests: digests, body)
        }
    }

    /// Only a passed check is kept; a failed one runs again and reports its own reason.
    func once<Value>(_ check: Check, dataRoot: URL, verify: () throws -> Value) throws -> Value {
        let key = Key(root: dataRoot.standardizedFileURL.path, check: check)
        if let known = lock.withLock({ results[key] }) as? Stored<Value> { return known.value }
        lock.withLock { counts[check, default: 0] += 1 }
        let value = try verify()
        lock.withLock { results[key] = Stored(value) }
        return value
    }
}
