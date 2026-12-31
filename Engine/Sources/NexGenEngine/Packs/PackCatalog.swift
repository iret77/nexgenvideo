import Foundation

/// The runtime registry of loaded format packs.
///
/// Packs are no longer compiled into the app: each ships as a signed `.ngvpack`
/// bundle, is loaded from disk by the host at startup (see the app's
/// `PluginLoader`), and registers itself here via `register(_:)`. The compiled-in
/// list is therefore EMPTY — every pack comes from the plugin library. The read
/// surface (`all`, `pack(named:)`, `registry(activePack:)`, `projectDirs`) is
/// unchanged, so the app-side wiring (get_ui_contract)
/// keeps resolving the active pack the same way; it just sees whatever is loaded.
public enum PackCatalog {
    /// Thread-safe backing store — the app registers packs on the main thread at
    /// launch, but `registry(activePack:)` is read from background tasks too.
    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var byName: [String: Pack] = [:]
        private var order: [String] = []
        private var revisions: [String: UInt64] = [:]
        private var nextRevision: UInt64 = 0

        func register(_ pack: Pack) {
            lock.lock(); defer { lock.unlock() }
            if byName[pack.name] == nil { order.append(pack.name) }
            byName[pack.name] = pack  // last-write-wins (a reload/update replaces in place)
            nextRevision &+= 1
            revisions[pack.name] = nextRevision
        }

        func remove(named name: String) {
            lock.lock(); defer { lock.unlock() }
            guard byName.removeValue(forKey: name) != nil else { return }
            order.removeAll { $0 == name }
            revisions[name] = nil
        }

        func removeAll() {
            lock.lock(); defer { lock.unlock() }
            byName.removeAll()
            order.removeAll()
            revisions.removeAll()
        }

        var all: [Pack] {
            lock.lock(); defer { lock.unlock() }
            return order.compactMap { byName[$0] }
        }

        func pack(named name: String) -> Pack? {
            lock.lock(); defer { lock.unlock() }
            return byName[name]
        }

        func revision(named name: String) -> UInt64 {
            lock.lock(); defer { lock.unlock() }
            return revisions[name, default: 0]
        }
    }

    private static let store = Store()

    /// Register a pack loaded from a `.ngvpack`. Idempotent by `name`
    /// (last-write-wins) so re-registering an updated build replaces it in place.
    public static func register(_ pack: Pack) { store.register(pack) }

    /// Drop one registered pack — for tests that register their own.
    public static func remove(named name: String) { store.remove(named: name) }

    /// Drop every registered pack — for tests that need a clean slate.
    public static func removeAll() { store.removeAll() }

    /// Every loaded pack, registration order.
    public static var all: [Pack] { store.all }

    /// The loaded pack whose `name` matches, or nil (the generic workflow).
    public static func pack(named name: String?) -> Pack? {
        guard let name else { return nil }
        return store.pack(named: name)
    }

    public static func revision(named name: String) -> UInt64 {
        store.revision(named: name)
    }

    /// An `EngineRegistry` with the active pack's contributions folded in
    /// (phases/dirs/uiContract/duration policy). Empty without an active or loaded pack.
    public static func registry(activePack name: String?) -> EngineRegistry {
        let registry = EngineRegistry()
        pack(named: name)?.register(registry)
        return registry
    }

    /// The active pack's extra project-layout subdirs (music: audio/lyrics/
    /// analysis), for `ProjectScaffold.initProject(extraDirs:)`. Empty when none.
    public static func projectDirs(activePack name: String?) -> [String] {
        guard let pack = pack(named: name) else { return [] }
        let registry = EngineRegistry()
        pack.register(registry)
        return registry.projectDirs
    }
}
