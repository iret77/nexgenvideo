import SwiftUI

struct ChatHistoryCue {
    let symbol: String
    let color: Color
    let label: String
}

struct ChatHistoryList: View {
    let sessions: [ChatSession]
    let currentId: UUID?
    let cuesBySessionID: [UUID: ChatHistoryCue]
    let canSwitch: Bool
    let onSelect: (UUID) -> Void
    let onDelete: (UUID) -> Void
    /// Inline in the activity panel's Sessions tab: fills the tab instead of floating as a popover.
    var inline = false

    private var sideInset: CGFloat { inline ? AppTheme.ActivityPanel.cardInset : AppTheme.Spacing.md }

    @State private var query = ""
    @State private var pendingDeletion: ChatSession?

    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    var body: some View {
        chrome(list)
            .confirmationDialog(
                "Delete conversation?",
                isPresented: deletionIsPresented,
                titleVisibility: .visible
            ) {
                if let pendingDeletion {
                    Button("Delete “\(pendingDeletion.title)”", role: .destructive) {
                        guard canSwitch else { return }
                        onDelete(pendingDeletion.id)
                        self.pendingDeletion = nil
                    }.disabled(!canSwitch)
                        .reviewAcceptanceProbe("agent.history.delete-confirm", state: canSwitch, text: pendingDeletion.id.uuidString)
                }
                Button("Cancel", role: .cancel) { pendingDeletion = nil }
                    .reviewAcceptanceProbe("agent.history.delete-cancel")
            } message: {
                Text("This permanently removes the selected conversation from history.")
            }
    }

    @ViewBuilder
    private func chrome<V: View>(_ content: V) -> some View {
        if inline {
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            content
                .frame(width: AppTheme.ComponentSize.chatHistoryWidth)
                .glassEffect(.clear, in: .rect(cornerRadius: AppTheme.Radius.md))
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if sessions.isEmpty {
                Text("No conversations yet")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
                    .padding(AppTheme.Spacing.md)
            } else {
                searchField
                Rectangle()
                    .fill(AppTheme.Border.subtleColor)
                    .frame(height: AppTheme.BorderWidth.hairline)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                        ForEach(filteredSessions) { session in
                            row(session: session)
                        }
                    }
                }
                .scrollIndicators(.never)
                .frame(maxHeight: inline ? .infinity : AppTheme.ComponentSize.chatHistoryMaxHeight)
            }
        }
    }

    private var filteredSessions: [ChatSession] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return sessions }
        return sessions.filter { $0.title.localizedCaseInsensitiveContains(needle) }
    }

    private var deletionIsPresented: Binding<Bool> {
        Binding(
            get: { pendingDeletion != nil },
            set: { if !$0 { pendingDeletion = nil } }
        )
    }

    private var searchField: some View {
        HStack(spacing: AppTheme.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.mutedColor)
            TextField("Search conversations", text: $query)
                .textFieldStyle(.plain)
                .interfaceFont(size: AppTheme.Typography.ui)
        }
        .padding(.horizontal, sideInset)
        .padding(.vertical, AppTheme.Spacing.sm)
        .reviewAcceptanceProbe("agent.history.search", text: query)
    }

    private func row(session: ChatSession) -> some View {
        let isCurrent = session.id == currentId
        let cue = cuesBySessionID[session.id]
        let now = Date()
        let updated = now.timeIntervalSince(session.updatedAt) < 60 ? String(localized: "Just now")
            : Self.formatter.localizedString(for: session.updatedAt, relativeTo: now)
        return HStack(spacing: AppTheme.Spacing.smMd) {
            Button { onSelect(session.id) } label: {
                HStack(spacing: AppTheme.Spacing.sm) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text(session.title)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: isCurrent ? .semibold : .regular)
                            .foregroundStyle(AppTheme.Text.primaryColor)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: AppTheme.Spacing.xs) {
                            Text(updated)
                            if let cue {
                                Label(cue.label, systemImage: cue.symbol)
                                    .foregroundStyle(cue.color)
                            }
                        }
                        .interfaceFont(size: AppTheme.Typography.metadata)
                        .foregroundStyle(AppTheme.Text.tertiaryColor)
                    }
                    Spacer(minLength: AppTheme.Spacing.sm)
                    if isCurrent {
                        Image(systemName: "checkmark")
                            .foregroundStyle(AppTheme.Text.tertiaryColor)
                            .accessibilityLabel("Current")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(
                [session.title, updated, isCurrent ? "Current" : nil, cue?.label]
                    .compactMap { $0 }
                    .joined(separator: ", ")
            )
            .disabled(!canSwitch && !isCurrent)
            .reviewAcceptanceProbe("agent.history.select." + session.id.uuidString, state: canSwitch || isCurrent, text: session.title)
            Button { pendingDeletion = session } label: {
                Image(systemName: "trash")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.mutedColor)
            }
            .buttonStyle(.plain)
            .disabled(!canSwitch)
            .accessibilityLabel("Delete \(session.title)")
            .reviewAcceptanceProbe("agent.history.delete." + session.id.uuidString, state: canSwitch)
        }
        .padding(.horizontal, sideInset)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(isCurrent ? AppTheme.Accent.primary.opacity(AppTheme.Opacity.muted) : AppTheme.Background.clearColor)
    }
}
