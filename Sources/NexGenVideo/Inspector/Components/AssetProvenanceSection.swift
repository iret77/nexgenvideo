import NexGenEngine
import SwiftUI

struct AssetProvenanceSection: View {
    let asset: MediaAsset
    /// The media inspector loads the origin once for all its parts; without one this section loads its own.
    var shared: Shared? = nil
    @State private var factsID = UUID()
    @Environment(EditorViewModel.self) private var editor
    @State private var ownRecord: MediaOriginRecord?
    @State private var originalFailure: String?
    @State private var checkingOriginal = false

    struct Shared { let record: MediaOriginRecord? }

    private var loadIdentity: MediaOriginRecord.Identity { .init(asset, editor: editor) }
    private var loadedReceipt: MediaOriginRecord? {
        let record = shared == nil ? ownRecord : shared?.record
        return record?.identity == loadIdentity ? record : nil
    }
    private var mediaDetails: Bool { shared != nil }
    private var resolvedInput: GenerationInput? { asset.generationInput ?? loadedReceipt?.input }
    private var loadFailure: String? { loadedReceipt?.failure }
    private var package: GenerationPackageV1? { loadedReceipt?.package }
    private var packageUnavailable: Bool { loadedReceipt.map { $0.package == nil } ?? false }

    private func projectReferenceStatus(_ index: Int) -> GenerationPackageInputs.ProjectReferenceStatus? {
        guard package != nil, let statuses = loadedReceipt?.projectReferences, statuses.indices.contains(index) else { return nil }
        return statuses[index]
    }

    private var events: [GenerationSpendEvent] {
        AssetProvenanceEvidence.events(for: resolvedInput, in: editor.generationLog.spendEvents)
    }

    var body: some View {
        Group {
            if mediaDetails { mediaFacts }
            provenanceContent
        }
        .task(id: loadIdentity) {
            let identity = loadIdentity
            originalFailure = nil
            guard !mediaDetails else { return }
            let loaded = await MediaOriginRecord.load(identity)
            guard !Task.isCancelled, loadIdentity == identity else { return }
            ownRecord = loaded
        }
    }

    private var provenanceContent: some View {
        Group {
            if let input = resolvedInput {
                InspectorSection("Origin") {
                    if !mediaDetails { row("Model", ModelRegistry.displayName(for: input.model)) }
                    row("Model ID", input.model)
                    if let target = package?.payload.target {
                        row("Provider", target.provider.displayName)
                        row("Route", target.transport.rawValue.uppercased())
                    } else if let recorded = events.last {
                        row("Provider", recorded.provider.displayName)
                        row("Route", recorded.transport.rawValue.uppercased())
                    } else if let routing = input.productionRouting {
                        row("Provider", GenerationProvider(rawValue: routing.providerID)?.displayName ?? "Unknown")
                        row("Route", ProviderTransport(rawValue: routing.transportID)?.rawValue.uppercased() ?? "Unknown")
                    } else {
                        row("Provider", "Unknown — no recorded route")
                        row("Route", "Unknown")
                    }
                    if !mediaDetails, let created = input.createdAt { row("Created", created.formatted(date: .abbreviated, time: .shortened)) }
                    row("Generation receipt", package != nil ? "Verified" : input.generationPackageID == nil ? "Not recorded" : packageUnavailable ? "Unavailable" : "Loading…")
                    if let revision = package?.payload.promptRevisionID { row("Prompt revision", revision) }
                    if !mediaDetails, let prompt = package?.payload.prompt { row("Submitted prompt", prompt, prompt: true) }
                    if let loadFailure {
                        Text(loadFailure).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                            .reviewAcceptanceProbe("asset.production-origin.error", text: loadFailure)
                    }
                }
                InspectorSection("Input Revisions") {
                    let references = package?.payload.references ?? input.referenceReceipts ?? []
                    if references.isEmpty {
                        row("References", input.referenceReceipts == nil && package == nil ? "Unknown — no recorded revisions" : "Not applicable — no reference inputs")
                    }
                    ForEach(references.indices, id: \.self) { index in
                        let reference = references[index]
                        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                            Text(referenceName(reference, index: index))
                                .interfaceFont(size: AppTheme.Typography.ui, weight: AppTheme.FontWeight.medium)
                            if let roles = package?.payload.referenceRoles, roles.indices.contains(index) {
                                row("Role", roles[index].replacingOccurrences(of: "_", with: " ").capitalized)
                            }
                            row("Source SHA-256", reference.sourceSHA256)
                            if reference.submittedSHA256 != reference.sourceSHA256 {
                                row("Submitted SHA-256", reference.submittedSHA256)
                            }
                            if GenerationPackageInputs.isProjectReference(reference) {
                                switch projectReferenceStatus(index) {
                                case .verified(let file)?:
                                    if file.type == .image {
                                        originalButton(reference.assetID) { showProjectOriginal(reference) }
                                    } else {
                                        row("Original", "In this project · " + file.path)
                                    }
                                case .missing?:
                                    row("Original", "Missing from this project")
                                case .changed?:
                                    row("Original", "Changed since this generation")
                                case .unverifiable?:
                                    row("Original", "Not verifiable for this generation")
                                case nil:
                                    row("Original", package == nil && !packageUnavailable && loadFailure == nil
                                        ? "Loading…" : "Unavailable without a verified generation receipt")
                                }
                            } else if let current = editor.mediaAssets.first(where: { $0.id == reference.assetID }) {
                                originalButton(current.id) { showOriginal(current, receipt: reference) }
                            } else {
                                row("Original", "Unavailable in this library")
                            }
                        }
                    }
                }
                if let originalFailure {
                    Text(originalFailure).foregroundStyle(AppTheme.Status.errorColor).textSelection(.enabled)
                        .reviewAcceptanceProbe("asset.original.error", text: originalFailure)
                }
                InspectorSection("Job and Cost") {
                    let jobs = Array(Set(events.compactMap(\.providerRequestId))).sorted()
                    row("Provider job", jobs.isEmpty ? "Not recorded" : jobs.joined(separator: "\n"))
                    let billed = events.filter { $0.kind == .charged }.compactMap(\.money).filter(\.isProviderBilled)
                    let reported = events.compactMap(\.providerCost)
                    if billed.isEmpty && reported.isEmpty {
                        row("Cost", "Unknown")
                    }
                    ForEach(billed.indices, id: \.self) { index in
                        row("Billed cost", money(billed[index]))
                    }
                    ForEach(reported.indices, id: \.self) { index in
                        row("Provider cost", "\(reported[index].amount.formatted(.number.precision(.fractionLength(0...2)))) \(reported[index].unit)")
                    }
                    if !billed.isEmpty {
                        row("Cost evidence", "Provider billing record")
                    } else if !reported.isEmpty {
                        row("Cost evidence", reported.map(\.source).joined(separator: "\n"))
                    }
                    if let estimate = package?.payload.estimate ?? events.first(where: { $0.kind == .reserved })?.money {
                        row("Estimate", money(estimate))
                    }
                }
            } else if let loadFailure {
                InspectorSection("Origin") { row("Source", "Unavailable — production provenance needs review")
                    Text(loadFailure).foregroundStyle(AppTheme.Text.secondaryColor).textSelection(.enabled)
                        .reviewAcceptanceProbe("asset.production-origin.error", text: loadFailure)
                }
            } else if loadedReceipt == nil {
                ProgressView("Reading source provenance…")
            } else {
                InspectorSection("Origin") {
                    row("Source", "Imported media")
                    row("Generation route", "Not applicable")
                }
            }
            if !mediaDetails, editor.usesProductionPlanningV2 { ProductionObjectLinksView(target: .media(asset.id)) }
        }
    }

    private var mediaFacts: some View {
        let rows = MediaInspectorFacts.rows(asset, input: resolvedInput)
        return AgentBlocksView(blocks: [.keyValue(title: nil, rows: rows)], messageID: factsID)
            .reviewAcceptanceProbe("media.asset.facts", text: rows.map { $0.0 + ": " + $0.1 }.joined(separator: "\n"))
    }

    private func showOriginal(_ current: MediaAsset, receipt: GenerationReferenceReceipt) {
        guard !checkingOriginal else { return }
        let identity = loadIdentity, id = current.id, url = current.url
        checkingOriginal = true; originalFailure = nil
        Task { @MainActor in
            defer { checkingOriginal = false }
            do {
                let hash = try await Task.detached(priority: .utility) { try FileDigest.sha256(of: url) }.value
                guard loadIdentity == identity, hash == receipt.sourceSHA256,
                      let original = editor.mediaAssets.first(where: { $0.id == id && $0.url == url }) else {
                    throw GateBlocked("The original input revision changed. Relink the recorded source before opening it.")
                }
                editor.selectMediaAsset(original)
            } catch { if loadIdentity == identity { originalFailure = error.localizedDescription } }
        }
    }

    private func showProjectOriginal(_ receipt: GenerationReferenceReceipt) {
        guard !checkingOriginal, let recorded = package, let home = editor.workingRoot else { return }
        let identity = loadIdentity
        checkingOriginal = true; originalFailure = nil
        Task { @MainActor in
            defer { checkingOriginal = false }
            do {
                let status = await Task.detached(priority: .utility) {
                    GenerationPackageInputs.projectReferenceStatus(receipt, package: recorded, home: home)
                }.value
                guard loadIdentity == identity, editor.workingRoot == home,
                      case .verified(let file)? = status, file.type == .image else {
                    throw GateBlocked(Self.projectOriginalFailure(status))
                }
                editor.openReferencePreview(ProjectReferenceImage(projectHome: home, path: file.path, name: file.name,
                    subject: .generationInput(assetID: file.id, sha256: file.sha256)))
            } catch { if loadIdentity == identity { originalFailure = error.localizedDescription } }
        }
    }

    private static func projectOriginalFailure(_ status: GenerationPackageInputs.ProjectReferenceStatus?) -> String {
        switch status {
        case .missing?: "The recorded project file is missing. Restore it before opening it."
        case .changed?: "The original input revision changed. Restore the recorded project file before opening it."
        default: "The original input can no longer be verified for this generation."
        }
    }

    private func originalButton(_ referenceID: String, action: @escaping () -> Void) -> some View {
        Button("Show Original", systemImage: "arrow.right", action: action)
            .buttonStyle(.inlineAction()).disabled(checkingOriginal)
            .reviewAcceptanceProbe("asset.\(asset.id).original.\(referenceID)", state: !checkingOriginal)
    }

    private func referenceName(_ reference: GenerationReferenceReceipt, index: Int) -> String {
        if let name = MediaFilename.normalized(reference.displayName), !MediaFilename.isContentAddressed(name) { return name }
        return editor.mediaAssets.first(where: { $0.id == reference.assetID })?.libraryDisplayName ?? "Reference \(index + 1)"
    }

    private func money(_ value: GenerationMoney) -> String {
        guard value.nativeAmount.isFinite, value.nativeAmount >= 0 else { return "Unavailable" }
        return String(format: "%.2f", value.nativeAmount) + " " + value.nativeCurrency
    }

    private func row(_ label: String, _ value: String, prompt: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xxs) {
            Text(label)
                .interfaceFont(size: AppTheme.Typography.metadata)
                .foregroundStyle(AppTheme.Text.secondaryColor)
            if prompt {
                PromptTextBlock(text: value, subject: asset.id)
            } else {
                Text(value)
                    .interfaceFont(size: AppTheme.Typography.ui)
                    .foregroundStyle(AppTheme.Text.primaryColor)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .reviewAcceptanceProbe("asset.\(asset.id).origin.\(label)", text: value)
    }
}
