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

    static func appending(_ event: Self, to events: [Self], limit: Int = 256) -> [Self] {
        if event.callID == nil, events.last?.callID == nil, events.last?.label == event.label { return events }
        return Array((events + [event]).suffix(limit))
    }

    static func toolCompletionLabel(tool: String, failed: Bool, continuesTurn: Bool) -> String? {
        if continuesTurn { return planningNextStep }
        return failed ? ToolRunPresentation.label(for: tool) + String(localized: " · rejected") : nil
    }

    static var planningNextStep: String { String(localized: "Planning the next step") }

    static func currentStep(_ events: [Self]) -> String? {
        events.last { $0.callID != nil && !$0.rejected && !$0.completed }?.label
            ?? events.last { $0.callID == nil && !$0.rejected }?.label
    }

    /// The step shown to the user: a rejected save the agent has not repeated yet reads as its correction.
    static func shownStep(_ events: [Self]) -> String? {
        if let running = events.last(where: { $0.callID != nil && !$0.rejected && !$0.completed }) { return running.label }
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

    static func target(tool: String, inputJSON: String) -> String? {
        guard let data = inputJSON.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let base = ToolRunPresentation.baseName(for: tool)
        guard ToolName(rawValue: base)?.isCanonicalArtifactWriter == true else {
            let identity = identity(args)
            return identity.isEmpty ? nil : identity.sorted().joined(separator: "|")
        }
        // The IDs inside a saved document are its content, not its target.
        let explicit = ["path", "artifact_path", "output_path", "target_path", "shot_id", "phase"]
            .compactMap { key in (args[key] as? String).map { key + "=" + $0 } }
        return explicit.isEmpty ? base : explicit.joined(separator: "|")
    }

    private static let identityKeys: Set<String> = [
        "action", "directive", "edge", "from", "gate", "key", "kind", "operation", "phase", "property", "query", "role",
        "target_phase", "tool", "trackIndex", "trackIndexes", "url",
    ]
    private static let identitySuffixes = ["Id", "Ids", "ID", "_id", "_ids", "Ref", "Refs", "_ref", "path", "Path", "Paths"]
    /// Named anew by every attempt.
    private static let attemptKeys: Set<String> = ["requestID", "draftTakeId"]

    /// Every argument that names what the call works on, nested entries included.
    private static func identity(_ value: Any, key: String = "") -> [String] {
        if let object = value as? [String: Any] { return object.flatMap { identity($0.value, key: $0.key) } }
        if let list = value as? [Any] { return list.flatMap { identity($0, key: key) } }
        guard !attemptKeys.contains(key), key == "id" || identityKeys.contains(key) || identitySuffixes.contains(where: { key.hasSuffix($0) })
        else { return [] }
        return ["\(key)=\(value)"]
    }

    /// Whether a later call of one tool repeats an earlier one; without proof it does not.
    static func repeats(tool: String, input: String, later: String, saves: Bool) -> Bool {
        let first = target(tool: tool, inputJSON: input)
        guard first == target(tool: tool, inputJSON: later) else { return false }
        if saves, first != nil { return true }
        guard let old = arguments(input), let new = arguments(later) else { return input == later }
        guard first != nil else { return NSDictionary(dictionary: old).isEqual(to: new) }
        return Set(old.keys).isSubset(of: new.keys)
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
        if failed {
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
