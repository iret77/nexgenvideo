import SwiftUI
import NexGenEngine

struct ProductionStyleReviewView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var snapshot: Snapshot?
    @State private var failed = false
    @State private var expanded = false

    private struct RefreshID: Hashable {
        let project: URL?
        let revision: Int
    }

    private struct Snapshot: Sendable {
        let home: URL
        let style: ResolvedProductionStyleV1
        let director: String
        let signature: String?
        let approved: Bool

        struct Row {
            let title: String
            let value: String
            var reason: String?
        }

        var rows: [Row] {
            var rows = style.dimensions.map { Row(title: $0.dimension.title, value: $0.value, reason: $0.reason) }
            if let signature { rows.insert(Row(title: String(localized: "Signature"), value: signature), at: 0) }
            return rows
        }

        static func read(home: URL) throws -> Self? {
            guard let root = DataRootResolver.dataRoot(of: home),
                  let style = try ProductionStyleStoreV1.load(dataRoot: root) else { return nil }
            let catalog = try EngineProductionKnowledgeResourcesV1.loadCatalog(dataRoot: root)
            let entries = catalog.library(id: "film-production-blueprints")?.entries ?? []
            let gates = try YAMLArtifactStore(dataRoot: root).load(Gates.self, at: PipelineLayout.gatesFile)
            return Self(home: home, style: style,
                director: entries.first { $0.id.rawValue == style.selection.directorID }?.title ?? style.selection.directorID,
                signature: style.selection.signatureID.flatMap { id in entries.first { $0.id.rawValue == id }?.title },
                approved: gates.get("production_design").approved)
        }
    }

    var body: some View {
        // SwiftUI runs no task on an empty Group, and only that task loads the snapshot.
        VStack(alignment: .leading, spacing: AppTheme.Spacing.none) {
            if let snapshot, snapshot.home == editor.workingRoot {
                DisclosureSection(probe: "style.disclosure", isExpanded: $expanded) { details(snapshot) } label: {
                    heading(snapshot)
                }
                .interfaceFont(size: AppTheme.Typography.ui)
                .foregroundStyle(AppTheme.Text.primaryColor)
                .padding(AppTheme.Spacing.md)
                AppDivider()
            } else if failed {
                Text("The production style needs to be updated before review.")
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .padding(AppTheme.Spacing.md)
            }
        }
        .task(id: RefreshID(project: editor.workingRoot, revision: editor.engineStateRevision)) {
            guard let home = editor.workingRoot else { snapshot = nil; failed = false; return }
            do {
                let value = try await Task.detached(priority: .utility) { try Snapshot.read(home: home) }.value
                guard !Task.isCancelled, editor.workingRoot == home else { return }
                if snapshot == nil { expanded = value?.approved == false }
                snapshot = value
                failed = false
            } catch {
                guard !Task.isCancelled, editor.workingRoot == home else { return }
                snapshot = nil
                failed = true
            }
        }
    }

    private func heading(_ snapshot: Snapshot) -> some View {
        HStack {
            Text("Production style").fontWeight(AppTheme.FontWeight.semibold)
            Spacer(minLength: AppTheme.Spacing.sm)
            Text(snapshot.approved ? "Approved" : "Proposed")
                .foregroundStyle(AppTheme.Text.secondaryColor)
        }
    }

    private func details(_ snapshot: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            Text(snapshot.director).fontWeight(AppTheme.FontWeight.semibold)
                .lineLimit(1).truncationMode(.tail).help(snapshot.director)
            Grid(alignment: .leading, horizontalSpacing: AppTheme.Spacing.mdLg, verticalSpacing: AppTheme.Spacing.sm) {
                ForEach(snapshot.rows, id: \.title) { row in
                    GridRow {
                        Text(row.title).foregroundStyle(AppTheme.Text.tertiaryColor).fixedSize()
                        Text(row.value.replacingOccurrences(of: "\n", with: " "))
                            .lineLimit(1).truncationMode(.tail).help(row.value)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            DisclosureSection("Why this style") { reasons(snapshot) }
            if snapshot.approved { TimelineStyleReviewView() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, AppTheme.Spacing.sm)
    }

    /// Every value in full with its reason; a row shows only what fits its line.
    @ViewBuilder
    private func reasons(_ snapshot: Snapshot) -> some View {
        Text(snapshot.director)
        ForEach(snapshot.rows, id: \.title) { row in
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                Text(row.title).foregroundStyle(AppTheme.Text.tertiaryColor)
                Text(row.value)
                if let reason = row.reason {
                    Text(reason).foregroundStyle(AppTheme.Text.secondaryColor)
                }
            }
        }
        if editor.declaredPluginName == "musicvideo" {
            Text("The approved original song determines the music and timing.")
        }
    }
}

extension ProductionStyleDimensionV1 {
    var title: String {
        switch self {
        case .character: String(localized: "Overall feel")
        case .composition: String(localized: "Composition")
        case .camera: String(localized: "Camera")
        case .editing: String(localized: "Editing")
        case .lighting: String(localized: "Lighting")
        case .color: String(localized: "Color")
        case .timing: String(localized: "Timing")
        case .sound: String(localized: "Sound direction")
        }
    }
}
