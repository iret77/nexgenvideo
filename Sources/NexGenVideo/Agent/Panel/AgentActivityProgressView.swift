import SwiftUI

struct AgentActivityEvent: Equatable {
    let at: Date?
    let label: String
    var callID: String? = nil
    var operation: String? = nil
    var target: String? = nil
    var rejected = false
    var retried = false
    var detail: String? = nil
    var completed = false
    /// The runtime reported that this announced call runs now.
    var executing = false

    static func appending(_ event: Self, to events: [Self], limit: Int = 256) -> [Self] {
        if event.callID == nil, events.last?.callID == nil, events.last?.label == event.label { return events }
        return Array((events + [event]).suffix(limit))
    }

    static var planningNextStep: String { String(localized: "Planning the next step") }

    static func currentStep(_ events: [Self]) -> String? {
        running(events)?.label
            ?? events.last { $0.callID == nil && !$0.rejected }?.label
    }

    /// Of several announced calls, the one the runtime reports as running.
    private static func running(_ events: [Self]) -> Self? {
        let open = events.filter { $0.callID != nil && !$0.rejected && !$0.completed }
        return open.last { $0.executing } ?? open.last
    }

    static func executing(id: String, in events: [Self]) -> [Self] {
        guard let index = events.lastIndex(where: { $0.callID == id && !$0.rejected && !$0.completed }) else { return events }
        var events = events
        events[index].executing = true
        return events
    }

    /// The step shown to the user: a rejected save the agent has not repeated yet reads as its correction.
    static func shownStep(_ events: [Self]) -> String? {
        if let running = running(events) { return running.label }
        if let save = events.last(where: { $0.savedObject != nil }), save.rejected, let object = save.savedObject {
            return String(localized: "Correcting \(object)")
        }
        return currentStep(events)
    }

    private var savedObject: String? {
        guard let operation else { return nil }
        if operation == "Write" || operation == "Edit" { return String(localized: "the file") }
        return switch ToolName(rawValue: operation) {
        case .writeAnalysisInterpretation: String(localized: "the audio analysis")
        case .writeBrief: String(localized: "the brief")
        case .writeProductionDesign: String(localized: "the production design")
        case .writeTreatment: String(localized: "the treatment")
        case .writeScript: String(localized: "the script")
        case .writeStoryboardBundle: String(localized: "the storyboard")
        case .writeShotPlanningDraft: String(localized: "the shot plan")
        case .writeBible: String(localized: "the references")
        case .writeShotlist: String(localized: "the shot list")
        default: nil
        }
    }

    /// The identity of a call as one comparable string; nil when its arguments name no object.
    static func target(tool: String, inputJSON: String) -> String? {
        guard let args = arguments(inputJSON) else { return nil }
        let base = ToolRunPresentation.baseName(for: tool)
        let selecting = selectors(base, args)
        if selecting.isEmpty, isDocumentWriter(base) { return base }
        guard namesObject(selecting), let data = try? JSONSerialization.data(withJSONObject: selecting, options: .sortedKeys) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private static let fileTools: Set<String> = ["write", "edit", "multiedit", "notebookedit"]
    /// What a file tool writes; every other argument selects where.
    private static let fileContentKeys: Set<String> = ["content", "old_string", "new_string", "replace_all", "edits", "new_source", "cell_type"]
    /// A document writer replaces one project document, so all but these is its content.
    private static let documentSelectorKeys: Set<String> = [
        "path", "artifact_path", "output_path", "target_path", "shot_id", "phase", "project_dir",
    ]
    /// Arguments that change how a call works, never what it works on; any argument not listed selects.
    private static let freeKeys: Set<String> = [
        "maxFrames", "wordTimestamps", "coordinateGrid", "limit", "reason", "rationale", "notes", "expected_fingerprint",
    ]
    private static let objectKeys: Set<String> = ["id", "gate", "key", "phase", "query", "target_phase", "technique", "trackIndex", "trackIndexes", "url"]
    private static let objectSuffixes = ["Id", "Ids", "ID", "_id", "_ids", "Ref", "Refs", "_ref", "path", "Path", "Paths"]

    private static func isDocumentWriter(_ base: String) -> Bool { ToolName(rawValue: base)?.isCanonicalArtifactWriter == true }

    /// Whether the tool's result is a saved document.
    static func saves(tool: String) -> Bool {
        let base = ToolRunPresentation.baseName(for: tool)
        return isDocumentWriter(base) || fileTools.contains(base.lowercased())
    }

    private static func selectors(_ base: String, _ args: [String: Any]) -> [String: Any] {
        if isDocumentWriter(base) { return args.filter { documentSelectorKeys.contains($0.key) } }
        let ignored = fileTools.contains(base.lowercased()) ? fileContentKeys : freeKeys
        return args.filter { !ignored.contains($0.key) }
    }

    private static func namesObject(_ value: Any, key: String = "") -> Bool {
        if let object = value as? [String: Any] { return object.contains { namesObject($0.value, key: $0.key) } }
        if let list = value as? [Any] { return list.contains { namesObject($0, key: key) } }
        return objectKeys.contains(key) || objectSuffixes.contains { key.hasSuffix($0) }
    }

    /// Whether a later call of one tool repeats an earlier one; a differing or missing selecting argument means it does not.
    static func repeats(tool: String, input: String, later: String) -> Bool {
        guard let old = arguments(input), let new = arguments(later) else { return input == later }
        let base = ToolRunPresentation.baseName(for: tool)
        let before = selectors(base, old), after = selectors(base, new)
        let shared = after.filter { before[$0.key] != nil }
        if isDocumentWriter(base) {
            // Its selectors are optional, so an omitted one is no other document.
            return NSDictionary(dictionary: before.filter { after[$0.key] != nil }).isEqual(to: shared)
        }
        guard NSDictionary(dictionary: before).isEqual(to: shared) else { return false }
        if saves(tool: base), !namesObject(before) { return NSDictionary(dictionary: old).isEqual(to: new) }
        // An added argument completes the call only when both already name the same object; a phase holds many.
        let objects = before.filter { !["phase", "target_phase"].contains($0.key) }
        return after.count == shared.count || (!saves(tool: base) && namesObject(objects))
    }

    private static func arguments(_ inputJSON: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(inputJSON.utf8))) as? [String: Any]
    }

    static func startingCall(id: String, tool: String, inputJSON: String, at: Date, in events: [Self]) -> [Self] {
        guard !events.contains(where: { $0.callID == id }) else { return events }
        var events = events
        let operation = ToolRunPresentation.baseName(for: tool)
        let target = target(tool: tool, inputJSON: inputJSON)
        if let target, let index = events.lastIndex(where: {
            $0.rejected && !$0.retried && $0.operation == operation && $0.target == target && $0.callID != id
        }) {
            events[index].retried = true
            events[index] = Self(at: events[index].at, label: events[index].label + String(localized: " · retried"),
                callID: events[index].callID, operation: operation, target: target,
                rejected: true, retried: true, detail: events[index].detail)
        }
        return appending(Self(at: at, label: ToolRunPresentation.label(for: tool, inputJSON: inputJSON),
            callID: id, operation: operation, target: target), to: events)
    }

    static func completingCall(id: String?, tool: String, failed: Bool, continuesTurn: Bool,
                               detail: String?, at: Date, in events: [Self]) -> [Self] {
        var events = events
        let call = id.flatMap { id in events.last { $0.callID == id && !$0.rejected } }
        if let index = events.lastIndex(where: { $0.callID == id && !$0.rejected }) { events[index].completed = true }
        // A call that never ran failed at nothing.
        if failed, !AgentToolOutcome.wasNotRun(detail) {
            events = appending(Self(at: at, label: (call?.label ?? ToolRunPresentation.label(for: tool))
                + String(localized: " · rejected"), callID: id,
                operation: call?.operation ?? ToolRunPresentation.baseName(for: tool), target: call?.target,
                rejected: true, detail: detail), to: events)
        }
        if continuesTurn { events = appending(Self(at: at, label: planningNextStep), to: events) }
        return events
    }
}

struct AgentActivityTiming: Equatable {
    static let quietAfterSeconds = 60
    /// No failure limit has been measured yet, so this stays above every silence a working agent has shown.
    static let lostAfterSeconds = 600

    let startedAt: Date
    let lastEventAt: Date?
    var providerConfirmedAt: Date? = nil
    var lifeSignAt: Date? = nil

    var lastSignalAt: Date? { [lastEventAt, providerConfirmedAt, lifeSignAt].compactMap { $0 }.max() }

    func elapsed(at now: Date) -> Int { Self.seconds(from: startedAt, to: now) }
    func silence(at now: Date) -> Int { Self.seconds(from: lastSignalAt ?? startedAt, to: now) }
    func isQuiet(at now: Date) -> Bool { silence(at: now) >= Self.quietAfterSeconds }
    func isLost(at now: Date) -> Bool { silence(at: now) >= Self.lostAfterSeconds }

    static func seconds(from start: Date, to end: Date) -> Int { max(0, Int(end.timeIntervalSince(start))) }

    static func clock(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// What running work tells the user about its duration; silence alone is never shown as a problem.
enum AgentActivityWork: Equatable {
    case agent, provider, host

    func note(quiet: Bool) -> String? {
        switch (self, quiet) {
        case (.agent, false): String(localized: "This can take several minutes.")
        case (.provider, true): String(localized: "Waiting for the provider. You don't need to do anything.")
        case (.agent, true), (.host, true): String(localized: "Still running. You don't need to do anything.")
        case (.provider, false), (.host, false): nil
        }
    }
}

struct AgentActivityProgressView: View {
    @Environment(\.projectPalette) private var palette
    let timing: AgentActivityTiming
    let work: AgentActivityWork
    let completed: Int
    let total: Int
    var scope: String = "in this operation"
    /// Replaces "N of M" where the count names a stage in progress instead of finished units.
    var countLabel: String? = nil
    let events: [AgentActivityEvent]
    /// Inside the live card the card's padding applies and the log scrolls within its own bound.
    var inCard = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            if total > 0 {
                let count = countLabel ?? "\(completed) of \(total) \(scope)"
                ProgressView(value: Double(min(completed, total)), total: Double(total))
                    .progressViewStyle(.linear)
                    .tint(palette.accent)
                    .accessibilityLabel(count)
                Text(count)
                    .lineLimit(1)
                    .reviewAcceptanceProbe("agent.live.stage", text: count)
            }
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let quiet = timing.isQuiet(at: context.date)
                let elapsed = AgentActivityTiming.clock(timing.elapsed(at: context.date))
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text([elapsed, work.note(quiet: quiet)].compactMap { $0 }.joined(separator: " · "))
                        .accessibilityLabel([String(localized: "Elapsed \(elapsed)"), work.note(quiet: quiet)]
                            .compactMap { $0 }.joined(separator: ". "))
                        .reviewAcceptanceProbe("agent.activity.state", text: quiet ? "quiet" : "working")
                    DisclosureSection("Show activity", probe: "agent.activity.disclosure") {
                        log(at: context.date)
                    }
                }
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .interfaceFont(size: AppTheme.Typography.ui)
        .foregroundStyle(AppTheme.Text.secondaryColor)
        .padding(.horizontal, inCard ? AppTheme.Spacing.none : AppTheme.Spacing.mdLg)
        .padding(.bottom, inCard ? AppTheme.Spacing.none : AppTheme.Spacing.sm)
    }

    @ViewBuilder private func log(at now: Date) -> some View {
        if inCard {
            ScrollView { entries(at: now) }
                .frame(maxHeight: AppTheme.ActivityPanel.liveEventsMaxHeight)
        } else {
            entries(at: now)
        }
    }

    private func entries(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            if let lastEventAt = timing.lastEventAt {
                Text("Last progress event \(Self.ago(lastEventAt, at: now)) ago")
            }
            if let sign = timing.lifeSignAt, sign > timing.lastEventAt ?? timing.startedAt {
                Text("Last sign of activity \(Self.ago(sign, at: now)) ago")
            }
            if let confirmed = timing.providerConfirmedAt {
                Text("Provider reports running · \(Self.ago(confirmed, at: now)) ago")
            }
            ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    Text(eventText(event)).fixedSize(horizontal: false, vertical: true)
                    if let detail = event.detail {
                        DisclosureSection("Show details") { Text(detail).textSelection(.enabled) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func eventText(_ event: AgentActivityEvent) -> String {
        guard let at = event.at else { return event.label }
        return "\(AgentActivityTiming.clock(AgentActivityTiming.seconds(from: timing.startedAt, to: at))) · \(event.label)"
    }

    private static func ago(_ date: Date, at now: Date) -> String {
        AgentActivityTiming.clock(AgentActivityTiming.seconds(from: date, to: now))
    }
}
