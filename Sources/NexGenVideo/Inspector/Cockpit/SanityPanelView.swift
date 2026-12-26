import NexGenEngine
import SwiftUI

// Read-only Sanity cockpit panel: one row per rule with the picture of its first shot; the full
// check texts sit behind Details. CockpitDataService.sanity maps "no shotlist" to a gentle placeholder.

struct SanityPanelView: View {
    @Environment(EditorViewModel.self) private var editor

    private enum LoadState: Equatable {
        case idle
        case loading
        case loaded(SanityData?)
        case failed(CockpitError)
    }

    @State private var state: LoadState = .idle
    @State private var loadToken = 0
    /// The shots' pictures by shot; nil until they are looked up.
    @State private var pictures: [String: ProductionShotPicture]?

    var body: some View {
        VStack(spacing: AppTheme.Spacing.none) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .task(id: editor.projectURL) { await load() }
        .onChange(of: editor.engineStateRevision) { _, _ in Task { await load() } }
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .idle, .loading:
            centeredProgress()
        case .failed(let error):
            CockpitStateView.error(error, title: "Couldn't run sanity",
                                   subject: "the sanity report",
                                   activePack: InstalledPack.named(editor.activePluginName),
                                   startProduction: { editor.startProduction() },
                                   isStarting: editor.productionStarting, hasProduction: editor.hasProductionPipeline) { Task { await load() } }
        case .loaded(nil):
            CockpitStateView.empty(icon: "checklist.unchecked", title: "Nothing to check",
                                   message: "Sanity runs once this project has a shotlist.")
        case .loaded(.some(let data)):
            loadedBody(data)
        }
    }

    @ViewBuilder
    private func loadedBody(_ data: SanityData) -> some View {
        let rules = data.rules, pictures = self.pictures
        if rules.isEmpty {
            CockpitStateView.empty(icon: "checkmark.seal", title: "All clear",
                                   message: "No consistency issues found.")
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                    Text(data.summary)
                        .foregroundStyle(AppTheme.Text.mutedColor)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    ForEach(rules) { rule in
                        if rule.id != rules.first?.id { AppDivider() }
                        ruleRow(rule, pictures: pictures)
                    }
                }
                .interfaceFont(size: AppTheme.Typography.ui)
                .padding(.horizontal, AppTheme.Spacing.lg)
                .padding(.vertical, AppTheme.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func ruleRow(_ rule: SanityRule, pictures: [String: ProductionShotPicture]?) -> some View {
        let key = rule.code.rawValue + "." + (rule.shotID ?? "project")
        return ReviewFindingRow(line: rule.line,
            place: rule.shotNumber.map { String(localized: "Shot \($0)") },
            weight: rule.code.level == .error ? .blocking : .note, meaning: label(rule.code.level),
            probe: "sanity.finding." + key, probeText: rule.code.level.rawValue + ": " + rule.line,
            detailsProbe: "sanity.details." + key) {
            if let shot = rule.shotID {
                let picture: ProductionShotPicture? = pictures.map { $0[shot] ?? ProductionShotPicture.missing }
                ReviewFindingPicture(content: picture?.content, image: picture.flatMap { image($0, rule: rule, shot: shot) },
                    backLabel: "Sanity Check", selected: editor.inspectedObject == .shot(shot), probe: "sanity.picture." + key)
            }
        } action: {
            EmptyView()
        } details: {
            Text(label(rule.code.level))
            ForEach(Array(rule.messages.enumerated()), id: \.offset) { _, message in
                Text(message)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } open: {
            // A finding points at a shot — clicking it inspects that shot (docs/UI_UX_CONCEPT.md §4).
            if let shot = rule.shotID {
                editor.inspectedObject = .shot(shot)
                editor.revealInspector()
            }
        }
    }

    /// A frame or sketch opens in the image viewer; footage has no still file to open.
    private func image(_ picture: ProductionShotPicture, rule: SanityRule, shot: String) -> ProductionImage? {
        guard let home = editor.workingRoot, case .picture(let source) = picture.content, source.isImage else { return nil }
        let title = [rule.shotNumber.map { String(localized: "Shot \($0)") }, picture.name].compactMap { $0 }.joined(separator: " · ")
        return .init(id: "sanity/" + shot, home: home, root: source.root, path: source.path, title: title, group: "sanity",
            sha256: source.sha256, object: .shot(shot))
    }

    private func label(_ level: Level) -> String {
        switch level {
        case .error: String(localized: "Problem")
        case .warn: String(localized: "Warning")
        case .info: String(localized: "Note")
        }
    }

    private func centeredProgress() -> some View {
        VStack { Spacer(); ProgressView().controlSize(.small); Spacer() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func load() async {
        guard let dir = editor.workingRoot else {
            state = .failed(.noProject)
            return
        }
        loadToken += 1
        let token = loadToken
        state = .loading
        pictures = nil
        let result = await CockpitDataService.sanity(projectDir: dir)
        guard token == loadToken else { return }
        switch result {
        case .success(let data):
            state = .loaded(data)
            guard let data, data.rules.contains(where: { $0.shotID != nil }) else { return }
            let framesApproved = editor.projectState?.phases.contains { $0.phase == "frames" && $0.approved && $0.approvalCurrent } == true
            let found = await data.pictures(home: dir, framesApproved: framesApproved)
            if token == loadToken { pictures = found }
        case .failure(let error): state = .failed(error)
        }
    }
}
