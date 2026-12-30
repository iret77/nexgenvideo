import AppKit
import SwiftUI

enum NewProjectFormat: Identifiable, Equatable {
    case generic
    case loaded(InstalledPack)
    case catalog(PluginCatalog.Entry)

    var id: String? {
        switch self {
        case .generic: nil
        case .loaded(let pack): pack.name
        case .catalog(let entry): entry.id
        }
    }

    static func options(
        loaded: [InstalledPack], catalog: [PluginCatalog.Entry], appVersion: String?
    ) -> [Self] {
        let loadedIDs = Set(loaded.map(\.name))
        let available = PluginManager.selectCompatiblePerPack(
            catalog, appVersion: appVersion, includeUnavailable: false
        ).filter { !loadedIDs.contains($0.id) }.sorted {
            switch $0.displayName.localizedCaseInsensitiveCompare($1.displayName) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: $0.id < $1.id
            }
        }
        return [.generic] + loaded.map(Self.loaded) + available.map(Self.catalog)
    }

    /// Why formats are missing from the list, shown beside the local install. A nil `catalog` is a failed fetch.
    static func missingPackReason(
        loaded: [InstalledPack], catalog: [PluginCatalog.Entry]?, appVersion: String?
    ) -> String? {
        guard let catalog else { return "The plugin library is unreachable." }
        let names = namesWithoutCompatiblePack(loaded: loaded, catalog: catalog, appVersion: appVersion)
        return names.isEmpty ? nil : "No \(names.joined(separator: ", ")) pack fits this version of NexGenVideo."
    }

    /// Catalog formats without any version for this app, by display name.
    static func namesWithoutCompatiblePack(
        loaded: [InstalledPack], catalog: [PluginCatalog.Entry], appVersion: String?
    ) -> [String] {
        let loadedIDs = Set(loaded.map(\.name))
        return PluginManager.selectCompatiblePerPack(catalog, appVersion: appVersion)
            .filter { !loadedIDs.contains($0.id) && PluginManager.installableEntry($0, appVersion: appVersion) == nil }
            .map(\.displayName).sorted()
    }
}

struct NewProjectFormatSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: String? = nil   // nil = generic
    @State private var options = NewProjectFormat.options(
        loaded: InstalledPack.all, catalog: [], appVersion: AppVersion.marketing
    )
    @State private var missingPackReason: String?
    @State private var loading = true
    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.lg) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                HStack {
                    Text("Choose a format")
                        .interfaceFont(size: AppTheme.Typography.section, weight: AppTheme.FontWeight.semibold)
                        .foregroundStyle(AppTheme.Text.primaryColor)
                    if loading {
                        ProgressView().controlSize(.small).padding(.leading, AppTheme.Spacing.xs)
                            .accessibilityIdentifier("home.format.loading")
                    }
                }
                Text("The format shapes your production workflow. It's set when you create the project — you can't switch it once production has started.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ScrollView {
                VStack(spacing: AppTheme.Spacing.mdLg) {
                    ForEach(options) { option in
                        switch option {
                        case .generic:
                            optionCard(id: nil, title: "Generic",
                                       subtitle: "Free-form AI editing — no fixed pipeline.", badge: nil)
                        case .loaded(let pack):
                            optionCard(id: pack.name, title: pack.displayName,
                                       subtitle: pack.benefit ?? pack.tagline ?? "", badge: pack.headerImage())
                        case .catalog(let entry):
                            optionCard(id: entry.id, title: entry.displayName,
                                       subtitle: entry.benefit ?? entry.tagline, badge: nil, catalog: entry)
                        }
                    }
                }
                .padding(.vertical, AppTheme.Spacing.xxs)
            }
            .frame(
                minHeight: AppTheme.ComponentSize.formatSheetCardListMinHeight,
                maxHeight: AppTheme.ComponentSize.formatSheetCardListMaxHeight
            )

            if let missingPackReason {
                HStack(spacing: AppTheme.Spacing.md) {
                    Text(missingPackReason)
                        .interfaceFont(size: AppTheme.Typography.ui)
                        .foregroundStyle(AppTheme.Text.secondaryColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Button("Install Format Pack…") {
                        finish(create: false)
                        LocalPackImport.presentPanel()
                    }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .reviewAcceptanceProbe("home.format.install-pack")
                }
            }

            HStack {
                Button("Cancel") { finish(create: false) }
                    .buttonStyle(.capsule(.secondary, size: .regular))
                    .keyboardShortcut(.cancelAction)
                    .reviewAcceptanceProbe("home.format.cancel")
                Spacer()
                Button("Create") { finish(create: true) }
                    .buttonStyle(.capsule(.prominent, size: .regular))
                    .keyboardShortcut(.defaultAction)
                    .reviewAcceptanceProbe("home.format.create", text: loading ? "loading" : "ready")
            }
        }
        .padding(AppTheme.Spacing.xl)
        .frame(width: AppTheme.ComponentSize.formatSheetWidth)
        .task {
            let result = await PluginCatalogService.fetch()
            guard !Task.isCancelled, !finished else { return }
            let catalog = try? result.get().plugins
            options = NewProjectFormat.options(
                loaded: InstalledPack.all, catalog: catalog ?? [], appVersion: AppVersion.marketing
            )
            missingPackReason = NewProjectFormat.missingPackReason(
                loaded: InstalledPack.all, catalog: catalog, appVersion: AppVersion.marketing
            )
            loading = false
        }
    }

    private func finish(create: Bool) {
        guard !finished else { return }
        finished = true
        dismiss()
        if create { AppState.shared.createNewProject(format: selected) }
    }

    /// Native banner aspect (728×193) — the hero frame matches it so a badge fills the full
    /// card width with no letterbox and no side crop.
    private func optionCard(id: String?, title: String, subtitle: String, badge: NSImage?,
                            catalog: PluginCatalog.Entry? = nil) -> some View {
        let isSelected = selected == id
        let accent = InstalledPack.named(id)?.palette.accent ?? AppTheme.Accent.primary
        return Button { selected = id } label: {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
                Group {
                    if let catalog {
                        PluginBadgeView(displayName: title, badgeURL: PluginManager.catalogBadge(catalog.badge), chrome: false)
                    } else if let badge {
                        // Banner art is authored at the hero aspect, so fit (not fill) shows all of it —
                        // fill shaves a subpixel row off the bottom when the frame height rounds down.
                        Image(nsImage: badge).resizable().scaledToFit()
                    } else {
                        AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle)
                            .overlay(
                                Image(systemName: "wand.and.stars")
                                    .interfaceFont(size: AppTheme.IconSize.lg)
                                    .foregroundStyle(AppTheme.Text.tertiaryColor)
                            )
                    }
                }
                .frame(maxWidth: .infinity)
                .aspectRatio(AppTheme.ComponentSize.pluginBadgeAspect, contentMode: .fit)
                .clipped()

                HStack(spacing: AppTheme.Spacing.md) {
                    VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                        Text(title)
                            .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.semibold)
                            .foregroundStyle(AppTheme.Text.primaryColor)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .interfaceFont(size: AppTheme.Typography.ui)
                                .foregroundStyle(AppTheme.Text.tertiaryColor)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: AppTheme.Spacing.sm)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .interfaceFont(size: AppTheme.Typography.title)
                        .foregroundStyle(isSelected ? AppTheme.Accent.primary : AppTheme.Text.mutedColor)
                }
                .padding(AppTheme.Spacing.mdLg)
            }
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .fill(isSelected ? accent.opacity(AppTheme.Opacity.faint)
                                     : AppTheme.Text.primaryColor.opacity(AppTheme.Opacity.subtle))
            )
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.md)
                    .strokeBorder(isSelected ? AppTheme.Accent.primary : AppTheme.Border.subtleColor,
                                  lineWidth: isSelected ? AppTheme.BorderWidth.thin : AppTheme.BorderWidth.hairline)
            )
            .contentShape(RoundedRectangle(cornerRadius: AppTheme.Radius.md))
        }
        .buttonStyle(.plain)
        .reviewAcceptanceProbe("home.format." + (id ?? "generic"), text: isSelected ? "selected" : "unselected")
    }
}
