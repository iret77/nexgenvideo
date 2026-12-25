@testable import NexGenEngine

extension YAMLCoding {
    /// True when two YAML documents describe the same structure regardless of mapping key order.
    static func semanticYAMLEqual(_ lhs: String, _ rhs: String) throws -> Bool {
        try canonical(lhs) == canonical(rhs)
    }
}
