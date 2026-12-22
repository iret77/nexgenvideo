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

    static func target(tool: String, inputJSON: String) -> String? {
        guard let data = inputJSON.data(using: .utf8),
              let args = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let explicit = ["file_path", "path", "artifact_path", "output_path", "target_path", "shot_id", "phase"]
            .compactMap { key in (args[key] as? String).map { key + "=" + $0 } }
        if !explicit.isEmpty { return explicit.joined(separator: "|") }
        let base = ToolRunPresentation.baseName(for: tool)
        return ToolName(rawValue: base)?.isCanonicalArtifactWriter == true ? base : nil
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
    static let unconfirmedAfterSeconds = 60

    let startedAt: Date
    let lastEventAt: Date?
    var providerConfirmedAt: Date? = nil

    var lastSignalAt: Date? { [lastEventAt, providerConfirmedAt].compactMap { $0 }.max() }

    func elapsed(at now: Date) -> Int { Self.seconds(from: startedAt, to: now) }
    func silence(at now: Date) -> Int { Self.seconds(from: lastSignalAt ?? startedAt, to: now) }
    func isUnconfirmed(at now: Date) -> Bool { silence(at: now) >= Self.unconfirmedAfterSeconds }

    static func seconds(from start: Date, to end: Date) -> Int { max(0, Int(end.timeIntervalSince(start))) }

    static func clock(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

struct AgentActivityProgressView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.projectPalette) private var palette
    let timing: AgentActivityTiming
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
                let unconfirmed = timing.isUnconfirmed(at: context.date)
                VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                    if unconfirmed {
                        Text("No response for \(AgentActivityTiming.clock(timing.silence(at: context.date))). The current state cannot be confirmed.")
                            .foregroundStyle(AppTheme.Status.warningColor)
                            .reviewAcceptanceProbe("agent.activity.unconfirmed")
                    }
                    DisclosureSection("Show activity", probe: "agent.activity.disclosure") {
                        log(at: context.date)
                    }
                }
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: unconfirmed) { _, isUnconfirmed in
                    let announcement = isUnconfirmed
                        ? "No recent response. The current state cannot be confirmed."
                        : "Response received"
                    AccessibilityNotification.Announcement(announcement).post()
                }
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
            Text("Elapsed \(AgentActivityTiming.clock(timing.elapsed(at: now)))")
            if let lastEventAt = timing.lastEventAt {
                Text("Last progress event \(Self.ago(lastEventAt, at: now)) ago")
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
