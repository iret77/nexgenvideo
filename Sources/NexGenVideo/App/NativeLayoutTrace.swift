import Foundation
import os

/// The latest updates and sizes of the acceptance probes. A stalled main thread that keeps adding entries shows which
/// view never settles; one that adds none loops inside the framework.
enum NativeLayoutTrace {
    struct Entry: Sendable {
        let uptime: TimeInterval
        let kind: String
        let id: String
        let size: CGSize?
    }

    struct Reading: Sendable {
        var total = 0
        var entries: [Entry] = []
    }

    private struct State: Sendable {
        var active = false
        var total = 0
        var ring: [Entry] = []
    }

    private static let capacity = 512
    private static let state = OSAllocatedUnfairLock(initialState: State())

    static func start() { state.withLock { $0.active = true } }

    static func note(_ kind: String, id: String, size: CGSize? = nil) {
        let uptime = ProcessInfo.processInfo.systemUptime
        state.withLock { current in
            guard current.active else { return }
            let entry = Entry(uptime: uptime, kind: kind, id: id, size: size)
            if current.ring.count < capacity { current.ring.append(entry) } else { current.ring[current.total % capacity] = entry }
            current.total += 1
        }
    }

    /// Oldest entry first.
    static func read() -> Reading {
        state.withLock { current in
            let start = current.ring.count < capacity ? 0 : current.total % capacity
            return Reading(total: current.total, entries: Array(current.ring[start...] + current.ring[..<start]))
        }
    }
}
