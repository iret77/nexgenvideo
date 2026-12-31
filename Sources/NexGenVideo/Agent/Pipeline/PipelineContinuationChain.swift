import Foundation
import NexGenEngine

/// A continued shot rests on the selected take of its predecessor, which rests on the one before. Checked from the last shot
/// down, every link nests one full check inside the other and a long chain runs out of stack. Here the first shot of the chain
/// is checked first and each later one finds its predecessor's result, passed or failed.
/// Results live only for the outermost check that started them, so every checkpoint still verifies the whole chain anew.
final class PipelineContinuationChain: @unchecked Sendable {
    private struct Key: Hashable { let root: String; let shotID: String }

    @TaskLocal private static var current: PipelineContinuationChain?

    private let lock = NSLock()
    private var results: [Key: Any] = [:]
    private var ordered: Set<Key> = []

    /// Shares the results of one synchronous check that asks for several shots of a chain. Never wrap a write.
    static func sharing<Value>(_ body: () throws -> Value) throws -> Value {
        guard current == nil else { return try body() }
        return try $current.withValue(PipelineContinuationChain(), operation: body)
    }

    /// The take of one shot, or the result this check already has for it.
    static func selected<Selected>(_ shotID: String, dataRoot: URL, verify: () throws -> Selected) throws -> Selected {
        guard let chain = current else { return try verify() }
        let key = Key(root: dataRoot.standardizedFileURL.path, shotID: shotID)
        if let known = chain.lock.withLock({ chain.results[key] }) as? Result<Selected, any Error> { return try known.get() }
        let value = try verify()
        chain.lock.withLock { chain.results[key] = Result<Selected, any Error>.success(value) }
        return value
    }

    /// Runs `body`, the check of `shotID`, once every predecessor has its result. `select` must ask through `selected`.
    static func predecessorsFirst<Selected, Value>(
        of shotID: String, chains: [ProductionPlanProjectionV1.ChainBinding], dataRoot: URL,
        select: (String) throws -> Selected, _ body: () throws -> Value
    ) throws -> Value {
        var predecessors: [String] = [], seen: Set = [shotID]
        while let next = chains.first(where: { $0.shotID == predecessors.last ?? shotID })?.predecessorShotID,
              seen.insert(next).inserted { predecessors.append(next) }
        guard !predecessors.isEmpty else { return try body() }
        return try sharing {
            guard let chain = current else { return try body() }
            let root = dataRoot.standardizedFileURL.path
            // A shot already in order is being checked further up; its predecessors have their results.
            let isNew = chain.lock.withLock { chain.ordered.insert(Key(root: root, shotID: shotID)).inserted }
            guard isNew else { return try body() }
            for predecessor in predecessors.reversed() {
                let key = Key(root: root, shotID: predecessor)
                guard chain.lock.withLock({ chain.ordered.insert(key).inserted && chain.results[key] == nil }) else { continue }
                do { _ = try select(predecessor) }
                catch let error as CancellationError { throw error }
                catch { chain.lock.withLock { chain.results[key] = Result<Selected, any Error>.failure(error) } }
            }
            return try body()
        }
    }
}
