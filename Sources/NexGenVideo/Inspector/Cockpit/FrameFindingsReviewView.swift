import SwiftUI
import NexGenEngine

struct FrameFindingsReviewView: View {
    @Environment(EditorViewModel.self) private var editor
    @State private var items: [Item] = []
    @State private var home: URL?
    @State private var failure: String?

    private var reviewImages: [ProductionImage] {
        guard let home, let root = DataRootResolver.dataRoot(of: home) else { return [] }
        return items.map { .init(id: $0.id, home: home, root: root, path: $0.audit.renderPath,
            title: $0.title, group: $0.audit.shotId, object: .shot($0.audit.shotId)) }
    }

    private struct Item: Identifiable, Sendable {
        let audit: FrameAudit
        let snapshot: String
        let title: String
        var id: String { audit.shotId + "/" + audit.role }
    }

    var body: some View {
        // The review page scrolls; a second scroll view here would cut the picture.
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            if let failure { Text(failure).foregroundStyle(AppTheme.Text.secondaryColor) }
            if home == editor.workingRoot {
                ForEach(items) { item in
                    FrameFindingsCard(audit: item.audit, snapshot: item.snapshot, title: item.title, project: home, images: reviewImages)
                        .id(item.snapshot)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .interfaceFont(size: AppTheme.Typography.ui)
        .task(id: "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision)") {
            let current = editor.workingRoot
            do {
                let loaded = try await Task.detached(priority: .utility) { () -> [Item] in
                    guard let current, let root = DataRootResolver.dataRoot(of: current),
                          FileManager.default.fileExists(atPath: root.appendingPathComponent(PipelineLayout.framesManifestFile).path) else { return [] }
                    let manifest = try loadFramesManifest(dataRoot: root)
                    let numbered = (try? ProductionPlanningLineageV2.projection(dataRoot: root))?.shots.map(\.id) ?? []
                    return try manifest.shots.flatMap { shot in
                        try shot.frames.compactMap { frame in
                            guard let audit = try loadFrameAudit(dataRoot: root, shotId: shot.shotId, frame: frame),
                                  !FrameAuditAcceptanceStoreV1.unresolvedChecks(audit).isEmpty else { return nil }
                            if (try? FrameAuditAcceptanceStoreV1.requireResolved(audit: audit, dataRoot: root)) != nil { return nil }
                            let name = numbered.firstIndex(of: shot.shotId).map { "Shot \($0 + 1)" } ?? shot.shotId
                            let role = switch audit.role {
                            case "start": String(localized: "Start frame")
                            case "end": String(localized: "End frame")
                            default: audit.role
                            }
                            return Item(audit: audit, snapshot: try FrameAuditAcceptanceStoreV1.snapshot(audit: audit, dataRoot: root),
                                title: "\(name) · \(role)")
                        }
                    }
                }.value
                guard !Task.isCancelled, current == editor.workingRoot else { return }
                home = current; items = loaded; failure = nil
            } catch {
                guard !Task.isCancelled, current == editor.workingRoot else { return }
                items = []; failure = "Frame findings need a current image and Production Design before they can be accepted."
            }
        }
    }
}

private struct FrameFindingsCard: View {
    @Environment(EditorViewModel.self) private var editor
    let audit: FrameAudit
    let snapshot: String
    let title: String
    let project: URL?
    let images: [ProductionImage]
    @State private var reason = ""
    @State private var busy = false
    @State private var expanded = false
    @State private var failure: String?
    @State private var readiness = NativeGateApprovalReadiness.blocked("Checking review readiness.")

    private var refreshID: String {
        let phase = project.flatMap { DataRootResolver.dataRoot(of: $0) }.flatMap {
            editor.pipelinePhaseRunCoordinator.runningPhase(projectRoot: $0)
        } ?? "idle"
        return "\(editor.workingRoot?.path ?? ""):\(editor.engineStateRevision):\(phase):\(snapshot)"
    }

    private var canAccept: Bool {
        !busy && readiness.isReady && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        DisclosureSection(probe: "frames.audit.open.\(audit.shotId).\(audit.role)", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                if let image = images.first(where: { $0.id == audit.shotId + "/" + audit.role }) {
                    ProductionImageThumbnail(image: image, images: images, backLabel: "Frame findings",
                        tileHeight: AppTheme.ComponentSize.productionStyleReviewMaxHeight)
                }
                ForEach(FrameAuditExpectations.reviewOrder(FrameAuditAcceptanceStoreV1.unresolvedChecks(audit)), id: \.self) { key in
                    if let check = audit.checks[key] {
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
                            if let title = FrameAuditExpectations.title(of: key) {
                                Text(title).fontWeight(AppTheme.FontWeight.semibold)
                                Text(check.expected)
                            } else {
                                Text(check.expected).fontWeight(AppTheme.FontWeight.semibold)
                            }
                            Text("Observed: " + check.observed)
                            if !check.note.isEmpty { Text(check.note).foregroundStyle(AppTheme.Text.secondaryColor) }
                        }
                    }
                }
                if let coverage = audit.checks[FrameInspectionCoverageV1.auditKey] {
                    Text("Checked: " + coverage.observed).foregroundStyle(AppTheme.Text.secondaryColor)
                }
                TextField("Reason for accepting these deviations", text: $reason)
                    .reviewAcceptanceProbe("frames.audit.reason.\(audit.shotId).\(audit.role)", text: reason)
                Button("Accept these deviations") {
                    busy = true
                    Task {
                        do {
                            try await NativeGateWriter.acceptFrameFindings(editor: editor, expectedProject: project, audit: audit, snapshot: snapshot, reason: reason)
                        } catch { failure = error.localizedDescription }
                        busy = false
                    }
                }
                .buttonStyle(InlineActionButtonStyle(variant: .approval))
                .disabled(!canAccept)
                .reviewAcceptanceProbe("frames.audit.accept.\(audit.shotId).\(audit.role)", state: canAccept)
                if let blocker = readiness.blocker { Text(blocker).foregroundStyle(AppTheme.Text.secondaryColor) }
                if let failure { Text(failure).foregroundStyle(AppTheme.Text.secondaryColor) }
            }
            .padding(.top, AppTheme.Spacing.sm)
        } label: {
            Text("Review deviations: \(title)")
        }
        .padding(AppTheme.Spacing.md)
        .task(id: refreshID) {
            readiness = .blocked("Checking review readiness.")
            let currentID = refreshID
            let value = await NativeGateWriter.frameFindingsReadiness(editor: editor, project: project, audit: audit, snapshot: snapshot)
            guard !Task.isCancelled, currentID == refreshID else { return }
            readiness = value
        }
    }
}
