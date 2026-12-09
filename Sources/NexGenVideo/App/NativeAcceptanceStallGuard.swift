import Darwin
import Dispatch
import Foundation
import HangStackSampler
import os

/// Ends a native acceptance run whose main queue stops serving work. It ticks on its own queue, so a stalled main
/// thread cannot hold it back, and leaves the stalled stage, its pointer step and the thread stacks as evidence.
enum NativeAcceptanceStallGuard {
    /// Far above any main-queue work of an acceptance run, below the harness's idle and total limits.
    static let limitSeconds: TimeInterval = 60
    static let recordName = "native-stall.json"
    static let sampleName = "native-stall.sample.txt"
    private static let suspensionSeconds: TimeInterval = 3.5
    private static let stackCaptures = 3
    // Bounds the captures, so the run ends even if a capture never returns.
    private static let exitDeadlineSeconds: TimeInterval = 25

    private struct Progress: Sendable {
        let file: URL
        let document: Data
    }

    private struct State: Sendable {
        var evidence: URL?
        var scale = 0.0
        var stage = "start"
        var step: String?
        var detail: String?
        var progress: Progress?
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
        let progress: Progress?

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

    /// Starts once per process on the main thread, which the stack capture needs to identify.
    static func start(evidence: URL, scale: Double) {
        ngv_sampler_initialize()
        let begins = state.withLock { current -> Bool in
            guard current.evidence == nil else { return false }
            current.evidence = evidence
            current.scale = scale
            return true
        }
        if begins { queue.async { tick() } }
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

    /// The progress document a driver last wrote; a stall records its failure there.
    static func persisted(_ document: Data, to file: URL) {
        state.withLock { $0.progress = Progress(file: file, document: document) }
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
        var stacks: [[String: Any]] = []
        for index in 0..<stackCaptures {
            // Repeated captures tell a blocked main thread from one that keeps running.
            if index > 0 { Thread.sleep(forTimeInterval: 1) }
            let name = "native-stall-\(index).stacks"
            let result = stall.evidence.appendingPathComponent(name).path.withCString { ngv_capture_self($0) }
            stacks.append(["file": name, "result": Int(result)])
        }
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
        guard let progress = stall.progress,
              var document = try? JSONSerialization.jsonObject(with: progress.document) as? [String: Any] else { return }
        document["failure"] = stall.reason
        document["stage"] = stall.stage
        write(document, to: progress.file)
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
