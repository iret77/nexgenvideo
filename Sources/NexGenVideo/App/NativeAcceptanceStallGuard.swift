import Darwin
import Dispatch
import Foundation
import HangStackSampler
import os

/// Step deadlines only end a hung step; a hosted Mac needs up to four times as long as macrunner.
enum NativeAcceptancePatience {
    static let factor = 4.0
}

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

/// Ends a native acceptance run whose main queue stops serving work. It ticks on its own queue, so a stalled main
/// thread cannot hold it back, and leaves the stalled stage, its pointer step and the thread stacks as evidence.
enum NativeAcceptanceStallGuard {
    /// Far above any main-queue work of an acceptance run, below the harness's idle and total limits.
    static let limitSeconds: TimeInterval = 60
    static let recordName = "native-stall.json"
    static let sampleName = "native-stall.sample.txt"
    static let layoutName = "native-stall-layout.json"
    private static let suspensionSeconds: TimeInterval = 3.5
    private static let stackCaptures = 3
    // Bounds the captures, so the run ends even if a capture never returns.
    private static let exitDeadlineSeconds: TimeInterval = 25

    private struct State: Sendable {
        var evidence: URL?
        var scale = 0.0
        var stage = "start"
        var step: String?
        var detail: String?
        var progress: NativeProgressJournal?
        var journals: [String: NativeProgressJournal] = [:]
        var ownsProcess = false
        var terminationHooked = false
        var probes = MainThreadHangProbeState(stallThreshold: NativeAcceptanceStallGuard.limitSeconds,
                                              monitorSuspensionThreshold: NativeAcceptanceStallGuard.suspensionSeconds)
        var fired = false
        var finished = false
    }

    private struct Stall: Sendable {
        let evidence: URL
        let scale: Double
        let seconds: TimeInterval
        let stage: String
        let step: String?
        let detail: String?
        let progress: NativeProgressJournal?

        var location: String {
            ([stage, step, detail].compactMap { $0 }).joined(separator: " › ")
        }

        var reason: String {
            "The main queue served no work for \(Int(seconds)) s during \(location); see \(NativeAcceptanceStallGuard.recordName)."
        }
    }

    private enum Action: Sendable {
        case none
        case ping(UInt64)
        case stall(Stall)
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    private static let queue = DispatchQueue(label: "de.h5ventures.nexgenvideo.acceptance-stall", qos: .userInitiated)
    nonisolated(unsafe) private static var termination: (any DispatchSourceSignal)?

    /// An acceptance run that owns this process lets its drivers' journals hook exit and SIGTERM; a unit test never does.
    static func ownProcess() {
        state.withLock { $0.ownsProcess = true }
    }

    /// Starts once per process on the main thread, which the stack capture needs to identify.
    static func start(evidence: URL, scale: Double) {
        ngv_sampler_initialize()
        ownProcess()
        let begins = state.withLock { current -> Bool in
            guard current.evidence == nil else { return false }
            current.evidence = evidence
            current.scale = scale
            return true
        }
        if begins {
            NativeLayoutTrace.start()
            queue.async { tick() }
        }
    }

    /// A new driver stage; it ends the previous stage's pointer step.
    static func enter(stage: String) {
        state.withLock { current in
            current.stage = stage
            current.step = nil
            current.detail = nil
        }
    }

    static func step(_ name: String?) {
        state.withLock { current in
            current.step = name
            current.detail = nil
        }
    }

    static func detail(_ name: String) {
        state.withLock { $0.detail = name }
    }

    /// The progress journal a driver last wrote; a stall records its failure in that journal's document.
    static func persisted(_ journal: NativeProgressJournal) {
        let hooks = state.withLock { current -> Bool in
            current.progress = journal
            current.journals[journal.file.standardizedFileURL.path] = journal
            let first = current.ownsProcess && !current.terminationHooked
            if first { current.terminationHooked = true }
            return first
        }
        if hooks { hookTermination() }
    }

    /// Writes every driver's whole progress document when the process exits or is terminated.
    private static func hookTermination() {
        atexit { NativeAcceptanceStallGuard.finishJournals() }
        // A caught signal, unlike an ignored one, is reset to the default in spawned children.
        signal(SIGTERM) { _ in }
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
        source.setEventHandler {
            NativeAcceptanceStallGuard.finishJournals()
            signal(SIGTERM, SIG_DFL)
            raise(SIGTERM)
        }
        source.resume()
        termination = source
    }

    private static func finishJournals() {
        for journal in state.withLock({ Array($0.journals.values) }) { journal.finish() }
    }

    private static func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let action = state.withLock { current -> Action in
            guard !current.fired, let evidence = current.evidence else { return .none }
            switch current.probes.tick(at: now) {
            case .ping(let id):
                return .ping(id)
            case .capture(let stallSeconds):
                current.fired = true
                return .stall(Stall(evidence: evidence, scale: current.scale, seconds: stallSeconds,
                                    stage: current.stage, step: current.step, detail: current.detail,
                                    progress: current.progress))
            case nil:
                return .none
            }
        }
        switch action {
        case .none:
            break
        case .ping(let id):
            DispatchQueue.main.async { answer(id) }
        case .stall(let stall):
            fire(stall)
            return
        }
        queue.asyncAfter(deadline: .now() + 1) { tick() }
    }

    private static func answer(_ id: UInt64) {
        state.withLock { $0.probes.acknowledge(id) }
    }

    private static func fire(_ stall: Stall) {
        markFailure(stall)
        write(record(stall, stacks: [], sample: "pending"), to: stall.evidence.appendingPathComponent(recordName))
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + exitDeadlineSeconds) {
            finish(stall, stacks: [], sample: "timedOut")
        }
        let traced = NativeLayoutTrace.read()
        var stacks: [[String: Any]] = []
        for index in 0..<stackCaptures {
            // Repeated captures tell a blocked main thread from one that keeps running.
            if index > 0 { Thread.sleep(forTimeInterval: 1) }
            let name = "native-stall-\(index).stacks"
            let result = stall.evidence.appendingPathComponent(name).path.withCString { ngv_capture_self($0) }
            stacks.append(["file": name, "result": Int(result)])
        }
        let later = NativeLayoutTrace.read()
        write(["entriesBeforeStacks": traced.total, "entriesAfterStacks": later.total,
               "latest": later.entries.map { entry -> [String: Any] in
                   ["uptime": entry.uptime, "kind": entry.kind, "id": entry.id,
                    "size": entry.size.map { [Double($0.width), Double($0.height)] } as Any? ?? NSNull()]
               }], to: stall.evidence.appendingPathComponent(layoutName))
        let sample = MainThreadHangWatchdog.captureProcessSample(to: stall.evidence.appendingPathComponent(sampleName))
        finish(stall, stacks: stacks, sample: sample)
    }

    private static func finish(_ stall: Stall, stacks: [[String: Any]], sample: String) {
        let finishes = state.withLock { current -> Bool in
            guard !current.finished else { return false }
            current.finished = true
            return true
        }
        guard finishes else { return }
        write(record(stall, stacks: stacks, sample: sample), to: stall.evidence.appendingPathComponent(recordName))
        let event: [String: Any] = ["event": "failed", "os": ProcessInfo.processInfo.operatingSystemVersionString,
                                    "scale": stall.scale, "reason": stall.reason, "stage": stall.stage]
        if let line = try? JSONSerialization.data(withJSONObject: event, options: [.sortedKeys]) {
            FileHandle.standardOutput.write(line + Data([10]))
        }
        _exit(2)
    }

    // The driver's own progress file names the failure and the stage it stopped in.
    private static func markFailure(_ stall: Stall) {
        stall.progress?.finish(failure: stall.reason, stage: stall.stage)
        finishJournals()
    }

    private static func record(_ stall: Stall, stacks: [[String: Any]], sample: String) -> [String: Any] {
        let root = stall.evidence.standardizedFileURL.path + "/"
        let progress = stall.progress.map { value -> String in
            let path = value.file.standardizedFileURL.path
            return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : value.file.lastPathComponent
        }
        return ["schema": "nexgenvideo/native-stall/1", "processID": Int(ProcessInfo.processInfo.processIdentifier),
                "reason": stall.reason, "stallSeconds": stall.seconds, "limitSeconds": limitSeconds,
                "stage": stall.stage, "step": stall.step as Any? ?? NSNull(), "detail": stall.detail as Any? ?? NSNull(),
                "progressFile": progress as Any? ?? NSNull(), "stacks": stacks,
                "sample": ["file": sampleName, "status": sample]]
    }

    private static func write(_ value: [String: Any], to url: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// A native driver's progress document, kept current in O(new data): each persist appends only the changed interactions
/// as one JSON line, and the whole document is written from the last persisted value when it is flushed, at exit,
/// on termination or on a stall. The lines hold what the document on disk does not yet contain.
final class NativeProgressJournal: @unchecked Sendable {
    let file: URL
    private let lines: URL
    private let lock = NSLock()
    private var handle: FileHandle?
    private var latest: [String: Any]?
    private var dirty = false

    init(file: URL) {
        self.file = file
        lines = file.deletingPathExtension().appendingPathExtension("journal.jsonl")
    }

    /// Records the value a driver just persisted and appends the line describing its change.
    func append(_ line: Data, value: [String: Any]) throws {
        lock.lock(); defer { lock.unlock() }
        latest = value
        dirty = true
        if handle == nil {
            guard FileManager.default.createFile(atPath: lines.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
            handle = try FileHandle(forWritingTo: lines)
        }
        try handle?.write(contentsOf: line)
    }

    /// Records and writes a whole value at once, as a driver's own failure does.
    func write(_ value: [String: Any]) throws {
        lock.lock(); defer { lock.unlock() }
        latest = value
        dirty = true
        try writeDocument(latest)
    }

    func flush() throws {
        lock.lock(); defer { lock.unlock() }
        try writeDocument(latest)
    }

    /// The process ends; a lock held by a stuck writer is not waited for, so the run still ends.
    func finish(failure: String? = nil, stage: String? = nil) {
        guard lock.lock(before: Date(timeIntervalSinceNow: 5)) else { return }
        defer { lock.unlock() }
        var value = latest
        if let failure, let stage {
            value?["failure"] = failure
            value?["stage"] = stage
            dirty = true
        }
        try? writeDocument(value)
    }

    private func writeDocument(_ value: [String: Any]?) throws {
        guard let value else { return }
        if dirty {
            let document = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
            try document.write(to: file, options: .atomic)
            dirty = false
        }
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: lines)
    }
}
