@testable import NexGenEngine

/// Loads packs into one engine registry for the pack tests.
final class PackRegistry {
    let engine = EngineRegistry()

    func load(_ pack: Pack) {
        pack.register(engine)
    }
}
